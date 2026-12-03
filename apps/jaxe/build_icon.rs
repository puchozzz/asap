//! The ASAP icon, drawn by code at build time (the repository keeps no
//! binary files): a dark rounded square, a gold sun with eight rays, and a
//! celeste band above and below it. Written as a Windows .ico with 32-bit
//! BMP images.

/// Sizes in the .ico; Explorer and the taskbar pick from these.
pub const SIZES: &[u32] = &[16, 24, 32, 48, 64, 128, 256];

const BG: [f32; 3] = [13.0, 15.0, 19.0];
const CELESTE: [f32; 3] = [116.0, 172.0, 223.0];
const SUN: [f32; 3] = [246.0, 180.0, 14.0];

/// Coverage of the shape at point (x, y), in a 0..1 square.
fn shapes(x: f32, y: f32) -> ([f32; 3], f32) {
    // Rounded square.
    let r = 0.18;
    let (dx, dy) = ((x - 0.5).abs() - (0.5 - r), (y - 0.5).abs() - (0.5 - r));
    let outside = (dx.max(0.0).powi(2) + dy.max(0.0).powi(2)).sqrt() - r;
    if outside > 0.0 {
        return ([0.0; 3], 0.0);
    }
    let mut c = BG;
    // Celeste bands (the flag's), thin, near the top and the bottom.
    if ((0.13..0.21).contains(&y) || (0.79..0.87).contains(&y)) && (0.2..0.8).contains(&x) {
        c = CELESTE;
    }
    // The sun: a disc and eight tapered rays.
    let (sx, sy) = (x - 0.5, y - 0.5);
    let d = (sx * sx + sy * sy).sqrt();
    if d < 0.13 {
        c = SUN;
    } else if (0.17..0.27).contains(&d) {
        let a = sy.atan2(sx);
        let step = std::f32::consts::PI / 4.0;
        let off = (a / step).round() * step - a;
        // Ray half-width shrinks with distance.
        let width = 0.075 * (1.0 - (d - 0.17) / 0.12);
        if (off.sin() * d).abs() < width * 0.5 {
            c = SUN;
        }
    }
    (c, 1.0)
}

/// RGBA pixels, top row first, 4×4 supersampled.
pub fn pixels(size: u32) -> Vec<[u8; 4]> {
    const SS: u32 = 4;
    let mut out = Vec::with_capacity((size * size) as usize);
    for py in 0..size {
        for px in 0..size {
            let (mut acc, mut cover) = ([0.0f32; 3], 0.0f32);
            for sy in 0..SS {
                for sx in 0..SS {
                    let x = (px as f32 + (sx as f32 + 0.5) / SS as f32) / size as f32;
                    let y = (py as f32 + (sy as f32 + 0.5) / SS as f32) / size as f32;
                    let (c, a) = shapes(x, y);
                    for i in 0..3 {
                        acc[i] += c[i] * a;
                    }
                    cover += a;
                }
            }
            let n = (SS * SS) as f32;
            let alpha = cover / n;
            let px = if cover > 0.0 {
                [
                    (acc[0] / cover).round() as u8,
                    (acc[1] / cover).round() as u8,
                    (acc[2] / cover).round() as u8,
                    (alpha * 255.0).round() as u8,
                ]
            } else {
                [0, 0, 0, 0]
            };
            out.push(px);
        }
    }
    out
}

/// The whole .ico file.
pub fn ico() -> Vec<u8> {
    let images: Vec<Vec<u8>> = SIZES.iter().map(|&s| bmp(s)).collect();
    let mut out = Vec::new();
    out.extend_from_slice(&[0, 0, 1, 0]);
    out.extend_from_slice(&(SIZES.len() as u16).to_le_bytes());
    let mut offset = 6 + 16 * SIZES.len() as u32;
    for (&s, img) in SIZES.iter().zip(&images) {
        let dim = if s >= 256 { 0 } else { s as u8 };
        out.extend_from_slice(&[dim, dim, 0, 0]);
        out.extend_from_slice(&1u16.to_le_bytes()); // planes
        out.extend_from_slice(&32u16.to_le_bytes()); // bits per pixel
        out.extend_from_slice(&(img.len() as u32).to_le_bytes());
        out.extend_from_slice(&offset.to_le_bytes());
        offset += img.len() as u32;
    }
    for img in images {
        out.extend_from_slice(&img);
    }
    out
}

/// One icon image: BITMAPINFOHEADER, BGRA rows bottom-up, then the AND mask.
fn bmp(size: u32) -> Vec<u8> {
    let px = pixels(size);
    let mask_row = size.div_ceil(32) * 4;
    let mut out = Vec::new();
    out.extend_from_slice(&40u32.to_le_bytes());
    out.extend_from_slice(&(size as i32).to_le_bytes());
    out.extend_from_slice(&(2 * size as i32).to_le_bytes()); // colour + mask
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&32u16.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
    out.extend_from_slice(&(size * size * 4 + mask_row * size).to_le_bytes());
    out.extend_from_slice(&[0; 16]);
    for y in (0..size).rev() {
        for x in 0..size {
            let [r, g, b, a] = px[(y * size + x) as usize];
            out.extend_from_slice(&[b, g, r, a]);
        }
    }
    for y in (0..size).rev() {
        let mut row = vec![0u8; mask_row as usize];
        for x in 0..size {
            if px[(y * size + x) as usize][3] == 0 {
                row[(x / 8) as usize] |= 0x80 >> (x % 8);
            }
        }
        out.extend_from_slice(&row);
    }
    out
}
