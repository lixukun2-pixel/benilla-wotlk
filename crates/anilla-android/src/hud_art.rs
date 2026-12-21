//! 移动端触控 HUD 纹理生成器（纯程序化魔兽暗金质感 + 3.3.5a 原版 MPQ BLP 图标圆切镀框）。
//!
//! 全部生成抗锯齿 RGBA8 sRGB 纹理并缓存为 `Handle<Image>`，运行时零帧分配。

use std::f32::consts::PI;

use anilla_core::ButtonTone;
use bevy::asset::RenderAssetUsages;
use bevy::image::Image;
use bevy::render::render_resource::{Extent3d, TextureDimension, TextureFormat};

const BTN_TEX_SIZE: u32 = 128;
const STICK_RING_SIZE: u32 = 224;
const STICK_KNOB_SIZE: u32 = 96;

/// 采样 3.3.5a 系统原生古铜暗金立体金属环颜色（与左上玩家头像、右上小地图外环一致）。
///
/// `band_t` 为径向位置：`0.0` = 内沿，`1.0` = 外沿。
fn sample_wow_metal_rim(
    band_t: f32,
    dx: f32,
    dy: f32,
    outer_r: f32,
    blue_active_glow: bool,
) -> (f32, f32, f32) {
    // 内外极细深黑描边，还原原版 UI 金属环的浮雕压边层次。
    if band_t < 0.14 || band_t > 0.88 {
        return (0.06, 0.05, 0.03);
    }
    let u = ((band_t - 0.14) / 0.74).clamp(0.0, 1.0);
    // 半圆金属管截面斜角：脊背高光偏向内侧 0.42 处。
    let ridge = (1.0 - ((u - 0.42).abs() / 0.58).powf(1.45)).clamp(0.0, 1.0);
    let bevel = 0.46 + 0.66 * ridge;
    let dir_light = 0.76 + 0.36 * ((1.0 - (dx + dy) / (2.0 * outer_r)).clamp(0.0, 1.0));
    let (base_r, base_g, base_b) = if blue_active_glow {
        (0.36, 0.78, 0.99)
    } else {
        // 3.3.5a 原版头像/小地图同款沉稳古铜暗金（低饱和度温润金属色）。
        (0.75, 0.64, 0.39)
    };
    (
        (base_r * bevel * dir_light).min(1.0),
        (base_g * bevel * dir_light).min(1.0),
        (base_b * bevel * dir_light).min(1.0),
    )
}

