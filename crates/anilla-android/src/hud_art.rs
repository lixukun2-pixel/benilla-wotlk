//! Procedural RGBA texture generator for the mobile touch HUD.
//!
//! Generates crisp, anti-aliased circular glass-dark medallions with WoW-themed rims, a crisp
//! built-in 5x7 bitmap font for labels (zero external font/image dependencies), and translucent
//! floating joystick ring + thumb puck textures once at startup.

use anilla_core::ButtonTone;
use bevy::asset::RenderAssetUsages;
use bevy::image::Image;
use bevy::render::render_resource::{Extent3d, TextureDimension, TextureFormat};

const BTN_TEX_SIZE: u32 = 128;
const STICK_RING_SIZE: u32 = 192;
const STICK_KNOB_SIZE: u32 = 96;

/// Build a crisp circular medallion button texture with centered uppercase label.
pub(crate) fn make_button_image(label: &str, tone: ButtonTone) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 3.0;
    let inner_r = outer_r - 5.5;

    let (rim_r, rim_g, rim_b) = tone_rim_rgb(tone);
    let (fill_r, fill_g, fill_b) = tone_fill_rgb(tone);

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            // Anti-aliased outer edge alpha.
            let outer_cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            // Rim band between inner_r and outer_r.
            let rim_t = ((dist - inner_r) / 1.5).clamp(0.0, 1.0);
            // Subtle top-down glass highlight inside the medallion.
            let top_gloss = (1.0 - (dy + outer_r) / (2.0 * outer_r)).clamp(0.0, 1.0);
            let gloss = top_gloss * top_gloss * 0.14;

            let bg_r = (fill_r + gloss).min(1.0);
            let bg_g = (fill_g + gloss).min(1.0);
            let bg_b = (fill_b + gloss).min(1.0);
            let bg_a = 0.62;

            let r = bg_r * (1.0 - rim_t) + rim_r * rim_t;
            let g = bg_g * (1.0 - rim_t) + rim_g * rim_t;
            let b = bg_b * (1.0 - rim_t) + rim_b * rim_t;
            let a = (bg_a * (1.0 - rim_t) + 0.90 * rim_t) * outer_cov;

            blend_pixel(&mut pixels, size, x, y, r, g, b, a);
        }
    }

    // Crisp centered 5x7 bitmap label scaled dynamically by label length.
    let chars: Vec<char> = label.chars().collect();
    let scale: u32 = match chars.len() {
        0 => 1,
        1 => 7,
        2 => 5,
        3 => 4,
        _ => 3,
    };
    let char_w = 5 * scale;
    let char_h = 7 * scale;
    let gap = scale;
    let total_w = (chars.len() as u32) * char_w + (chars.len().saturating_sub(1) as u32) * gap;
    let start_x = (size.saturating_sub(total_w)) / 2;
    let start_y = (size.saturating_sub(char_h)) / 2;

    for (i, ch) in chars.iter().enumerate() {
        let gx = start_x + (i as u32) * (char_w + gap);
        let rows = glyph_5x7(*ch);
        // Subtle 1px drop shadow first for legibility against bright snow/sky.
        draw_glyph(
            &mut pixels,
            size,
            gx + 2,
            start_y + 2,
            scale,
            rows,
            0.0,
            0.0,
            0.0,
            0.72,
        );
        draw_glyph(
            &mut pixels,
            size,
            gx,
            start_y,
            scale,
            rows,
            0.97,
            0.95,
            0.88,
            0.98,
        );
    }

    rgba_image(size, size, pixels)
}

/// Build the floating joystick outer ring texture (translucent dark disc + glowing ring + ticks).
pub(crate) fn make_stick_ring_image() -> Image {
    let size = STICK_RING_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 4.0;
    let ring_w = 4.5;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 2.0 {
                continue;
            }
            let outer_cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            let ring_inner = outer_r - ring_w;
            let rim_t = ((dist - ring_inner) / 1.5).clamp(0.0, 1.0);

            // Subtle cardinal direction tick marks along the inner edge.
            let near_axis = (dx.abs() < 3.0 || dy.abs() < 3.0)
                && dist > outer_r * 0.74
                && dist < ring_inner - 2.0;

            let (r, g, b, a) = if near_axis {
                (0.95, 0.85, 0.55, 0.45 * outer_cov)
            } else {
                let r = 0.06 * (1.0 - rim_t) + 0.92 * rim_t;
                let g = 0.08 * (1.0 - rim_t) + 0.82 * rim_t;
                let b = 0.12 * (1.0 - rim_t) + 0.52 * rim_t;
                let a = (0.26 * (1.0 - rim_t) + 0.72 * rim_t) * outer_cov;
                (r, g, b, a)
            };
            blend_pixel(&mut pixels, size, x, y, r, g, b, a);
        }
    }

    rgba_image(size, size, pixels)
}

