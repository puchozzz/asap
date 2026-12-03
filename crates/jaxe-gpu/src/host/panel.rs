//! ASAP Performance Monitor: the run's numbers on the picture, drawn by us
//! over the presented frame (off by default; F3 cycles compact → detailed →
//! hidden while one of our windows has the focus; `JAXE_PANEL=1` /
//! `ASAP_PANEL=1` shows it from the start, `ASAP_PANEL_MODE=detailed` picks
//! the larger one, `ASAP_PANEL_POS` the corner).
//!
//! Cost: the picture is painted on the CPU at most once a second (text
//! with the system's Segoe UI through GDI, antialiased), uploaded into a
//! small texture, and each frame one triangle, cut to the box by the
//! scissor, blends it over the back buffer: a black, semi-transparent card
//! with rounded corners. Where that pipeline cannot be made, the box is
//! copied opaque as before.
//!
//! Every value is measured; a value that could not be measured reads
//! `N/A`. Frame rates come from `crate::perfmon`: native (rendered) frames,
//! generated (frame generation) frames and their sum, the output, apart.
//! "GPU busy" is the share of time the card had our work queued (the
//! card clock of the frame line), not the driver's utilization counter.

// Painting helpers take the box and its style as plain arguments.
#![allow(clippy::too_many_arguments)]
use std::collections::HashMap;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU8, Ordering};
use std::time::{Duration, Instant};

use windows::Win32::Graphics::Direct3D::Fxc::D3DCompile;
use windows::Win32::Graphics::Direct3D::ID3DBlob;
use windows::Win32::Graphics::Direct3D12::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::core::{PCSTR, s};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_F3};
use windows_sys::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId};

use super::{Host, HostList, transition};

/// How often the overlay repaints its picture.
const EVERY: Duration = Duration::from_millis(500);

/// Base 5x7 glyph bitmap size (the fallback font).
const GLYPH: (u32, u32) = (5, 7);

/// Uploads written in turn: the card reads the others, a second or more old.
const UPLOADS: usize = 4;

/// The version shown.
const VERSION: &str = concat!("ASAP ", env!("CARGO_PKG_VERSION"), " AMD Experimental");

// Palette (sRGB 0..255). Celeste: the light blue of Argentina's flag.
// ASAP's palette (the launcher's): warm black, cream, soft orange.
const CARD: [u8; 3] = [14, 12, 10];
const CARD_ALPHA: u8 = 200;
const ACCENT: [u8; 3] = [242, 153, 74];
const ACCENT_SOFT: [u8; 3] = [150, 98, 54];
const SUN: [u8; 3] = [242, 153, 74];
const CREAM: [u8; 3] = [243, 235, 221];
const MUTED: [u8; 3] = [166, 156, 142];
const FAINT: [u8; 3] = [58, 50, 44];
const WARN: [u8; 3] = [240, 110, 90];

/// What the overlay shows.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
enum Mode {
    Hidden = 0,
    Compact = 1,
    Detailed = 2,
}

impl Mode {
    fn from_u8(v: u8) -> Mode {
        match v {
            1 => Mode::Compact,
            2 => Mode::Detailed,
            _ => Mode::Hidden,
        }
    }

    /// F3: compact → detailed → hidden → compact.
    fn next(self) -> Mode {
        match self {
            Mode::Hidden => Mode::Compact,
            Mode::Compact => Mode::Detailed,
            Mode::Detailed => Mode::Hidden,
        }
    }
}

fn initial_mode(panel: Option<&str>, mode: Option<&str>) -> Mode {
    let on = panel.is_some_and(|v| v != "0");
    if !on {
        return Mode::Hidden;
    }
    match mode.map(|m| m.trim().to_ascii_lowercase()) {
        Some(m) if m == "detailed" || m == "detallado" || m == "full" => Mode::Detailed,
        _ => Mode::Compact,
    }
}

fn mode_cell() -> &'static AtomicU8 {
    static MODE: OnceLock<AtomicU8> = OnceLock::new();
    MODE.get_or_init(|| {
        let panel = std::env::var("JAXE_PANEL").ok();
        let mode = std::env::var("JAXE_PANEL_MODE").ok();
        AtomicU8::new(initial_mode(panel.as_deref(), mode.as_deref()) as u8)
    })
}

fn mode() -> Mode {
    Mode::from_u8(mode_cell().load(Ordering::Relaxed))
}

/// F3 was pressed since the last call, with one of our windows in front.
fn pressed() -> bool {
    static DOWN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    // SAFETY: a plain query.
    let down = unsafe { GetAsyncKeyState(i32::from(VK_F3)) } < 0;
    if DOWN.swap(down, Ordering::Relaxed) || !down {
        return false;
    }
    let mut process = 0;
    // SAFETY: plain queries; room for the answer.
    unsafe { GetWindowThreadProcessId(GetForegroundWindow(), &mut process) };
    process == std::process::id()
}

/// Corner where the box goes (`JAXE_PANEL_POS=top-right|top-left|bottom-right|bottom-left`).
/// Defaults to `top-right` so the overlay never covers top-left objectives.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Corner {
    TopRight,
    TopLeft,
    BottomRight,
    BottomLeft,
}

fn parse_corner(v: &str) -> Corner {
    match v.trim().to_ascii_lowercase().as_str() {
        "top-left" | "tl" | "left" => Corner::TopLeft,
        "bottom-right" | "br" => Corner::BottomRight,
        "bottom-left" | "bl" => Corner::BottomLeft,
        _ => Corner::TopRight,
    }
}

fn corner() -> Corner {
    static CORNER: OnceLock<Corner> = OnceLock::new();
    *CORNER.get_or_init(|| parse_corner(&std::env::var("JAXE_PANEL_POS").unwrap_or_default()))
}

/// Where a box of `box_size` goes on `screen`, `margin` pixels from the edges.
fn panel_origin(corner: Corner, screen: (u32, u32), box_size: (u32, u32), margin: u32) -> (u32, u32) {
    let w = box_size.0.min(screen.0);
    let h = box_size.1.min(screen.1);
    let right = screen.0.saturating_sub(w).saturating_sub(margin);
    let bottom = screen.1.saturating_sub(h).saturating_sub(margin);
    let (left, top) = (margin.min(screen.0 - w), margin.min(screen.1 - h));
    match corner {
        Corner::TopLeft => (left, top),
        Corner::TopRight => (right, top),
        Corner::BottomLeft => (left, bottom),
        Corner::BottomRight => (right, bottom),
    }
}

/// UI scale for the swap chain's height: 1 at 1080p, 1.33 at 1440p, 2 at 4K.
fn ui_scale(height: u32) -> f32 {
    (height as f32 / 1080.0).clamp(0.75, 3.0)
}

/// The player's size for the overlay on top of [`ui_scale`]
/// (`JAXE_PANEL_SCALE` / `ASAP_PANEL_SCALE`, 0.5 to 2; 1 unset or malformed).
fn user_scale() -> f32 {
    static SCALE: OnceLock<f32> = OnceLock::new();
    *SCALE.get_or_init(|| parse_scale(std::env::var("JAXE_PANEL_SCALE").ok().as_deref()))
}

fn parse_scale(spec: Option<&str>) -> f32 {
    spec.and_then(|v| v.trim().parse::<f32>().ok()).filter(|v| v.is_finite() && (0.5..=2.0).contains(v)).unwrap_or(1.0)
}

/// Logical box sizes (at 1080p).
const COMPACT: (u32, u32) = (318, 112);
const DETAILED: (u32, u32) = (372, 375);
const BANNER: (u32, u32) = (440, 64);

fn box_size(logical: (u32, u32), scale: f32) -> (u32, u32) {
    ((logical.0 as f32 * scale).round() as u32, (logical.1 as f32 * scale).round() as u32)
}

/// An RGBA picture, straight alpha.
struct Canvas {
    w: usize,
    h: usize,
    px: Vec<[u8; 4]>,
}

impl Canvas {
    fn new(w: u32, h: u32) -> Canvas {
        Canvas { w: w as usize, h: h as usize, px: vec![[0; 4]; (w * h) as usize] }
    }

    /// Blends `color` at `alpha` (0..=255) times `cover` (0..=1) over pixel `(x, y)`.
    fn blend(&mut self, x: usize, y: usize, [r, g, b]: [u8; 3], alpha: u8, cover: f32) {
        if x >= self.w || y >= self.h || cover <= 0.0 {
            return;
        }
        let a = f32::from(alpha) / 255.0 * cover.min(1.0);
        let d = &mut self.px[y * self.w + x];
        let da = f32::from(d[3]) / 255.0;
        let out_a = a + da * (1.0 - a);
        if out_a <= 0.0 {
            return;
        }
        let mix = |s: u8, dc: u8| ((f32::from(s) * a + f32::from(dc) * da * (1.0 - a)) / out_a).round() as u8;
        *d = [mix(r, d[0]), mix(g, d[1]), mix(b, d[2]), (out_a * 255.0).round() as u8];
    }

    /// A filled rectangle with corners of `radius` pixels, antialiased.
    fn rounded(&mut self, x: f32, y: f32, w: f32, h: f32, radius: f32, color: [u8; 3], alpha: u8) {
        let (x0, y0) = (x.floor().max(0.0) as usize, y.floor().max(0.0) as usize);
        let (x1, y1) = (((x + w).ceil() as usize).min(self.w), ((y + h).ceil() as usize).min(self.h));
        let r = radius.min(w / 2.0).min(h / 2.0).max(0.0);
        for py in y0..y1 {
            for px in x0..x1 {
                let (cx, cy) = (px as f32 + 0.5, py as f32 + 0.5);
                // Distance outside the rounded rectangle (signed-distance style).
                let qx = (x + r - cx).max(cx - (x + w - r)).max(0.0);
                let qy = (y + r - cy).max(cy - (y + h - r)).max(0.0);
                let inside_x = cx >= x && cx <= x + w;
                let inside_y = cy >= y && cy <= y + h;
                let cover = if qx > 0.0 && qy > 0.0 {
                    (r + 0.5 - (qx * qx + qy * qy).sqrt()).clamp(0.0, 1.0)
                } else if inside_x && inside_y {
                    1.0
                } else {
                    0.0
                };
                self.blend(px, py, color, alpha, cover);
            }
        }
    }

