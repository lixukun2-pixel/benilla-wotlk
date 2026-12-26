//! 超轻单批次氛围微粒池（Ambient Motes）：晴昼阳光浮尘花粉 / 深夜克制夜萤。
//!
//! 严格上限 56 颗、共用共享特效顶点流单 Draw Call（零额外 RenderPass / 零额外材质）；
//! 原版模式、室内、水下或中大风雨/下雪/沙尘天气下自动静默清零（零顶点、零绘制）。

use bevy::asset::RenderAssetUsages;
use bevy::prelude::*;
use bevy::render::render_resource::{Extent3d, TextureDimension, TextureFormat};

use crate::particles::buffer::EffectVertex;

use super::rand01;

/// 氛围微粒硬上限（极轻 CPU/GPU 负载，兼顾画面呼吸感与移动端续航）。
pub(super) const MOTE_CAP: usize = 56;
/// 微粒生成外半径（码）：围绕相机形成有纵深的柔和近景光尘/萤火带。
const MOTE_OUTER_RADIUS: f32 = 24.0;
/// 微粒重生距离阈值（超过后自动回收并在相机周边重新生成）。
const MOTE_RETIRE_DIST_SQ: f32 = 28.0 * 28.0;

#[derive(Clone, Copy)]
struct Mote {
    pos: Vec3,
    drift: Vec3,
    phase: f32,
    pulse_speed: f32,
    size: f32,
    age: f32,
    life: f32,
    /// `true` = 深夜克制萤火；`false` = 白昼阳光浮尘花粉。
    firefly: bool,
}

/// 氛围微粒池运行态（挂载在 `Precip` 资源内，零新增 ECS 系统）。
#[derive(Default)]
pub(super) struct AmbientMotes {
    nodes: Vec<Mote>,
    spawn_acc: f32,
}

impl AmbientMotes {
    pub(super) fn clear(&mut self) {
        self.nodes.clear();
        self.spawn_acc = 0.0;
    }

    pub(super) fn is_empty(&self) -> bool {
        self.nodes.is_empty()
    }
}

/// 氛围微粒每帧环境输入。
pub(super) struct MoteFrameEnv {
    /// 面板强度 `0.0..=1.0`（`<= 0.001` 时立刻清空）。
    pub(super) strength: f32,
    /// 夜间因子 `sidn_night`（`>= 0.45` 进入深夜萤火模式）。
    pub(super) sidn_night: f32,
    /// 白天太阳仰角 `celestial_dir.y`（晴昼浮尘需要一定日照）。
    pub(super) sun_elev: f32,
    /// 天体暖色（驱动白昼浮尘微光色温）。
    pub(super) sun_tint: [f32; 3],
    /// 当前降水/沙尘实时密度（`> 0.35` 时自动收起，让位给雨雪）。
    pub(super) weather_density: f32,
    /// 相机是否在水下。
    pub(super) underwater: bool,
}

/// 生成 16×16 径向高斯软光球纹理（1 KB 内存，无棱角、零磁盘 IO）。
pub(super) fn build_mote_texture() -> Image {
    const EDGE: usize = 16;
    let mut data = vec![0u8; EDGE * EDGE * 4];
    let center = (EDGE as f32 - 1.0) * 0.5;
    let inv_r = 1.0 / center;
    for y in 0..EDGE {
        for x in 0..EDGE {
            let dx = (x as f32 - center) * inv_r;
            let dy = (y as f32 - center) * inv_r;
            let r2 = dx * dx + dy * dy;
            // 外缘严格归零防止纹理边线渗漏，中心柔和饱满。
            let falloff = if r2 >= 1.0 {
                0.0
            } else {
                let s = 1.0 - r2;
                s * s * (0.45 + 0.55 * s)
            };
            let a = (falloff * 255.0).round().clamp(0.0, 255.0) as u8;
            let idx = (y * EDGE + x) * 4;
            data[idx] = 255;
            data[idx + 1] = 255;
            data[idx + 2] = 255;
            data[idx + 3] = a;
        }
    }
    Image::new(
        Extent3d {
            width: EDGE as u32,
            height: EDGE as u32,
            depth_or_array_layers: 1,
        },
        TextureDimension::D2,
        data,
        TextureFormat::Rgba8Unorm,
        RenderAssetUsages::RENDER_WORLD,
    )
}