/// 将 3.3.5a 原版 BLP 解码出的 RGBA 像素裁剪为圆形并镀上原生古铜暗金立体圆框。
///
/// - `uv_crop = (u0, v0, u1, v1)` 允许精确裁去 `UI-MicroButton-*-Up.blp` / `UI-PVP-*.blp` 的透明留白与方框外边；
/// - `icon_scale` 控制图标在圆内的占比（`1.0` 满圆铺开，`0.58` 用于将 `32×32` 暴雪指针交互图标居中清晰显示不模糊）。
pub(crate) fn compose_wow_icon_medallion(
    src_rgba: &[u8],
    src_w: u32,
    src_h: u32,
    uv_crop: (f32, f32, f32, f32),
    icon_scale: f32,
    _tone: ButtonTone,
    blue_active_glow: bool,
) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 2.0;
    let inner_r = outer_r - 9.0;
    let (u0, v0, u1, v1) = uv_crop;
    let icon_r = inner_r * icon_scale.clamp(0.35, 1.0);

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            let outer_cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);

            if dist < inner_r + 1.0 && src_w > 0 && src_h > 0 {
                let vignette = 1.0 - (dist / inner_r).powi(3) * 0.22;
                let (sr, sg, sb, sa) = if dx.abs() <= icon_r && dy.abs() <= icon_r {
                    // 在目标缩放盒内双线性采样原版 BLP 图标。
                    let nx = ((dx / icon_r) * 0.5 + 0.5).clamp(0.0, 1.0);
                    let ny = ((dy / icon_r) * 0.5 + 0.5).clamp(0.0, 1.0);
                    let u = u0 + (u1 - u0) * nx;
                    let v = v0 + (v1 - v0) * ny;
                    sample_bilinear(src_rgba, src_w, src_h, u, v)
                } else {
                    (0.0, 0.0, 0.0, 0.0)
                };
                // 深石底盘托起带透明通道的微菜单/徽章/指针交互贴图。
                let base_r = 0.07 * (1.0 - sa) + sr * sa;
                let base_g = 0.07 * (1.0 - sa) + sg * sa;
                let base_b = 0.08 * (1.0 - sa) + sb * sa;
                let inner_cov = (inner_r + 1.0 - dist).clamp(0.0, 1.0);
                blend_pixel(
                    &mut pixels,
                    size,
                    x,
                    y,
                    base_r * vignette,
                    base_g * vignette,
                    base_b * vignette,
                    inner_cov * outer_cov,
                );
            }

            // 统一 3.3.5a 系统原生古铜暗金立体金属外框（激活态切为亮蓝光环）。
            if dist >= inner_r - 1.0 {
                let rim_cov = ((dist - (inner_r - 0.8)) / 1.4).clamp(0.0, 1.0) * outer_cov;
                let band_t = ((dist - inner_r) / (outer_r - inner_r)).clamp(0.0, 1.0);
                let (r, g, b) = sample_wow_metal_rim(band_t, dx, dy, outer_r, blue_active_glow);
                blend_pixel(&mut pixels, size, x, y, r, g, b, rim_cov * 0.98);
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 生成经典魔兽原生古铜暗金立体圆形大外环（用于左下常驻摇杆）。
pub(crate) fn make_stick_ring_image() -> Image {
    let size = STICK_RING_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 3.5;
    let rim_inner = outer_r - 13.0;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            let outer_cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            if dist < rim_inner {
                // 柔和半透明暗夜底盘（不遮挡后方地形）。
                let radial = (dist / rim_inner).clamp(0.0, 1.0);
                let a = (0.16 + 0.24 * radial * radial) * outer_cov;
                blend_pixel(&mut pixels, size, x, y, 0.04, 0.04, 0.06, a);
            } else {
                let band_t = ((dist - rim_inner) / (outer_r - rim_inner)).clamp(0.0, 1.0);
                let (r, g, b) = sample_wow_metal_rim(band_t, dx, dy, outer_r, false);
                blend_pixel(&mut pixels, size, x, y, r, g, b, 0.96 * outer_cov);
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 生成常驻摇杆居中立体古铜暗金镶边拇指球。
pub(crate) fn make_stick_knob_image() -> Image {
    let size = STICK_KNOB_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 2.5;
    let inner_r = outer_r - 8.5;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            let outer_cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            if dist < inner_r {
                let gloss = (1.0 - (dy + inner_r) / (2.0 * inner_r)).clamp(0.0, 1.0) * 0.12;
                blend_pixel(
                    &mut pixels,
                    size,
                    x,
                    y,
                    0.07 + gloss,
                    0.07 + gloss,
                    0.09 + gloss,
                    0.66 * outer_cov,
                );
            } else {
                let band_t = ((dist - inner_r) / (outer_r - inner_r)).clamp(0.0, 1.0);
                let (r, g, b) = sample_wow_metal_rim(band_t, dx, dy, outer_r, false);
                blend_pixel(&mut pixels, size, x, y, r, g, b, 0.97 * outer_cov);
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 生成动作条空槽（半透明原生古铜金属空圆圈；拖放物品时亮金提示）。
pub(crate) fn make_empty_slot_image(drop_highlight: bool) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 2.5;
    let inner_r = outer_r - if drop_highlight { 8.5 } else { 7.0 };

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            let cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            if dist < inner_r {
                let a = if drop_highlight { 0.44 } else { 0.28 };
                blend_pixel(&mut pixels, size, x, y, 0.05, 0.05, 0.07, a * cov);
            } else if drop_highlight {
                let band_t = ((dist - inner_r) / (outer_r - inner_r)).clamp(0.0, 1.0);
                let (mr, mg, mb) = sample_wow_metal_rim(band_t, dx, dy, outer_r, false);
                blend_pixel(
                    &mut pixels,
                    size,
                    x,
                    y,
                    (mr * 1.25).min(1.0),
                    (mg * 1.22).min(1.0),
                    (mb * 0.95).min(1.0),
                    0.96 * cov,
                );
            } else {
                let band_t = ((dist - inner_r) / (outer_r - inner_r)).clamp(0.0, 1.0);
                let (mr, mg, mb) = sample_wow_metal_rim(band_t, dx, dy, outer_r, false);
                blend_pixel(&mut pixels, size, x, y, mr, mg, mb, 0.72 * cov);
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 生成带清晰居中文字标签的暗金圆形按钮（用于 2~5 切条、载具退出、编辑栏按钮等）。
pub(crate) fn make_button_image(label: &str, tone: ButtonTone) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, tone);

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
        draw_glyph(&mut pixels, size, gx + 2, start_y + 2, scale, rows, 0.0, 0.0, 0.0, 0.72);
        draw_glyph(&mut pixels, size, gx, start_y, scale, rows, 0.99, 0.95, 0.84, 0.98);
    }

    rgba_image(size, size, pixels)
}

/// 精致 8 齿魔兽暗金齿轮图标（用于小地图右下角 Menu 按钮，及箱子/门/锣兜底图）。
pub(crate) fn make_gear_icon_image(tone: ButtonTone) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, tone);
    let c = (size as f32) * 0.5;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - c;
            let dy = (y as f32 + 0.5) - c;
            let dist = (dx * dx + dy * dy).sqrt();
            let ang = dy.atan2(dx);
            // 8 齿锯齿波形成标准机械齿轮轮廓。
            let tooth = ((ang * 8.0).cos() * 0.5 + 0.5).powf(0.45);
            let outer = 24.0 + tooth * 11.5;
            let hole = 11.0;
            if dist <= outer + 0.8 && dist >= hole - 0.8 {
                let cov = (outer + 0.8 - dist).clamp(0.0, 1.0)
                    * (dist - (hole - 0.8)).clamp(0.0, 1.0);
                let sheen = 0.82 + 0.28 * ((1.0 - (dx + dy) / 70.0).clamp(0.0, 1.0));
                blend_pixel(
                    &mut pixels,
                    size,
                    x,
                    y,
                    (0.95 * sheen).min(1.0),
                    (0.78 * sheen).min(1.0),
                    (0.35 * sheen).min(1.0),
                    cov * 0.98,
                );
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 简笔画眼睛图标：`slashed = false` 为张开眼睛（显示 HUD），`true` 为眼睛加斜线（隐藏 HUD）。
pub(crate) fn make_eye_icon_image(slashed: bool) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(
        &mut pixels,
        size,
        if slashed {
            ButtonTone::Crimson
        } else {
            ButtonTone::Slate
        },
    );
    let c = (size as f32) * 0.5;
    let (sr, sg, sb) = if slashed {
        (0.98, 0.72, 0.72)
    } else {
        (0.96, 0.97, 0.99)
    };

    // 绘制上下对称弧形简笔画眼廓 + 居中圆瞳孔。
    for i in 0..=120 {
        let t = (i as f32) / 120.0;
        let lx = -34.0 + t * 68.0;
        let norm = (lx / 34.0).clamp(-1.0, 1.0);
        let curve = (1.0 - norm * norm) * 22.0;
        draw_disc(&mut pixels, size, c + lx, c - curve, 3.4, sr, sg, sb, 0.96);
        draw_disc(&mut pixels, size, c + lx, c + curve, 3.4, sr, sg, sb, 0.96);
    }
    // 瞳孔圆环与实心眼珠。
    draw_disc(&mut pixels, size, c, c, 10.5, sr, sg, sb, 0.96);
    draw_disc(&mut pixels, size, c, c, 4.8, 0.08, 0.11, 0.16, 0.95);

    // 隐藏 HUD 时叠加一条醒目抗锯齿斜线。
    if slashed {
        draw_segment(&mut pixels, size, c - 31.0, c - 28.0, c + 31.0, c + 28.0, 4.2, 0.99, 0.86, 0.42, 0.98);
    }

    rgba_image(size, size, pixels)
}

/// 底中聊天区「小喇叭语音输入」图标（`listening` 录音时呈醒目红色声波）。
pub(crate) fn make_speaker_icon_image(listening: bool) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(
        &mut pixels,
        size,
        if listening {
            ButtonTone::Crimson
        } else {
            ButtonTone::Emerald
        },
    );
    let c = (size as f32) * 0.5;

    // 喇叭主体（梯形 + 尾座）。
    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - c;
            let dy = (y as f32 + 0.5) - c;
            let in_tail = dx >= -29.0 && dx <= -13.0 && dy.abs() <= 11.0;
            let in_cone = dx >= -14.0
                && dx <= 5.0
                && dy.abs() <= 11.0 + (dx + 14.0) * (16.0 / 19.0);
            if in_tail || in_cone {
                blend_pixel(&mut pixels, size, x, y, 0.94, 0.99, 0.95, 0.96);
            }
        }
    }
    // 两条右侧弧形声波。
    let (wr, wg, wb) = if listening {
        (1.0, 0.88, 0.36)
    } else {
        (0.56, 0.96, 0.68)
    };
    for &arc_r in &[16.0f32, 27.0f32] {
        for i in -38..=38 {
            let ang = (i as f32) * PI / 180.0;
            let px = c + 4.0 + arc_r * ang.cos();
            let py = c + arc_r * ang.sin();
            draw_disc(&mut pixels, size, px, py, 2.8, wr, wg, wb, 0.95);
        }
    }

    rgba_image(size, size, pixels)
}