    fn fill(&mut self, x: u32, y: u32, w: u32, h: u32, color: [u8; 3], alpha: u8) {
        for py in y as usize..((y + h) as usize).min(self.h) {
            for px in x as usize..((x + w) as usize).min(self.w) {
                self.blend(px, py, color, alpha, 1.0);
            }
        }
    }

    /// The fallback text: the 5x7 dot font at an integer size.
    fn dots(&mut self, mut x: u32, y: u32, px: u32, color: [u8; 3], text: &str) -> u32 {
        for ch in text.bytes() {
            let bits = glyph(ch.to_ascii_uppercase());
            for (row, &mask) in bits.iter().enumerate() {
                for col in 0..GLYPH.0 {
                    if (mask >> (GLYPH.0 - 1 - col)) & 1 != 0 {
                        self.fill(x + col * px, y + row as u32 * px, px, px, color, 255);
                    }
                }
            }
            x += (GLYPH.0 + 1) * px;
        }
        x
    }

    /// RGBA8 rows `pitch` bytes apart.
    fn pack(&self, pitch: usize) -> Vec<u8> {
        let mut out = vec![0u8; pitch * self.h];
        for y in 0..self.h {
            for x in 0..self.w {
                out[y * pitch + x * 4..y * pitch + x * 4 + 4].copy_from_slice(&self.px[y * self.w + x]);
            }
        }
        out
    }
}

/// Text: Segoe UI through GDI (antialiased, grayscale), or the dot font
/// where GDI fails.
struct Text {
    dc: windows::Win32::Graphics::Gdi::HDC,
    fonts: HashMap<(u32, u32), windows::Win32::Graphics::Gdi::HFONT>,
}

impl Text {
    fn new() -> Option<Text> {
        use windows::Win32::Graphics::Gdi::CreateCompatibleDC;
        // SAFETY: a memory DC of our own.
        let dc = unsafe { CreateCompatibleDC(None) };
        (!dc.is_invalid()).then(|| Text { dc, fonts: HashMap::new() })
    }

    fn font(&mut self, px: u32, weight: u32) -> windows::Win32::Graphics::Gdi::HFONT {
        use windows::Win32::Graphics::Gdi::*;
        *self.fonts.entry((px, weight)).or_insert_with(|| {
            // SAFETY: a plain font creation with a static face name.
            unsafe {
                CreateFontW(
                    -(px as i32),
                    0,
                    0,
                    0,
                    weight as i32,
                    0,
                    0,
                    0,
                    DEFAULT_CHARSET,
                    OUT_TT_PRECIS,
                    CLIP_DEFAULT_PRECIS,
                    ANTIALIASED_QUALITY,
                    (VARIABLE_PITCH.0 | FF_SWISS.0) as u32,
                    windows::core::w!("Segoe UI"),
                )
            }
        })
    }

    /// Draws `text` with its top left at `(x, y)`, `px` high; the x after it.
    fn draw(&mut self, c: &mut Canvas, x: f32, y: f32, px: f32, weight: u32, color: [u8; 3], text: &str) -> f32 {
        use windows::Win32::Foundation::SIZE;
        use windows::Win32::Graphics::Gdi::*;
        let px = px.round().max(6.0) as u32;
        let font = self.font(px, weight);
        let wide: Vec<u16> = text.encode_utf16().collect();
        if wide.is_empty() {
            return x;
        }
        // SAFETY: our DC and font; buffers sized as told; the DIB is ours
        // until it is deleted below.
        unsafe {
            let old_font = SelectObject(self.dc, font.into());
            let mut size = SIZE::default();
            let _ = GetTextExtentPoint32W(self.dc, &wide, &mut size);
            let (w, h) = (size.cx.max(1) as usize + 2, size.cy.max(1) as usize + 2);
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: w as i32,
                    biHeight: -(h as i32),
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits = std::ptr::null_mut();
            let Ok(dib) = CreateDIBSection(Some(self.dc), &info, DIB_RGB_COLORS, &mut bits, None, 0) else {
                SelectObject(self.dc, old_font);
                return c.dots(x as u32, y as u32, (px / 8).max(1), color, text) as f32;
            };
            let old_bitmap = SelectObject(self.dc, dib.into());
            std::ptr::write_bytes(bits.cast::<u8>(), 0, w * h * 4);
            SetBkMode(self.dc, TRANSPARENT);
            SetTextColor(self.dc, windows::Win32::Foundation::COLORREF(0x00FF_FFFF));
            let _ = TextOutW(self.dc, 1, 1, &wide);
            let _ = GdiFlush();
            let pixels = std::slice::from_raw_parts(bits.cast::<u8>(), w * h * 4);
            let (ox, oy) = (x.round() as isize - 1, y.round() as isize - 1);
            for row in 0..h {
                for col in 0..w {
                    let p = &pixels[(row * w + col) * 4..(row * w + col) * 4 + 3];
                    let cover = f32::from(p[0].max(p[1]).max(p[2])) / 255.0;
                    let (cx, cy) = (ox + col as isize, oy + row as isize);
                    if cover > 0.0 && cx >= 0 && cy >= 0 {
                        c.blend(cx as usize, cy as usize, color, 255, cover);
                    }
                }
            }
            SelectObject(self.dc, old_bitmap);
            SelectObject(self.dc, old_font);
            let _ = DeleteObject(dib.into());
            x + size.cx as f32
        }
    }

    /// The width `text` takes at `px` / `weight`.
    fn width(&mut self, px: f32, weight: u32, text: &str) -> f32 {
        use windows::Win32::Foundation::SIZE;
        use windows::Win32::Graphics::Gdi::*;
        let font = self.font(px.round().max(6.0) as u32, weight);
        let wide: Vec<u16> = text.encode_utf16().collect();
        let mut size = SIZE::default();
        // SAFETY: our DC and font.
        unsafe {
            let old = SelectObject(self.dc, font.into());
            let _ = GetTextExtentPoint32W(self.dc, &wide, &mut size);
            SelectObject(self.dc, old);
        }
        size.cx as f32
    }
}

impl Drop for Text {
    fn drop(&mut self) {
        use windows::Win32::Graphics::Gdi::*;
        // SAFETY: our own GDI objects.
        unsafe {
            for (_, f) in self.fonts.drain() {
                let _ = DeleteObject(f.into());
            }
            let _ = DeleteDC(self.dc);
        }
    }
}

// SAFETY: GDI memory DCs and fonts are used by one thread at a time (the
// presenter's, under its lock).
unsafe impl Send for Text {}


/// Seven rows of five dots, the leftmost the highest bit.
#[rustfmt::skip]
const fn glyph(c: u8) -> [u8; 7] {
    match c {
        b'0' => [0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110],
        b'1' => [0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110],
        b'2' => [0b01110, 0b10001, 0b00001, 0b00110, 0b01000, 0b10000, 0b11111],
        b'3' => [0b11110, 0b00001, 0b00001, 0b01110, 0b00001, 0b00001, 0b11110],
        b'4' => [0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010],
        b'5' => [0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110],
        b'6' => [0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110],
        b'7' => [0b11111, 0b00001, 0b00010, 0b00010, 0b00100, 0b00100, 0b00100],
        b'8' => [0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110],
        b'9' => [0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100],
        b'A' => [0b00100, 0b01010, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001],
        b'B' => [0b11110, 0b10001, 0b10001, 0b11110, 0b10001, 0b10001, 0b11110],
        b'C' => [0b01111, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b01111],
        b'D' => [0b11110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b11110],
        b'E' => [0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b11111],
        b'F' => [0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b10000],
        b'G' => [0b01111, 0b10000, 0b10000, 0b10011, 0b10001, 0b10001, 0b01111],
        b'H' => [0b10001, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001],
        b'I' => [0b01110, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110],
        b'J' => [0b00111, 0b00010, 0b00010, 0b00010, 0b00010, 0b10010, 0b01100],
        b'K' => [0b10001, 0b10010, 0b10100, 0b11000, 0b10100, 0b10010, 0b10001],
        b'L' => [0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b11111],
        b'M' => [0b10001, 0b11011, 0b10101, 0b10101, 0b10001, 0b10001, 0b10001],
        b'N' => [0b10001, 0b11001, 0b11001, 0b10101, 0b10011, 0b10011, 0b10001],
        b'O' => [0b01110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110],
        b'P' => [0b11110, 0b10001, 0b10001, 0b11110, 0b10000, 0b10000, 0b10000],
        b'Q' => [0b01110, 0b10001, 0b10001, 0b10001, 0b10101, 0b10010, 0b01101],
        b'R' => [0b11110, 0b10001, 0b10001, 0b11110, 0b10100, 0b10010, 0b10001],
        b'S' => [0b01111, 0b10000, 0b10000, 0b01110, 0b00001, 0b00001, 0b11110],
        b'T' => [0b11111, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100],
        b'U' => [0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110],
        b'V' => [0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01010, 0b00100],
        b'W' => [0b10001, 0b10001, 0b10001, 0b10101, 0b10101, 0b11011, 0b10001],
        b'X' => [0b10001, 0b10001, 0b01010, 0b00100, 0b01010, 0b10001, 0b10001],
        b'Y' => [0b10001, 0b10001, 0b01010, 0b00100, 0b00100, 0b00100, 0b00100],
        b'Z' => [0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b11111],
        b'.' => [0, 0, 0, 0, 0, 0b01100, 0b01100],
        b'/' => [0b00001, 0b00010, 0b00010, 0b00100, 0b01000, 0b01000, 0b10000],
        b'-' => [0, 0, 0, 0b11111, 0, 0, 0],
        b'>' => [0b10000, 0b01000, 0b00100, 0b00010, 0b00100, 0b01000, 0b10000],
        b'|' => [0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100],
        b'%' => [0b11001, 0b11010, 0b00010, 0b00100, 0b01000, 0b01011, 0b10011],
        b':' => [0, 0b00100, 0b00100, 0, 0b00100, 0b00100, 0],
        b' ' => [0; 7],
        _ => [0b11111, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b11111],
    }
}

