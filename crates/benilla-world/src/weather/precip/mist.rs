//! The mist companion every precip type owns in the reference: up to 128 fog-coloured 12×12 puffs
//! streaming through the camera's height band. The near haze of reference rain is not these puffs,
//! invisible within 6 yd, but the scene fog's storm lerp at `min(1, density·4)`
//! (`update_time_lighting`).

use avian3d::prelude::{SpatialQuery, SpatialQueryFilter};
use bevy::prelude::*;

use crate::weather::{WeatherKind, WeatherState};

use super::pool::{HeightCache, CELL};
use super::{rand01, wow_azimuth_to_bevy, WeatherWind};

/// Mist spawn-rate gain `Q` per kind and leg, in `2·max(density − 0.5, 0)·K·Q` nodes/s: rain18 /38,
/// snow24 /48. Every scalar on these paths is a per-kind pair.
const MIST_Q_RAIN: f32 = if super::SHADER_LEG { 38.0 } else { 18.0 };
const MIST_Q_SNOW: f32 = if super::SHADER_LEG { 48.0 } else { 24.0 };
/// Node capacity, a ctor argument.
pub(super) const MIST_CAP: usize = 128;
/// Half the 12×12 puff quad (a ctor argument).
const MIST_HALF: f32 = 6.0;
/// Puff floor bias, `z = max(ground, seeded z) + 6`: the max makes a volume.
const MIST_FLOOR: f32 = 6.0;
/// Placement box: ctor args {44, 44, 25} stored as-is, so the scatter is ±22 × ±22 × ±12.5.
const MIST_EXT_XY: f32 = 44.0;
const MIST_EXT_Z: f32 = 25.0;
/// Each node's polar motion basis in the wind-heading frame; it is born `1.5·dir` upstream of the
/// camera.
const MIST_AZ_BASE: f32 = -1.57;
const MIST_AZ_SCALE: f32 = 0.349;
/// Per-type radius base and span (ctor arguments).
const MIST_R_RAIN: (f32, f32) = (5.0, 1.2);
const MIST_R_SNOW: (f32, f32) = (9.0, 3.0);
const MIST_DIR_Z_BASE: f32 = 0.333_333_34;
const MIST_DIR_Z_SCALE: f32 = 0.033_333_335;
const MIST_PLACE_SCALE: f32 = 1.5;
/// Per-corner alpha `linearstep(6, 18, corner→cam)·trapezoid`, uncapped: a mid-life puff past
/// 18 yd is fully opaque.
pub(super) const MIST_ALPHA_NEAR: f32 = 6.0;
pub(super) const MIST_ALPHA_FAR: f32 = 18.0;
/// Node life, draw 8: `round((2.7 ± 0.15)·1024)` ticks of the 1024 Hz weather clock.
const MIST_LIFE_BASE: f32 = 2.7;
const MIST_LIFE_SCALE: f32 = 0.3;
/// The fade trapezoid's ramp length in seconds, not an alpha cap.
const MIST_FADE_S: f32 = 0.4;
/// The tail draw, ±1.667: the isotropic `0.5·dt²·tail` term of the advance.
const MIST_TAIL_SCALE: f32 = 3.333_333_3;
/// Below its follow target a node's `tail` grows 5/3 per frame, a frame-rate-dependent rise-assist
/// in the reference too.
const MIST_TAIL_RISE: f32 = 5.0 / 3.0;
/// The spawn path lookahead: `min(64, round(planarSpeed·0.96/CELL))` heights, one grid cell apart
/// along the node's heading, about 1 s of travel (≈5 rain, ≈8 snow).
const MIST_LOOKAHEAD_SPEED_S: f32 = 0.96;
const MIST_LOOKAHEAD_MAX: usize = 64;
/// Slope validity: group `m` fails when `s[m+k] − s[m]` exceeds 0.5, 0.75, 1.0 for k = 1, 2, 3;
/// life is cut to `(valid + 1)/count` of itself, so puffs die at walls.
const MIST_SLOPE_1: f32 = 0.5;
const MIST_SLOPE_2: f32 = 0.75;
const MIST_SLOPE_3: f32 = 1.0;
/// The follow's upward per-frame z step cap; its exact scalar order is untraced.
const MIST_Z_STEP_CAP: f32 = 3.0;

