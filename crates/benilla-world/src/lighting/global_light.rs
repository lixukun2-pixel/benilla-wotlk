//! The one shared global light, as the reference has a single scene light every draw reads.
//!
//! One persistent storage buffer, which every material binds at `storage(90)`: [`build_light_data`]
//! packs the resolved light each frame and [`upload_light`] writes it in place. Material assets
//! are never mutated after creation, since Bevy rebuilds the bind group of a mutated material.

use benilla_formats::LiquidKind;
use bevy::prelude::*;
use bevy::render::extract_resource::{ExtractResource, ExtractResourcePlugin};
use bevy::render::render_resource::{Buffer, BufferDescriptor, BufferUsages};
use bevy::render::renderer::{RenderDevice, RenderQueue};
use bevy::render::{Render, RenderApp, RenderSystems};

use super::enhance::{lightning_envelope, StormVisualState, VisualEnhancement};
use super::prop_probes::MAX_PROP_PROBES;
use super::{sh, WowLighting};
use crate::dev_state::DebugState;
use crate::ext_shadow::{shadow_value, ExtShadowQuality};
use crate::view::ViewDistance;
use crate::view::Viewer;
use crate::view::WorldCamera;
use crate::weather::{WeatherKind, WeatherState};
use crate::world_map::CurrentMap;

/// The shared light, std430-packed as `vec4<f32>` rows (all `vec4`, so std430 equals std140). Every
/// shader that binds the buffer (`wow_model`, `terrain`, `liquid`, `wdl`, `wow_effect`,
/// `static_gx`) mirrors this row order as a prefix; keep them in sync.
///   0 light_ambient (w=the character ambient, a unit's ambient multiplier) · 1 light_diffuse
///   (w=clamp on) · 2 light_sun (w=dir/SH enable) ·
///   3 light_spec (w=terrain shininess 20) · 4 fog_color (w=enable) ·
///   5 fog_params (x=start y=end z=cutoff w=farclip) · 6-8 sh_c10_{r,g,b} · 9-11 sh_c13_{r,g,b} ·
///   12 sh_c16 · 13-14 water river {shallow,deep} (w=alpha) · 15-16 water ocean (the same) ·
///   17 grade: `.x` the SIDN night fraction, `.yzw` the sun's SH DC at intensity 1 ·
///   18 wmo_fog_color · 19 wmo_fog_params (x=start y=end): the interior fog triple, read by
///      interior-tagged content in place of 4-5 ·
///   20 point_count (x = live entries, y = the horizon's far plane, read by `wdl`, z = the scene
///      fog's rate, w = the interior fog's) ·
///   21-36 移动端画质增强参数（默认全 0 走原版路径）：
///      21 enh_flags (`x`=清澈活水, `y`=大气强度, `z`=逐像素多点光, `w`=平滑雨天湿润度) ·
///      22 enh_fog (`x`=高度雾密度, `y`=高度衰减 k, `z`=平滑低谷基准高度, `w`=天体散射强度) ·
///      23 enh_celestial (`xyz`=当前主天体方向, `w`=85 yd 内近景光源数) ·
///      24 enh_sky_horizon (`rgb`=地平线天色, `w`=水面写实倒影/折射强度) ·
///      25 enh_sky_zenith (`rgb`=高空天色, `w`=实时降雨涟漪强度) ·
///      26 enh_celestial_tint (`rgb`=天体散射与波光色, `w`=截断动画时钟秒) ·
///      27 enh_sky_storm (`x`=物理大气与星空, `y`=立体体积云与云影, `z`=闪电脉冲亮度, `w`=有效云覆盖度) ·
///      28 enh_lightning (`xyz`=闪电爆发天穹方向, `w`=锯齿电弧可见度) ·
///      29 enh_extra (`x`=室外大地云影有效强度, `y`=星空系数, `z`=暴风融合度 `storm_bcc`, `w`=活体植被风动强度) ·
///      30 enh_wind (`xy`=世界主风向 XZ, `z`=天气风力强度, `w`=阵风自然脉冲倍率) ·
///      31-34 enh_trample0..3 (`xyz`=玩家/坐骑实时落脚点与 3 级历史足迹世界坐标, `w`=压弯与缓弹权重) ·
///      35 enh_atmo2 (`x`=雨天低洼动态积雾, `y`=夜窗透光与立体光影强度, `z`=水下焦散沉浸强度, `w`=当前水面世界 Y) ·
///      36 enh_underwater (`rgb`=水下深水吸收雾色, `w`=相机入水深度) ·
///      37 enh_rain_fog (`x`=雨天地面流雾有效浓淡, `y`=平滑地面基准高度 Y, `z`=雨天地面雾层高度 yd, `w`=深邃夜晚压暗强度 nd_deep) ·
///   38+ the point-light table, two rows per light,
///      `[pos.xyz, range]` and `[rgb, kind_flag]` (`kind_flag = 1.0` 为柔和窗光外溢，`0.0` 为火把/普通点光),
///      here because Bevy's clusterable buffer is
///      fragment-only in the view layout and the point term is per vertex.
///
/// The GPU buffer is larger: the interior-prop probes and the skin-palette regions follow this
/// prefix. They stay out of this struct because the extract clones it by value every frame, and
/// ~900 KB overflowed a render thread's stack.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
struct LightStd430 {
    rows: [[f32; 4]; LIGHT_HEADER_ROWS],
    points: [[f32; 4]; 2 * MAX_POINT_LIGHTS],
}

/// Header row count of the layout above (rows 0..=37), which every light blob sizes against.
pub const LIGHT_HEADER_ROWS: usize = 38;

/// Packs the model-lighting core from `(ambient, diffuse, sun_dir)` and leaves every other lane
/// alone: rows 0-2, the SH block (6-11 and 12 `.xyz`, ambient in the DC `.w` lanes) and the sun's
/// SH DC on 17 `.yzw`, the exterior M2 lane's light. The sun's bands are `Model2.bls`'s
/// `E(n) = D·(3 + 16μ + 15μ²)/34`, μ = n·u toward the light, the interior lane's
/// [`sh::prop_probe_coeffs`] fold: all linear in `D`, so a consumer scales each by the intensity
/// (packed at 1). Producers call this and never copy the layout.
pub fn pack_model_core_rows(
    rows: &mut [[f32; 4]; LIGHT_HEADER_ROWS],
    ambient: [f32; 3],
    diffuse: [f32; 3],
    sun_dir: Vec3,
) {
    rows[0] = [ambient[0], ambient[1], ambient[2], 1.0]; // 0 light_ambient (w=character ambient 1)
    rows[1] = [diffuse[0], diffuse[1], diffuse[2], 1.0]; // 1 light_diffuse (w=clamp on)
    rows[2] = [sun_dir.x, sun_dir.y, sun_dir.z, 1.0]; // 2 light_sun (w=dir/SH enable 1.0)
    let sun = sh::prop_probe_coeffs([0.0; 3], &[(-sun_dir, diffuse)]);
    // The sun folds at intensity 1 without ambient: ambient takes the DC lanes unscaled, and the
    // fold's own DC moves to row 17 `.yzw`, where the shader scales it by the intensity.
    for (i, row) in sun.iter().enumerate().take(6) {
        rows[6 + i] = row.to_array(); // 6-8 sh_c10_{r,g,b} · 9-11 sh_c13_{r,g,b}
    }
    rows[6][3] = ambient[0]; // the DC lanes carry ambient alone
    rows[7][3] = ambient[1];
    rows[8][3] = ambient[2];
    rows[12][0] = sun[6].x; // 12 sh_c16 xyz; .w is the receive's
    rows[12][1] = sun[6].y;
    rows[12][2] = sun[6].z;
    // 17 `.yzw`: the sun's SH DC at intensity 1; `.x` (SIDN) is the scene's.
    rows[17][1] = sun[0].w;
    rows[17][2] = sun[1].w;
    rows[17][3] = sun[2].w;
}

/// The reference commits a point light's diffuse raw, `colour × intensity × modelFade`, over-gamut
/// included: its packer stores a peak-normalized byte colour and the peak `max(1, r, g, b)`, and
/// the light setup decodes them back before the GL light is set. Saturation comes from the
/// per-vertex clamp of the summed lighting, never from the commit. Deviation: the round trip's
/// 8-bit quantization is skipped, because it moves a channel by under 0.5 %.
pub fn commit_raw(rgb: [f32; 3]) -> [f32; 3] {
    rgb.map(|c| c.max(0.0))
}

/// Capacity of the point-light table, fixed in the WGSL mirror structs (keep in sync); past it
/// [`build_light_data`] keeps the lights nearest the camera.
pub(super) const MAX_POINT_LIGHTS: usize = 256;

/// Lights are packed only within this camera distance (yd): a light's effect ends at its 48 yd
/// range, a pool past 300 yd is sub-pixel and fogged, and the cap bounds the per-vertex walk.
const POINT_PACK_RADIUS: f32 = 300.0;

/// The rooms a point light belongs to: a WMO's MOLT fixture (the groups whose MOLR names it) or a
/// prop's M2 light (the groups whose MODR names the prop). The reference admits a WMO's props only
/// in frames the portal walk visits their group, so a culled room's torch registers no light;
/// [`build_light_data`] drops the light while its rooms are culled. A newtype, since a bare
/// [`crate::wmo_portal::WmoGroupVis`] would enlist the light in `apply_model_visibility`.
#[derive(Component)]
pub struct LightRooms(pub(crate) crate::wmo_portal::WmoGroupVis);