/// Private committed bytes of the current process.
fn process_private_bytes() -> u64 {
    use windows_sys::Win32::System::ProcessStatus::{K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS};
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let mut c = PROCESS_MEMORY_COUNTERS {
        cb: size_of::<PROCESS_MEMORY_COUNTERS>() as u32,
        ..Default::default()
    };
    // SAFETY: our own process and a sized structure.
    unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut c, c.cb) };
    c.PagefileUsage as u64
}

/// CPU brand name from CPUID (`0x80000002..=0x80000004`), trimmed.
fn cpu_name() -> &'static str {
    static NAME: OnceLock<String> = OnceLock::new();
    NAME.get_or_init(|| {
        #[cfg(target_arch = "x86_64")]
        {
            let mut raw = [0u8; 48];
            for (i, leaf) in (0x8000_0002u32..=0x8000_0004).enumerate() {
                let r = std::arch::x86_64::__cpuid(leaf);
                raw[i * 16..i * 16 + 4].copy_from_slice(&r.eax.to_le_bytes());
                raw[i * 16 + 4..i * 16 + 8].copy_from_slice(&r.ebx.to_le_bytes());
                raw[i * 16 + 8..i * 16 + 12].copy_from_slice(&r.ecx.to_le_bytes());
                raw[i * 16 + 12..i * 16 + 16].copy_from_slice(&r.edx.to_le_bytes());
            }
            let s = String::from_utf8_lossy(&raw);
            let clean = s
                .trim_matches(|c: char| c == '\0' || c.is_whitespace())
                .replace("8-Core Processor", "")
                .replace("16-Core Processor", "")
                .replace("12-Core Processor", "")
                .replace("6-Core Processor", "")
                .replace("Processor", "");
            clean.split_whitespace().collect::<Vec<_>>().join(" ")
        }
        #[cfg(not(target_arch = "x86_64"))]
        {
            "CPU".to_owned()
        }
    })
}

/// Name and dedicated capacity of the adapter used for this sample.
fn gpu_info(host: &Host) -> (String, Option<u64>) {
    let Some(adapter) = host.adapter.as_ref() else {
        return ("GPU".to_owned(), None);
    };
    // SAFETY: plain DXGI descriptor query.
    let Ok(desc) = (unsafe { adapter.GetDesc1() }) else {
        return ("GPU".to_owned(), None);
    };
    let end = desc.Description.iter().position(|&c| c == 0).unwrap_or(desc.Description.len());
    let name = String::from_utf16_lossy(&desc.Description[..end]).trim().to_owned();
    (if name.is_empty() { "GPU".to_owned() } else { name }, Some(desc.DedicatedVideoMemory as u64))
}

/// System RAM: `(used_phys, total_phys, used_commit, total_commit)` in bytes.
fn system_memory() -> (u64, u64, u64, u64) {
    use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    // SAFETY: plain sized query.
    let mut m: MEMORYSTATUSEX = unsafe { std::mem::zeroed() };
    m.dwLength = size_of::<MEMORYSTATUSEX>() as u32;
    if unsafe { GlobalMemoryStatusEx(&mut m) } == 0 {
        return (0, 0, 0, 0);
    }
    (
        m.ullTotalPhys.saturating_sub(m.ullAvailPhys),
        m.ullTotalPhys,
        m.ullTotalPageFile.saturating_sub(m.ullAvailPageFile),
        m.ullTotalPageFile,
    )
}

/// The PC's memory as `32GB DDR5-6000`: installed size, the modules' type and
/// the speed they run at, as Task Manager shows it (SMBIOS memory devices: the
/// configured speed, else the rated one). What is not known is left out.
fn ram_name() -> &'static str {
    use windows_sys::Win32::System::SystemInformation::{GetPhysicallyInstalledSystemMemory, GetSystemFirmwareTable};
    static NAME: OnceLock<String> = OnceLock::new();
    NAME.get_or_init(|| {
        let mut kb = 0u64;
        // SAFETY: a plain query into our variable.
        let gb = if unsafe { GetPhysicallyInstalledSystemMemory(&mut kb) } != 0 { (kb as f64 / 1_048_576.0).round() as u64 } else { 0 };
        const RSMB: u32 = 0x5253_4D42;
        // SAFETY: a size query, then the table into a buffer of that size.
        let size = unsafe { GetSystemFirmwareTable(RSMB, 0, std::ptr::null_mut(), 0) };
        let mut raw = vec![0u8; size as usize];
        let got = if size > 8 { unsafe { GetSystemFirmwareTable(RSMB, 0, raw.as_mut_ptr(), size) } } else { 0 };
        // The table follows an 8-byte header (`RawSMBIOSData`).
        let (kind, speed) = if got > 8 { memory_from_smbios(&raw[8..got.min(size) as usize]) } else { (None, 0) };
        let size = if gb > 0 { format!("{gb}GB") } else { String::new() };
        let text = match (kind, speed) {
            (Some(k), 1..) => format!("{size} {k}-{speed}"),
            (Some(k), 0) => format!("{size} {k}"),
            (None, 1..) => format!("{size} RAM {speed}MT/S"),
            (None, 0) => format!("{size} RAM"),
        };
        text.trim().to_owned()
    })
}

/// The memory devices (SMBIOS type 17) of a raw SMBIOS table: their type's
/// name and the highest speed in MT/s (configured where given, else rated).
fn memory_from_smbios(table: &[u8]) -> (Option<&'static str>, u32) {
    let (mut kind, mut speed) = (None, 0u32);
    let mut at = 0usize;
    while at + 4 <= table.len() {
        let (ty, len) = (table[at], usize::from(table[at + 1]));
        if len < 4 || at + len > table.len() {
            break;
        }
        let f = &table[at..at + len];
        let word = |o: usize| f.get(o..o + 2).map(|b| u16::from_le_bytes([b[0], b[1]]));
        let dword = |o: usize| f.get(o..o + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]));
        // Speed fields: 0 unknown, 0xFFFF the extended dword instead.
        let mts = |o: usize, ext: usize| match word(o) {
            Some(0xFFFF) => dword(ext).unwrap_or(0),
            Some(v) => u32::from(v),
            None => 0,
        };
        if ty == 17 && word(0x0C).is_some_and(|size| size != 0) {
            kind = kind.or(match f.get(0x12) {
                Some(0x18) => Some("DDR3"),
                Some(0x1A) => Some("DDR4"),
                Some(0x1D) => Some("LPDDR3"),
                Some(0x1E) => Some("LPDDR4"),
                Some(0x22) => Some("DDR5"),
                Some(0x23) => Some("LPDDR5"),
                _ => None,
            });
            let configured = mts(0x20, 0x58);
            speed = speed.max(if configured > 0 { configured } else { mts(0x15, 0x54) });
        }
        if ty == 127 {
            break;
        }
        // The structure's strings follow it, ended by two zero bytes.
        let mut end = at + len;
        while end + 1 < table.len() && (table[end], table[end + 1]) != (0, 0) {
            end += 1;
        }
        at = end + 2;
    }
    (kind, speed)
}

/// Per-logical-CPU utilization tracker via `NtQuerySystemInformation(8)`.
#[derive(Default)]
struct CpuMeter {
    prev: Vec<(i64, i64)>,
    total_pct: f32,
    cores_pct: Vec<f32>,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct SysProcPerfInfo {
    idle: i64,
    kernel: i64,
    user: i64,
    dpc: i64,
    interrupt: i64,
    interrupt_count: u32,
    _pad: u32,
}

impl CpuMeter {
    fn sample(&mut self) {
        use windows_sys::Win32::System::LibraryLoader::{GetModuleHandleA, GetProcAddress};
        type NtQuery = unsafe extern "system" fn(u32, *mut u8, u32, *mut u32) -> i32;
        static FN: OnceLock<Option<NtQuery>> = OnceLock::new();
        let query = *FN.get_or_init(|| {
            // SAFETY: querying ntdll export by name.
            unsafe {
                let ntdll = GetModuleHandleA(c"ntdll.dll".as_ptr().cast());
                if ntdll.is_null() {
                    return None;
                }
                let p = GetProcAddress(ntdll, c"NtQuerySystemInformation".as_ptr().cast())?;
                Some(std::mem::transmute::<unsafe extern "system" fn() -> isize, NtQuery>(p))
            }
        });
        let Some(query) = query else { return };
        let n = std::thread::available_parallelism().map_or(8, |n| n.get()).min(64);
        let mut buf = vec![SysProcPerfInfo::default(); n];
        let mut ret = 0u32;
        // SystemProcessorPerformanceInformation = 8.
        // SAFETY: querying SystemProcessorPerformanceInformation into sized buffer.
        let status = unsafe {
            query(8, buf.as_mut_ptr().cast(), (buf.len() * size_of::<SysProcPerfInfo>()) as u32, &mut ret)
        };
        if status < 0 {
            return;
        }
        let count = (ret as usize / size_of::<SysProcPerfInfo>()).min(buf.len());
        if count == 0 {
            return;
        }
        let now: Vec<(i64, i64)> = buf[..count].iter().map(|p| (p.idle, p.kernel + p.user)).collect();
        if self.prev.len() == count {
            self.cores_pct.clear();
            let mut sum = 0.0f32;
            for (&(pi, pt), &(ni, nt)) in self.prev.iter().zip(&now) {
                let busy = busy_pct((pi, pt), (ni, nt));
                self.cores_pct.push(busy);
                sum += busy;
            }
            self.total_pct = sum / count as f32;
        }
        self.prev = now;
    }
}

/// The counters read for it. They grow, and go back to 0 with the frame-rate
/// line (right behind a look of ours).
#[derive(Clone, Copy, Default)]
struct Counters([u64; COUNTERS]);

const COUNTERS: usize = 11;

impl Counters {
    fn now() -> Counters {
        use super::{CARD_CLOCK_US, COPY_BACK, PREPARING};
        let get = |a: &std::sync::atomic::AtomicU64| a.load(Ordering::Relaxed);
        #[cfg(feature = "diagnostics")]
        let record_ns = crate::copystat::peek(crate::copystat::C::RecordNs);
        #[cfg(not(feature = "diagnostics"))]
        let record_ns = 0;
        Counters([
            super::worked(),
            get(&CARD_CLOCK_US[0]),
            get(&CARD_CLOCK_US[1]),
            get(&CARD_CLOCK_US[2]),
            get(&PREPARING[3]),
            get(&COPY_BACK[0]),
            get(&COPY_BACK[1]),
            get(&crate::shadow::CARD_STATS[0]),
            crate::draw::dropped_now(),
            record_ns,
            crate::draw::drawn(),
        ])
    }

