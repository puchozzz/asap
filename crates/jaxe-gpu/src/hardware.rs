//! `asap.exe hardware`: what this PC's D3D12 device really offers, as JSON,
//! for the launcher (recommendations, which FSR / frame generation options
//! can work) and the technical report. Every value is asked of D3D12/DXGI on
//! the same adapter ASAP renders with; a query that fails is `null`.

use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D12::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::core::Interface;

/// JSON string escaping for the few free-text fields.
fn quote(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn feature<T: Default>(device: &ID3D12Device, which: D3D12_FEATURE) -> Option<T> {
    let mut data = T::default();
    // SAFETY: `data` is the structure of `which`, with its size.
    unsafe { device.CheckFeatureSupport(which, (&raw mut data).cast(), size_of::<T>() as u32) }.ok()?;
    Some(data)
}

fn opt<T: std::fmt::Display>(v: Option<T>) -> String {
    v.map_or_else(|| "null".into(), |v| v.to_string())
}

/// RDNA generation from the PCI device ID ranges AMD uses (null when not
/// recognised; the launcher then goes by the name).
fn rdna(vendor: u32, device: u32) -> Option<&'static str> {
    if vendor != 0x1002 {
        return None;
    }
    match device {
        0x73a0..=0x73ff | 0x7400..=0x743f | 0x163f | 0x164d | 0x1681 => Some("RDNA2"),
        0x7440..=0x74ff | 0x15bf | 0x15c8 | 0x1900 | 0x1901 => Some("RDNA3"),
        0x7550..=0x75ff => Some("RDNA4"),
        0x7310..=0x734f => Some("RDNA1"),
        _ => None,
    }
}

fn shader_model(device: &ID3D12Device) -> Option<String> {
    // Ask from the newest the headers know down: the runtime answers with
    // the highest it supports at or below the one asked.
    for asked in [D3D_SHADER_MODEL_6_8, D3D_SHADER_MODEL_6_7, D3D_SHADER_MODEL_6_6, D3D_SHADER_MODEL_6_5, D3D_SHADER_MODEL_6_0] {
        let mut sm = D3D12_FEATURE_DATA_SHADER_MODEL { HighestShaderModel: asked };
        // SAFETY: a correctly sized feature structure.
        if unsafe { device.CheckFeatureSupport(D3D12_FEATURE_SHADER_MODEL, (&raw mut sm).cast(), size_of_val(&sm) as u32) }
            .is_ok()
        {
            let v = sm.HighestShaderModel.0;
            return Some(format!("{}.{}", v >> 4, v & 0xf));
        }
    }
    None
}

fn max_feature_level(device: &ID3D12Device) -> Option<String> {
    let levels = [D3D_FEATURE_LEVEL_12_2, D3D_FEATURE_LEVEL_12_1, D3D_FEATURE_LEVEL_12_0];
    let mut data = D3D12_FEATURE_DATA_FEATURE_LEVELS {
        NumFeatureLevels: levels.len() as u32,
        pFeatureLevelsRequested: levels.as_ptr(),
        MaxSupportedFeatureLevel: D3D_FEATURE_LEVEL_12_0,
    };
    // SAFETY: the structure points at `levels`, alive for the call.
    unsafe { device.CheckFeatureSupport(D3D12_FEATURE_FEATURE_LEVELS, (&raw mut data).cast(), size_of_val(&data) as u32) }
        .ok()?;
    let v = data.MaxSupportedFeatureLevel.0 as u32;
    Some(format!("{}_{}", v >> 12, (v >> 8) & 0xf))
}

/// The UMD driver version DXGI reports, as `a.b.c.d`.
fn driver_version(adapter: &IDXGIAdapter3) -> Option<String> {
    // SAFETY: plain query.
    let v = unsafe { adapter.CheckInterfaceSupport(&IDXGIDevice::IID) }.ok()? as u64;
    Some(format!("{}.{}.{}.{}", v >> 48, (v >> 32) & 0xffff, (v >> 16) & 0xffff, v & 0xffff))
}

/// Which D3D12Core.dll the process loaded: the Agility runtime beside the
/// executable or the system's.
fn d3d12_core_path() -> Option<String> {
    use windows::Win32::System::LibraryLoader::{GetModuleFileNameW, GetModuleHandleW};
    // SAFETY: plain module queries into a local buffer.
    unsafe {
        let module = GetModuleHandleW(windows::core::w!("D3D12Core.dll")).ok()?;
        let mut path = [0u16; 520];
        let len = GetModuleFileNameW(Some(module), &mut path) as usize;
        (len > 0).then(|| String::from_utf16_lossy(&path[..len]))
    }
}

fn tearing(factory: &IDXGIFactory4) -> Option<bool> {
    let factory5 = factory.cast::<IDXGIFactory5>().ok()?;
    let mut supported = 0u32;
    // SAFETY: a u32 for DXGI_FEATURE_PRESENT_ALLOW_TEARING.
    unsafe { factory5.CheckFeatureSupport(DXGI_FEATURE_PRESENT_ALLOW_TEARING, (&raw mut supported).cast(), 4) }.ok()?;
    Some(supported != 0)
}

