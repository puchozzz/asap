//! ASAP telemetry: one JSON line a second with what the runtime measured,
//! for the launcher's benchmark and the technical report.
//!
//! `JAXE_TELEMETRY_LOG=<file.jsonl>` (`ASAP_TELEMETRY_LOG`). The overlay's
//! sampler fills the records whether or not the overlay is shown; a thread
//! of its own writes them, so the presenting thread never waits for the disk.
//! Only measured values are written: a field that is not known is `null`.

use std::sync::OnceLock;
use std::sync::mpsc::Sender;

/// One second of measurements.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Record {
    /// Seconds since the first record.
    pub t_s: f64,
    pub native_fps: f64,
    pub generated_fps: f64,
    pub output_fps: f64,
    pub avg_ms: f64,
    pub max_ms: f64,
    pub low1_fps: f64,
    pub low01_fps: f64,
    /// All logical processors, and the busiest one (a saturated thread shows
    /// here while the total stays low).
    pub cpu_pct: Option<f32>,
    pub cpu_peak_core_pct: Option<f32>,
    /// The card's busy share of the frame (from its idle time).
    pub gpu_busy_pct: Option<u32>,
    /// The card's idle time per frame, microseconds.
    pub gpu_idle_us: Option<f64>,
    /// Shader-written memory compared and copied back to title memory per
    /// frame (CPU work that waits for the card).
    pub copy_back_us: Option<f64>,
    pub process_commit_bytes: Option<u64>,
    pub ram_used_bytes: Option<u64>,
    pub ram_total_bytes: Option<u64>,
    pub vram_used_bytes: Option<u64>,
    pub vram_budget_bytes: Option<u64>,
    /// The runtime's own local VRAM: textures, render targets, buffers, BVH.
    pub vram_split_bytes: Option<[u64; 4]>,
    pub draws_per_frame: Option<f64>,
    pub dropped_draws_per_frame: Option<f64>,
    pub cut_indirect_per_frame: Option<f64>,
    /// Pipelines being compiled right now (shader stutter source).
    pub pipelines_compiling: u64,
    pub upscaler: u8,
    pub render_size: [u32; 2],
    pub output_size: [u32; 2],
    pub frame_generation: u8,
    pub frame_generation_active: bool,
}

fn num(v: f64) -> String {
    if v.is_finite() { format!("{v:.3}") } else { "null".into() }
}

fn opt<T: std::fmt::Display>(v: Option<T>) -> String {
    v.map_or_else(|| "null".into(), |v| v.to_string())
}

fn opt_f(v: Option<f64>) -> String {
    v.map_or_else(|| "null".into(), num)
}

impl Record {
    /// The record as one line of JSON (no trailing newline).
    pub fn json(&self) -> String {
        let split = self.vram_split_bytes.map_or_else(
            || "null".into(),
            |[t, r, b, v]| format!("{{\"textures\":{t},\"render_targets\":{r},\"buffers\":{b},\"bvh\":{v}}}"),
        );
        format!(
            concat!(
                "{{\"t_s\":{},\"native_fps\":{},\"generated_fps\":{},\"output_fps\":{},\"avg_ms\":{},\"max_ms\":{},",
                "\"low1_fps\":{},\"low01_fps\":{},\"cpu_pct\":{},\"cpu_peak_core_pct\":{},\"gpu_busy_pct\":{},",
                "\"gpu_idle_us\":{},\"copy_back_us\":{},\"process_commit_bytes\":{},\"ram_used_bytes\":{},",
                "\"ram_total_bytes\":{},\"vram_used_bytes\":{},\"vram_budget_bytes\":{},\"vram_split_bytes\":{},",
                "\"draws_per_frame\":{},\"dropped_draws_per_frame\":{},\"cut_indirect_per_frame\":{},",
                "\"pipelines_compiling\":{},\"upscaler\":{},\"render_size\":[{},{}],\"output_size\":[{},{}],",
                "\"frame_generation\":{},\"frame_generation_active\":{}}}"
            ),
            num(self.t_s),
            num(self.native_fps),
            num(self.generated_fps),
            num(self.output_fps),
            num(self.avg_ms),
            num(self.max_ms),
            num(self.low1_fps),
            num(self.low01_fps),
            opt(self.cpu_pct.map(|v| format!("{v:.1}"))),
            opt(self.cpu_peak_core_pct.map(|v| format!("{v:.1}"))),
            opt(self.gpu_busy_pct),
            opt_f(self.gpu_idle_us),
            opt_f(self.copy_back_us),
            opt(self.process_commit_bytes),
            opt(self.ram_used_bytes),
            opt(self.ram_total_bytes),
            opt(self.vram_used_bytes),
            opt(self.vram_budget_bytes),
            split,
            opt_f(self.draws_per_frame),
            opt_f(self.dropped_draws_per_frame),
            opt_f(self.cut_indirect_per_frame),
            self.pipelines_compiling,
            self.upscaler,
            self.render_size[0],
            self.render_size[1],
            self.output_size[0],
            self.output_size[1],
            self.frame_generation,
            self.frame_generation_active,
        )
    }
}