    /// What came since `before`, per frame.
    fn since(self, before: Counters, frames: f64) -> [f64; COUNTERS] {
        let mut out = [0.0; COUNTERS];
        for (i, out) in out.iter_mut().enumerate() {
            let (was, is) = (before.0[i], self.0[i]);
            *out = if is >= was { is - was } else { is } as f64 / frames;
        }
        out
    }
}

/// A processor's or card's full model name without the decorations that only
/// take room: `(R)`, `(TM)`, `CPU @ 2.90GHz`, `8-Core Processor`, `w/ Radeon
/// Graphics`, extra spaces. `AMD Ryzen 7 9800X3D 8-Core Processor` ->
/// `AMD RYZEN 7 9800X3D`; `Intel(R) Core(TM) i5-10400F CPU @ 2.90GHz` ->
/// `INTEL CORE I5-10400F`.
fn short_name(name: &str) -> String {
    let mut n = name.replace("(R)", "").replace("(r)", "").replace("(TM)", "").replace("(tm)", "");
    for cut in [" CPU @", " @ ", " with Radeon", " w/ Radeon", " Processor"] {
        if let Some(i) = n.find(cut) {
            n.truncate(i);
        }
    }
    let words: Vec<&str> = n.split_whitespace().filter(|w| !(w.ends_with("-Core") || w.ends_with("-core"))).collect();
    words.join(" ").to_ascii_uppercase()
}


/// What one picture of the overlay shows.
#[derive(Clone, Debug)]
struct Snapshot {
    stats: crate::perfmon::Stats,
    history_ms: Vec<f32>,
    /// Frame generation: loaded (3 analytical, 4 ML, 0 none) and running.
    fg_loaded: u8,
    fg_active: bool,
    /// The PC upscaler (FSR major version, 0 none) and its last upscale.
    fsr_version: u8,
    render_size: [u32; 2],
    output_size: [u32; 2],
    screen: (u32, u32),
    cpu_name: String,
    cpu_pct: Option<f32>,
    /// The busiest logical processor (one saturated thread shows here).
    cpu_peak_pct: Option<f32>,
    gpu_name: String,
    gpu_busy_pct: Option<u32>,
    proc_ram: Option<u64>,
    sys_ram: Option<(u64, u64)>,
    vram: Option<(u64, u64)>,
    vram_dedicated: Option<u64>,
    /// What the runtime itself holds in local VRAM: `[textures, render targets,
    /// buffers, ray tracing BVH]` (the rest of the usage is the driver's and other
    /// allocations nobody counts).
    vram_split: Option<[u64; 4]>,
    /// The console profile the title runs as.
    series_s: bool,
    /// Host pipelines queued and not made yet.
    compiling: u64,
    draws: Option<f64>,
    dropped: Option<f64>,
    refused: Option<f64>,
}

/// The runtime's own local-VRAM use, by kind (the same counters JAXE's HUD summed).
fn vram_split() -> [u64; 4] {
    use std::sync::atomic::Ordering;
    let all_tex = crate::resource::HOST_TEXTURES[1].load(Ordering::Relaxed);
    let filled_tex = crate::resource::KINDS[1].load(Ordering::Relaxed);
    let targets = all_tex.saturating_sub(filled_tex);
    let pool = crate::pool::memory()[0] << 20;
    let textures = filled_tex.max(pool) + crate::tiles::given_total();
    let [buffers, bvh] = crate::shadow::vram_breakdown();
    [textures, targets, buffers, bvh]
}

fn gib(bytes: u64) -> f64 {
    bytes as f64 / (1u64 << 30) as f64
}

const NA: &str = "N/A";

fn fps_text(v: f64) -> String {
    if v > 0.0 && v.is_finite() { format!("{:.0}", v.round()) } else { NA.to_owned() }
}

fn ms_text(v: f64) -> String {
    if v > 0.0 && v.is_finite() { format!("{v:.1} ms") } else { NA.to_owned() }
}

fn res_text(size: [u32; 2]) -> String {
    if size[0] > 0 && size[1] > 0 { format!("{}\u{00d7}{}", size[0], size[1]) } else { NA.to_owned() }
}

/// The FSR quality mode of a render → output ratio (FSR's own presets).
fn fsr_mode(render: [u32; 2], output: [u32; 2]) -> &'static str {
    if render[0] == 0 || output[0] == 0 {
        return "";
    }
    let ratio = f64::from(output[0]) / f64::from(render[0]);
    match ratio {
        r if r >= 2.9 => "Ultra Performance",
        r if r >= 1.95 => "Performance",
        r if r >= 1.65 => "Balanced",
        r if r >= 1.45 => "Quality",
        r if r >= 1.05 => "Custom",
        _ => "Native AA",
    }
}

/// `(FSR label, internal resolution, output resolution)`.
fn render_labels(s: &Snapshot) -> (String, String, String) {
    let screen = [s.screen.0, s.screen.1];
    if s.fsr_version == 0 || s.render_size[0] == 0 {
        // The PC upscaler is not used: the title's own picture is shown.
        // What it renders at inside is not known here.
        return ("Off (title's own)".to_owned(), NA.to_owned(), res_text(screen));
    }
    let output = if s.output_size[0] > 0 { s.output_size } else { screen };
    (
        format!("FSR {} {}", s.fsr_version, fsr_mode(s.render_size, output)),
        res_text(s.render_size),
        res_text(output),
    )
}

/// Frame generation's state and its colour.
fn fg_label(s: &Snapshot) -> (String, [u8; 3]) {
    let name = |v: u8| if v >= 4 { "FG 4 ML" } else { "FG 3" };
    match (s.fg_loaded, s.fg_active) {
        (0, _) => ("Off".to_owned(), MUTED),
        (v, true) => (format!("{} on", name(v)), ACCENT),
        (v, false) => (format!("{} waiting", name(v)), MUTED),
    }
}

fn pct_text(v: Option<f32>) -> String {
    v.filter(|v| v.is_finite()).map_or_else(|| NA.to_owned(), |v| format!("{:.0}%", v.round()))
}

fn pair_gb(used: Option<(u64, u64)>) -> String {
    used.filter(|u| u.1 > 0).map_or_else(|| NA.to_owned(), |(u, t)| format!("{:.1} / {:.1} GB", gib(u), gib(t)))
}

/// A line of frame times, newest on the right, with 16.7 and 33.3 ms guides.
fn graph(c: &mut Canvas, x: f32, y: f32, w: f32, h: f32, history: &[f32], guides: bool) {
    c.rounded(x, y, w, h, 3.0, [255, 255, 255], 10);
    let top = 50.0f32;
    let to_y = |ms: f32| y + h - 1.0 - (ms / top).clamp(0.0, 1.0) * (h - 2.0);
    if guides {
        for ms in [16.7f32, 33.3] {
            let gy = to_y(ms).round() as u32;
            c.fill(x as u32, gy, w as u32, 1, FAINT, 255);
        }
    }
    let n = history.len();
    if n < 2 {
        return;
    }
    let columns = w.floor() as usize;
    let mut last: Option<f32> = None;
    for col in 0..columns {
        let i = (col * n / columns.max(1)).min(n - 1);
        let ms = history[i];
        let yv = to_y(ms);
        let (a, b) = last.map_or((yv, yv), |l| (l.min(yv), l.max(yv)));
        let color = if ms > 50.0 { WARN } else { ACCENT };
        for py in a.floor() as usize..=b.ceil() as usize {
            c.blend(x as usize + col, py, color, 255, 1.0);
        }
        last = Some(yv);
    }
}

/// Header: the sun, ASAP and the monitor's name.
fn header(c: &mut Canvas, t: &mut Text, k: f32, w: f32) {
    let sun = 5.0 * k;
    c.rounded(12.0 * k, 12.0 * k, sun * 2.0, sun * 2.0, sun, SUN, 255);
    let x = t.draw(c, 30.0 * k, 7.0 * k, 15.0 * k, 700, ACCENT, "ASAP");
    t.draw(c, x + 7.0 * k, 9.5 * k, 11.0 * k, 400, MUTED, "Performance Monitor");
    // A thin celeste rule under the header.
    c.fill((12.0 * k) as u32, (28.0 * k) as u32, (w - 24.0 * k) as u32, k.max(1.0) as u32, ACCENT_SOFT, 120);
}

/// Label on the left, value right-aligned at `right`.
fn row(c: &mut Canvas, t: &mut Text, k: f32, x: f32, right: f32, y: f32, label: &str, value: &str, color: [u8; 3]) {
    t.draw(c, x, y, 12.0 * k, 400, MUTED, label);
    let vw = t.width(12.5 * k, 600, value);
    t.draw(c, right - vw, y, 12.5 * k, 600, color, value);
}

fn card(logical: (u32, u32), k: f32) -> Canvas {
    let (w, h) = box_size(logical, k);
    let mut c = Canvas::new(w, h);
    c.rounded(0.0, 0.0, w as f32, h as f32, 10.0 * k, CARD, CARD_ALPHA);
    c
}

fn paint_compact(s: &Snapshot, t: &mut Text, k: f32) -> Canvas {
    let mut c = card(COMPACT, k);
    let w = c.w as f32;
    header(&mut c, t, k, w);
    // The output rate, large; native, generated and the 1% low beside it.
    let x = t.draw(&mut c, 14.0 * k, 32.0 * k, 34.0 * k, 700, CREAM, &fps_text(s.stats.output_fps));
    t.draw(&mut c, x + 4.0 * k, 52.0 * k, 11.0 * k, 600, MUTED, "FPS shown");
    let (cx, right) = (150.0 * k, w - 14.0 * k);
    row(&mut c, t, k, cx, right, 34.0 * k, "Render", &fps_text(s.stats.native_fps), CREAM);
    let generated = if s.fg_loaded == 0 { NA.to_owned() } else { fps_text(s.stats.generated_fps).replace(NA, "0") };
    row(&mut c, t, k, cx, right, 49.0 * k, "Frame Gen", &generated, if s.fg_active { ACCENT } else { MUTED });
    row(&mut c, t, k, cx, right, 64.0 * k, "1% low", &fps_text(s.stats.low1_fps), CREAM);
    // Frame time and its line.
    t.draw(&mut c, 14.0 * k, 84.0 * k, 12.0 * k, 600, CREAM, &ms_text(s.stats.avg_ms));
    graph(&mut c, 76.0 * k, 84.0 * k, w - 90.0 * k, 18.0 * k, &s.history_ms, false);
    c
}