/// 底中聊天区「打字对话气泡」图标。
pub(crate) fn make_chat_bubble_icon_image() -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, ButtonTone::Gold);
    let c = (size as f32) * 0.5;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - c;
            let dy = (y as f32 + 0.5) - c;
            let in_rect = dx.abs() <= 27.0 && dy >= -22.0 && dy <= 12.0;
            let in_tail = dx >= -18.0 && dx <= -2.0 && dy >= 10.0 && dy <= 24.0 && (dx + 18.0) >= (dy - 10.0) * 0.8;
            if in_rect || in_tail {
                blend_pixel(&mut pixels, size, x, y, 0.96, 0.86, 0.54, 0.95);
            }
        }
    }
    for &ox in &[-13.0f32, 0.0, 13.0] {
        draw_disc(&mut pixels, size, c + ox, c - 5.0, 3.6, 0.14, 0.10, 0.05, 0.96);
    }

    rgba_image(size, size, pixels)
}

/// 底中聊天区展开 / 收起箭头图标（`▲` / `▼`）。
pub(crate) fn make_chevron_icon_image(down: bool) -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, ButtonTone::Slate);
    let c = (size as f32) * 0.5;
    let (y_tip, y_base) = if down { (c + 15.0, c - 13.0) } else { (c - 15.0, c + 13.0) };
    draw_segment(&mut pixels, size, c - 24.0, y_base, c, y_tip, 4.6, 0.56, 0.84, 0.99, 0.98);
    draw_segment(&mut pixels, size, c, y_tip, c + 24.0, y_base, 4.6, 0.56, 0.84, 0.99, 0.98);
    rgba_image(size, size, pixels)
}

/// 右下整合大圆左下角「TAB 选最近敌对目标」图标（红色准星 + TAB）。
pub(crate) fn make_target_enemy_icon_image() -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, ButtonTone::Crimson);
    let c = (size as f32) * 0.5;
    let cy = c - 8.0;
    // 红色瞄准环 + 四向准星线。
    for i in 0..180 {
        let a = (i as f32) * 2.0 * PI / 180.0;
        draw_disc(&mut pixels, size, c + 20.0 * a.cos(), cy + 20.0 * a.sin(), 2.6, 0.98, 0.42, 0.42, 0.96);
    }
    draw_segment(&mut pixels, size, c, cy - 30.0, c, cy - 12.0, 2.8, 0.98, 0.42, 0.42, 0.96);
    draw_segment(&mut pixels, size, c, cy + 12.0, c, cy + 30.0, 2.8, 0.98, 0.42, 0.42, 0.96);
    draw_segment(&mut pixels, size, c - 30.0, cy, c - 12.0, cy, 2.8, 0.98, 0.42, 0.42, 0.96);
    draw_segment(&mut pixels, size, c + 12.0, cy, c + 30.0, cy, 2.8, 0.98, 0.42, 0.42, 0.96);
    // 底部清晰 TAB 字标。
    let tab = ['T', 'A', 'B'];
    for (i, ch) in tab.iter().enumerate() {
        draw_glyph(
            &mut pixels,
            size,
            34 + (i as u32) * 22,
            88,
            3,
            glyph_5x7(*ch),
            0.99,
            0.84,
            0.84,
            0.96,
        );
    }
    rgba_image(size, size, pixels)
}