/// One mist puff.
struct MistNode {
    pos: Vec3,
    /// The wind-yawed motion basis, `pos += dt·dir` per frame: `|dir|` yd/s at any frame rate.
    dir: Vec3,
    /// The isotropic `0.5·dt²·tail` term of the advance.
    tail: f32,
    age: f32,
    /// Seconds, cut short at spawn by the slope walk.
    life: f32,
    /// The ground baked per cell at spawn; the render reads no grid.
    path: Vec<f32>,
    /// Horizontal speed in yd/s; the path index advances `speed·age/CELL`.
    planar_speed: f32,
    /// 该雾团相对地面的贴地抬升高度（原版固定 6.0 码；雨天增强受地面雾高度滑块调节）。
    floor_bias: f32,
}

/// 雨天地面雾增强参数（默认全关，严格遵循 3.3.5a 原版行为）。
#[derive(Clone, Copy, Debug, Default)]
pub(super) struct MistEnhParams {
    /// 是否启用了任意画质增强（非原版复古）。
    pub active: bool,
    /// 山谷高度雾增强是否开启（提前软化降雨雾气门槛）。
    pub early_fog: bool,
    /// 雨天地面雾浓淡（0..1）。
    pub rain_fog_density: f32,
    /// 雨天地面雾高度（0..1，映射贴地高度范围）。
    pub rain_fog_height: f32,
}

/// The mist pool; it spawns only above the 0.5 density knee.
#[derive(Default)]
pub(super) struct Mist {
    nodes: Vec<MistNode>,
    budget: f32,
}

impl Mist {
    /// A type change retires the unborn nodes; live ones finish their lives.
    pub(super) fn cut(&mut self) {
        self.budget = 0.0;
    }

    /// 立即清空所有活跃雾团与预算（用于从画质面板切换天气、进入下雪/沙尘或关停雨雾时立刻停雾）。
    pub(super) fn clear(&mut self) {
        self.nodes.clear();
        self.budget = 0.0;
    }
}

/// The first invalid group's index, which is how many groups before it were valid.
fn first_invalid_group(path: &[f32]) -> Option<usize> {
    let n = path.len();
    for m in 0..n {
        let jump = |k: usize, lim: f32| m + k < n && path[m + k] - path[m] > lim;
        if jump(1, MIST_SLOPE_1) || jump(2, MIST_SLOPE_2) || jump(3, MIST_SLOPE_3) {
            return Some(m);
        }
    }
    None
}

/// The spawn accumulator, `min(acc + dt·rate, MIST_CAP)`: the raw dt with the fraction kept, so the
/// mist holds through a hitch while the flakes thin. The ceiling, 128 at all three ctor call sites,
/// is a spiral guard, never a budget cap.
fn accrue(budget: f32, rate: f32, dt: f32) -> f32 {
    (budget + rate * dt).min(MIST_CAP as f32)
}

/// 计算当前帧降雨/降雪雾气的生成速率：原版严格遵循 `0.5` 门槛；开启大气高度雾增强后
/// 提前至 `0.30` 柔和起雾，使小雨与微雪同样具备温润的空气雾感。
pub(super) fn mist_spawn_rate(
    kind: WeatherKind,
    effect_density: f32,
    density_gain: f32,
    q: f32,
    early_fog: bool,
) -> f32 {
    if kind == WeatherKind::Fine {
        return 0.0;
    }
    if early_fog {
        (effect_density - 0.30).max(0.0) * 1.45 * density_gain * q
    } else {
        2.0 * (effect_density - 0.5).max(0.0) * density_gain * q
    }
}