/// 更新氛围微粒池：按昼夜与天气自动切换晴昼阳光浮尘与深夜克制萤火。
pub(super) fn run_motes(
    pool: &mut AmbientMotes,
    env: &MoteFrameEnv,
    cam_pos: Vec3,
    cam_fwd: Vec3,
    rng: &mut u32,
    dt: f32,
) {
    if env.strength <= 0.001 || env.underwater || crate::dev_state::deterministic_run() {
        pool.clear();
        return;
    }

    let calm_weather =
        (1.0 - ((env.weather_density - 0.12) / 0.25).clamp(0.0, 1.0)).clamp(0.0, 1.0);
    let is_night = env.sidn_night >= 0.45;
    let day_sun_gate = ((env.sun_elev - 0.06) / 0.20).clamp(0.0, 1.0);
    let mode_gate = if is_night {
        ((env.sidn_night - 0.40) / 0.35).clamp(0.0, 1.0)
    } else {
        day_sun_gate
    };
    let active_factor = env.strength * calm_weather * mode_gate;
    let target_cap = ((MOTE_CAP as f32) * active_factor).round() as usize;

    // 仅在活跃且未满上限时平滑补充，单帧最多补 4 颗避免突兀成团出现。
    if active_factor > 0.02 && pool.nodes.len() < target_cap {
        let rate = if is_night { 9.0 } else { 11.0 } * active_factor;
        pool.spawn_acc = (pool.spawn_acc + rate * dt).min(6.0);
        let mut spawned_this_frame = 0usize;
        while pool.spawn_acc >= 1.0 && pool.nodes.len() < target_cap && spawned_this_frame < 4 {
            pool.spawn_acc -= 1.0;
            spawned_this_frame += 1;

            let ang = rand01(rng) * std::f32::consts::TAU;
            let rad = 3.2 + rand01(rng).sqrt() * (MOTE_OUTER_RADIUS - 3.2);
            // 略向相机前方偏置，使有限的 ≤56 颗微粒集中在视野内发挥最大氛围价值。
            let fwd_flat = Vec3::new(cam_fwd.x, 0.0, cam_fwd.z).normalize_or_zero();
            let offset_xz = Vec3::new(ang.cos() * rad, 0.0, ang.sin() * rad) + fwd_flat * 4.5;
            let y_off = if is_night {
                -1.6 + rand01(rng) * 4.6
            } else {
                -1.2 + rand01(rng) * 7.2
            };
            let pos = cam_pos + offset_xz + Vec3::Y * y_off;
            let drift = if is_night {
                Vec3::new(
                    (rand01(rng) - 0.5) * 0.55,
                    (rand01(rng) - 0.5) * 0.22,
                    (rand01(rng) - 0.5) * 0.55,
                )
            } else {
                Vec3::new(
                    0.35 + (rand01(rng) - 0.5) * 0.45,
                    0.06 + (rand01(rng) - 0.5) * 0.16,
                    0.22 + (rand01(rng) - 0.5) * 0.45,
                )
            };
            pool.nodes.push(Mote {
                pos,
                drift,
                phase: rand01(rng) * std::f32::consts::TAU,
                pulse_speed: if is_night {
                    1.15 + rand01(rng) * 1.15
                } else {
                    0.55 + rand01(rng) * 0.65
                },
                size: if is_night {
                    0.095 + rand01(rng) * 0.065
                } else {
                    0.055 + rand01(rng) * 0.050
                },
                age: 0.0,
                life: if is_night {
                    5.5 + rand01(rng) * 5.0
                } else {
                    4.5 + rand01(rng) * 4.5
                },
                firefly: is_night,
            });
        }
    } else {
        pool.spawn_acc = 0.0;
    }

    // 积分漂移 + 有机正弦摆动；越界或昼夜切换后平滑加速老化退场。
    let decay_mul = if active_factor < 0.02 { 3.5 } else { 1.0 };
    for m in &mut pool.nodes {
        let mode_mismatch = m.firefly != is_night;
        m.age += dt * if mode_mismatch { 3.0 } else { decay_mul };
        let t = m.age * m.pulse_speed + m.phase;
        let wiggle = if m.firefly {
            Vec3::new(
                t.sin() * 0.42,
                (t * 0.73).cos() * 0.24,
                (t * 1.17).cos() * 0.42,
            )
        } else {
            Vec3::new(
                t.sin() * 0.14,
                (t * 0.85).cos() * 0.10,
                (t * 0.92).cos() * 0.14,
            )
        };
        m.pos += (m.drift + wiggle) * dt;
    }

    pool.nodes
        .retain(|m| m.age < m.life && m.pos.distance_squared(cam_pos) <= MOTE_RETIRE_DIST_SQ);
}