/// An authored point light (an M2 light, a WMO MOLT omni, a carried torch) as the packed table
/// reads it. Not a Bevy `PointLight`: nothing here reads clustered lights, and Bevy would run its
/// light passes over every one each frame.
#[derive(Component, Clone, Copy, Debug, PartialEq)]
pub struct WorldPointLight {
    /// Linear RGB, hue preserved.
    pub color: [f32; 3],
    /// `4π × authored intensity`, the `PointLight` convention, which the packer's `/(4π)` undoes.
    pub intensity: f32,
    /// The ≤3-nearest selection radius (yd).
    pub range: f32,
}

/// 室外 WMO 夜间窗户玻璃外溢暖光标记：由 WMO 生成阶段从室外 `SIDN` 窗户簇聚类生成，
/// 仅在开启「夜窗透光与立体补光」且开启逐像素点光、并处于黄昏/夜间（`sidn_night > 0`）时接入点光表；
/// 原版复古模式与白天完全跳过（零开销、零改动原版 3 盏顶点光表）。
#[derive(Component, Clone, Copy, Debug, Default)]
pub struct WindowSpillLight;

/// The packed light for this frame, extracted for [`upload_light`].
#[derive(Resource, Clone, Copy, ExtractResource)]
struct WowLightData(LightStd430);

impl Default for WowLightData {
    fn default() -> Self {
        Self(LightStd430 {
            rows: [[0.0; 4]; LIGHT_HEADER_ROWS],
            points: [[0.0; 4]; 2 * MAX_POINT_LIGHTS],
        })
    }
}

/// The persistent storage buffer every material binds, created by [`new_shared_light_buffer`] and
/// extracted to the render world; a `Buffer` clone shares the GPU resource.
#[derive(Resource, Clone, ExtractResource)]
pub struct SharedLightBuffer(pub Buffer);

/// Registers the light pack, the probe publish, their extracts and the render-world uploads.
pub(super) fn register(app: &mut App) {
    app.init_resource::<WowLightData>()
        .init_resource::<super::prop_probes::PropProbeExtract>()
        .add_plugins(ExtractResourcePlugin::<WowLightData>::default())
        .add_plugins(ExtractResourcePlugin::<SharedLightBuffer>::default())
        .add_plugins(ExtractResourcePlugin::<super::prop_probes::PropProbeExtract>::default())
        // After transform propagation: a carried light (a torch in a hand) is a child of a moving
        // joint, so its `GlobalTransform` is this frame's only once `Propagate` has run.
        .add_systems(
            PostUpdate,
            build_light_data
                // The render's lights (`0x4f8ea0`).
                .in_set(crate::schedule::WorldWork::Render)
                .after(bevy::transform::TransformSystems::Propagate)
                .after(super::update_time_lighting),
        )
        // After the spawners (PostUpdate): publish the probe table for extraction on change.
        .add_systems(
            PostUpdate,
            // The render's light probes (`0x4f8ea0`).
            super::prop_probes::publish_prop_probes
                .in_set(crate::schedule::WorldWork::Render)
                // Ahead of the palettes' census, which reports the table it publishes.
                .before(crate::rig_palette::census_rig_palettes),
        );
    // A headless build (no GPU, `backends: None`), as the schedule tests use, has no render app.
    if let Some(render_app) = app.get_sub_app_mut(RenderApp) {
        render_app.add_systems(
            Render,
            (upload_light, super::prop_probes::upload_prop_probes)
                .in_set(RenderSystems::PrepareResources),
        );
    }
}

/// Creates the shared light buffer, sized by [`light_blob_bytes`], from the main-world
/// `RenderDevice`; the assets foundation builds it at startup.
pub fn new_shared_light_buffer(device: &RenderDevice) -> SharedLightBuffer {
    SharedLightBuffer(device.create_buffer(&BufferDescriptor {
        label: Some("wow_shared_light"),
        size: light_blob_bytes(),
        usage: BufferUsages::STORAGE | BufferUsages::COPY_DST,
        mapped_at_creation: false,
    }))
}

/// The shared light buffer's full size: the per-frame blob ([`LIGHT_HEADER_ROWS`] rows and the
/// point table), the interior-prop probe region and the skin-palette regions. Every buffer bound
/// as `wow_light` must be this big: wgpu validates the bound size against `wow_model.wgsl`'s
/// whole layout at each draw.
pub fn light_blob_bytes() -> u64 {
    per_frame_blob_bytes()
        + (7 * MAX_PROP_PROBES * 16) as u64
        + crate::rig_palette::palette_regions_bytes()
}

/// The per-frame prefix's size, which is also the probe region's offset.
pub(super) fn per_frame_blob_bytes() -> u64 {
    std::mem::size_of::<LightStd430>() as u64
}

/// 画质增强每帧平滑态与雷暴闪电状态机（挂载于 `build_light_data` 的 `Local`，零额外 ECS 系统）。
struct EnhFrameState {
    /// 平滑跟踪后的相机海拔高度，用于计算各海拔地图自适应的高度雾基准面。
    smooth_cam_y: Option<f32>,
    /// 平滑跟踪后的角色脚底地面海拔高度，用于雨天贴地流雾基准面（跳跃不剧烈抖动）。
    smooth_ground_y: Option<f32>,
    /// 雨天平滑湿润度（0..1，淋雨约 15 秒湿透，停雨约 28 秒风干）。
    wetness: f32,
    /// 雨天低洼动态积雾（0..1，淋雨约 20 秒渐积，停雨约 45 秒形成“雨后山岚”缓散）。
    rain_mist_accum: f32,
    /// 上一帧所在地图 ID，切图时重置湿润与高度缓存。
    last_map: Option<u32>,
    /// 上一帧相机世界坐标，大跨度瞬移时直接重置高度缓存。
    last_cam: Option<Vec3>,
    /// 雷暴随机源（xorshift32，非零初值）。
    storm_rng: u32,
    /// 距离下一次闪电触发的倒计时（秒）。
    next_flash_in: f32,
    /// 当前闪电已持续的秒数（`< 0.0` 表示当前无活跃闪电）。
    flash_age: f32,
    /// 本次闪电是否为双脉冲（主闪 + 余闪）。
    flash_double: bool,
    /// 本次闪电爆发方向（天穹单位向量）。
    flash_dir: Vec3,
    /// 本次闪电电弧随机种子。
    flash_seed: f32,
    /// 尚未到达的延迟雷声队列：`(剩余延迟秒, 音量强度)`。
    pending_thunder: Vec<(f32, f32)>,
    /// 玩家/坐骑踩草的 3 级历史缓弹足迹槽：`[x, y, z, strength]`（移动后约 0.9s 平滑回正）。
    trample_trail: [[f32; 4]; 3],
    /// 上一次落入历史足迹槽的角色脚底坐标。
    last_trample_anchor: Option<Vec3>,
}

impl Default for EnhFrameState {
    fn default() -> Self {
        Self {
            smooth_cam_y: None,
            smooth_ground_y: None,
            wetness: 0.0,
            rain_mist_accum: 0.0,
            last_map: None,
            last_cam: None,
            storm_rng: 0x6c8e_9cf5,
            next_flash_in: 3.0,
            flash_age: -1.0,
            flash_double: true,
            flash_dir: Vec3::new(0.4, 0.35, -0.84).normalize(),
            flash_seed: 0.0,
            pending_thunder: Vec::new(),
            trample_trail: [[0.0; 4]; 3],
            last_trample_anchor: None,
        }
    }
}

impl EnhFrameState {
    fn next_rand01(&mut self) -> f32 {
        let mut x = self.storm_rng;
        if x == 0 {
            x = 0x6c8e_9cf5;
        }
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        self.storm_rng = x;
        (x & 0x00ff_ffff) as f32 / 16_777_216.0
    }
}

/// 近景逐像素点光源距离上限（码），供片元阶段快速剪枝循环。
const NEAR_POINT_RADIUS_SQ: f32 = 85.0 * 85.0;

/// 将画质增强的只读输入、雷暴视觉输出与每帧平滑态聚合为单一 `SystemParam`，
/// 避免 `build_light_data` 参数总数超过 Bevy 的 16 元组上限。
#[derive(bevy::ecs::system::SystemParam)]
struct EnhInputs<'w, 's> {
    enhance: Option<Res<'w, VisualEnhancement>>,
    weather: Option<Res<'w, WeatherState>>,
    map: Option<Res<'w, CurrentMap>>,
    interior: Option<Res<'w, crate::wmo_portal::CameraInteriorClaim>>,
    eye_liquid: crate::liquid::EyeLiquid<'w>,
    storm: Option<ResMut<'w, StormVisualState>>,
    state: Local<'s, EnhFrameState>,
}