/// 右下整合大圆右上角「选最近盟友」图标（翠绿护盾 + 医疗十字）。
pub(crate) fn make_target_friend_icon_image() -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, ButtonTone::Emerald);
    let c = (size as f32) * 0.5;
    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - c;
            let dy = (y as f32 + 0.5) - c;
            if dy >= -28.0 && dy <= 30.0 {
                let half_w = if dy < 4.0 {
                    25.0
                } else {
                    (25.0 * (1.0 - ((dy - 4.0) / 26.0).powf(1.35))).max(0.0)
                };
                if dx.abs() <= half_w {
                    let rim = (half_w - dx.abs()) < 3.5 || dy < -24.5;
                    let (r, g, b) = if rim {
                        (0.56, 0.96, 0.68)
                    } else {
                        (0.10, 0.44, 0.22)
                    };
                    blend_pixel(&mut pixels, size, x, y, r, g, b, 0.95);
                }
            }
        }
    }
    draw_segment(&mut pixels, size, c, c - 14.0, c, c + 14.0, 4.2, 0.92, 1.0, 0.94, 0.98);
    draw_segment(&mut pixels, size, c - 14.0, c, c + 14.0, c, 4.2, 0.92, 1.0, 0.94, 0.98);
    rgba_image(size, size, pixels)
}

/// 右下整合大圆右下角「跳跃」图标（向上跃起天蓝箭头）。
pub(crate) fn make_jump_icon_image() -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, ButtonTone::Steel);
    let c = (size as f32) * 0.5;
    draw_segment(&mut pixels, size, c, c - 26.0, c, c + 24.0, 6.2, 0.38, 0.82, 0.99, 0.98);
    draw_segment(&mut pixels, size, c - 22.0, c - 4.0, c, c - 28.0, 6.2, 0.72, 0.94, 1.0, 0.98);
    draw_segment(&mut pixels, size, c + 22.0, c - 4.0, c, c - 28.0, 6.2, 0.72, 0.94, 1.0, 0.98);
    rgba_image(size, size, pixels)
}

/// 摇杆自动奔跑「飞翼靴」矢量兜底图标（若有原版 `Ability_Rogue_Sprint` 则优先用 MPQ 原版图）。
pub(crate) fn make_autorun_wing_icon_image() -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    draw_medallion_base(&mut pixels, size, ButtonTone::Crimson);
    let c = (size as f32) * 0.5;
    // 金色飞翼线条 + 动感靴影。
    draw_segment(&mut pixels, size, c - 28.0, c - 8.0, c + 24.0, c - 20.0, 5.2, 0.99, 0.84, 0.36, 0.98);
    draw_segment(&mut pixels, size, c - 22.0, c + 2.0, c + 22.0, c - 6.0, 4.8, 0.98, 0.72, 0.26, 0.98);
    draw_segment(&mut pixels, size, c - 18.0, c + 14.0, c + 18.0, c + 14.0, 6.0, 0.94, 0.52, 0.22, 0.98);
    draw_segment(&mut pixels, size, c - 14.0, c + 6.0, c - 14.0, c + 20.0, 5.5, 0.94, 0.52, 0.22, 0.98);
    rgba_image(size, size, pixels)
}

/// 摇杆 2 秒上推蓄力金色光环。
pub(crate) fn make_charge_ring_image() -> Image {
    let size = BTN_TEX_SIZE;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let c = (size as f32) * 0.5;
    let outer_r = c - 2.0;
    let inner_r = outer_r - 7.5;
    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - c;
            let dy = (y as f32 + 0.5) - c;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist >= inner_r - 1.0 && dist <= outer_r + 1.0 {
                let cov = (outer_r + 1.0 - dist).clamp(0.0, 1.0)
                    * (dist - (inner_r - 1.0)).clamp(0.0, 1.0);
                blend_pixel(&mut pixels, size, x, y, 1.0, 0.86, 0.28, cov * 0.92);
            }
        }
    }
    rgba_image(size, size, pixels)
}

/// 圆形菜单半透明原生古铜衬底圆盘。
pub(crate) fn make_radial_backdrop_image() -> Image {
    let size = 256u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let c = (size as f32) * 0.5;
    let r = c - 4.0;
    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - c;
            let dy = (y as f32 + 0.5) - c;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > r {
                continue;
            }
            let t = (dist / r).clamp(0.0, 1.0);
            let alpha = (1.0 - t * t) * 0.68;
            blend_pixel(&mut pixels, size, x, y, 0.04, 0.04, 0.06, alpha);
            // 中间细古铜金属轨道环（与原生头像/小地图金属色一致）。
            let orbit = (dist - r * 0.68).abs();
            if orbit < 3.0 {
                let band_t = ((dist - (r * 0.68 - 3.0)) / 6.0).clamp(0.0, 1.0);
                let (mr, mg, mb) = sample_wow_metal_rim(band_t, dx, dy, r, false);
                blend_pixel(&mut pixels, size, x, y, mr, mg, mb, 0.72);
            }
        }
    }
    rgba_image(size, size, pixels)
}