fn paint_detailed(s: &Snapshot, t: &mut Text, k: f32) -> Canvas {
    let mut c = card(DETAILED, k);
    let w = c.w as f32;
    header(&mut c, t, k, w);
    let (l, r) = (14.0 * k, w - 14.0 * k);
    let x = t.draw(&mut c, l, 32.0 * k, 34.0 * k, 700, CREAM, &fps_text(s.stats.output_fps));
    t.draw(&mut c, x + 4.0 * k, 52.0 * k, 11.0 * k, 600, MUTED, "FPS presented");
    let cx = 196.0 * k;
    row(&mut c, t, k, cx, r, 34.0 * k, "Render", &fps_text(s.stats.native_fps), CREAM);
    let generated = if s.fg_loaded == 0 { NA.to_owned() } else { fps_text(s.stats.generated_fps).replace(NA, "0") };
    row(&mut c, t, k, cx, r, 49.0 * k, "Frame Gen", &generated, if s.fg_active { ACCENT } else { MUTED });
    row(&mut c, t, k, cx, r, 64.0 * k, "1% / 0.1% low", &format!("{} / {}", fps_text(s.stats.low1_fps), fps_text(s.stats.low01_fps)), CREAM);

    // Frame times.
    let mut y = 84.0 * k;
    t.draw(&mut c, l, y, 11.0 * k, 600, ACCENT_SOFT, "FRAMETIME");
    let detail = format!("avg {}  ·  max {}", ms_text(s.stats.avg_ms), ms_text(s.stats.max_ms));
    let dw = t.width(11.0 * k, 400, &detail);
    t.draw(&mut c, r - dw, y, 11.0 * k, 400, MUTED, &detail);
    y += 16.0 * k;
    graph(&mut c, l, y, w - 28.0 * k, 44.0 * k, &s.history_ms, true);
    y += 52.0 * k;

    // System.
    t.draw(&mut c, l, y, 11.0 * k, 600, ACCENT_SOFT, "SYSTEM");
    y += 16.0 * k;
    let cpu = format!("CPU  {}", trunc(&short_name(&s.cpu_name), 18));
    let cpu_value = match (s.cpu_pct, s.cpu_peak_pct) {
        (Some(all), Some(peak)) => format!("{all:.0}%  \u{00b7}  core max {peak:.0}%"),
        (all, _) => pct_text(all),
    };
    row(&mut c, t, k, l, r, y, &cpu, &cpu_value, CREAM);
    y += 15.0 * k;
    let gpu = format!("GPU  {}", trunc(&short_name(&s.gpu_name), 22));
    row(&mut c, t, k, l, r, y, &gpu, &pct_text(s.gpu_busy_pct.map(|v| v as f32)), CREAM);
    y += 15.0 * k;
    let ram_label = format!("RAM  {}", trunc(ram_name(), 24));
    row(&mut c, t, k, l, r, y, &ram_label, &pair_gb(s.sys_ram), CREAM);
    y += 15.0 * k;
    let process = s.proc_ram.map_or_else(|| NA.to_owned(), |p| format!("{:.1} GB", gib(p)));
    row(&mut c, t, k, l, r, y, "ASAP process (commit)", &process, CREAM);
    y += 15.0 * k;
    let vram = match (s.vram, s.vram_dedicated) {
        (Some((used, _)), Some(total)) if total > 0 => format!("{:.1} / {:.1} GB", gib(used), gib(total)),
        (Some(v), _) => pair_gb(Some(v)),
        _ => NA.to_owned(),
    };
    row(&mut c, t, k, l, r, y, "VRAM", &vram, CREAM);
    y += 15.0 * k;
    let split = s.vram_split.map_or_else(
        || NA.to_owned(),
        |[tex, rt, buf, bvh]| {
            let mut text = format!("tex {:.1} · RT {:.1} · buf {:.1}", gib(tex), gib(rt), gib(buf));
            if bvh > 0 {
                text += &format!(" · BVH {:.1}", gib(bvh));
            }
            text + " GB"
        },
    );
    row(&mut c, t, k, l, r, y, "  of which", &split, MUTED);
    y += 20.0 * k;

    // Rendering.
    t.draw(&mut c, l, y, 11.0 * k, 600, ACCENT_SOFT, "RENDER");
    y += 16.0 * k;
    let (fsr, internal, output) = render_labels(s);
    row(&mut c, t, k, l, r, y, "Internal / output", &format!("{internal}  \u{2192}  {output}"), CREAM);
    y += 15.0 * k;
    row(&mut c, t, k, l, r, y, "Upscaler", &fsr, if s.fsr_version > 0 { ACCENT } else { MUTED });
    y += 15.0 * k;
    let (fg, fg_color) = fg_label(s);
    row(&mut c, t, k, l, r, y, "Frame Generation", &fg, fg_color);
    y += 15.0 * k;
    row(&mut c, t, k, l, r, y, "Console profile", if s.series_s { "Series S" } else { "Series X" }, CREAM);
    y += 15.0 * k;
    let shaders = if s.compiling > 0 { format!("compiling {}", s.compiling) } else { "ready".to_owned() };
    row(&mut c, t, k, l, r, y, "Shaders", &shaders, if s.compiling > 0 { WARN } else { MUTED });
    y += 15.0 * k;
    let per = |v: Option<f64>| v.map_or_else(|| NA.to_owned(), |v| format!("{:.0}", v.round()));
    let diag = format!("{} draws · {} dropped · {} cut", per(s.draws), per(s.dropped), per(s.refused));
    let flagged = s.dropped.is_some_and(|v| v >= 1.0) || s.refused.is_some_and(|v| v >= 1.0);
    row(&mut c, t, k, l, r, y, "Per frame", &diag, if flagged { WARN } else { MUTED });

    // Footer.
    let vw = t.width(10.0 * k, 400, VERSION);
    let bottom = c.h as f32 - 17.0 * k;
    t.draw(&mut c, r - vw, bottom, 10.0 * k, 400, FAINT_TEXT, VERSION);
    c
}

const FAINT_TEXT: [u8; 3] = [110, 100, 88];

/// The banner shown while shaders are compiled in the background.
fn paint_banner(remaining: u64, peak: u64, t: &mut Text, k: f32) -> Canvas {
    let mut c = card(BANNER, k);
    let w = c.w as f32;
    t.draw(&mut c, 16.0 * k, 10.0 * k, 14.0 * k, 600, CREAM, &format!("Compiling shaders \u{2014} {remaining} left"));
    t.draw(&mut c, 16.0 * k, 29.0 * k, 11.0 * k, 400, MUTED, "Frame rate and lighting settle once this is done");
    let (bx, by, bw, bh) = (16.0 * k, 48.0 * k, w - 32.0 * k, 5.0 * k);
    c.rounded(bx, by, bw, bh, bh / 2.0, FAINT, 255);
    let total = peak.max(remaining).max(1);
    let done = total.saturating_sub(remaining) as f32 / total as f32;
    c.rounded(bx, by, (bw * done).max(bh), bh, bh / 2.0, ACCENT, 255);
    c
}

/// Top-center origin for the banner, moved to the bottom if the
/// overlay's box would cover it.
fn banner_origin(screen: (u32, u32), banner: (u32, u32), pad: u32, hud_box: Option<(u32, u32, u32, u32)>) -> (u32, u32) {
    let bw = banner.0.min(screen.0);
    let bh = banner.1.min(screen.1);
    let x = screen.0.saturating_sub(bw) / 2;
    let top_y = pad.min(screen.1.saturating_sub(bh));
    if let Some((hx, hy, hw, hh)) = hud_box {
        let overlaps = x < hx + hw && x + bw > hx && top_y < hy + hh && top_y + bh > hy;
        if overlaps {
            return (x, screen.1.saturating_sub(bh + pad));
        }
    }
    (x, top_y)
}

fn trunc(s: &str, max: usize) -> String {
    if s.chars().count() <= max { s.to_owned() } else { s.chars().take(max).collect() }
}

const SHADER: &str = r#"
#define RS "RootConstants(num32BitConstants=4, b0), DescriptorTable(SRV(t0), visibility=SHADER_VISIBILITY_PIXEL)"
cbuffer C : register(b0) { int2 origin; uint linear_out; uint unused; };
Texture2D<float4> img : register(t0);
[RootSignature(RS)]
float4 vs(uint id : SV_VertexID) : SV_Position {
    float2 uv = float2((id << 1) & 2, id & 2);
    return float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
}
[RootSignature(RS)]
float4 ps(float4 at : SV_Position) : SV_Target {
    int2 p = int2(at.xy) - origin;
    float4 c = img.Load(int3(p, 0));
    if (linear_out != 0) c.rgb = pow(abs(c.rgb), 2.2);
    return c;
}
"#;

fn compile(entry: PCSTR, target: PCSTR) -> windows::core::Result<ID3DBlob> {
    let mut code: Option<ID3DBlob> = None;
    // SAFETY: the source and names live through the call; the out pointer is ours.
    unsafe {
        D3DCompile(SHADER.as_ptr().cast(), SHADER.len(), s!("asap_overlay"), None, None, entry, target, 0, 0, &mut code, None)?;
    }
    code.ok_or_else(windows::core::Error::empty)
}

/// The pipeline that blends pictures over the back buffer, one per format.
struct Blender {
    vs: ID3DBlob,
    ps: ID3DBlob,
    root: ID3D12RootSignature,
    psos: HashMap<i32, ID3D12PipelineState>,
    heap: ID3D12DescriptorHeap,
    step: u32,
}

// SAFETY: D3D12 objects are free-threaded; blobs are read only.
unsafe impl Send for Blender {}