/// The mist's frame: accrue, spawn one node per whole unit, stream, retire. The 0.5 knee sits on
/// the ramped effect density the drop kinematics read (`effect+0xd0`), not the raw wire grade.
pub(super) fn run_mist(
    mist: &mut Mist,
    weather: &WeatherState,
    wind: &WeatherWind,
    heights: &mut HeightCache,
    spatial: &SpatialQuery,
    filter: &SpatialQueryFilter,
    rng: &mut u32,
    dt: f32,
    cam_pos: Vec3,
    enh: MistEnhParams,
) {
    // 下雪与沙暴天气在开启画质增强或由画质面板切换时不产生雾气，并立即清空旧雾团。
    if (enh.active || weather.forced_override)
        && matches!(weather.effect_kind, WeatherKind::Snow | WeatherKind::Sand)
    {
        mist.clear();
        return;
    }
    // 面板切换回晴天时立即清空残留雾气，避免切换后继续飘散数秒。
    if weather.forced_override && weather.effect_kind == WeatherKind::Fine {
        mist.clear();
        return;
    }
    // 开启画质增强且处于雨天时，雾团浓淡与高度完全受「雨天地面雾」双滑块控制；拉到 0% 立即停雾。
    let enhanced_rain = enh.active && weather.effect_kind == WeatherKind::Rain;
    if enhanced_rain && enh.rain_fog_density <= 0.001 {
        mist.clear();
        return;
    }

    // One grid per effect: cast from the drops' spawn plane, since from the camera an indoor ray
    // starts under the ceiling and fills the room, and two planes would thrash the height cache.
    let cast_plane = cam_pos.y
        + match weather.effect_kind {
            WeatherKind::Snow => super::SNOW_Z_OFF,
            _ => super::RAIN_Z_OFF,
        };
    let (q, (r_base, r_span)) = match weather.effect_kind {
        WeatherKind::Snow => (MIST_Q_SNOW, MIST_R_SNOW),
        _ => (MIST_Q_RAIN, MIST_R_RAIN),
    };
    // Sand takes the rain law here; the reference's sand mist has no 0.5 knee, no ×2 and a
    // 15/4.5 radius.
    let rate = if enhanced_rain {
        let rain_drive = (weather.effect_density - 0.15).max(0.0) * 1.18;
        rain_drive.clamp(0.0, 1.0)
            * (0.35 + 0.85 * enh.rain_fog_density)
            * weather.density_gain()
            * q
    } else {
        mist_spawn_rate(
            weather.effect_kind,
            weather.effect_density,
            weather.density_gain(),
            q,
            enh.early_fog,
        )
    };
    let floor_bias = if enhanced_rain {
        1.1 + enh.rain_fog_height * 4.9
    } else {
        MIST_FLOOR
    };
    let ext_z = if enhanced_rain {
        2.0 + enh.rain_fog_height * 10.0
    } else {
        MIST_EXT_Z
    };
    mist.budget = accrue(mist.budget, rate, dt);
    let yaw = wind.mist_yaw();
    while mist.budget >= 1.0 && mist.nodes.len() < MIST_CAP {
        mist.budget -= 1.0;
        // A polar motion basis and a box scatter, both in the wind-heading frame.
        let az = MIST_AZ_BASE + (rand01(rng) - 0.5) * MIST_AZ_SCALE;
        let radius = r_base + (rand01(rng) - 0.5) * r_span;
        let rise = MIST_DIR_Z_BASE + (rand01(rng) - 0.5) * MIST_DIR_Z_SCALE;
        let dir = yaw * (wow_azimuth_to_bevy(az) * radius + Vec3::Y * rise);
        let place = yaw
            * Vec3::new(
                (rand01(rng) - 0.5) * MIST_EXT_XY,
                (rand01(rng) - 0.5) * ext_z,
                (rand01(rng) - 0.5) * MIST_EXT_XY,
            );
        let mut pos = cam_pos - dir * MIST_PLACE_SCALE + place;
        // Over a building the ground is the roof (the grid is a max from above): rooms never fill.
        let ground = heights.ground_y(pos.x, pos.z, cast_plane, spatial, filter);
        pos.y = if enhanced_rain {
            ground + floor_bias + rand01(rng) * (ext_z * 0.45)
        } else {
            floor_bias + pos.y.max(ground)
        };
        // The lookahead: bake the path's ground, then cut life at the first slope jump (a wall).
        let planar = Vec3::new(dir.x, 0.0, dir.z);
        let planar_speed = planar.length();
        let n = ((planar_speed * MIST_LOOKAHEAD_SPEED_S / CELL).round() as usize)
            .min(MIST_LOOKAHEAD_MAX);
        let step = if n > 0 {
            planar / planar_speed * CELL
        } else {
            Vec3::ZERO
        };
        let mut path = Vec::with_capacity(n.max(1));
        path.push(ground);
        for m in 1..n {
            let at = pos + step * m as f32;
            path.push(heights.ground_y(at.x, at.z, cast_plane, spatial, filter));
        }
        let mut life = MIST_LIFE_BASE + (rand01(rng) - 0.5) * MIST_LIFE_SCALE;
        if let Some(valid) = first_invalid_group(&path) {
            if valid == 0 {
                continue; // stillborn
            }
            life *= (valid + 1) as f32 / path.len() as f32;
        }
        mist.nodes.push(MistNode {
            pos,
            dir,
            tail: (rand01(rng) - 0.5) * MIST_TAIL_SCALE,
            age: 0.0,
            life,
            path,
            planar_speed,
            floor_bias,
        });
    }
    for n in &mut mist.nodes {
        n.age += dt;
        // `pos += dt·dir + 0.5·dt²·tail`; the follow target lerps the baked path (+floor_bias), and below
        // it the tail grows and z steps up, capped per frame.
        n.pos += n.dir * dt + Vec3::splat(0.5 * dt * dt * n.tail);
        let idx = (n.planar_speed * n.age / CELL).max(0.0);
        let (lo, hi) = (idx.floor() as usize, idx.ceil() as usize);
        let last = n.path.len() - 1;
        let (a, b) = (n.path[lo.min(last)], n.path[hi.min(last)]);
        let target = a + (b - a) * idx.fract() + n.floor_bias;
        if n.pos.y < target {
            n.tail += MIST_TAIL_RISE;
            n.pos.y = (n.pos.y + MIST_Z_STEP_CAP).min(target);
        }
    }
    mist.nodes.retain(|n| n.age < n.life);
}