/// 生成 1×1 纯白像素纹理（配合 `Sprite::color` + `custom_size` 绘制经验条、聊天底框、网格线）。
pub(crate) fn make_white_pixel_image() -> Image {
    rgba_image(1, 1, vec![255, 255, 255, 255])
}

/// 生成「编辑 HUD」全屏对齐网格贴图（平铺 24px 细网格 + 中心十字亮金基准线）。
pub(crate) fn make_edit_grid_image() -> Image {
    let w = 640u32;
    let h = 360u32;
    let mut pixels = vec![0u8; (w * h * 4) as usize];
    let step = 16u32; // 在 900p 拉伸下对应约 24~40px 清晰视觉网格。
    for y in 0..h {
        for x in 0..w {
            let on_center = x == w / 2 || y == h / 2;
            let on_grid = (x % step == 0) || (y % step == 0);
            if on_center {
                blend_pixel(&mut pixels, w, x, y, 0.98, 0.80, 0.24, 0.58);
            } else if on_grid {
                blend_pixel(&mut pixels, w, x, y, 0.24, 0.76, 0.98, 0.26);
            }
        }
    }
    rgba_image(w, h, pixels)
}

/// 生成「编辑 HUD」单个模块的发光边框纹理（低填充透明度，确保内部中文占位名称清晰锐利）。
pub(crate) fn make_edit_box_image(active: bool) -> Image {
    let size = 128u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let (r, g, b, fill_a, border_a) = if active {
        (0.99, 0.84, 0.26, 0.14, 0.96)
    } else {
        (0.24, 0.76, 0.98, 0.06, 0.84)
    };
    for y in 0..size {
        for x in 0..size {
            let border = x < 3 || x >= size - 3 || y < 3 || y >= size - 3;
            let dash = ((x + y) / 6) % 2 == 0;
            if border && (active || dash) {
                blend_pixel(&mut pixels, size, x, y, r, g, b, border_a);
            } else {
                blend_pixel(&mut pixels, size, x, y, r, g, b, fill_a);
            }
        }
    }
    rgba_image(size, size, pixels)
}

/// 生成编辑 HUD 选中框右下角的亮金色圆形斜拉缩放手柄纹理（内置 ↘ 双向箭头）。
pub(crate) fn make_resize_handle_image() -> Image {
    let size = 64u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let c = (size as f32) * 0.5;
    draw_disc(&mut pixels, size, c, c, c - 2.0, 0.06, 0.05, 0.04, 0.96);
    draw_disc(&mut pixels, size, c, c, c - 5.0, 0.98, 0.80, 0.24, 0.98);
    // 深色对角双向缩放箭头（↖ ↘）。
    draw_segment(&mut pixels, size, 20.0, 20.0, 44.0, 44.0, 2.6, 0.08, 0.06, 0.04, 0.96);
    draw_segment(&mut pixels, size, 20.0, 20.0, 30.0, 20.0, 2.4, 0.08, 0.06, 0.04, 0.96);
    draw_segment(&mut pixels, size, 20.0, 20.0, 20.0, 30.0, 2.4, 0.08, 0.06, 0.04, 0.96);
    draw_segment(&mut pixels, size, 44.0, 44.0, 34.0, 44.0, 2.4, 0.08, 0.06, 0.04, 0.96);
    draw_segment(&mut pixels, size, 44.0, 44.0, 44.0, 34.0, 2.4, 0.08, 0.06, 0.04, 0.96);
    rgba_image(size, size, pixels)
}

/// 底中聊天区 3.3.5a 原生古铜暗金立体金属边框底板（紧贴经验条上沿）。
pub(crate) fn make_chat_panel_image() -> Image {
    let w = 480u32;
    let h = 160u32;
    let mut pixels = vec![0u8; (w * h * 4) as usize];
    for y in 0..h {
        for x in 0..w {
            let dist_edge = x.min(w - 1 - x).min(y).min(h - 1 - y);
            let top_left = x < 4 || y < 4;
            let corner = (x < 6 || x >= w - 6) && (y < 6 || y >= h - 6);
            if dist_edge == 0 || dist_edge == 4 {
                // 最外与最内 1px 深黑浮雕压边。
                blend_pixel(&mut pixels, w, x, y, 0.05, 0.04, 0.03, 0.94);
            } else if dist_edge < 4 {
                // 古铜暗金金属斜角（上左高光，下右沉稳暗铜，四角铆钉微亮）。
                let ridge: f32 = if dist_edge == 2 { 1.08 } else { 0.74 };
                let light: f32 = if top_left { 1.06 } else { 0.78 };
                let rivet: f32 = if corner { 1.12 } else { 1.0 };
                let f: f32 = ridge * light * rivet;
                blend_pixel(
                    &mut pixels,
                    w,
                    x,
                    y,
                    (0.75 * f).min(1.0),
                    (0.64 * f).min(1.0),
                    (0.39 * f).min(1.0),
                    0.94,
                );
            } else {
                blend_pixel(&mut pixels, w, x, y, 0.04, 0.04, 0.06, 0.56);
            }
        }
    }
    rgba_image(w, h, pixels)
}