/// Views the blender holds: two for the overlay and two for the banner, used in
/// turn, so a picture made again never rewrites a view a frame in flight reads.
const SLOTS: u32 = 4;

impl Blender {
    fn new(host: &Host) -> windows::core::Result<Blender> {
        let (vs, ps) = (compile(s!("vs"), s!("vs_5_1"))?, compile(s!("ps"), s!("ps_5_1"))?);
        // SAFETY: the blob's own bytes; plain creation.
        unsafe {
            let bytes = std::slice::from_raw_parts(vs.GetBufferPointer().cast::<u8>(), vs.GetBufferSize());
            let root: ID3D12RootSignature = host.device.CreateRootSignature(0, bytes)?;
            let heap: ID3D12DescriptorHeap = host.device.CreateDescriptorHeap(&D3D12_DESCRIPTOR_HEAP_DESC {
                Type: D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV,
                NumDescriptors: SLOTS,
                Flags: D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE,
                NodeMask: 0,
            })?;
            let step = host.device.GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
            Ok(Blender { vs, ps, root, psos: HashMap::new(), heap, step })
        }
    }

    fn pso(&mut self, host: &Host, format: DXGI_FORMAT) -> Option<ID3D12PipelineState> {
        if let Some(p) = self.psos.get(&format.0) {
            return Some(p.clone());
        }
        let code = |b: &ID3DBlob| D3D12_SHADER_BYTECODE {
            // SAFETY: a live blob.
            pShaderBytecode: unsafe { b.GetBufferPointer() },
            // SAFETY: as above.
            BytecodeLength: unsafe { b.GetBufferSize() },
        };
        let mut desc = D3D12_GRAPHICS_PIPELINE_STATE_DESC {
            // SAFETY: borrowed for the call; the root signature outlives it.
            pRootSignature: unsafe { std::mem::transmute_copy(&self.root) },
            VS: code(&self.vs),
            PS: code(&self.ps),
            SampleMask: u32::MAX,
            RasterizerState: D3D12_RASTERIZER_DESC {
                FillMode: D3D12_FILL_MODE_SOLID,
                CullMode: D3D12_CULL_MODE_NONE,
                DepthClipEnable: true.into(),
                ..Default::default()
            },
            PrimitiveTopologyType: D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE,
            NumRenderTargets: 1,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            ..Default::default()
        };
        desc.RTVFormats[0] = format;
        desc.BlendState.RenderTarget[0] = D3D12_RENDER_TARGET_BLEND_DESC {
            BlendEnable: true.into(),
            LogicOpEnable: false.into(),
            SrcBlend: D3D12_BLEND_SRC_ALPHA,
            DestBlend: D3D12_BLEND_INV_SRC_ALPHA,
            BlendOp: D3D12_BLEND_OP_ADD,
            SrcBlendAlpha: D3D12_BLEND_ONE,
            DestBlendAlpha: D3D12_BLEND_INV_SRC_ALPHA,
            BlendOpAlpha: D3D12_BLEND_OP_ADD,
            LogicOp: D3D12_LOGIC_OP_NOOP,
            RenderTargetWriteMask: D3D12_COLOR_WRITE_ENABLE_ALL.0 as u8,
        };
        // SAFETY: a complete description.
        let pso: ID3D12PipelineState = match unsafe { host.device.CreateGraphicsPipelineState(&desc) } {
            Ok(p) => p,
            Err(e) => {
                tracing::warn!(error = %e, format = format.0, "ASAP overlay: no blend pipeline for this format");
                return None;
            }
        };
        // Keep the root signature alive in the description's borrow.
        let _ = &desc;
        self.psos.insert(format.0, pso.clone());
        Some(pso)
    }
}

/// One picture on the card: an RGBA8 texture, the uploads it is filled
/// from in turn, and its view in the blender's heap.
struct Sprite {
    slot: u32,
    width: u32,
    height: u32,
    pitch: u32,
    uploads: Vec<(ID3D12Resource, *mut u8)>,
    texture: ID3D12Resource,
    turn: usize,
    fresh: bool,
    readable: bool,
}

// SAFETY: free-threaded resources; the mappings are written under the presenter's lock.
unsafe impl Send for Sprite {}

impl Sprite {
    fn new(host: &Host, blender: &Blender, slot: u32, (width, height): (u32, u32)) -> Option<Sprite> {
        let pitch = (width * 4).next_multiple_of(D3D12_TEXTURE_DATA_PITCH_ALIGNMENT);
        let bytes = u64::from(pitch) * u64::from(height);
        let uploads = (0..UPLOADS).map(|_| host.upload_buffer(bytes)).collect::<Option<Vec<_>>>()?;
        let desc = D3D12_RESOURCE_DESC {
            Dimension: D3D12_RESOURCE_DIMENSION_TEXTURE2D,
            Width: u64::from(width),
            Height: height,
            DepthOrArraySize: 1,
            MipLevels: 1,
            Format: DXGI_FORMAT_R8G8B8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            ..Default::default()
        };
        let mut texture: Option<ID3D12Resource> = None;
        // SAFETY: plain creation of a texture and of its view in our heap.
        unsafe {
            host.device
                .CreateCommittedResource(
                    &D3D12_HEAP_PROPERTIES { Type: D3D12_HEAP_TYPE_DEFAULT, ..Default::default() },
                    D3D12_HEAP_FLAG_NONE,
                    &desc,
                    D3D12_RESOURCE_STATE_COMMON,
                    None,
                    &mut texture,
                )
                .ok()?;
            let texture = texture?;
            let at = D3D12_CPU_DESCRIPTOR_HANDLE {
                ptr: blender.heap.GetCPUDescriptorHandleForHeapStart().ptr + (slot * blender.step) as usize,
            };
            host.device.CreateShaderResourceView(&texture, None, at);
            Some(Sprite { slot, width, height, pitch, uploads, texture, turn: 0, fresh: false, readable: false })
        }
    }

    fn write(&mut self, canvas: &Canvas) {
        debug_assert_eq!((canvas.w, canvas.h), (self.width as usize, self.height as usize));
        let picture = canvas.pack(self.pitch as usize);
        self.turn = (self.turn + 1) % UPLOADS;
        // SAFETY: a mapped upload buffer of the picture's size that the card read a second or more ago.
        unsafe { std::ptr::copy_nonoverlapping(picture.as_ptr(), self.uploads[self.turn].1, picture.len()) };
        self.fresh = true;
    }

    /// Records the upload, if there is a new picture.
    fn upload(&mut self, list: &ID3D12GraphicsCommandList) {
        if !std::mem::take(&mut self.fresh) {
            return;
        }
        let before = if self.readable { D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE } else { D3D12_RESOURCE_STATE_COMMON };
        // SAFETY: an open list; live resources; the box lies within both.
        unsafe {
            list.ResourceBarrier(&[transition(&self.texture, before, D3D12_RESOURCE_STATE_COPY_DEST)]);
            let from = D3D12_TEXTURE_COPY_LOCATION {
                pResource: std::mem::transmute_copy(&self.uploads[self.turn].0),
                Type: D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT,
                Anonymous: D3D12_TEXTURE_COPY_LOCATION_0 {
                    PlacedFootprint: D3D12_PLACED_SUBRESOURCE_FOOTPRINT {
                        Offset: 0,
                        Footprint: D3D12_SUBRESOURCE_FOOTPRINT {
                            Format: DXGI_FORMAT_R8G8B8A8_UNORM,
                            Width: self.width,
                            Height: self.height,
                            Depth: 1,
                            RowPitch: self.pitch,
                        },
                    },
                },
            };
            let to = D3D12_TEXTURE_COPY_LOCATION {
                pResource: std::mem::transmute_copy(&self.texture),
                Type: D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX,
                Anonymous: D3D12_TEXTURE_COPY_LOCATION_0 { SubresourceIndex: 0 },
            };
            list.CopyTextureRegion(&to, 0, 0, 0, &from, None);
            list.ResourceBarrier(&[transition(
                &self.texture,
                D3D12_RESOURCE_STATE_COPY_DEST,
                D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,
            )]);
        }
        self.readable = true;
    }

    fn retire(self) {
        crate::host::retire_resource(self.texture);
        for (upload, _) in self.uploads {
            crate::host::retire_resource(upload);
        }
    }
}

/// The overlay of a presenter.
pub(super) struct Panel {
    since: Instant,
    frames: u32,
    before: Counters,
    cpu: CpuMeter,
    screen: (u32, u32),
    snap: Option<Snapshot>,
    changed: bool,
    blender: Option<Blender>,
    failed: bool,
    text: Option<Text>,
    hud: Option<(Mode, f32, Sprite)>,
    banner: Option<(f32, Sprite)>,
    compile_making: u64,
    compile_peak: u64,
    compile_since: Instant,
    compile_zero_since: Option<Instant>,
    compile_changed: bool,
    refused_seen: u64,
    /// When the telemetry log's first record was taken.
    telemetry_start: Option<Instant>,
}

impl Panel {
    pub(super) fn new() -> Panel {
        let now = Instant::now();
        Panel {
            since: now,
            frames: 0,
            before: Counters::default(),
            cpu: CpuMeter::default(),
            screen: (0, 0),
            snap: None,
            changed: false,
            blender: None,
            failed: false,
            text: None,
            hud: None,
            banner: None,
            compile_making: 0,
            compile_peak: 0,
            compile_since: now,
            compile_zero_since: None,
            compile_changed: false,
            refused_seen: super::BUDGET_REFUSED_TOTAL.load(Ordering::Relaxed),
            telemetry_start: None,
        }
    }