/// The report, one JSON object. `Err` only when no D3D12 device can be made
/// at all (said why).
pub fn report() -> Result<String, String> {
    let device = jaxe_shader::emit::host::create_preferred_device().map_err(|e| format!("no D3D12 device: {e}"))?;
    // SAFETY: plain DXGI queries.
    let factory: IDXGIFactory4 =
        unsafe { CreateDXGIFactory2(DXGI_CREATE_FACTORY_FLAGS(0)) }.map_err(|e| format!("DXGI: {e}"))?;
    // SAFETY: as above.
    let adapter: Option<IDXGIAdapter3> = unsafe { factory.EnumAdapterByLuid(device.GetAdapterLuid()) }.ok();
    // SAFETY: as above.
    let desc = adapter.as_ref().and_then(|a| unsafe { a.GetDesc1() }.ok());
    let name = desc.as_ref().map(|d| String::from_utf16_lossy(&d.Description).trim_end_matches('\0').to_owned());
    let (vendor, device_id) = desc.as_ref().map_or((0, 0), |d| (d.VendorId, d.DeviceId));
    let o: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS);
    let o1: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS1> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS1);
    let o5: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS5> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS5);
    let o6: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS6> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS6);
    let o7: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS7> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS7);
    let o12: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS12> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS12);
    let o16: Option<D3D12_FEATURE_DATA_D3D12_OPTIONS16> = feature(&device, D3D12_FEATURE_D3D12_OPTIONS16);
    let arch: Option<D3D12_FEATURE_DATA_ARCHITECTURE1> = feature(&device, D3D12_FEATURE_ARCHITECTURE1);
    let core = d3d12_core_path();
    let agility = core.as_deref().map(|p| {
        let p = p.to_ascii_lowercase();
        p.contains("\\d3d12\\d3d12core.dll") && !p.contains("\\system32\\")
    });
    Ok(format!(
        concat!(
            "{{\"adapter\":{},\"vendor_id\":\"{:#06x}\",\"device_id\":\"{:#06x}\",\"architecture\":{},",
            "\"dedicated_vram_bytes\":{},\"shared_memory_bytes\":{},\"driver_version\":{},",
            "\"max_feature_level\":{},\"shader_model\":{},\"resource_binding_tier\":{},\"tiled_resources_tier\":{},",
            "\"wave_ops\":{},\"wave_lanes_min\":{},\"wave_lanes_max\":{},\"total_lanes\":{},",
            "\"raytracing_tier\":{},\"variable_shading_rate_tier\":{},\"mesh_shader_tier\":{},",
            "\"sampler_feedback_tier\":{},\"enhanced_barriers\":{},\"gpu_upload_heap\":{},\"uma\":{},",
            "\"tearing\":{},\"agility_runtime\":{},\"d3d12_core\":{}}}"
        ),
        opt(name.as_deref().map(quote)),
        vendor,
        device_id,
        opt(rdna(vendor, device_id).map(quote)),
        opt(desc.as_ref().map(|d| d.DedicatedVideoMemory)),
        opt(desc.as_ref().map(|d| d.SharedSystemMemory)),
        opt(adapter.as_ref().and_then(driver_version).as_deref().map(quote)),
        opt(max_feature_level(&device).as_deref().map(quote)),
        opt(shader_model(&device).as_deref().map(quote)),
        opt(o.map(|o| o.ResourceBindingTier.0)),
        opt(o.map(|o| o.TiledResourcesTier.0)),
        opt(o1.map(|o| o.WaveOps.as_bool())),
        opt(o1.map(|o| o.WaveLaneCountMin)),
        opt(o1.map(|o| o.WaveLaneCountMax)),
        opt(o1.map(|o| o.TotalLaneCount)),
        opt(o5.map(|o| o.RaytracingTier.0)),
        opt(o6.map(|o| o.VariableShadingRateTier.0)),
        opt(o7.map(|o| o.MeshShaderTier.0)),
        opt(o7.map(|o| o.SamplerFeedbackTier.0)),
        opt(o12.map(|o| o.EnhancedBarriersSupported.as_bool())),
        opt(o16.map(|o| o.GPUUploadHeapSupported.as_bool())),
        opt(arch.map(|a| a.UMA.as_bool())),
        opt(tearing(&factory)),
        opt(agility),
        opt(core.as_deref().map(quote)),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quotes_escape() {
        assert_eq!(quote("AMD \"Radeon\" \\ x"), "\"AMD \\\"Radeon\\\" \\\\ x\"");
    }

    #[test]
    fn rdna_generations_by_device_id() {
        assert_eq!(rdna(0x1002, 0x73bf), Some("RDNA2")); // RX 6800 XT / 6900 XT (Navi 21)
        assert_eq!(rdna(0x1002, 0x744c), Some("RDNA3")); // RX 7900 XTX (Navi 31)
        assert_eq!(rdna(0x1002, 0x7550), Some("RDNA4")); // RX 9070 XT (Navi 48)
        assert_eq!(rdna(0x10de, 0x2684), None);
    }
}