/// 底边经验条 3.3.5a 原生古铜暗金立体金属边框底槽（带 10 段经典刻度分隔）。
pub(crate) fn make_xp_bar_bg_image() -> Image {
    let w = 512u32;
    let h = 16u32;
    let mut pixels = vec![0u8; (w * h * 4) as usize];
    for y in 0..h {
        for x in 0..w {
            let dist_y = y.min(h - 1 - y);
            let dist_x = x.min(w - 1 - x);
            let dist_edge = dist_y.min(dist_x);
            if dist_edge == 0 {
                blend_pixel(&mut pixels, w, x, y, 0.05, 0.04, 0.03, 0.96);
            } else if dist_edge == 1 || dist_edge == 2 {
                let top = y < 3;
                let f: f32 = if dist_edge == 1 {
                    if top { 1.05 } else { 0.72 }
                } else {
                    0.82
                };
                blend_pixel(
                    &mut pixels,
                    w,
                    x,
                    y,
                    (0.75 * f).min(1.0),
                    (0.64 * f).min(1.0),
                    (0.39 * f).min(1.0),
                    0.95,
                );
            } else {
                // 内部深黑底槽。
                blend_pixel(&mut pixels, w, x, y, 0.04, 0.04, 0.06, 0.88);
            }
        }
    }
    rgba_image(w, h, pixels)
}

fn draw_medallion_base(pixels: &mut [u8], size: u32, _tone: ButtonTone) {
    let center = (size as f32) * 0.5;
    let outer_r = center - 2.0;
    let inner_r = outer_r - 9.0;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.5 {
                continue;
            }
            let outer_cov = (outer_r + 0.75 - dist).clamp(0.0, 1.0);
            if dist < inner_r + 0.6 {
                // 统一 3.3.5a 原生深炭黑石内底（带极轻顶部高光与底部阴角）。
                let top_gloss = (1.0 - (dy + inner_r) / (2.0 * inner_r)).clamp(0.0, 1.0);
                let gloss = top_gloss * top_gloss * 0.09;
                let inner_cov = (inner_r + 0.6 - dist).clamp(0.0, 1.0);
                blend_pixel(
                    pixels,
                    size,
                    x,
                    y,
                    0.07 + gloss,
                    0.07 + gloss,
                    0.08 + gloss,
                    0.84 * inner_cov * outer_cov,
                );
            }
            if dist >= inner_r - 1.0 {
                let rim_cov = ((dist - (inner_r - 0.8)) / 1.4).clamp(0.0, 1.0) * outer_cov;
                let band_t = ((dist - inner_r) / (outer_r - inner_r)).clamp(0.0, 1.0);
                let (r, g, b) = sample_wow_metal_rim(band_t, dx, dy, outer_r, false);
                blend_pixel(pixels, size, x, y, r, g, b, rim_cov * 0.98);
            }
        }
    }
}

fn sample_bilinear(rgba: &[u8], w: u32, h: u32, u: f32, v: f32) -> (f32, f32, f32, f32) {
    let fx = (u * (w as f32 - 1.0)).clamp(0.0, (w - 1) as f32);
    let fy = (v * (h as f32 - 1.0)).clamp(0.0, (h - 1) as f32);
    let x0 = fx.floor() as u32;
    let y0 = fy.floor() as u32;
    let x1 = (x0 + 1).min(w - 1);
    let y1 = (y0 + 1).min(h - 1);
    let tx = fx - (x0 as f32);
    let ty = fy - (y0 as f32);

    let px = |x: u32, y: u32| -> [f32; 4] {
        let i = ((y * w + x) * 4) as usize;
        if i + 3 >= rgba.len() {
            return [0.0; 4];
        }
        [
            f32::from(rgba[i]) / 255.0,
            f32::from(rgba[i + 1]) / 255.0,
            f32::from(rgba[i + 2]) / 255.0,
            f32::from(rgba[i + 3]) / 255.0,
        ]
    };
    let c00 = px(x0, y0);
    let c10 = px(x1, y0);
    let c01 = px(x0, y1);
    let c11 = px(x1, y1);
    let mut out = [0.0f32; 4];
    for ch in 0..4 {
        let top = c00[ch] * (1.0 - tx) + c10[ch] * tx;
        let bot = c01[ch] * (1.0 - tx) + c11[ch] * tx;
        out[ch] = top * (1.0 - ty) + bot * ty;
    }
    (out[0], out[1], out[2], out[3])
}