    /// A frame was presented; `line`: the frame line's counters go back to
    /// 0 right after this call.
    pub(super) fn frame(&mut self, line: bool) {
        if pressed() {
            let next = mode().next();
            mode_cell().store(next as u8, Ordering::Relaxed);
            self.changed = true;
            self.frames = 0;
            tracing::info!(mode = ?next, "ASAP Performance Monitor (F3)");
        }
        let now = Instant::now();
        self.track_compiles(now);
        // Hidden: no sampling at all, unless the telemetry log wants the numbers.
        let telemetry = crate::telemetry::enabled();
        if mode() == Mode::Hidden && !telemetry {
            self.frames = 0;
            return;
        }
        if self.frames == 0 {
            (self.since, self.before) = (now, Counters::now());
            self.refused_seen = super::BUDGET_REFUSED_TOTAL.load(Ordering::Relaxed);
            self.cpu.sample();
        }
        self.frames += 1;
        let elapsed = now - self.since;
        if self.snap.is_some() && elapsed < EVERY && !(line && elapsed * 2 >= EVERY) {
            return;
        }
        let Some(host) = super::host() else { return };
        self.cpu.sample();
        let frames = f64::from(self.frames.max(1));
        let counters = Counters::now();
        let c = counters.since(self.before, frames);
        self.before = counters;
        let refused_total = super::BUDGET_REFUSED_TOTAL.load(Ordering::Relaxed);
        let refused = refused_total.saturating_sub(self.refused_seen) as f64 / frames;
        self.refused_seen = refused_total;
        let stats = crate::perfmon::stats();
        // The card's idle time per frame against the frame's time.
        let frame_ms = elapsed.as_secs_f64() * 1e3 / frames;
        let measured = self.frames > 1 && frame_ms > 0.0;
        let gpu_busy_pct =
            measured.then(|| ((1.0 - (c[1] / 1e3).min(frame_ms) / frame_ms) * 100.0).clamp(0.0, 100.0).round() as u32);
        let [local, _shared] = host.sample_video_memory();
        let (sys_used, sys_total, _, _) = system_memory();
        let (gpu_name, dedicated) = gpu_info(host);
        let upscaler = crate::external::upscaler_status();
        let private = process_private_bytes();
        let cpu_peak = self.cpu.cores_pct.iter().copied().fold(None, |m: Option<f32>, v| Some(m.map_or(v, |m| m.max(v))));
        if telemetry {
            let started = *self.telemetry_start.get_or_insert(now);
            crate::telemetry::write(&crate::telemetry::Record {
                t_s: (now - started).as_secs_f64(),
                native_fps: stats.native_fps,
                generated_fps: stats.generated_fps,
                output_fps: stats.output_fps,
                avg_ms: stats.avg_ms,
                max_ms: stats.max_ms,
                low1_fps: stats.low1_fps,
                low01_fps: stats.low01_fps,
                cpu_pct: (!self.cpu.cores_pct.is_empty()).then_some(self.cpu.total_pct),
                cpu_peak_core_pct: cpu_peak,
                gpu_busy_pct,
                gpu_idle_us: measured.then_some(c[1]),
                copy_back_us: measured.then_some(c[5]),
                process_commit_bytes: (private > 0).then_some(private),
                ram_used_bytes: (sys_total > 0).then_some(sys_used),
                ram_total_bytes: (sys_total > 0).then_some(sys_total),
                vram_used_bytes: local.map(|s| s.CurrentUsage),
                vram_budget_bytes: local.map(|s| s.Budget),
                vram_split_bytes: local.map(|_| vram_split()),
                draws_per_frame: measured.then_some(c[10]),
                dropped_draws_per_frame: measured.then_some(c[8]),
                cut_indirect_per_frame: measured.then_some(refused),
                pipelines_compiling: crate::pipeline::making(),
                upscaler: upscaler.0,
                render_size: upscaler.1,
                output_size: upscaler.2,
                frame_generation: crate::framegen::loaded_version(),
                frame_generation_active: crate::framegen::active(),
            });
        }
        self.snap = Some(Snapshot {
            stats,
            history_ms: crate::perfmon::recent_ms(400),
            fg_loaded: crate::framegen::loaded_version(),
            fg_active: crate::framegen::active(),
            fsr_version: upscaler.0,
            render_size: upscaler.1,
            output_size: upscaler.2,
            screen: self.screen,
            cpu_name: cpu_name().to_owned(),
            cpu_pct: (!self.cpu.cores_pct.is_empty()).then_some(self.cpu.total_pct),
            cpu_peak_pct: cpu_peak,
            gpu_name,
            gpu_busy_pct,
            proc_ram: (private > 0).then_some(private),
            sys_ram: (sys_total > 0).then_some((sys_used, sys_total)),
            vram: local.map(|s| (s.CurrentUsage, s.Budget)),
            vram_dedicated: dedicated,
            vram_split: local.map(|_| vram_split()),
            series_s: crate::console::current().is_series_s(),
            compiling: crate::pipeline::making(),
            draws: measured.then_some(c[10]),
            dropped: measured.then_some(c[8]),
            refused: measured.then_some(refused),
        });
        self.changed = true;
        (self.since, self.frames) = (now, 0);
    }

    fn track_compiles(&mut self, now: Instant) {
        let making = crate::pipeline::making();
        if making > 0 {
            self.compile_zero_since = None;
            self.compile_peak = self.compile_peak.max(making);
            if self.compile_making == 0 || (self.compile_making != making && now.duration_since(self.compile_since) >= EVERY) {
                self.compile_making = making;
                self.compile_since = now;
                self.compile_changed = true;
            }
        } else if self.compile_making != 0 {
            self.compile_making = 0;
            self.compile_zero_since = Some(now);
        } else if let Some(since) = self.compile_zero_since
            && now.duration_since(since) >= Duration::from_secs(2)
        {
            self.compile_peak = 0;
            self.compile_zero_since = None;
        }
    }