/// Build the floating joystick inner thumb puck texture.
pub(crate) fn make_stick_knob_image() -> Image {
    let size = STICK_KNOB_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 3.0;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            let cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            let radial = (1.0 - dist / outer_r).clamp(0.0, 1.0);
            let r = 0.82 + 0.16 * radial;
            let g = 0.70 + 0.22 * radial;
            let b = 0.36 + 0.34 * radial;
            let a = (0.70 + 0.20 * radial) * cov;
            blend_pixel(&mut pixels, size, x, y, r, g, b, a);
        }
    }

    rgba_image(size, size, pixels)
}

fn rgba_image(width: u32, height: u32, data: Vec<u8>) -> Image {
    Image::new(
        Extent3d {
            width,
            height,
            depth_or_array_layers: 1,
        },
        TextureDimension::D2,
        data,
        TextureFormat::Rgba8UnormSrgb,
        RenderAssetUsages::RENDER_WORLD,
    )
}

fn tone_rim_rgb(tone: ButtonTone) -> (f32, f32, f32) {
    match tone {
        ButtonTone::Gold => (0.94, 0.78, 0.36),
        ButtonTone::Steel => (0.46, 0.74, 0.96),
        ButtonTone::Emerald => (0.38, 0.86, 0.56),
        ButtonTone::Crimson => (0.94, 0.38, 0.34),
        ButtonTone::Slate => (0.72, 0.76, 0.84),
    }
}

fn tone_fill_rgb(tone: ButtonTone) -> (f32, f32, f32) {
    match tone {
        ButtonTone::Gold => (0.14, 0.11, 0.06),
        ButtonTone::Steel => (0.07, 0.11, 0.17),
        ButtonTone::Emerald => (0.06, 0.14, 0.10),
        ButtonTone::Crimson => (0.19, 0.06, 0.06),
        ButtonTone::Slate => (0.09, 0.10, 0.13),
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_glyph(
    pixels: &mut [u8],
    tex_size: u32,
    ox: u32,
    oy: u32,
    scale: u32,
    rows: [u8; 7],
    r: f32,
    g: f32,
    b: f32,
    a: f32,
) {
    for (row_idx, &bits) in rows.iter().enumerate() {
        for col in 0..5u32 {
            if (bits & (1 << (4 - col))) == 0 {
                continue;
            }
            for sy in 0..scale {
                for sx in 0..scale {
                    let px = ox + col * scale + sx;
                    let py = oy + (row_idx as u32) * scale + sy;
                    if px < tex_size && py < tex_size {
                        blend_pixel(pixels, tex_size, px, py, r, g, b, a);
                    }
                }
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn blend_pixel(
    pixels: &mut [u8],
    width: u32,
    x: u32,
    y: u32,
    sr: f32,
    sg: f32,
    sb: f32,
    sa: f32,
) {
    let idx = ((y * width + x) * 4) as usize;
    let dr = f32::from(pixels[idx]) / 255.0;
    let dg = f32::from(pixels[idx + 1]) / 255.0;
    let db = f32::from(pixels[idx + 2]) / 255.0;
    let da = f32::from(pixels[idx + 3]) / 255.0;

    let out_a = sa + da * (1.0 - sa);
    if out_a <= 1e-5 {
        return;
    }
    let out_r = (sr * sa + dr * da * (1.0 - sa)) / out_a;
    let out_g = (sg * sa + dg * da * (1.0 - sa)) / out_a;
    let out_b = (sb * sa + db * da * (1.0 - sa)) / out_a;

    pixels[idx] = (out_r.clamp(0.0, 1.0) * 255.0) as u8;
    pixels[idx + 1] = (out_g.clamp(0.0, 1.0) * 255.0) as u8;
    pixels[idx + 2] = (out_b.clamp(0.0, 1.0) * 255.0) as u8;
    pixels[idx + 3] = (out_a.clamp(0.0, 1.0) * 255.0) as u8;
}

/// Minimal crisp 5x7 uppercase + digit bitmap glyphs for HUD medallion labels.
fn glyph_5x7(c: char) -> [u8; 7] {
    match c.to_ascii_uppercase() {
        '0' => [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        '1' => [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        '2' => [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
        '3' => [0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E],
        '4' => [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        '5' => [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        '6' => [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E],
        '7' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        '8' => [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        '9' => [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
        'A' => [0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'B' => [0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E],
        'C' => [0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E],
        'D' => [0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C],
        'E' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F],
        'F' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
        'G' => [0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F],
        'H' => [0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'I' => [0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E],
        'J' => [0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C],
        'K' => [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
        'L' => [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
        'M' => [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
        'N' => [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11],
        'O' => [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'P' => [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
        'Q' => [0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D],
        'R' => [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
        'S' => [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
        'T' => [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        'U' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'V' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
        'W' => [0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11],
        'X' => [0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11],
        'Y' => [0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04],
        'Z' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F],
        _ => [0x00; 7],
    }
}