/// Mist puffs: 12×12 camera-facing quads in the current fog colour (so drawn fog-off), alpha per
/// corner so a quad beside the camera shows its far corners.
pub(super) fn push_mist(
    out: &mut Vec<crate::particles::buffer::EffectVertex>,
    mist: &Mist,
    cam_right: Vec3,
    cam_up: Vec3,
    cam_pos: Vec3,
    fog_color: [f32; 3],
    alpha_scale: f32,
    near_far: (f32, f32),
) {
    if alpha_scale <= 0.001 {
        return;
    }
    let r = cam_right * MIST_HALF;
    let u = cam_up * MIST_HALF;
    let span = (near_far.1 - near_far.0).max(0.5);
    for node in mist.nodes.iter().take(MIST_CAP) {
        // A wall-bound puff's life was cut at spawn, so this same ramp fades it before the wall.
        let trapezoid = (node.age / MIST_FADE_S).clamp(0.0, 1.0)
            * ((node.life - node.age) / MIST_FADE_S).clamp(0.0, 1.0);
        let c = node.pos;
        // Perimeter order (bl, br, tr, tl).
        for (corner, uv) in [
            (c - r - u, [0.0, 1.0]),
            (c + r - u, [1.0, 1.0]),
            (c + r + u, [1.0, 0.0]),
            (c - r + u, [0.0, 0.0]),
        ] {
            let dist_a = ((corner.distance(cam_pos) - near_far.0) / span).clamp(0.0, 1.0);
            out.push(crate::particles::buffer::EffectVertex {
                pos: corner.to_array(),
                uv,
                color: [
                    fog_color[0],
                    fog_color[1],
                    fog_color[2],
                    (dist_a * trapezoid * alpha_scale).clamp(0.0, 1.0),
                ],
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The shader leg's 38 nodes/s against the ceiling of [`MIST_CAP`].
    #[test]
    fn a_hitch_keeps_its_mist_backlog_up_to_the_node_capacity() {
        let rate = 2.0 * (1.0 - 0.5) * 1.0 * MIST_Q_RAIN; // full density, weatherDensity 3 → 38/s
        let after = accrue(0.0, rate, 1.0);
        assert!(
            (after - rate).abs() < 1e-3,
            "a 1 s stall owes {rate} nodes, accumulator kept {after}"
        );
        assert_eq!(accrue(0.0, rate, 60.0), MIST_CAP as f32);
        assert!(
            accrue(0.0, rate, 3.0) < MIST_CAP as f32,
            "a 3 s stall must still be carried whole — the binary's ceiling is 3.4 s at this rate"
        );
        // The fraction carries across frames.
        let dt = 1.0 / 60.0;
        let (mut budget, mut spawned) = (0.0f32, 0u32);
        for _ in 0..60 {
            budget = accrue(budget, rate, dt);
            while budget >= 1.0 {
                budget -= 1.0;
                spawned += 1;
            }
        }
        assert_eq!(
            spawned, 38,
            "a second at 38 nodes/s must spawn 38, not 30-odd"
        );
    }

    /// The reason `REF_FPS_GAIN` scales the drop rate alone.
    #[test]
    fn mist_throughput_does_not_move_with_the_frame_rate() {
        let rate = 2.0 * (1.0 - 0.5) * 1.0 * MIST_Q_SNOW;
        let over_a_second = |fps: u32| {
            let (mut budget, mut spawned) = (0.0f32, 0u32);
            for _ in 0..fps {
                budget = accrue(budget, rate, 1.0 / fps as f32);
                while budget >= 1.0 {
                    budget -= 1.0;
                    spawned += 1;
                }
            }
            spawned
        };
        assert_eq!(over_a_second(60), 48);
        assert_eq!(over_a_second(30), 48, "half the frames, the same mist");
        assert_eq!(over_a_second(144), 48);
    }

    #[test]
    fn snow_and_rain_mist_gains_are_separate_constants() {
        assert!((MIST_Q_RAIN - 38.0).abs() < 1e-6, "rain shader Q");
        assert!((MIST_Q_SNOW - 48.0).abs() < 1e-6, "snow shader Q");
        // Only `Q` splits: the knee and the doubling are shared.
        let at = |q: f32, d: f32| 2.0 * (d - 0.5f32).max(0.0) * q;
        assert!((at(MIST_Q_SNOW, 1.0) / at(MIST_Q_RAIN, 1.0) - 48.0 / 38.0).abs() < 1e-6);
        assert_eq!(at(MIST_Q_SNOW, 0.5), 0.0, "the 0.5 knee is shared");
    }

    #[test]
    fn slope_walk_flags_the_wall() {
        assert_eq!(first_invalid_group(&[10.0, 10.2, 10.4, 10.6, 10.8]), None);
        // A wall's roof at sample 2 (+5 yd): m=0 sees s[2]−s[0] = 5 > 0.75 → stillborn.
        assert_eq!(
            first_invalid_group(&[10.0, 10.1, 15.0, 15.0, 15.0]),
            Some(0)
        );
        // The jump at sample 4 of 5: m=1 first sees it via k=3 (s[4]−s[1] > 1.0).
        assert_eq!(
            first_invalid_group(&[10.0, 10.1, 10.2, 10.3, 15.0]),
            Some(1)
        );
        // Gentle rises pass: a sustained slope must stay under ~0.33 yd per cell.
        assert_eq!(first_invalid_group(&[10.0, 10.3, 10.5, 10.7, 10.9]), None);
    }

    #[test]
    fn early_fog_softens_light_rain_knee_while_vanilla_keeps_half() {
        assert_eq!(
            mist_spawn_rate(WeatherKind::Rain, 0.4, 1.0, MIST_Q_RAIN, false),
            0.0,
            "vanilla keeps strict 0.5 knee"
        );
        assert!(
            mist_spawn_rate(WeatherKind::Rain, 0.4, 1.0, MIST_Q_RAIN, true) > 0.0,
            "enhanced mode begins soft mist at 0.30 density"
        );
        assert_eq!(
            mist_spawn_rate(WeatherKind::Fine, 1.0, 1.0, MIST_Q_RAIN, true),
            0.0
        );
    }
}