fn path() -> Option<std::path::PathBuf> {
    std::env::var_os("JAXE_TELEMETRY_LOG").filter(|v| !v.is_empty()).map(Into::into)
}

/// Whether records are wanted (the setting is read once).
pub fn enabled() -> bool {
    sender().is_some()
}

fn sender() -> Option<&'static std::sync::Mutex<Sender<String>>> {
    static SEND: OnceLock<Option<std::sync::Mutex<Sender<String>>>> = OnceLock::new();
    SEND.get_or_init(|| {
        let path = path()?;
        let file = std::fs::File::create(&path)
            .inspect_err(|e| tracing::warn!(path = %path.display(), error = %e, "telemetry log not opened"))
            .ok()?;
        let (send, receive) = std::sync::mpsc::channel::<String>();
        std::thread::Builder::new()
            .name("asap-telemetry".into())
            .spawn(move || {
                use std::io::Write;
                let mut out = std::io::BufWriter::new(file);
                while let Ok(line) = receive.recv() {
                    let _ = writeln!(out, "{line}");
                    let _ = out.flush();
                }
            })
            .ok()?;
        tracing::info!(path = %path.display(), "telemetry log (one JSON line a second)");
        Some(std::sync::Mutex::new(send))
    })
    .as_ref()
}

/// Writes one record (dropped when telemetry is off).
pub fn write(record: &Record) {
    if let Some(send) = sender() {
        let _ = send.lock().unwrap_or_else(|e| e.into_inner()).send(record.json());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_values_are_null_and_the_line_is_json_shaped() {
        let r = Record { t_s: 1.0, native_fps: 59.94, cpu_pct: Some(23.0), vram_split_bytes: Some([1, 2, 3, 0]), ..Record::default() };
        let line = r.json();
        assert!(line.starts_with('{') && line.ends_with('}'));
        assert!(line.contains("\"native_fps\":59.940"));
        assert!(line.contains("\"gpu_busy_pct\":null"));
        assert!(line.contains("\"cpu_pct\":23.0"));
        assert!(line.contains("\"vram_split_bytes\":{\"textures\":1,\"render_targets\":2,\"buffers\":3,\"bvh\":0}"));
        assert_eq!(line.matches('{').count(), line.matches('}').count());
        assert!(!line.contains("NaN") && !line.contains("inf"));
    }

    #[test]
    fn non_finite_numbers_become_null() {
        let r = Record { avg_ms: f64::NAN, max_ms: f64::INFINITY, ..Record::default() };
        let line = r.json();
        assert!(line.contains("\"avg_ms\":null") && line.contains("\"max_ms\":null"));
    }
}