/// Packs the resolved [`WowLighting`], the fog toggle, the farclip and the nearest point lights
/// into the std430 blob.
#[allow(clippy::type_complexity)]
fn build_light_data(
    light: Res<WowLighting>,
    mut enh_in: EnhInputs,
    debug: Res<DebugState>,
    view: Res<ViewDistance>,
    character_ambient: Option<Res<super::CharacterAmbient>>,
    terrain: Option<Res<crate::terrain_stream::TerrainOptions>>,
    quality: Option<Res<ExtShadowQuality>>,
    viewer: Option<Res<Viewer>>,
    cam: Query<&GlobalTransform, With<WorldCamera>>,
    lights_q: Query<(
        &WorldPointLight,
        &GlobalTransform,
        Option<&LightRooms>,
        Option<&WindowSpillLight>,
    )>,
    // The per-frame portal PVS, for the rooms term.
    portals: Query<&crate::wmo_portal::WmoPortalInstance>,
    mut data: ResMut<WowLightData>,
    time: Res<Time>,
    mut last_dump: Local<f64>,
    mut last_rows_dump: Local<f64>,
) {
    let l = &*light;
    let enh = enh_in
        .enhance
        .as_deref()
        .map_or(VisualEnhancement::VANILLA, |e| e.sanitized());
    let terrain = terrain.map_or_else(Default::default, |t| *t);
    let fog_enable = if debug.lighting.disable_fog { 0.0 } else { 1.0 };
    let farclip = view.farclip;
    // River and lake share the non-ocean swatch.
    let (rs, rd, rsa, rda) = l.water_colors(LiquidKind::Still);
    let (os, od, osa, oda) = l.water_colors(LiquidKind::Ocean);

    let (cam_pos, cam_fwd) = cam
        .single()
        .map(|t| (t.translation(), *t.forward()))
        .unwrap_or((Vec3::ZERO, Vec3::NEG_Z));
    let dt = time.delta_secs().clamp(0.0, 0.25);

    // 雷暴多脉冲闪电状态机（仅中大雨或雷暴模式、开启雷暴增强且非确定性截帧时激活）。
    let rain_dens = enh_in
        .weather
        .as_deref()
        .filter(|w| w.kind == WeatherKind::Rain && w.effect_density > 0.05)
        .map_or(0.0, |w| w.effect_density.clamp(0.0, 1.0));
    let storm_boost = enh_in
        .weather
        .as_deref()
        .is_some_and(|w| w.thunderstorm_mode);
    let cam_inside = enh_in.interior.as_deref().is_some_and(|i| i.0.is_some());
    let storm_active = !enh.is_vanilla()
        && enh.thunderstorm > 0.001
        && !crate::dev_state::deterministic_run()
        && (storm_boost || rain_dens > 0.45);

    let (mut flash_intensity, mut bolt_alpha, lightning_dir, bolt_seed) = {
        let enh_state = &mut *enh_in.state;
        // 推进待播雷声倒计时，到点后推入 `StormVisualState::thunder_cues`。
        let mut ready_cues: Vec<f32> = Vec::new();
        enh_state.pending_thunder.retain_mut(|(rem, vol)| {
            *rem -= dt;
            if *rem <= 0.0 {
                ready_cues.push(*vol);
                false
            } else {
                true
            }
        });
        if !ready_cues.is_empty() {
            if let Some(storm_res) = enh_in.storm.as_deref_mut() {
                storm_res.thunder_cues.extend(ready_cues);
            }
        }

        if storm_active {
            if enh_state.flash_age >= 0.0 {
                enh_state.flash_age += dt;
                if enh_state.flash_age > 0.65 {
                    enh_state.flash_age = -1.0;
                }
            } else {
                enh_state.next_flash_in -= dt;
                if enh_state.next_flash_in <= 0.0 {
                    // 按相机前向左右 ±72°、仰角 15°..34° 触发，保证天空电弧与云爆易于入镜。
                    let yaw_off = (enh_state.next_rand01() - 0.5) * 2.50;
                    let base_yaw = cam_fwd.z.atan2(cam_fwd.x);
                    let yaw = base_yaw + yaw_off;
                    let elev = 0.26 + enh_state.next_rand01() * 0.34;
                    let (se, ce) = elev.sin_cos();
                    enh_state.flash_dir = Vec3::new(ce * yaw.cos(), se, ce * yaw.sin()).normalize();
                    enh_state.flash_double = enh_state.next_rand01() > 0.28;
                    enh_state.flash_seed = enh_state.next_rand01() * 100.0;
                    enh_state.flash_age = 0.0;

                    // 物理光声延迟：约 0.45~2.35 秒后传出雷鸣，越近音量越浑厚。
                    let dist_u = enh_state.next_rand01();
                    let delay = 0.45 + dist_u * 1.90;
                    let vol = (1.0 - dist_u * 0.45) * enh.thunderstorm;
                    if enh_state.pending_thunder.len() < 4 {
                        enh_state
                            .pending_thunder
                            .push((delay, vol.clamp(0.35, 1.0)));
                    }

                    // 下一次闪电间隔：雷暴模式 6.5..14.5s，普通大雨 12.0..26.0s。
                    let r = enh_state.next_rand01();
                    enh_state.next_flash_in = if storm_boost {
                        6.5 + r * 8.0
                    } else {
                        12.0 + r * 14.0
                    };
                }
            }
            let (raw_f, raw_b) = if enh_state.flash_age >= 0.0 {
                lightning_envelope(enh_state.flash_age, enh_state.flash_double)
            } else {
                (0.0, 0.0)
            };
            (
                raw_f * enh.thunderstorm,
                raw_b * enh.thunderstorm,
                enh_state.flash_dir,
                enh_state.flash_seed,
            )
        } else {
            enh_state.flash_age = -1.0;
            enh_state.next_flash_in = enh_state.next_flash_in.clamp(1.2, 3.5);
            enh_state.pending_thunder.clear();
            (0.0, 0.0, enh_state.flash_dir, enh_state.flash_seed)
        }
    };
    if cam_inside {
        // 室内削弱闪电照度，避免隔墙刺眼闪白。
        flash_intensity *= 0.12;
        bolt_alpha = 0.0;
    }
    if let Some(storm_res) = enh_in.storm.as_deref_mut() {
        if (storm_res.flash_intensity - flash_intensity).abs() > 1e-4
            || (storm_res.bolt_alpha - bolt_alpha).abs() > 1e-4
            || storm_res.lightning_dir != lightning_dir
            || (storm_res.bolt_seed - bolt_seed).abs() > 1e-4
        {
            storm_res.flash_intensity = flash_intensity;
            storm_res.bolt_alpha = bolt_alpha;
            storm_res.lightning_dir = lightning_dir;
            storm_res.bolt_seed = bolt_seed;
        }
    }

    // 深邃夜晚压暗：仅当开启 `night_darken` 且处于夜间（`sidn_night > 0`）时压低环境光、月光与雾色；
    // 采用渐进深邃曲线（中档保持清晰通透，满档 100% 呈现真正深沉的暗夜质感，同时保留最低轮廓可见度与火把高反差）。
    let nd = (enh.night_darken * l.sidn_night).clamp(0.0, 1.0);
    let nd_deep = nd * (0.65 + 0.35 * nd);
    let (mut eff_ambient, mut eff_diffuse, mut eff_fog_color) = if nd > 0.001 {
        let amb = [
            (l.ambient[0] * (1.0 - 0.78 * nd_deep)).max(0.016),
            (l.ambient[1] * (1.0 - 0.75 * nd_deep)).max(0.018),
            (l.ambient[2] * (1.0 - 0.66 * nd_deep)).max(0.026),
        ];
        let diff = [
            l.diffuse[0] * (1.0 - 0.56 * nd_deep),
            l.diffuse[1] * (1.0 - 0.54 * nd_deep),
            l.diffuse[2] * (1.0 - 0.44 * nd_deep),
        ];
        let fog = [
            (l.fog_color[0] * (1.0 - 0.74 * nd_deep)).max(0.012),
            (l.fog_color[1] * (1.0 - 0.72 * nd_deep)).max(0.015),
            (l.fog_color[2] * (1.0 - 0.64 * nd_deep)).max(0.022),
        ];
        (amb, diff, fog)
    } else {
        (l.ambient, l.diffuse, l.fog_color)
    };
    // 雷暴闪电脉冲：瞬间为室外世界注入克制冷蓝白电光，照亮雨夜建筑、山体与远雾。
    if flash_intensity > 0.001 && !cam_inside {
        let f = flash_intensity;
        eff_ambient = [
            (eff_ambient[0] + 0.22 * f).min(0.95),
            (eff_ambient[1] + 0.27 * f).min(0.97),
            (eff_ambient[2] + 0.36 * f).min(1.0),
        ];
        eff_diffuse = [
            (eff_diffuse[0] + 0.42 * f).min(1.15),
            (eff_diffuse[1] + 0.50 * f).min(1.18),
            (eff_diffuse[2] + 0.64 * f).min(1.22),
        ];
        eff_fog_color = [
            (eff_fog_color[0] + 0.24 * f).min(0.96),
            (eff_fog_color[1] + 0.30 * f).min(0.98),
            (eff_fog_color[2] + 0.40 * f).min(1.0),
        ];
    }

    // Built in a scratch copy and written through `ResMut` only when a row moved: the extract
    // clones this 8.6 KB blob every frame it reads as changed.
    let mut fresh = data.0;
    fresh.rows = [[0.0; 4]; LIGHT_HEADER_ROWS];
    let rows = &mut fresh.rows;
    rows[3] = [l.spec[0], l.spec[1], l.spec[2], 20.0]; // 3 light_spec (w=terrain shininess 20)
                                                       // 4 fog_color (w=enable)
    rows[4] = [
        eff_fog_color[0],
        eff_fog_color[1],
        eff_fog_color[2],
        fog_enable,
    ];
    // 下雪与沙尘暴在开启画质增强或通过画质面板切换时不叠加近距灰白暴风雾幕，保持雪景与沙暴画面通透。
    let weather_kind = enh_in
        .weather
        .as_deref()
        .map_or(WeatherKind::Fine, |w| w.current_kind());
    let weather_forced = enh_in
        .weather
        .as_deref()
        .is_some_and(|w| w.forced_override);
    let is_snow_or_sand = matches!(weather_kind, WeatherKind::Snow | WeatherKind::Sand);
    let suppress_snow_sand_fog = is_snow_or_sand && (!enh.is_vanilla() || weather_forced);
    let (eff_fog_start, eff_fog_end) = if suppress_snow_sand_fog {
        (l.fog_start.max(farclip * 0.48), l.fog_end.max(farclip * 1.02))
    } else {
        (l.fog_start, l.fog_end)
    };
    rows[5] = [eff_fog_start, eff_fog_end, 0.0, farclip]; // 5 fog_params (z below; w=farclip)
    rows[13] = [rs[0], rs[1], rs[2], rsa]; // 13 water river shallow (w=alpha)
    rows[14] = [rd[0], rd[1], rd[2], rda]; // 14 water river deep
    rows[15] = [os[0], os[1], os[2], osa]; // 15 water ocean shallow
    rows[16] = [od[0], od[1], od[2], oda]; // 16 water ocean deep
    rows[17][0] = l.sidn_night;
    // Row 17 `.x` is the SIDN night fraction and `.yzw` the core packer's; 18/19 are the interior
    // fog triple, 19.zw the terrain options, and 12.w mode 5.
    rows[18] = [
        l.wmo_fog_color[0],
        l.wmo_fog_color[1],
        l.wmo_fog_color[2],
        fog_enable,
    ];
    rows[19] = [
        l.wmo_fog_start,
        l.wmo_fog_end,
        if terrain.specular { 1.0 } else { 0.0 }, // 19.z Terrain Highlights
        if terrain.low_mip { 1.0 } else { 0.0 },  // 19.w Terrain Texture Low's half-size maps
    ];
    // Rows 0-2, 6-12.xyz and 17.yzw: the model-light core.
    pack_model_core_rows(rows, eff_ambient, eff_diffuse, l.sun_dir);
    // Row 0 `.w`: the factor on a unit's ambient (`0x7c1968`); off-world blobs keep the 1.
    rows[0][3] = character_ambient.map_or(1.0, |c| c.factor);
    // The point table: lights within [`POINT_PACK_RADIUS`], nearest first past capacity. Dividing
    // by 4π undoes the spawn's premultiply, so the colour is the authored `colour × intensity`,
    // committed raw. Entries past the count stay stale; the count row guards every reader.
    let value = shadow_value(quality.map_or(0, |q| q.0));
    fresh.rows[12][3] = f32::from(value == 3);
    let viewer_copy = viewer.as_deref().copied();
    if value == 1 {
        // The cutoff plane's height: 2 yd above the camera's target, else the camera (`0x79abbf`).
        fresh.rows[5][2] = viewer_copy
            .and_then(|v| v.at)
            .map_or(cam_pos.y, |at| at.y + 2.0);
    }
    let window_spill_gain =
        if enh.window_light > 0.001 && enh.point_light_scale > 0.001 && l.sidn_night > 0.005 {
            (enh.window_light * l.sidn_night).clamp(0.0, 1.0)
        } else {
            0.0
        };
    let mut pts: Vec<(f32, Vec3, f32, [f32; 3], bool)> = lights_q
        .iter()
        .filter(|(_, _, rooms, window_spill)| {
            if window_spill.is_some() && window_spill_gain <= 0.001 {
                return false;
            }
            // A culled room's light registers nothing in the reference ([`LightRooms`]); a light
            // that names no rooms always passes.
            crate::wmo_portal::room_admits(
                rooms.map(|r| &r.0),
                rooms.and_then(|r| portals.get(r.0.instance).ok()),
            )
        })
        .filter_map(|(pl, gt, _, window_spill)| {
            let p = gt.translation();
            let d2 = p.distance_squared(cam_pos);
            let is_window = window_spill.is_some();
            let max_r = if is_window {
                90.0
            } else {
                POINT_PACK_RADIUS
            };
            (d2 < max_r * max_r).then(|| {
                let c = pl.color;
                let spill_mul = if is_window { window_spill_gain } else { 1.0 };
                let s = (pl.intensity / (4.0 * std::f32::consts::PI)) * spill_mul;
                let rgb = commit_raw([c[0] * s, c[1] * s, c[2] * s]);
                (d2, p, pl.range, rgb, is_window)
            })
        })
        .collect();
    pts.sort_by(|a, b| a.0.total_cmp(&b.0));
    pts.truncate(MAX_POINT_LIGHTS);
    fresh.rows[20] = [pts.len() as f32, view.horizon_far(), 0.0, 0.0];
    // The fog curves' exponents, `factor = linear^rate` in every world shader (`0x7ecd80`).
    fresh.rows[20][2] = l.fog_rate;
    fresh.rows[20][3] = l.wmo_fog_rate;

    let time_sec = (time.elapsed_secs_f64() % 3600.0) as f32;
    let pixel_lights_on = enh.point_light_scale > 0.001;
    let point_night_boost = if pixel_lights_on {
        (1.0 + 0.52 * nd_deep) * enh.point_light_scale
    } else {
        1.0
    };
    let window_night_boost = if pixel_lights_on {
        (0.76 + 0.24 * enh.point_light_scale) * (1.0 + 0.14 * nd_deep)
    } else {
        1.0
    };
    let mut near_point_count = 0u32;
    for (i, (d2, p, range, rgb, is_window)) in pts.iter().enumerate() {
        if *d2 <= NEAR_POINT_RADIUS_SQ && near_point_count < 48 {
            near_point_count += 1;
        }
        let mut out_rgb = *rgb;
        if pixel_lights_on {
            // 窗外溢光采用更柔和的室内炉火微呼吸与克制倍率；火把/篝火保留鲜明火焰摇曳与暗夜反差。
            let phase = p.x * 1.7 + p.z * 2.3;
            let scale = if *is_window {
                let soft_flicker = 1.0 + 0.032 * (time_sec * 3.1 + phase).sin();
                window_night_boost * soft_flicker
            } else {
                let warm_fire = out_rgb[0] > out_rgb[2] * 1.25 && out_rgb[0] > 0.25;
                let flicker = if warm_fire {
                    1.0 + 0.055 * (time_sec * 5.1 + phase).sin()
                        + 0.025 * (time_sec * 11.3 + phase * 1.7).sin()
                } else {
                    1.0
                };
                point_night_boost * flicker
            };
            out_rgb = [out_rgb[0] * scale, out_rgb[1] * scale, out_rgb[2] * scale];
        }
        fresh.points[2 * i] = [p.x, p.y, p.z, *range];
        fresh.points[2 * i + 1] = [
            out_rgb[0],
            out_rgb[1],
            out_rgb[2],
            if *is_window { 1.0 } else { 0.0 },
        ];
    }

    // 仅在启用任意画质增强时写入 rows[21..30]，原版复古模式下全 0 且不引入动态时钟，
    // 保证静止帧的脏检测（`data.0 != fresh`）与原版 100% 一致、零多余上传。
    if !enh.is_vanilla() {
        let cur_map = enh_in.map.as_deref().map(|m| m.0);
        let enh_state = &mut *enh_in.state;
        let teleported = enh_state.last_map != cur_map
            || enh_state
                .last_cam
                .is_some_and(|prev| prev.distance_squared(cam_pos) > 60.0 * 60.0);
        if teleported || enh_state.smooth_cam_y.is_none() {
            enh_state.smooth_cam_y = Some(cam_pos.y);
            enh_state.smooth_ground_y = Some(
                viewer_copy
                    .and_then(|v| v.at)
                    .map_or(cam_pos.y - 2.2, |p| p.y),
            );
            if enh_state.last_map != cur_map {
                enh_state.wetness = 0.0;
                enh_state.rain_mist_accum = 0.0;
            }
            if teleported {
                enh_state.trample_trail = [[0.0; 4]; 3];
                enh_state.last_trample_anchor = None;
            }
        } else if let Some(prev_y) = enh_state.smooth_cam_y {
            let alpha = 1.0 - (-dt * 1.5).exp();
            enh_state.smooth_cam_y = Some(prev_y + (cam_pos.y - prev_y) * alpha);
            let raw_g = viewer_copy
                .and_then(|v| v.at)
                .map_or(cam_pos.y - 2.2, |p| p.y);
            let g_alpha = 1.0 - (-dt * 2.5).exp();
            let prev_g = enh_state.smooth_ground_y.unwrap_or(raw_g);
            enh_state.smooth_ground_y = Some(prev_g + (raw_g - prev_g) * g_alpha);
        }
        enh_state.last_map = cur_map;
        enh_state.last_cam = Some(cam_pos);

        let weather_dens = enh_in
            .weather
            .as_deref()
            .map_or(0.0, |w| w.effect_density.clamp(0.0, 1.0));

        if enh.wet_strength > 0.001 {
            let target_wet = (rain_dens * 1.15).min(1.0);
            if target_wet > enh_state.wetness {
                enh_state.wetness = (enh_state.wetness + dt * 0.07).min(target_wet);
            } else {
                enh_state.wetness = (enh_state.wetness - dt * 0.035).max(target_wet);
            }
        } else {
            enh_state.wetness = 0.0;
        }

        // 雨天动态积雾与贴地流雾状态机：仅雨天/雷暴生效（约 3 秒快速起雾便于实时预览）；
        // 切至下雪/沙尘或从画质面板切离雨天时立即清零，不残留多余雾气。
        let rain_active = weather_kind == WeatherKind::Rain && (rain_dens > 0.05 || storm_boost);
        if (enh.height_fog > 0.001 || enh.rain_fog_density > 0.001) && rain_active {
            let target_mist = if storm_boost {
                1.0
            } else {
                (0.62 + 0.48 * rain_dens).clamp(0.0, 1.0)
            };
            if target_mist > enh_state.rain_mist_accum {
                enh_state.rain_mist_accum =
                    (enh_state.rain_mist_accum + dt * 0.35).min(target_mist);
            } else {
                enh_state.rain_mist_accum =
                    (enh_state.rain_mist_accum - dt * 0.15).max(target_mist);
            }
        } else if is_snow_or_sand || weather_forced || (enh.height_fog <= 0.001 && enh.rain_fog_density <= 0.001) {
            enh_state.rain_mist_accum = 0.0;
        } else {
            enh_state.rain_mist_accum = (enh_state.rain_mist_accum - dt * 0.04).max(0.0);
        }
        let rain_mist_eff = if is_snow_or_sand {
            0.0
        } else {
            (enh_state.rain_mist_accum * enh.height_fog).clamp(0.0, 1.0)
        };
        let rain_ground_fog_dens = if rain_active && enh.rain_fog_density > 0.001 {
            (enh_state.rain_mist_accum * enh.rain_fog_density).clamp(0.0, 1.0)
        } else {
            0.0
        };
        let ground_base_y = enh_state
            .smooth_ground_y
            .unwrap_or_else(|| enh_state.smooth_cam_y.unwrap_or(cam_pos.y) - 2.2);
        let rain_ground_fog_h = 1.5 + enh.rain_fog_height * 10.5;

        // 确定当前主天体（白天太阳，夜晚白月）及对应散射/波光色温。
        let sun_up = l.celestial_dir.y > 0.02;
        let cel_dir = if sun_up {
            l.celestial_dir.normalize_or(Vec3::Y)
        } else {
            l.moon_dir_white.normalize_or(Vec3::Y)
        };
        // 黎明/黄昏低空太阳略增雾与暖金散射；暴风雨阴天减弱天体光晕。
        let low_sun = if sun_up {
            (1.0 - (cel_dir.y / 0.35).clamp(0.0, 1.0)) * 0.25
        } else {
            0.0
        };
        let storm_clear = (1.0 - 0.65 * l.storm_bcc).clamp(0.15, 1.0);
        // 下雪与沙尘不叠加增强高度雾；晴天/雨天保留山谷高度雾与雨天山岚。
        let h_density = if is_snow_or_sand {
            0.0
        } else {
            enh.height_fog
                * (0.0055 + 0.0065 * rain_dens + 0.0095 * enh_state.rain_mist_accum)
                * (1.0 + low_sun)
        };
        let h_falloff = 0.042 + 0.024 * enh_state.rain_mist_accum;
        let h_base_y = enh_state.smooth_cam_y.unwrap_or(cam_pos.y) - 14.0;
        let scatter_strength = enh.scatter * if sun_up { 0.42 } else { 0.20 } * storm_clear;
        let atmo_gate = enh.height_fog.max(enh.scatter).max(rain_ground_fog_dens);

        let cel_tint = if sun_up {
            [
                (l.celestial_tint[0] * (1.0 + 0.15 * low_sun)).min(1.15),
                l.celestial_tint[1],
                l.celestial_tint[2] * (1.0 - 0.20 * low_sun),
            ]
        } else {
            [0.62, 0.76, 0.96]
        };

        let sky_dim = 1.0 - 0.72 * nd_deep;
        let sky_hor = [
            (l.sky[4][0] * sky_dim + 0.32 * flash_intensity).min(1.0),
            (l.sky[4][1] * sky_dim + 0.38 * flash_intensity).min(1.0),
            (l.sky[4][2] * sky_dim + 0.48 * flash_intensity).min(1.0),
        ];
        let sky_zen = [
            (0.5 * (l.sky[1][0] + l.sky[2][0]) * sky_dim + 0.28 * flash_intensity).min(1.0),
            (0.5 * (l.sky[1][1] + l.sky[2][1]) * sky_dim + 0.34 * flash_intensity).min(1.0),
            (0.5 * (l.sky[1][2] + l.sky[2][2]) * sky_dim + 0.45 * flash_intensity).min(1.0),
        ];
        let anim_clock = if enh.water > 0.001
            || enh.water_reflection > 0.001
            || enh.height_fog > 0.001
            || enh.rain_fog_density > 0.001
            || enh.window_light > 0.001
            || pixel_lights_on
            || enh.volumetric_clouds > 0.001
            || enh.sky_atmosphere > 0.001
            || enh.thunderstorm > 0.001
            || enh.foliage_wind > 0.001
        {
            time_sec
        } else {
            0.0
        };

        // 水下沉浸重构（Luxvelum "Water Under Water"）：仅清水/海水潜入时激活，排除岩浆与毒液。
        let eye_sub = enh_in.eye_liquid.submersion();
        let (uw_str, uw_surface_y, uw_rgb, uw_eye_depth) = if enh.water > 0.001
            && matches!(
                eye_sub,
                benilla_formats::Submersion::Water | benilla_formats::Submersion::Ocean
            ) {
            let depth = enh_in.eye_liquid.depth().clamp(0.0, 60.0);
            let is_ocean = matches!(eye_sub, benilla_formats::Submersion::Ocean);
            let deep = if is_ocean { od } else { rd };
            let target_tint = if is_ocean {
                [0.04, 0.22, 0.34]
            } else {
                [0.06, 0.28, 0.30]
            };
            let uw_dim = 1.0 - 0.52 * nd;
            let uw_c = [
                ((deep[0] * 0.55 + target_tint[0] * 0.45) * uw_dim + 0.14 * flash_intensity)
                    .clamp(0.015, 0.85),
                ((deep[1] * 0.55 + target_tint[1] * 0.45) * uw_dim + 0.20 * flash_intensity)
                    .clamp(0.045, 0.90),
                ((deep[2] * 0.55 + target_tint[2] * 0.45) * uw_dim + 0.26 * flash_intensity)
                    .clamp(0.065, 0.95),
            ];
            (enh.water, cam_pos.y + depth.max(0.25), uw_c, depth)
        } else {
            (0.0, 0.0, [0.0; 3], 0.0)
        };

        // 有效云层覆盖度：保留原版地区云量基因，雨天自动抬高至阴云密布。
        let eff_cloud_cov = l
            .cloud_density
            .max(l.storm_bcc * 0.85)
            .max(if storm_boost { 0.88 } else { 0.0 })
            .clamp(0.0, 1.0);
        // 室外大地游移云影强度：仅白昼太阳升起且非全阴暴风雨时最立体，夜晚自动柔和淡出。
        let sun_elev_gate = ((l.celestial_dir.y - 0.04) / 0.24).clamp(0.0, 1.0);
        let partial_cloud = (eff_cloud_cov * 1.4).clamp(0.18, 1.0) * (1.0 - 0.55 * l.storm_bcc);
        let cloud_shadow_str = enh.volumetric_clouds * sun_elev_gate * partial_cloud;

        // 活体植被风场与玩家/坐骑踩草缓弹尾迹（零额外 Pass，联动天气强风）。
        let (wind_row, trample_rows) = if enh.foliage_wind > 0.001 {
            // 与云影风向同源并随时间缓慢 ±16° 摆动，营造自然起伏感。
            let wind_ang = 0.55 + 0.28 * (anim_clock * 0.13).sin();
            let (ws, wc) = wind_ang.sin_cos();
            let weather_wind = match weather_kind {
                WeatherKind::Fine => 1.0,
                WeatherKind::Rain => {
                    1.0 + 1.05 * weather_dens + if storm_boost { 0.65 } else { 0.0 }
                }
                WeatherKind::Snow => 1.0 + 0.65 * weather_dens,
                WeatherKind::Sand => 1.0 + 1.45 * weather_dens,
            };
            let wind_str = weather_wind * enh.foliage_wind;
            // 多频自然阵风包络（4~12s 一波扫过草原），暴风时阵风更猛烈。
            let gust = 0.72
                + 0.28 * (0.5 + 0.5 * (anim_clock * 0.43).sin())
                + 0.18 * (0.5 + 0.5 * (anim_clock * 1.07 + 1.3).sin())
                + 0.20 * l.storm_bcc;

            // 先对历史足迹槽做平滑指数回弹（约 0.9s 从压倒恢复直立）。
            let decay = (-dt * 2.45).exp();
            for slot in &mut enh_state.trample_trail {
                slot[3] *= decay;
                if slot[3] < 0.015 {
                    *slot = [0.0; 4];
                }
            }
            let live_trample = if let Some(v) = viewer_copy.filter(|v| v.at.is_some()) {
                let foot = v.at.unwrap();
                let speed_boost = ((v.planar_speed - 3.5) / 10.5).clamp(0.0, 1.0);
                // 站立 0.95 -> 奔跑/坐骑疾驰平滑提升至 1.35（更大拨草范围与压弯深度）。
                let strength = (0.95 + 0.40 * speed_boost) * enh.foliage_wind;
                match enh_state.last_trample_anchor {
                    Some(prev) => {
                        let d_horiz = Vec2::new(foot.x - prev.x, foot.z - prev.z).length();
                        if d_horiz > 18.0 {
                            // 瞬移或跳崖直接重置尾迹，避免留下异地压痕。
                            enh_state.trample_trail = [[0.0; 4]; 3];
                            enh_state.last_trample_anchor = Some(foot);
                        } else if d_horiz >= 1.15 {
                            enh_state.trample_trail[2] = enh_state.trample_trail[1];
                            enh_state.trample_trail[1] = enh_state.trample_trail[0];
                            enh_state.trample_trail[0] = [prev.x, prev.y, prev.z, strength * 0.92];
                            enh_state.last_trample_anchor = Some(foot);
                        }
                    }
                    None => {
                        enh_state.last_trample_anchor = Some(foot);
                    }
                }
                [foot.x, foot.y, foot.z, strength]
            } else {
                enh_state.last_trample_anchor = None;
                [0.0; 4]
            };
            (
                [wc, ws, wind_str, gust],
                [
                    live_trample,
                    enh_state.trample_trail[0],
                    enh_state.trample_trail[1],
                    enh_state.trample_trail[2],
                ],
            )
        } else {
            enh_state.trample_trail = [[0.0; 4]; 3];
            enh_state.last_trample_anchor = None;
            ([0.0; 4], [[0.0; 4]; 4])
        };

        fresh.rows[21] = [
            enh.water,
            atmo_gate,
            enh.point_light_scale,
            enh_state.wetness * enh.wet_strength,
        ];
        fresh.rows[22] = [h_density, h_falloff, h_base_y, scatter_strength];
        fresh.rows[23] = [cel_dir.x, cel_dir.y, cel_dir.z, near_point_count as f32];
        fresh.rows[24] = [sky_hor[0], sky_hor[1], sky_hor[2], enh.water_reflection];
        fresh.rows[25] = [sky_zen[0], sky_zen[1], sky_zen[2], rain_dens];
        fresh.rows[26] = [cel_tint[0], cel_tint[1], cel_tint[2], anim_clock];
        fresh.rows[27] = [
            enh.sky_atmosphere,
            enh.volumetric_clouds,
            flash_intensity,
            eff_cloud_cov,
        ];
        fresh.rows[28] = [
            lightning_dir.x,
            lightning_dir.y,
            lightning_dir.z,
            bolt_alpha,
        ];
        fresh.rows[29] = [
            cloud_shadow_str,
            l.star_alpha,
            l.storm_bcc,
            enh.foliage_wind,
        ];
        fresh.rows[30] = wind_row;
        fresh.rows[31] = trample_rows[0];
        fresh.rows[32] = trample_rows[1];
        fresh.rows[33] = trample_rows[2];
        fresh.rows[34] = trample_rows[3];
        fresh.rows[35] = [rain_mist_eff, enh.window_light, uw_str, uw_surface_y];
        fresh.rows[36] = [uw_rgb[0], uw_rgb[1], uw_rgb[2], uw_eye_depth];
        fresh.rows[37] = [
            rain_ground_fog_dens,
            ground_base_y,
            rain_ground_fog_h,
            nd_deep,
        ];
    } else {
        enh_in.state.wetness = 0.0;
        enh_in.state.rain_mist_accum = 0.0;
        enh_in.state.trample_trail = [[0.0; 4]; 3];
        enh_in.state.last_trample_anchor = None;
    }
    // `WOW_POINTS_DUMP=1` prints the nearest 8 packed lights once a second; `=frame` every frame,
    // which a pool that changes frame to frame needs.
    static POINTS_DUMP: std::sync::OnceLock<Option<std::ffi::OsString>> =
        std::sync::OnceLock::new();
    if let Some(mode) = POINTS_DUMP.get_or_init(|| std::env::var_os("WOW_POINTS_DUMP")) {
        let every = if mode.as_os_str() == "frame" {
            0.0
        } else {
            1.0
        };
        let now = time.elapsed_secs_f64();
        if now - *last_dump >= every {
            *last_dump = now;
            // Candidates for the camera chunk's three slots: the Chebyshev box of `terrain.wgsl`'s
            // `TERRAIN_REACH` (keep in sync), with the 48 yd sphere's count beside it.
            let cell = 533.333_3 / 16.0;
            let half = 32.0 * 533.333_3;
            let snap = |v: f32| (((half + v) / cell).floor() + 0.5) * cell - half;
            let anchor = Vec3::new(snap(cam_pos.x), cam_pos.y, snap(cam_pos.z));
            let (mut boxed, mut sphere) = (0usize, 0usize);
            for (_, p, _, _, _) in &pts {
                let dv = *p - anchor;
                boxed += usize::from(dv.x.abs().max(dv.z.abs()) <= 33.570_166);
                sphere += usize::from(dv.length() <= 48.0);
            }
            eprintln!(
                "[points] {} packed, cam {cam_pos:.1?} — this chunk's candidates: {boxed} (was {sphere} at the 48 yd sphere), 3 slots",
                pts.len()
            );
            for (d2, p, _, rgb, _) in pts.iter().take(8) {
                eprintln!(
                    "  d {:6.2}  at [{:8.2},{:7.2},{:8.2}]  rgb [{:.3},{:.3},{:.3}]",
                    d2.sqrt(),
                    p.x,
                    p.y,
                    p.z,
                    rgb[0],
                    rgb[1],
                    rgb[2]
                );
            }
        }
    }
    // `WOW_LIGHT_DUMP=frame` (or `=1` for once a second) prints every packed header row as raw f32
    // bits, so a change below a printed decimal still shows.
    static LIGHT_DUMP: std::sync::OnceLock<Option<std::ffi::OsString>> = std::sync::OnceLock::new();
    if let Some(mode) = LIGHT_DUMP.get_or_init(|| std::env::var_os("WOW_LIGHT_DUMP")) {
        let every = if mode.as_os_str() == "frame" {
            0.0
        } else {
            1.0
        };
        let now = time.elapsed_secs_f64();
        if now - *last_rows_dump >= every {
            *last_rows_dump = now;
            let hash = data
                .0
                .rows
                .iter()
                .flatten()
                .fold(0xcbf2_9ce4_8422_2325u64, |h, v| {
                    (h ^ u64::from(v.to_bits())).wrapping_mul(0x1000_0000_01b3)
                });
            eprintln!("[light] rows {hash:#018x}");
            for (i, r) in fresh.rows.iter().enumerate() {
                eprintln!(
                    "  {i:2} {:08x} {:08x} {:08x} {:08x}   {:9.5} {:9.5} {:9.5} {:9.5}",
                    r[0].to_bits(),
                    r[1].to_bits(),
                    r[2].to_bits(),
                    r[3].to_bits(),
                    r[0],
                    r[1],
                    r[2],
                    r[3],
                );
            }
        }
    }
    if data.0 != fresh {
        data.0 = fresh;
    }
}