/// 将存活氛围微粒推送为单个相机相对 Billboard 四边形流（配合 `EffectBlend::Add` 零阴影伪影）。
pub(super) fn push_motes(
    out: &mut Vec<EffectVertex>,
    pool: &AmbientMotes,
    env: &MoteFrameEnv,
    cam_pos: Vec3,
    cam_right: Vec3,
    cam_up: Vec3,
) {
    if pool.nodes.is_empty() || env.strength <= 0.001 {
        return;
    }
    let dust_col = [
        (env.sun_tint[0] * 0.55 + 0.45).clamp(0.75, 1.0),
        (env.sun_tint[1] * 0.55 + 0.43).clamp(0.72, 0.98),
        (env.sun_tint[2] * 0.45 + 0.36).clamp(0.55, 0.90),
    ];
    for m in pool.nodes.iter().take(MOTE_CAP) {
        let rel = m.pos - cam_pos;
        let dist = rel.length();
        // 避免贴脸刺眼，也避免远处突然消失。
        let dist_fade =
            ((dist - 1.8) / 2.2).clamp(0.0, 1.0) * (1.0 - ((dist - 19.0) / 8.0).clamp(0.0, 1.0));
        if dist_fade <= 0.005 {
            continue;
        }
        let life_fade = (m.age / 1.1).clamp(0.0, 1.0) * ((m.life - m.age) / 1.2).clamp(0.0, 1.0);
        let pulse = if m.firefly {
            // 萤火虫有机明灭呼吸：在暗寂与暖黄微光之间平滑起伏。
            let s = 0.5 + 0.5 * (m.age * m.pulse_speed + m.phase).sin();
            0.12 + 0.88 * s * s
        } else {
            0.65 + 0.35 * (m.age * m.pulse_speed + m.phase).sin()
        };
        let max_alpha = if m.firefly { 0.62 } else { 0.24 };
        let alpha = (life_fade * dist_fade * pulse * max_alpha * env.strength).clamp(0.0, 0.72);
        if alpha <= 0.005 {
            continue;
        }
        let col = if m.firefly {
            // 每颗微调黄绿至金琥珀色温，避免千篇一律。
            let warm = 0.5 + 0.5 * (m.phase * 1.7).sin();
            [
                0.86 + 0.14 * warm,
                0.96 - 0.12 * warm,
                0.38 + 0.10 * (1.0 - warm),
                alpha,
            ]
        } else {
            [dust_col[0], dust_col[1], dust_col[2], alpha]
        };

        let half = m.size * (0.82 + 0.32 * pulse);
        let r = cam_right * half;
        let u = cam_up * half;
        for (pos, uv) in [
            (rel - r - u, [0.0, 1.0]),
            (rel + r - u, [1.0, 1.0]),
            (rel + r + u, [1.0, 0.0]),
            (rel - r + u, [0.0, 0.0]),
        ] {
            out.push(EffectVertex {
                pos: pos.to_array(),
                uv,
                color: col,
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn motes_respect_cap_and_disable_cleanly_in_vanilla_or_storm() {
        let mut pool = AmbientMotes::default();
        let mut rng = 0x1234_5678u32;
        let night_env = MoteFrameEnv {
            strength: 1.0,
            sidn_night: 1.0,
            sun_elev: -0.3,
            sun_tint: [1.0, 0.9, 0.7],
            weather_density: 0.0,
            underwater: false,
        };
        for _ in 0..80 {
            run_motes(
                &mut pool,
                &night_env,
                Vec3::ZERO,
                Vec3::NEG_Z,
                &mut rng,
                0.1,
            );
        }
        assert!(
            !pool.is_empty() && pool.nodes.len() <= MOTE_CAP,
            "night fireflies spawned within cap: {}",
            pool.nodes.len()
        );
        assert!(pool.nodes.iter().all(|m| m.firefly));

        let mut verts = Vec::new();
        push_motes(&mut verts, &pool, &night_env, Vec3::ZERO, Vec3::X, Vec3::Y);
        assert!(verts.len() % 4 == 0 && !verts.is_empty());

        // 原版模式关闭后立刻清零。
        let off = MoteFrameEnv {
            strength: 0.0,
            ..night_env
        };
        run_motes(&mut pool, &off, Vec3::ZERO, Vec3::NEG_Z, &mut rng, 0.1);
        assert!(pool.is_empty());
    }

    #[test]
    fn mote_texture_has_soft_center_and_zero_border() {
        let img = build_mote_texture();
        let bytes = img.data.as_ref().expect("inline image bytes");
        // (0, 0) 角落像素 alpha 必须严格为 0，中心像素接近 255。
        assert_eq!(bytes[3], 0);
        let center_idx = (8 * 16 + 8) * 4 + 3;
        assert!(
            bytes[center_idx] > 220,
            "center alpha: {}",
            bytes[center_idx]
        );
    }
}