    /// Records the overlay and/or the compile banner blended over `back`, a
    /// buffer of the swap chain of that size and format, in the copy
    /// destination state (and left in it).
    pub(super) fn draw(&mut self, host: &Host, list: &HostList, back: &ID3D12Resource, (width, height): (u32, u32), format: DXGI_FORMAT) {
        self.screen = (width, height);
        let mode = mode();
        let draw_hud = mode != Mode::Hidden && self.snap.is_some();
        let draw_banner = self.compile_making > 0;
        if self.failed || (!draw_hud && !draw_banner) {
            return;
        }
        #[cfg(feature = "diagnostics")]
        let _ours = crate::replay::record::unrecorded();
        if self.blender.is_none() {
            match Blender::new(host) {
                Ok(b) => self.blender = Some(b),
                Err(e) => {
                    tracing::warn!(error = %e, "ASAP overlay could not be made; it stays off");
                    self.failed = true;
                    return;
                }
            }
        }
        if self.text.is_none() {
            self.text = Text::new();
        }
        let k = ui_scale(height) * user_scale();
        let margin = (12.0 * k).round() as u32;
        let Some(blender) = self.blender.as_mut() else { return };
        let Some(pso) = blender.pso(host, format) else {
            self.failed = true;
            return;
        };
        let mut boxes: Vec<(u32, (u32, u32), (u32, u32))> = Vec::with_capacity(2);
        let mut hud_box = None;

        if draw_hud && let (Some(snap), Some(text)) = (self.snap.as_ref(), self.text.as_mut()) {
            let logical = if mode == Mode::Detailed { DETAILED } else { COMPACT };
            let size = box_size(logical, k);
            if self.hud.as_ref().is_none_or(|(m, kk, _)| *m != mode || *kk != k) {
                let slot = match self.hud.take() {
                    Some((_, _, old)) => {
                        let next = old.slot ^ 1;
                        old.retire();
                        next
                    }
                    None => 0,
                };
                self.hud = Sprite::new(host, blender, slot, size).map(|s| (mode, k, s));
                self.changed = true;
            }
            if let Some((_, _, sprite)) = &mut self.hud {
                if std::mem::take(&mut self.changed) {
                    let canvas = if mode == Mode::Detailed { paint_detailed(snap, text, k) } else { paint_compact(snap, text, k) };
                    sprite.write(&canvas);
                }
                sprite.upload(&list.list);
                let origin = panel_origin(corner(), (width, height), size, margin);
                hud_box = Some((origin.0, origin.1, size.0, size.1));
                boxes.push((sprite.slot, origin, size));
            }
        }
        if draw_banner && let Some(text) = self.text.as_mut() {
            let size = box_size(BANNER, k);
            if self.banner.as_ref().is_none_or(|(kk, _)| *kk != k) {
                let slot = match self.banner.take() {
                    Some((_, old)) => {
                        let next = old.slot ^ 1;
                        old.retire();
                        next
                    }
                    None => 2,
                };
                self.banner = Sprite::new(host, blender, slot, size).map(|s| (k, s));
                self.compile_changed = true;
            }
            if let Some((_, sprite)) = &mut self.banner {
                if std::mem::take(&mut self.compile_changed) {
                    sprite.write(&paint_banner(self.compile_making, self.compile_peak, text, k));
                }
                sprite.upload(&list.list);
                boxes.push((sprite.slot, banner_origin((width, height), size, margin, hud_box), size));
            }
        }
        if boxes.is_empty() {
            return;
        }
        let Some(rtv) = host.rtv(Some(back), None) else { return };
        let linear = u32::from(format == DXGI_FORMAT_R16G16B16A16_FLOAT);
        // SAFETY: an open list, live resources, and our heap's views.
        unsafe {
            let l = &list.list;
            l.ResourceBarrier(&[transition(back, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_RENDER_TARGET)]);
            l.OMSetRenderTargets(1, Some(&rtv.handle), false, None);
            l.SetDescriptorHeaps(&[Some(blender.heap.clone())]);
            l.SetGraphicsRootSignature(&blender.root);
            l.SetPipelineState(&pso);
            l.IASetPrimitiveTopology(windows::Win32::Graphics::Direct3D::D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            l.RSSetViewports(&[D3D12_VIEWPORT { Width: width as f32, Height: height as f32, MaxDepth: 1.0, ..Default::default() }]);
            let gpu = blender.heap.GetGPUDescriptorHandleForHeapStart();
            for (slot, (x, y), (w, h)) in boxes {
                let (w, h) = (w.min(width.saturating_sub(x)), h.min(height.saturating_sub(y)));
                l.RSSetScissorRects(&[windows::Win32::Foundation::RECT {
                    left: x as i32,
                    top: y as i32,
                    right: (x + w) as i32,
                    bottom: (y + h) as i32,
                }]);
                let constants = [x, y, linear, 0];
                l.SetGraphicsRoot32BitConstants(0, 4, constants.as_ptr().cast(), 0);
                l.SetGraphicsRootDescriptorTable(1, D3D12_GPU_DESCRIPTOR_HANDLE { ptr: gpu.ptr + u64::from(slot * blender.step) });
                l.DrawInstanced(3, 1, 0, 0);
            }
            l.ResourceBarrier(&[transition(back, D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_COPY_DEST)]);
        }
        list.keep(&blender.heap);
        if let Some((_, _, s)) = &self.hud {
            list.keep(&s.texture);
        }
        if let Some((_, s)) = &self.banner {
            list.keep(&s.texture);
        }
    }
}

impl Drop for Panel {
    fn drop(&mut self) {
        if let Some((_, _, s)) = self.hud.take() {
            s.retire();
        }
        if let Some((_, s)) = self.banner.take() {
            s.retire();
        }
    }
}

/// How busy a core was between two reads of its (idle, kernel + user)
/// counters, in percent. A core's counters can step back between two
/// reads (seen on a Ryzen 7 7700): that reads as idle rather than making
/// `clamp(0, negative)` panic on the submitting thread.
fn busy_pct((pi, pt): (i64, i64), (ni, nt): (i64, i64)) -> f32 {
    let span = nt - pt;
    if span <= 0 {
        return 0.0;
    }
    let di = (ni - pi).clamp(0, span) as f32;
    ((1.0 - di / span as f32) * 100.0).clamp(0.0, 100.0)
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn f3_cycles_compact_detailed_hidden() {
        assert_eq!(Mode::Hidden.next(), Mode::Compact);
        assert_eq!(Mode::Compact.next(), Mode::Detailed);
        assert_eq!(Mode::Detailed.next(), Mode::Hidden);
        for m in [Mode::Hidden, Mode::Compact, Mode::Detailed] {
            assert_eq!(Mode::from_u8(m as u8), m);
        }
    }

    #[test]
    fn the_first_mode_comes_from_the_settings() {
        assert_eq!(initial_mode(None, None), Mode::Hidden);
        assert_eq!(initial_mode(Some("0"), Some("detailed")), Mode::Hidden);
        assert_eq!(initial_mode(Some("1"), None), Mode::Compact);
        assert_eq!(initial_mode(Some("1"), Some(" Detailed ")), Mode::Detailed);
        assert_eq!(initial_mode(Some("1"), Some("compact")), Mode::Compact);
    }

    #[test]
    fn corners_and_margins() {
        assert_eq!(parse_corner(""), Corner::TopRight);
        assert_eq!(parse_corner("bottom-left"), Corner::BottomLeft);
        assert_eq!(panel_origin(Corner::TopLeft, (1920, 1080), (318, 112), 12), (12, 12));
        assert_eq!(panel_origin(Corner::TopRight, (1920, 1080), (318, 112), 12), (1590, 12));
        assert_eq!(panel_origin(Corner::BottomRight, (1920, 1080), (318, 112), 12), (1590, 956));
        // A box wider than the screen sits at 0.
        assert_eq!(panel_origin(Corner::TopRight, (200, 100), (318, 112), 12), (0, 0));
    }

    #[test]
    fn scale_follows_the_height() {
        assert_eq!(ui_scale(1080), 1.0);
        assert_eq!(parse_scale(None), 1.0);
        assert_eq!(parse_scale(Some("1.25")), 1.25);
        assert_eq!(parse_scale(Some("9")), 1.0);
        assert_eq!(parse_scale(Some("x")), 1.0);
        assert_eq!(box_size(COMPACT, ui_scale(2160)), (636, 224));
    }

    fn snap() -> Snapshot {
        Snapshot {
            stats: crate::perfmon::summarize(&[(1000.0 / 30.0, 1); 60]),
            history_ms: vec![33.0, 34.0, 60.0, 33.0],
            fg_loaded: 3,
            fg_active: true,
            fsr_version: 4,
            render_size: [1920, 1080],
            output_size: [3840, 2160],
            screen: (3840, 2160),
            cpu_name: "AMD Ryzen 9 7900X 12-Core Processor".into(),
            cpu_pct: Some(34.0),
            cpu_peak_pct: Some(97.0),
            gpu_name: "AMD Radeon RX 6800 XT".into(),
            gpu_busy_pct: Some(91),
            proc_ram: Some(9 << 30),
            sys_ram: Some((14 << 30, 32 << 30)),
            vram: Some((11 << 30, 15 << 30)),
            vram_dedicated: Some(16 << 30),
            vram_split: Some([6 << 30, 2 << 30, 1 << 30, 0]),
            series_s: true,
            compiling: 3,
            draws: Some(8900.0),
            dropped: Some(0.0),
            refused: Some(0.0),
        }
    }

    #[test]
    fn labels_say_what_is_known_and_na_otherwise() {
        let mut s = snap();
        assert_eq!(render_labels(&s), ("FSR 4 Performance".into(), "1920\u{00d7}1080".into(), "3840\u{00d7}2160".into()));
        assert_eq!(fg_label(&s).0, "FG 3 on");
        s.fg_active = false;
        assert_eq!(fg_label(&s).0, "FG 3 waiting");
        s.fg_loaded = 0;
        assert_eq!(fg_label(&s).0, "Off");
        s.fsr_version = 0;
        let (fsr, internal, output) = render_labels(&s);
        assert_eq!((fsr.as_str(), internal.as_str()), ("Off (title's own)", NA));
        assert_eq!(output, "3840\u{00d7}2160");
        assert_eq!(fps_text(0.0), NA);
        assert_eq!(ms_text(f64::NAN), NA);
        assert_eq!(pct_text(None), NA);
        assert_eq!(pair_gb(None), NA);
        assert_eq!(fsr_mode([2560, 1440], [3840, 2160]), "Quality");
    }

    #[test]
    fn the_card_is_semi_transparent_with_rounded_corners() {
        let c = card(COMPACT, 1.0);
        let at = |x: usize, y: usize| c.px[y * c.w + x];
        assert_eq!(at(0, 0)[3], 0, "the corner is cut");
        assert_eq!(at(c.w / 2, c.h / 2)[3], CARD_ALPHA, "the middle is see-through black");
        assert_eq!(&at(c.w / 2, c.h / 2)[..3], &CARD);
    }

    #[test]
    fn both_modes_paint_at_every_scale() {
        let Some(mut text) = Text::new() else { return };
        for k in [1.0, ui_scale(1440), ui_scale(2160)] {
            let c = paint_compact(&snap(), &mut text, k);
            assert_eq!((c.w as u32, c.h as u32), box_size(COMPACT, k));
            let d = paint_detailed(&snap(), &mut text, k);
            assert_eq!((d.w as u32, d.h as u32), box_size(DETAILED, k));
            // Some text was drawn: opaque pixels exist.
            assert!(d.px.iter().any(|p| p[3] == 255));
            let b = paint_banner(10, 40, &mut text, k);
            assert_eq!((b.w as u32, b.h as u32), box_size(BANNER, k));
        }
    }

    #[test]
    fn the_banner_moves_off_the_overlay() {
        assert_eq!(banner_origin((1920, 1080), (440, 64), 12, Some((1590, 12, 318, 112))), (740, 12));
        assert_eq!(banner_origin((1280, 720), (440, 64), 12, Some((420, 12, 440, 112))), (420, 720 - 64 - 12));
    }

    #[test]
    fn names_are_full_models_without_decorations() {
        assert_eq!(short_name("AMD Ryzen 9 7900X 12-Core Processor"), "AMD RYZEN 9 7900X");
        assert_eq!(short_name("Intel(R) Core(TM) i5-10400F CPU @ 2.90GHz"), "INTEL CORE I5-10400F");
        assert_eq!(short_name("AMD Radeon RX 6800 XT"), "AMD RADEON RX 6800 XT");
    }

    #[test]
    fn counters_that_went_back_to_nothing_count_from_there() {
        let (mut a, mut b) = (Counters::default(), Counters::default());
        (a.0[0], b.0[0]) = (10, 30);
        (a.0[1], b.0[1]) = (50, 20);
        let c = b.since(a, 10.0);
        assert_eq!((c[0], c[1]), (2.0, 2.0));
    }

    #[test]
    fn memory_type_and_speed_come_from_smbios() {
        // A DDR5 module rated 4800 MT/s running at 6000, an empty slot, the end.
        let mut module = vec![0u8; 0x28];
        module[..4].copy_from_slice(&[17, 0x28, 0x11, 0]);
        module[0x0C..0x0E].copy_from_slice(&16384u16.to_le_bytes());
        module[0x12] = 0x22;
        module[0x15..0x17].copy_from_slice(&4800u16.to_le_bytes());
        module[0x20..0x22].copy_from_slice(&6000u16.to_le_bytes());
        let mut empty = vec![0u8; 0x28];
        empty[..4].copy_from_slice(&[17, 0x28, 0x12, 0]);
        let mut table = Vec::new();
        for s in [&module, &empty] {
            table.extend_from_slice(s);
            table.extend_from_slice(b"DIMM 0\0\0");
        }
        table.extend_from_slice(&[127, 4, 0xFF, 0xFF, 0, 0]);
        assert_eq!(memory_from_smbios(&table), (Some("DDR5"), 6000));
        // No configured speed: the rated one.
        module[0x20..0x22].copy_from_slice(&0u16.to_le_bytes());
        let mut table = module.clone();
        table.extend_from_slice(&[0, 0, 127, 4, 0, 0, 0, 0]);
        assert_eq!(memory_from_smbios(&table), (Some("DDR5"), 4800));
        assert_eq!(memory_from_smbios(&[]), (None, 0));
    }

}

#[cfg(test)]
mod busy_tests {
    use super::busy_pct;

    #[test]
    fn busy_is_the_share_of_time_not_idle() {
        assert_eq!(busy_pct((0, 0), (25, 100)), 75.0);
        assert_eq!(busy_pct((0, 0), (100, 100)), 0.0);
    }

    #[test]
    fn counters_that_step_back_do_not_panic() {
        assert_eq!(busy_pct((10, 156_250), (10, 0)), 0.0);
        assert_eq!(busy_pct((500, 1_000), (400, 900)), 0.0);
        assert_eq!(busy_pct((500, 1_000), (400, 1_100)), 100.0);
    }
}