/// Render world, in `PrepareResources`: writes the packed light into the shared buffer before any
/// draw reads it, skipping unchanged frames.
fn upload_light(
    queue: Res<RenderQueue>,
    buffer: Option<Res<SharedLightBuffer>>,
    data: Option<Res<WowLightData>>,
) {
    let (Some(buffer), Some(data)) = (buffer, data) else {
        return;
    };
    if !data.is_changed() && !buffer.is_changed() {
        return;
    }
    queue.write_buffer(&buffer.0, 0, bytemuck::bytes_of(&data.0));
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `wow_model.wgsl`'s exterior doodad and entity lane over the packed rows gives
    /// `E = A + I·D·(4/17)(0.375 + 2μ + 1.875μ²)`: ambient never scales by the intensity I, and
    /// every sun band scales by it once. `eval_sh_lane` mirrors the WGSL line for line, so a swap
    /// in the shader shows only when the two are read side by side.
    #[test]
    fn the_sh_response_lane_matches_the_closed_form_at_every_intensity() {
        // A committed Stormwind pair at minute ≈1185, from the reference's uploaded constants.
        let ambient = [102.0 / 255.0, 97.0 / 255.0, 123.0 / 255.0];
        let diffuse = [255.0 / 255.0, 112.0 / 255.0, 0.0];
        let sun_dir = Vec3::new(0.31, -0.82, 0.48).normalize(); // travel dir; to-light = −this
        let mut rows = [[0.0f32; 4]; LIGHT_HEADER_ROWS];
        pack_model_core_rows(&mut rows, ambient, diffuse, sun_dir);

        /// The SH branch of `wow_model.wgsl`'s exterior lane, verbatim.
        fn eval_sh_lane(rows: &[[f32; 4]; LIGHT_HEADER_ROWS], n: Vec3, intensity: f32) -> [f32; 3] {
            let quad = [n.x * n.y, n.y * n.z, n.z * n.z, n.x * n.z];
            let x2y2 = n.x * n.x - n.y * n.y;
            let dot3 = |r: [f32; 4]| r[0] * n.x + r[1] * n.y + r[2] * n.z;
            let dot4 =
                |r: [f32; 4]| r[0] * quad[0] + r[1] * quad[1] + r[2] * quad[2] + r[3] * quad[3];
            [0usize, 1, 2].map(|ch| {
                // sh_c10_{r,g,b} = rows[6+ch] (.w = ambient) · sh_c13_{r,g,b} = rows[9+ch]
                // sh_c16.xyz = rows[12][ch] · grade.yzw = rows[17][1+ch] (the sun's DC, at I=1)
                rows[6 + ch][3]
                    + rows[17][1 + ch] * intensity
                    + intensity * (dot3(rows[6 + ch]) + dot4(rows[9 + ch]) + rows[12][ch] * x2y2)
            })
        }

        let u = -sun_dir; // toward-light unit
        let f = |mu: f32| (4.0 / 17.0) * (0.375 + 2.0 * mu + 1.875 * mu * mu);
        // A side-on normal (μ = 0) and a mid-back one (μ ≈ −0.53, the lobe's negative dip).
        let side = u.cross(Vec3::Y).normalize();
        let mid_back = (u * -0.5333 + side * (1.0f32 - 0.5333 * 0.5333).sqrt()).normalize();
        for (label, n) in [
            ("facing", u),
            ("away", -u),
            ("side-on", side),
            ("mid-back", mid_back),
        ] {
            for intensity in [0.5f32, 1.0, 2.5] {
                let mu = n.dot(u);
                let got = eval_sh_lane(&rows, n, intensity);
                for ch in 0..3 {
                    let want = ambient[ch] + intensity * diffuse[ch] * f(mu);
                    assert!(
                        (got[ch] - want).abs() < 1e-5,
                        "{label} I={intensity} ch{ch}: got {} want {want}",
                        got[ch]
                    );
                }
            }
        }
        // At μ = 1 the lobe equals the FFP peak `A + D`, by the 16/17 accumulate scale.
        let peak = eval_sh_lane(&rows, u, 1.0);
        for ch in 0..3 {
            let ffp_peak = ambient[ch] + diffuse[ch]; // ambient + D·max(N·L,0) at N·L = 1
            assert!(
                (peak[ch] - ffp_peak).abs() < 1e-5,
                "peak ch{ch}: SH {} vs FFP {}",
                peak[ch],
                ffp_peak
            );
        }
        // The mid-back dip goes below ambient, the reference's SH ringing; clamping per term
        // instead of the sum would erase it.
        let dip = eval_sh_lane(&rows, mid_back, 1.0);
        assert!(
            dip[0] < ambient[0],
            "mid-back should dip below ambient: {} vs {}",
            dip[0],
            ambient[0]
        );
    }

    /// A held torch, authored `(0.467, 0.290, 0.133) × 3.0`, commits its raw product through the
    /// real packer, red 40% past white.
    #[test]
    fn the_torch_commits_the_raw_authored_product() {
        let mut app = App::new();
        app.init_resource::<WowLighting>()
            .init_resource::<crate::dev_state::DebugState>()
            .init_resource::<crate::view::ViewDistance>()
            .init_resource::<WowLightData>()
            .init_resource::<Time>()
            .add_systems(Update, build_light_data);
        app.world_mut()
            .spawn((crate::view::WorldCamera, GlobalTransform::IDENTITY));
        // The authored torch light, through the spawn recipe.
        app.world_mut().spawn((
            crate::terrain_stream::point_light([0.466_666_7, 0.290_196_1, 0.133_333_34], 3.0),
            GlobalTransform::from_translation(Vec3::new(0.0, 1.5, 0.0)),
        ));
        app.update();

        let rows = &app.world().resource::<WowLightData>().0;
        assert_eq!(rows.rows[20][0], 1.0, "the light packed");
        let rgb = rows.points[1];
        // Over-white is kept: saturation is the receiving vertex's clamp, not the commit's.
        assert!(
            (rgb[0] - 1.400_000_1).abs() < 1e-4,
            "red commits raw past white: {rgb:?}"
        );
        assert!(
            (rgb[1] - 0.870_588_3).abs() < 1e-4,
            "green commits raw: {rgb:?}"
        );
        assert!((rgb[2] - 0.4).abs() < 1e-4, "blue commits raw: {rgb:?}");
    }

    /// The packed SH block gives `Model2.bls`'s `clamp01(A + D·I·(3 + 16μ + 15μ²)/34)` at each
    /// intensity rung (2.5 lit, 1.0 mid-band, 0.5 MCSH-shadowed), with ambient in the DC lanes and
    /// the sun's DC on `grade.yzw`.
    #[test]
    fn exterior_lane_reproduces_the_closed_form_at_every_intensity_rung() {
        let ambient = [0.30, 0.32, 0.38];
        let diffuse = [0.85, 0.70, 0.45];
        let sun_dir = Vec3::new(0.3, -0.8, 0.52).normalize(); // travel dir; to-light = −sun_dir
        let mut rows = [[0.0f32; 4]; LIGHT_HEADER_ROWS];
        pack_model_core_rows(&mut rows, ambient, diffuse, sun_dir);
        // The shader's exterior eval over the packed rows, per channel, at intensity `i`.
        let eval = |n: Vec3, i: f32| -> [f32; 3] {
            let quad = [n.x * n.y, n.y * n.z, n.z * n.z, n.x * n.z];
            [0usize, 1, 2].map(|ch| {
                let c10 = rows[6 + ch];
                let c13 = rows[9 + ch];
                let lin = c10[0] * n.x + c10[1] * n.y + c10[2] * n.z;
                let q: f32 = (0..4).map(|k| c13[k] * quad[k]).sum::<f32>()
                    + rows[12][ch] * (n.x * n.x - n.y * n.y);
                (c10[3] + rows[17][1 + ch] * i + i * (lin + q)).clamp(0.0, 1.0)
            })
        };
        let u = -sun_dir; // toward-light
        let side = u.cross(Vec3::Y).normalize();
        for i in [2.5f32, 1.0, 0.5] {
            for (n, mu, who) in [
                (u, 1.0f32, "facing"),
                (-u, -1.0, "away"),
                (side, 0.0, "side"),
            ] {
                let b = (3.0 + 16.0 * mu + 15.0 * mu * mu) / 34.0;
                let got = eval(n, i);
                for ch in 0..3 {
                    let want = (ambient[ch] + diffuse[ch] * i * b).clamp(0.0, 1.0);
                    assert!(
                        (got[ch] - want).abs() < 1e-5,
                        "I={i} {who}: ch{ch} got {} want {want}",
                        got[ch]
                    );
                }
            }
        }
        // Over the back hemisphere the sun term never dips below the closed form's minimum,
        // −0.0373·C·I at μ ≈ −0.53.
        let zero_amb = {
            let mut r = [[0.0f32; 4]; LIGHT_HEADER_ROWS];
            pack_model_core_rows(&mut r, [0.0; 3], diffuse, sun_dir);
            r
        };
        let eval0 = |n: Vec3, i: f32| -> f32 {
            let quad = [n.x * n.y, n.y * n.z, n.z * n.z, n.x * n.z];
            let c10 = zero_amb[6];
            let c13 = zero_amb[9];
            let lin = c10[0] * n.x + c10[1] * n.y + c10[2] * n.z;
            let q: f32 = (0..4).map(|k| c13[k] * quad[k]).sum::<f32>()
                + zero_amb[12][0] * (n.x * n.x - n.y * n.y);
            zero_amb[6][3] + zero_amb[17][1] * i + i * (lin + q)
        };
        for k in 0..=20 {
            let mu = -1.0 + k as f32 / 20.0;
            let n = (u * mu + side * (1.0 - mu * mu).sqrt()).normalize();
            let floor = -0.0374 * diffuse[0] * 2.5;
            assert!(
                eval0(n, 2.5) >= floor,
                "μ={mu}: ringing {} below the closed-form floor {floor}",
                eval0(n, 2.5)
            );
        }
    }

    #[test]
    fn vanilla_mode_leaves_enhancement_rows_zero_and_lighting_untouched() {
        let mut app = App::new();
        app.insert_resource(WowLighting {
            ambient: [0.4, 0.4, 0.5],
            diffuse: [0.8, 0.7, 0.6],
            fog_color: [0.5, 0.6, 0.7],
            sidn_night: 1.0,
            ..Default::default()
        })
        .insert_resource(VisualEnhancement::VANILLA)
        .init_resource::<crate::dev_state::DebugState>()
        .init_resource::<crate::view::ViewDistance>()
        .init_resource::<WowLightData>()
        .init_resource::<Time>()
        .add_systems(Update, build_light_data);
        app.world_mut()
            .spawn((crate::view::WorldCamera, GlobalTransform::IDENTITY));
        app.update();

        let blob = &app.world().resource::<WowLightData>().0;
        assert_eq!(blob.rows[0][0], 0.4);
        assert_eq!(blob.rows[4][0], 0.5);
        for row in 21..LIGHT_HEADER_ROWS {
            assert_eq!(blob.rows[row], [0.0; 4], "vanilla row {row} must be zero");
        }
    }

    #[test]
    fn enhancement_packs_night_darken_near_count_and_wetness() {
        let mut app = App::new();
        app.insert_resource(WowLighting {
            ambient: [0.4, 0.4, 0.4],
            diffuse: [0.6, 0.6, 0.6],
            fog_color: [0.5, 0.5, 0.5],
            sidn_night: 1.0,
            celestial_dir: Vec3::new(0.0, -0.5, 1.0).normalize(),
            moon_dir_white: Vec3::new(0.0, 0.6, 0.8).normalize(),
            ..Default::default()
        })
        .insert_resource(VisualEnhancement::CINEMATIC)
        .insert_resource({
            let mut ws = WeatherState::default();
            ws.kind = WeatherKind::Rain;
            ws.effect_density = 1.0;
            ws
        })
        .init_resource::<crate::dev_state::DebugState>()
        .init_resource::<crate::view::ViewDistance>()
        .init_resource::<WowLightData>()
        .init_resource::<Time>()
        .add_systems(Update, build_light_data);
        app.world_mut()
            .spawn((crate::view::WorldCamera, GlobalTransform::IDENTITY));
        app.world_mut().spawn((
            crate::terrain_stream::point_light([1.0, 0.5, 0.2], 2.0),
            GlobalTransform::from_translation(Vec3::new(10.0, 1.0, 0.0)),
        ));
        app.world_mut().spawn((
            crate::terrain_stream::point_light([1.0, 0.5, 0.2], 2.0),
            GlobalTransform::from_translation(Vec3::new(150.0, 1.0, 0.0)),
        ));
        app.world_mut()
            .resource_mut::<Time>()
            .advance_by(std::time::Duration::from_millis(200));
        app.update();

        let blob = &app.world().resource::<WowLightData>().0;
        assert!(blob.rows[0][0] < 0.30, "night darken should dim ambient");
        assert!(blob.rows[4][0] < 0.40, "night darken should dim fog");
        assert_eq!(blob.rows[21][0], 1.0, "water enabled");
        assert_eq!(blob.rows[21][1], 1.0, "atmosphere gate");
        assert_eq!(blob.rows[21][2], 1.25, "cinematic pixel light scale");
        assert!(blob.rows[21][3] > 0.0, "rain should increase wetness");
        assert_eq!(blob.rows[23][3], 1.0, "only the 10yd light is within 85yd");
        assert_eq!(blob.rows[25][3], 1.0, "rain ripples reflect rain density");
        assert_eq!(blob.rows[29][3], 1.0, "foliage wind enabled in cinematic");
        assert!(blob.rows[30][2] > 1.8, "heavy rain boosts foliage wind");
    }

    #[test]
    fn foliage_wind_packs_wind_and_trample_trail() {
        let mut app = App::new();
        app.insert_resource(WowLighting::default())
            .insert_resource(VisualEnhancement::BALANCED)
            .insert_resource(Viewer {
                at: Some(Vec3::new(10.0, 2.0, 10.0)),
                planar_speed: 7.0,
                ..Default::default()
            })
            .init_resource::<crate::dev_state::DebugState>()
            .init_resource::<crate::view::ViewDistance>()
            .init_resource::<WowLightData>()
            .init_resource::<Time>()
            .add_systems(Update, build_light_data);
        app.world_mut()
            .spawn((crate::view::WorldCamera, GlobalTransform::IDENTITY));

        app.world_mut()
            .resource_mut::<Time>()
            .advance_by(std::time::Duration::from_millis(100));
        app.update();
        let b1 = app.world().resource::<WowLightData>().0;
        assert!((b1.rows[29][3] - VisualEnhancement::BALANCED.foliage_wind).abs() < 1e-5);
        assert!(b1.rows[31][3] > 0.8, "live foot trample active");
        assert_eq!(b1.rows[32][3], 0.0, "no history before moving");

        // Move > 1.15 yd to push previous footstep into the spring-back trail.
        app.world_mut().resource_mut::<Viewer>().at = Some(Vec3::new(12.0, 2.0, 10.0));
        app.world_mut()
            .resource_mut::<Time>()
            .advance_by(std::time::Duration::from_millis(100));
        app.update();
        let b2 = app.world().resource::<WowLightData>().0;
        assert!((b2.rows[31][0] - 12.0).abs() < 1e-4, "live trample moved");
        assert!(
            (b2.rows[32][0] - 10.0).abs() < 1e-4,
            "trail recorded old foot"
        );
        assert!(b2.rows[32][3] > 0.6, "trail starts strong");

        // Wait 1s stationary: trail should smoothly spring back toward zero.
        for _ in 0..10 {
            app.world_mut()
                .resource_mut::<Time>()
                .advance_by(std::time::Duration::from_millis(150));
            app.update();
        }
        let b3 = app.world().resource::<WowLightData>().0;
        assert!(
            b3.rows[32][3] < 0.1,
            "trail decayed smoothly: {}",
            b3.rows[32][3]
        );
    }

    #[test]
    fn phase3_packs_rain_mist_window_spill_and_underwater_caustics() {
        let mut app = App::new();
        app.insert_resource(WowLighting {
            sidn_night: 0.0,
            ..Default::default()
        })
        .insert_resource(VisualEnhancement::CINEMATIC)
        .insert_resource({
            let mut ws = WeatherState::default();
            ws.kind = WeatherKind::Rain;
            ws.effect_density = 1.0;
            ws
        })
        .insert_resource(crate::liquid::Underwater(
            benilla_formats::Submersion::Water,
        ))
        .insert_resource(crate::liquid::SubmergedEye {
            depth: 4.5,
            eye_z: -2.0,
        })
        .init_resource::<crate::dev_state::DebugState>()
        .init_resource::<crate::view::ViewDistance>()
        .init_resource::<WowLightData>()
        .init_resource::<Time>()
        .add_systems(Update, build_light_data);
        app.world_mut().spawn((
            crate::view::WorldCamera,
            GlobalTransform::from_translation(Vec3::new(0.0, 10.0, 0.0)),
        ));
        // 室外窗户溢光：白天必须被跳过，夜晚点亮。
        app.world_mut().spawn((
            crate::terrain_stream::point_light([1.0, 0.72, 0.35], 0.9),
            GlobalTransform::from_translation(Vec3::new(8.0, 12.0, 0.0)),
            WindowSpillLight,
        ));

        app.world_mut()
            .resource_mut::<Time>()
            .advance_by(std::time::Duration::from_millis(200));
        app.update();
        let day = app.world().resource::<WowLightData>().0;
        assert_eq!(day.rows[20][0], 0.0, "window spill light is skipped by day");
        assert!(day.rows[35][0] > 0.0, "rain accumulates low-lying mist");
        assert_eq!(day.rows[35][1], 1.0, "window light strength packed");
        assert_eq!(day.rows[35][2], 1.0, "water submersion enables caustics");
        assert!(
            (day.rows[35][3] - 14.5).abs() < 1e-4,
            "surface_y = cam_y + depth"
        );
        assert!(day.rows[36][2] > 0.05, "underwater tint packed");

        // 切至夜晚且进入岩浆：窗光亮起，但岩浆绝不开启清水焦散。
        app.world_mut().resource_mut::<WowLighting>().sidn_night = 1.0;
        app.world_mut()
            .resource_mut::<crate::liquid::Underwater>()
            .0 = benilla_formats::Submersion::Magma;
        app.world_mut()
            .resource_mut::<Time>()
            .advance_by(std::time::Duration::from_millis(200));
        app.update();
        let night = app.world().resource::<WowLightData>().0;
        assert_eq!(night.rows[20][0], 1.0, "window spill light wakes at night");
        assert_eq!(night.points[1][3], 1.0, "window spill light carries w=1 flag");
        assert_eq!(night.rows[35][2], 0.0, "magma never enables water caustics");
        assert!(night.rows[37][0] > 0.0, "rain enables ground-hugging rain mist");
        assert!(night.rows[37][2] > 6.0, "cinematic rain fog height packed");

        // 切至下雪/沙暴：所有雨雾与增强高度雾必须立即停止清零，且近距暴风雾被推远。
        {
            let mut ws = app.world_mut().resource_mut::<WeatherState>();
            ws.kind = WeatherKind::Snow;
            ws.effect_kind = WeatherKind::Snow;
            ws.effect_density = 1.0;
            ws.forced_override = true;
        }
        app.world_mut()
            .resource_mut::<Time>()
            .advance_by(std::time::Duration::from_millis(50));
        app.update();
        let snow = app.world().resource::<WowLightData>().0;
        assert_eq!(snow.rows[22][0], 0.0, "snow suppresses enhanced height fog");
        assert_eq!(snow.rows[35][0], 0.0, "snow immediately stops valley rain mist");
        assert_eq!(snow.rows[37][0], 0.0, "snow immediately stops ground rain mist");
        assert!(snow.rows[5][0] >= 100.0, "snow pushes back negative storm veil");
    }
}