#[allow(clippy::too_many_arguments)]
fn draw_disc(
    pixels: &mut [u8],
    size: u32,
    cx: f32,
    cy: f32,
    radius: f32,
    r: f32,
    g: f32,
    b: f32,
    a: f32,
) {
    let x0 = (cx - radius - 1.5).floor().max(0.0) as u32;
    let x1 = (cx + radius + 1.5).ceil().min((size - 1) as f32) as u32;
    let y0 = (cy - radius - 1.5).floor().max(0.0) as u32;
    let y1 = (cy + radius + 1.5).ceil().min((size - 1) as f32) as u32;
    for y in y0..=y1 {
        for x in x0..=x1 {
            let d = (((x as f32 + 0.5) - cx).powi(2) + ((y as f32 + 0.5) - cy).powi(2)).sqrt();
            let cov = (radius + 0.75 - d).clamp(0.0, 1.0);
            if cov > 0.0 {
                blend_pixel(pixels, size, x, y, r, g, b, a * cov);
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_segment(
    pixels: &mut [u8],
    size: u32,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    radius: f32,
    r: f32,
    g: f32,
    b: f32,
    a: f32,
) {
    let steps = ((x1 - x0).hypot(y1 - y0).ceil() as u32).max(1) * 2;
    for i in 0..=steps {
        let t = (i as f32) / (steps as f32);
        draw_disc(
            pixels,
            size,
            x0 + (x1 - x0) * t,
            y0 + (y1 - y0) * t,
            radius,
            r,
            g,
            b,
            a,
        );
    }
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

/// 生成动作条冷却顺时针扇形半透明黑影遮罩（`step` = 1..=`total_steps`，从 12 点钟方向顺时针收窄）。
pub(crate) fn make_cd_sweep_image(step: u32, total_steps: u32) -> Image {
    let size = 96u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    // 精确落在原生古铜金属外环内侧，绝不遮盖金属边框。
    let inner_r = center - 8.5;
    let frac = (step as f32 / total_steps.max(1) as f32).clamp(0.0, 1.0);
    if frac <= 0.001 {
        return rgba_image(size, size, pixels);
    }
    // 已走过的角度范围：[0, elapsed_ang)，剩余阴影区：[elapsed_ang, 2*PI]。
    let elapsed_ang = (1.0 - frac) * 2.0 * PI;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > inner_r + 0.8 {
                continue;
            }
            let disc_cov = (inner_r + 0.5 - dist).clamp(0.0, 1.0);
            // 从正上方 (0, -1) 顺时针起算角度，范围 [0, 2*PI)。
            let mut cw_ang = dx.atan2(-dy);
            if cw_ang < 0.0 {
                cw_ang += 2.0 * PI;
            }
            if cw_ang >= elapsed_ang {
                // 扫描指针边缘加一条柔和亮白细边增强转动辨识度。
                let edge_dist = (cw_ang - elapsed_ang) * dist;
                if frac < 0.985 && edge_dist < 1.8 && dist > 3.0 {
                    blend_pixel(&mut pixels, size, x, y, 0.94, 0.96, 1.0, 0.65 * disc_cov);
                } else {
                    blend_pixel(&mut pixels, size, x, y, 0.02, 0.03, 0.05, 0.68 * disc_cov);
                }
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 生成动作条居中冷却倒计时粗体数字贴图（带 8 向黑描边，支持秒/小数/分/时）。
pub(crate) fn make_cd_text_image(label: &str, urgent: bool) -> Image {
    let size = 96u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let chars: Vec<char> = label.chars().collect();
    if chars.is_empty() {
        return rgba_image(size, size, pixels);
    }

    let scale: u32 = match chars.len() {
        1 => 6,
        2 => 5,
        3 => 4,
        _ => 3,
    };
    let gap = scale.max(2);
    let char_w = |ch: char| -> u32 { if ch == '.' { 2 * scale } else { 5 * scale } };
    let total_w: u32 = chars.iter().map(|&c| char_w(c)).sum::<u32>()
        + (chars.len().saturating_sub(1) as u32) * gap;
    let char_h = 7 * scale;
    let start_x = size.saturating_sub(total_w) / 2;
    let start_y = size.saturating_sub(char_h) / 2;

    let (fr, fg, fb) = if urgent {
        (1.0, 0.88, 0.22)
    } else {
        (0.99, 0.98, 0.94)
    };

    let mut gx = start_x;
    for &ch in &chars {
        let rows = glyph_5x7(ch);
        let draw_x = if ch == '.' { gx.saturating_sub(scale) } else { gx };
        // 厚实 8 向黑色描边，确保任何亮色技能图标上倒计时都清晰锐利。
        let offsets: [(i32, i32); 8] = [
            (-2, 0),
            (2, 0),
            (0, -2),
            (0, 2),
            (-2, -2),
            (2, -2),
            (-2, 2),
            (2, 2),
        ];
        for (ox, oy) in offsets {
            let px = (draw_x as i32 + ox).max(0) as u32;
            let py = (start_y as i32 + oy).max(0) as u32;
            draw_glyph(&mut pixels, size, px, py, scale, rows, 0.0, 0.0, 0.0, 0.92);
        }
        draw_glyph(&mut pixels, size, draw_x, start_y, scale, rows, fr, fg, fb, 1.0);
        gx += char_w(ch) + gap;
    }

    rgba_image(size, size, pixels)
}

/// 生成动作条状态内光环贴图（用于清晰区分超距红圈与缺蓝蓝圈）。
pub(crate) fn make_status_ring_image(r: f32, g: f32, b: f32) -> Image {
    let size = 96u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let outer_r = center - 7.5;
    let inner_r = outer_r - 9.0;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = (dx * dx + dy * dy).sqrt();
            if dist > outer_r + 1.0 || dist < inner_r - 1.0 {
                continue;
            }
            let outer_cov = (outer_r + 0.6 - dist).clamp(0.0, 1.0);
            let t = ((dist - inner_r) / (outer_r - inner_r)).clamp(0.0, 1.0);
            let a = t * t * 0.88 * outer_cov;
            blend_pixel(&mut pixels, size, x, y, r, g, b, a);
        }
    }

    rgba_image(size, size, pixels)
}

/// 解析点到线段的最短欧氏距离（用于绘制高清抗锯齿白色大叉）。
fn dist_point_to_segment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) -> f32 {
    let abx = bx - ax;
    let aby = by - ay;
    let len_sq = abx * abx + aby * aby;
    if len_sq <= 1e-6 {
        return (px - ax).hypot(py - ay);
    }
    let t = (((px - ax) * abx + (py - ay) * aby) / len_sq).clamp(0.0, 1.0);
    let cx = ax + abx * t;
    let cy = ay + aby * t;
    (px - cx).hypot(py - cy)
}

/// 生成 AOE 滑动瞄准专用「红色圆圈 + 白色大叉」取消按钮贴图（160×160 高清抗锯齿，带柔和外发光）。
///
/// - `hovered = false`：常态（深暗红半透明圆底 + 醒目亮红圆环 + 洁白粗叉）；
/// - `hovered = true`：划入激活态（炽烈绯红实底 + 高亮双红环光晕 + 加粗亮白叉）。
pub(crate) fn make_aoe_cancel_image(hovered: bool) -> Image {
    let size = 160u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    // 主红圈本体半径约占纹理 70/80，外侧留白给柔和红光外溢。
    let circle_r = if hovered { 63.0 } else { 60.0 };
    let rim_w = if hovered { 6.2 } else { 4.8 };
    let halo_r = circle_r + if hovered { 15.0 } else { 11.0 };
    let x_arm = if hovered { 23.0 } else { 20.5 };
    let x_half_w = if hovered { 5.4 } else { 4.6 };

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = dx.hypot(dy);
            if dist > halo_r + 1.0 {
                continue;
            }

            // 1. 柔和红光外晕（紧贴圆环外缘向外自然衰减）。
            if dist > circle_r - 1.0 {
                let t = (1.0 - (dist - (circle_r - 1.0)) / (halo_r - (circle_r - 1.0))).clamp(0.0, 1.0);
                let halo_a = t * t * if hovered { 0.62 } else { 0.34 };
                blend_pixel(&mut pixels, size, x, y, 1.0, 0.16, 0.14, halo_a);
            }

            // 2. 深暗红渐变圆底。
            if dist <= circle_r + 0.8 {
                let cov = (circle_r + 0.8 - dist).clamp(0.0, 1.0);
                let radial = (dist / circle_r).clamp(0.0, 1.0);
                let (br, bg, bb, ba) = if hovered {
                    (
                        0.48 + 0.24 * radial,
                        0.05 + 0.04 * radial,
                        0.05 + 0.03 * radial,
                        0.94,
                    )
                } else {
                    (
                        0.24 + 0.16 * radial,
                        0.03 + 0.02 * radial,
                        0.035 + 0.02 * radial,
                        0.84,
                    )
                };
                blend_pixel(&mut pixels, size, x, y, br, bg, bb, ba * cov);
            }

            // 3. 醒目亮红色立体圆环边框（外圈极细暗描边 + 内脊亮红高光）。
            let rim_in = circle_r - rim_w;
            if dist >= rim_in - 1.2 && dist <= circle_r + 1.0 {
                let in_cov = ((dist - (rim_in - 0.8)) / 1.4).clamp(0.0, 1.0);
                let out_cov = ((circle_r + 0.8 - dist) / 1.4).clamp(0.0, 1.0);
                let band_t = ((dist - rim_in) / rim_w).clamp(0.0, 1.0);
                let ridge = (1.0 - ((band_t - 0.52).abs() / 0.48)).clamp(0.0, 1.0);
                let (rr, rg, rb) = if hovered {
                    (1.0, 0.24 + 0.36 * ridge, 0.20 + 0.28 * ridge)
                } else {
                    (0.96, 0.16 + 0.22 * ridge, 0.14 + 0.18 * ridge)
                };
                blend_pixel(&mut pixels, size, x, y, rr, rg, rb, in_cov * out_cov * 0.99);
            }

            // 4. 居中清晰洁白色大叉（带柔和暗红阴影描边，确保任何背景下锐利醒目）。
            if dist < rim_in - 2.0 {
                let d1 = dist_point_to_segment(dx, dy, -x_arm, -x_arm, x_arm, x_arm);
                let d2 = dist_point_to_segment(dx, dy, -x_arm, x_arm, x_arm, -x_arm);
                let xd = d1.min(d2);
                if xd <= x_half_w + 3.0 {
                    let shadow_cov = ((x_half_w + 2.8 - xd) / 2.2).clamp(0.0, 1.0);
                    blend_pixel(&mut pixels, size, x, y, 0.12, 0.01, 0.01, shadow_cov * 0.58);
                }
                if xd <= x_half_w + 1.0 {
                    let cov = (x_half_w + 0.7 - xd).clamp(0.0, 1.0);
                    blend_pixel(&mut pixels, size, x, y, 1.0, 0.98, 0.96, cov);
                }
            }
        }
    }

    rgba_image(size, size, pixels)
}

/// 生成当前正在瞄准的 AOE 源技能外侧金色脉冲光环（128×128）。
pub(crate) fn make_aoe_source_glow_image() -> Image {
    let size = 128u32;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let center = (size as f32) * 0.5;
    let peak_r = 54.5f32;
    let inner_r = 45.0f32;
    let outer_r = 63.0f32;

    for y in 0..size {
        for x in 0..size {
            let dx = (x as f32 + 0.5) - center;
            let dy = (y as f32 + 0.5) - center;
            let dist = dx.hypot(dy);
            if dist < inner_r || dist > outer_r {
                continue;
            }
            let a = if dist <= peak_r {
                let t = ((dist - inner_r) / (peak_r - inner_r)).clamp(0.0, 1.0);
                t * t * 0.92
            } else {
                let t = (1.0 - (dist - peak_r) / (outer_r - peak_r)).clamp(0.0, 1.0);
                t * t * 0.92
            };
            blend_pixel(&mut pixels, size, x, y, 1.0, 0.84, 0.28, a);
        }
    }

    rgba_image(size, size, pixels)
}

fn glyph_5x7(c: char) -> [u8; 7] {
    match c.to_ascii_uppercase() {
        '.' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C],
        '-' => [0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00],
        '+' => [0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00],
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
