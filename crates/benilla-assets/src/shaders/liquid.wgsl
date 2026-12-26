// Liquid shader, one arm per reference liquid renderer:
//   ADT MCLQ river/ocean: `ocean0_s.bls`, the depth swatch on stage 0 and
//     the animated sheet on stage 1; the only arm with a depth ramp.
//   WMO MLIQ water, split on `MOGP.flags & 0x48`: exterior
//     binds `MapObjExtWater0.bls`, interior is fixed-function and unlit.
//   Magma/slime: the sheet is the opaque body.
//
// The ADT combine, `Shaders\Pixel\ocean0_s.bls` (0.25 is the program's own `PARAM`):
//   rgb   = primary·colorTex.rgb + detail.rgb + (secondary + 0.25)·detail.a
//   alpha = colorTex.a
// colorTex is the depth swatch off the zone's `Light.dbc` water bands (IntBand 16/17 river/lake,
// 14/15 ocean), rebuilt every frame; detail is the `lake_a` or
// `ocean_h` frame, near-black RGB and the ripple in alpha, which its authored mips fade with
// distance, so the sampler's mips and anisotropy matter; primary is the lit default white vertex
// (`glColorMaterial`); secondary is the sun sheen.
//
// Culling is off for every kind: all four reference liquid passes disable GL_CULL_FACE. Water
// blends with depth write off; magma and slime are opaque and write depth. Output is raw gamma.

#import bevy_pbr::{
    mesh_functions,
    forward_io::Vertex,
    view_transformations::position_world_to_clip,
    mesh_view_bindings::{view, globals},
}

@group(#{MATERIAL_BIND_GROUP}) @binding(100) var frames: texture_2d_array<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(101) var frames_samp: sampler;

struct LiquidParams {
    // x = fullbright (magma/slime); y = ocean swatch; z = interior fog; w = sun-sheen shininess.
    kind: vec4<f32>,
    // x = renderer (`LiquidPath`): 0 = ADT MCLQ, 1 = WMO exterior, 2 = WMO interior; yzw reserved.
    path: vec4<f32>,
    // y = frame count; z = scroll flag (WMO magma/slime only, liquid nibbles 6/7); w = clock
    // enable (0 on a deterministic run).
    anim: vec4<f32>,
};
@group(#{MATERIAL_BIND_GROUP}) @binding(102) var<uniform> w: LiquidParams;

// 半分辨率水体前场景快照：.rgb = 已解析 gamma 场景色，.a = 线性视线深度（码）；未启用时全 0。
@group(#{MATERIAL_BIND_GROUP}) @binding(103) var scene_snapshot: texture_2d<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(104) var scene_snapshot_samp: sampler;

// The prefix of the shared global light (`lighting::global_light`); it must match row for row.
struct WowLight {
    light_ambient: vec4<f32>,      // 0  rgb = ambient; w = the character ambient (unread)
    light_diffuse: vec4<f32>,      // 1  rgb = sun diffuse; w = clamp flag
    light_sun: vec4<f32>,          // 2  xyz = sun travel direction (to-light = −xyz)
    light_spec: vec4<f32>,         // 3  rgb = row-9 specular colour; w = terrain shininess, unread
    fog_color: vec4<f32>,          // 4  rgb = scene fog (block 1, gamma 0..1); w = enable (>0.5)
    fog_params: vec4<f32>,         // 5  x = start yd; y = end yd; w = the farclip wall
    _sh: array<vec4<f32>, 6>,      // 6-11  model SH coefficients, unread here
    _sh_c16: vec4<f32>,            // 12
    water_river: array<vec4<f32>, 2>, // 13-14 river/lake shallow, deep (IntBand 16/17); w = alpha
    water_ocean: array<vec4<f32>, 2>, // 15-16 ocean shallow, deep (IntBand 14/15); w = alpha
    _grade: vec4<f32>,             // 17
    wmo_fog_color: vec4<f32>,      // 18 rgb = interior fog (block 2); w = enable
    wmo_fog_params: vec4<f32>,     // 19 x = start yd; y = end yd
    point_count: vec4<f32>,        // 20 z = the scene fog's rate, w = the interior fog's
    // 21-36: 移动端画质增强参数（原版模式全 0）。
    enh_flags: vec4<f32>,          // 21 x = 清澈活水, y = 大气强度, z = 逐像素点光, w = 湿润度
    enh_fog: vec4<f32>,            // 22 x = 高度雾密度, y = 衰减 k, z = 基准海拔, w = 天体散射
    enh_celestial: vec4<f32>,      // 23 xyz = 主天体方向, w = 85yd 近景光源数
    enh_sky_horizon: vec4<f32>,    // 24 rgb = 地平线天色, w = 水面写实倒影/折射强度
    enh_sky_zenith: vec4<f32>,     // 25 rgb = 高空天色, w = 降雨涟漪强度
    enh_celestial_tint: vec4<f32>, // 26 rgb = 天体波光/散射色, w = 动画时钟秒
    enh_sky_storm: vec4<f32>,      // 27 x = 大气星空, y = 立体体积云, z = 闪电亮度, w = 云覆盖度
    enh_lightning: vec4<f32>,      // 28 xyz = 闪电爆发方向, w = 电弧可见度
    enh_extra: vec4<f32>,          // 29 x = 云影强度, y = 星空系数, z = storm_bcc, w = 活体植被
    enh_wind: vec4<f32>,           // 30 xy = 风向, z = 风力, w = 阵风脉冲
    enh_trample0: vec4<f32>,       // 31 踩草实时落脚点
    enh_trample1: vec4<f32>,       // 32 踩草尾迹 1
    enh_trample2: vec4<f32>,       // 33 踩草尾迹 2
    enh_trample3: vec4<f32>,       // 34 踩草尾迹 3
    enh_atmo2: vec4<f32>,          // 35 x = 雨天积雾, y = 夜窗立体光影, z = 水下焦散, w = 水面 Y
    enh_underwater: vec4<f32>,     // 36 rgb = 水下深水吸收色, w = 相机入水深度
    enh_rain_fog: vec4<f32>,       // 37 x = 雨天地面雾浓淡, y = 地面基准 Y, z = 雾层高度, w = 深邃夜色
    points: array<vec4<f32>, 512>, // 38+ 动态点光源表（供夜间水面灯光倒影）
};
@group(#{MATERIAL_BIND_GROUP}) @binding(90) var<storage, read> wow_light: WowLight;

struct LiquidVsOut {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) world_position: vec4<f32>,
    @location(1) world_normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) depth: f32,
    // The sun sheen, per vertex and interpolated, as the reference's fixed-function stage does.
    @location(4) secondary_vtx: vec3<f32>,
    // A WMO interior pool's `MOMT.diffColor`, as its reference vertex carries; white elsewhere.
    @location(5) vcolor: vec4<f32>,
    // `MeshTag` bit 30: the room's per-frame interior-fog gate, as in the reference.
    @location(6) @interpolate(flat) room_fog: u32,
}

// Sun sheen (`secondary`): the Blinn highlight `light_spec.rgb · (N·H)^shininess`.
fn sun_sheen(world_normal: vec3<f32>, world_pos: vec3<f32>) -> vec3<f32> {
    let n = normalize(world_normal);
    let to_light = -normalize(wow_light.light_sun.xyz);
    // Local viewer, per vertex: the reference sets `GL_LIGHT_MODEL_LOCAL_VIEWER = 1`.
    let to_view = normalize(view.world_position.xyz - world_pos);
    let half_v = normalize(to_light + to_view);
    let ndoth = max(dot(n, half_v), 0.0);
    return wow_light.light_spec.rgb * pow(ndoth, max(w.kind.w, 1.0));
}

fn anim_time() -> f32 {
    return w.anim.w * globals.time;
}

// The 24 fps flip, 30 frames over 1.25 s, floored to a whole frame.
fn frame_layer() -> i32 {
    return i32(floor(anim_time() * 24.0) % max(w.anim.y, 1.0));
}

fn apply_scroll(uv: vec2<f32>) -> vec2<f32> {
    return vec2<f32>(uv.x, uv.y + w.anim.z * fract(anim_time() / 10.0));
}

// The reference's fog curve (every world vertex program, `0x7ecd80`): the linear factor
// `(end - z) / (end - start)` clamped to [0, 1], raised to the rate (row 20; 0 reads as 1).
fn fog_curve(span: vec2<f32>, rate: f32, eye_z: f32) -> f32 {
    let linear = clamp((span.y - eye_z) / max(span.y - span.x, 0.001), 0.0, 1.0);
    let r = select(1.0, rate, rate > 0.0);
    return select(pow(linear, r), linear, r == 1.0);
}

fn liquid_mist_hash(p: vec2<f32>) -> f32 {
    var p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + vec3<f32>(33.33));
    return fract((p3.x + p3.y) * p3.z);
}

fn liquid_mist_noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(liquid_mist_hash(i), liquid_mist_hash(i + vec2<f32>(1.0, 0.0)), u.x),
        mix(liquid_mist_hash(i + vec2<f32>(0.0, 1.0)), liquid_mist_hash(i + vec2<f32>(1.0, 1.0)), u.x),
        u.y,
    );
}

// 计算当前片元的大气雾颜色与可见度系数（`vec4(fog_rgb, factor)`；`factor == 1` 表示无雾）。
fn eval_fog(world_pos: vec3<f32>, room_fog: u32) -> vec4<f32> {
    var fog_color = wow_light.fog_color;
    var fog_span = wow_light.fog_params.xy;
    var fog_rate = wow_light.point_count.z;
    let is_interior_fog = w.kind.z > 0.5 && room_fog != 0u;
    if (is_interior_fog) {
        fog_color = wow_light.wmo_fog_color;
        fog_span = wow_light.wmo_fog_params.xy;
        fog_rate = wow_light.point_count.w;
    }
    if (w.kind.z > 0.5) {
        fog_rate = 1.0;
    }
    if (fog_color.w <= 0.5) {
        return vec4<f32>(fog_color.xyz, 1.0);
    }
    let eye_z = -(view.view_from_world * vec4<f32>(world_pos, 1.0)).z;
    var factor = fog_curve(fog_span, fog_rate, eye_z);
    var out_fog_rgb = fog_color.xyz;
    // 大气增强：室外水面叠加独立的解析指数高度雾、天体前向散射与雨天贴地流雾。
    if ((wow_light.enh_flags.y > 0.001 || wow_light.enh_rain_fog.x > 0.001) && !is_interior_fog) {
        let to_pos = world_pos - view.world_position.xyz;
        let dist = length(to_pos);
        if (wow_light.enh_fog.x > 0.00001) {
            let h_falloff = wow_light.enh_fog.y;
            let h0 = clamp(view.world_position.y - wow_light.enh_fog.z, -40.0, 120.0);
            let kd = h_falloff * to_pos.y;
            let base_exp = exp(-h_falloff * h0);
            let safe_kd = select(kd, 1.0, abs(kd) < 1e-3);
            let height_int = select(
                base_exp * (1.0 - exp(-clamp(kd, -20.0, 20.0))) / safe_kd,
                base_exp,
                abs(kd) < 1e-3,
            );
            let near_gate = smoothstep(18.0, 65.0, dist);
            let h_fog = clamp(1.0 - exp(-wow_light.enh_fog.x * dist * height_int), 0.0, 0.68) * near_gate;
            factor = factor * (1.0 - h_fog);
        }
        if (wow_light.enh_fog.w > 0.001) {
            let v_dir = to_pos / max(dist, 1e-4);
            let cos_t = max(dot(v_dir, wow_light.enh_celestial.xyz), 0.0);
            let mie = pow(cos_t, 6.0) * wow_light.enh_fog.w;
            out_fog_rgb = mix(out_fog_rgb, wow_light.enh_celestial_tint.rgb, clamp(mie, 0.0, 0.55));
        }
        let g_dens = wow_light.enh_rain_fog.x;
        if (g_dens > 0.001) {
            let g_base = wow_light.enh_rain_fog.y;
            let g_h = max(wow_light.enh_rain_fog.z, 1.2);
            let y_cam = view.world_position.y - g_base;
            let y_px = world_pos.y - g_base;
            let k = 1.65 / g_h;
            let h_cam = max(y_cam, -2.0);
            let kd_g = k * (y_px - h_cam);
            let base_e = exp(-k * max(h_cam, 0.0));
            let safe_kdg = select(kd_g, 1.0, abs(kd_g) < 1e-3);
            let slab_int = select(
                base_e * (1.0 - exp(-clamp(kd_g, -18.0, 18.0))) / safe_kdg,
                base_e,
                abs(kd_g) < 1e-3,
            );
            let top_fade = 1.0 - smoothstep(g_h * 0.45, g_h * 1.55, max(y_px, 0.0));
            let ft = wow_light.enh_celestial_tint.w;
            let wdir = select(vec2<f32>(0.85, 0.52), wow_light.enh_wind.xy, length(wow_light.enh_wind.xy) > 0.1);
            let wperp = vec2<f32>(-wdir.y, wdir.x);
            let mp1 = world_pos.xz * 0.055 - wdir * (ft * 0.42);
            let mp2 = world_pos.xz * 0.125 - (wdir * 0.72 + wperp * 0.35) * (ft * 0.68) + vec2<f32>(11.7, 5.3);
            let wisp = liquid_mist_noise(mp1) * 0.58 + liquid_mist_noise(mp2) * 0.42;
            let wisp_mod = mix(0.42, 1.48, smoothstep(0.18, 0.85, wisp));
            let near_g = smoothstep(2.2, 16.0, dist);
            let sigma = (0.018 + 0.068 * g_dens * g_dens) * wisp_mod;
            let g_fog = clamp(1.0 - exp(-sigma * dist * clamp(slab_int, 0.0, 1.65)), 0.0, 0.76 * g_dens)
                * near_g * mix(0.30, 1.0, top_fade);
            if (g_fog > 0.001) {
                let mist_col = mix(out_fog_rgb, wow_light.enh_sky_horizon.rgb * 0.88 + vec3<f32>(0.022, 0.028, 0.038), 0.22);
                let total_vis = factor * (1.0 - g_fog);
                let total_fog_w = max(1.0 - total_vis, 1e-4);
                out_fog_rgb = (out_fog_rgb * ((1.0 - factor) * (1.0 - g_fog)) + mist_col * g_fog) / total_fog_w;
                factor = total_vis;
            }
        }
    }
    return vec4<f32>(out_fog_rgb, factor);
}

fn apply_fog(rgb: vec3<f32>, world_pos: vec3<f32>, room_fog: u32) -> vec3<f32> {
    let fog = eval_fog(world_pos, room_fog);
    return mix(fog.rgb, rgb, fog.w);
}

// ── 写实清澈活水核心算法 ────────────────────────────────────────────────────────────────────

// 单层交错网格雨滴扩散涟漪斜率。
fn rain_ripple_slope(p: vec2<f32>, t: f32, scale: f32, speed: f32, seed_offset: vec2<f32>) -> vec2<f32> {
    let cell_uv = p * scale + seed_offset;
    let id = floor(cell_uv);
    let f = fract(cell_uv) - vec2<f32>(0.5);
    let h = fract(sin(dot(id, vec2<f32>(127.1, 311.7))) * 43758.5453);
    let cycle = fract(t * speed + h);
    let rad = cycle * 0.46;
    let dist_c = length(f);
    let ring = dist_c - rad;
    let pulse = exp(-ring * ring * 105.0) * (1.0 - cycle);
    let dir = f / max(dist_c, 1e-3);
    return dir * (ring * 13.5 * pulse);
}

// 6 层多尺度写实波纹法线：大涌浪（2 层）+ 中风浪（2 层）+ 丝绸毛细细纹（2 层）+ 降雨涟漪。
// 各频率按距离分级平滑衰减，避免手机屏幕远距摩尔纹闪烁。
fn realistic_water_normal(
    world_pos: vec3<f32>,
    t: f32,
    rain: f32,
    eye_z: f32,
    detail_a: f32,
    is_ocean: bool,
) -> vec3<f32> {
    let p = world_pos.xz;
    let speed = 1.0 + 0.50 * rain;
    let amp_boost = (1.0 + 0.30 * rain) * select(1.0, 1.28, is_ocean);

    // 1. 大尺度缓慢涌浪（12~18 码）：赋予活水呼吸感并柔和弯折对岸倒影。
    let d1 = vec2<f32>(0.88, 0.47);
    let d2 = vec2<f32>(-0.39, 0.92);
    let ph1 = dot(p, d1) * 0.34 + t * 0.95 * speed;
    let ph2 = dot(p, d2) * 0.52 + t * 1.25 * speed;
    let macro_fade = clamp(1.0 - eye_z / 360.0, 0.12, 1.0);
    var slope = vec2<f32>(0.0);
    slope += d1 * (cos(ph1 + 0.25 * sin(ph1)) * 0.022) * macro_fade;
    slope += d2 * (cos(ph2 + 0.25 * sin(ph2)) * 0.017) * macro_fade;

    // 2. 中尺度风推交错波（2.8~4.6 码）：表现微风拂过湖面的推进波澜。
    let d3 = vec2<f32>(0.62, -0.78);
    let d4 = vec2<f32>(-0.84, -0.54);
    let ph3 = dot(p, d3) * 1.25 + t * 1.75 * speed;
    let ph4 = dot(p, d4) * 1.92 + t * 2.15 * speed;
    let mid_fade = 1.0 - smoothstep(45.0, 210.0, eye_z);
    slope += d3 * (cos(ph3 + 0.32 * sin(ph3)) * 0.024) * mid_fade;
    slope += d4 * (cos(ph4 + 0.30 * sin(ph4)) * 0.019) * mid_fade;

    // 3. 高频丝绸/鳞片级毛细微浪（0.7~1.4 码）：把黄昏晚霞切碎成水平闪烁丝绸光带。
    let d5 = vec2<f32>(0.29, 0.96);
    let d6 = vec2<f32>(-0.74, 0.67);
    let warp = sin(p.x * 0.65 - p.y * 0.48 + t * 0.85) * 0.85;
    let ph5 = dot(p, d5) * 3.85 + warp + t * 2.80 * speed;
    let ph6 = dot(p, d6) * 5.90 - warp * 0.7 + t * 3.45 * speed;
    let cap_fade = 1.0 - smoothstep(18.0, 110.0, eye_z);
    slope += d5 * (cos(ph5) * 0.028) * cap_fade;
    slope += d6 * (cos(ph6) * 0.021) * cap_fade;

    // 仅借用原版流向帧极微弱的扰动（不显示 2004 白色卡通线条），使急流/海浪保留流向特征。
    slope += vec2<f32>(detail_a - 0.5, 0.5 - detail_a) * (0.022 * cap_fade);
    slope *= amp_boost;

    // 4. 双网格降雨涟漪（近距 42 码内）。
    if (rain > 0.02 && eye_z < 42.0) {
        let rain_fade = (1.0 - smoothstep(24.0, 42.0, eye_z)) * rain;
        let r1 = rain_ripple_slope(p, t, 0.62, 1.15, vec2<f32>(0.0, 0.0));
        let r2 = rain_ripple_slope(p, t, 0.83, 1.38, vec2<f32>(17.3, 9.1));
        slope += (r1 + r2 * 0.75) * rain_fade;
    }

    return normalize(vec3<f32>(-slope.x, 1.0, -slope.y));
}

// 浅水阳光焦散（双波干涉柔和光网，仅白昼浅水近景可见）。
fn shallow_caustics(xz: vec2<f32>, t: f32) -> f32 {
    let p1 = xz * 1.15 + vec2<f32>(t * 0.42, -t * 0.28);
    let p2 = vec2<f32>(xz.x * 0.82 - xz.y * 0.94, xz.x * 0.94 + xz.y * 0.82) * 1.48
        + vec2<f32>(-t * 0.35, t * 0.46);
    let w1 = abs(sin(p1.x + sin(p1.y * 1.3)) + cos(p1.y - cos(p1.x * 1.2)));
    let w2 = abs(sin(p2.x - cos(p2.y * 1.1)) + cos(p2.y + sin(p2.x * 1.3)));
    let ridge = clamp(1.0 - min(w1, w2) * 0.65, 0.0, 1.0);
    return pow(ridge, 3.2);
}

fn refl_cloud_hash(p: vec2<f32>) -> f32 {
    var p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + vec3<f32>(33.33));
    return fract((p3.x + p3.y) * p3.z);
}

fn refl_cloud_noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(refl_cloud_hash(i), refl_cloud_hash(i + vec2<f32>(1.0, 0.0)), u.x),
        mix(refl_cloud_hash(i + vec2<f32>(0.0, 1.0)), refl_cloud_hash(i + vec2<f32>(1.0, 1.0)), u.x),
        u.y,
    );
}

// 写实四段式天空 + 晚霞方位辉光 + 省电程序化流云倒影 + 雷暴闪电倒影（SSR 越界或省电模式使用）。
fn sample_sky_reflection(R: vec3<f32>) -> vec3<f32> {
    let elev = clamp(R.y, 0.0, 1.0);
    let hor = wow_light.enh_sky_horizon.rgb;
    let zen = wow_light.enh_sky_zenith.rgb;
    let fog_c = wow_light.fog_color.rgb;
    // 低掠角略带岸影沉稳基调，避免水面远处发白发灰；抬高视角过渡到晚霞地平线与天顶。
    let bank_shadow = fog_c * 0.74;
    let low_band = mix(bank_shadow, hor, smoothstep(0.0, 0.16, elev));
    var sky = mix(low_band, zen, smoothstep(0.10, 0.72, elev));

    // 面向低空夕阳/朝阳时，在地平线附近叠加细腻暖粉/金橙晚霞反射光带。
    if (wow_light.enh_celestial.y > 0.01) {
        let cel_dir = normalize(wow_light.enh_celestial.xyz);
        let cos_sun = max(dot(normalize(R), cel_dir), 0.0);
        let low_sun = 1.0 - smoothstep(0.04, 0.48, cel_dir.y);
        let warm_band = pow(cos_sun, 5.0) * (0.28 + 0.45 * low_sun) * (1.0 - smoothstep(0.18, 0.65, elev));
        let r_h = vec2<f32>(R.x, R.z);
        let c_h = vec2<f32>(cel_dir.x, cel_dir.z);
        let r_hl = length(r_h);
        let c_hl = length(c_h);
        let horiz_cos = select(
            0.0,
            max(dot(r_h, c_h) / max(r_hl * c_hl, 1e-4), 0.0),
            r_hl > 1e-3 && c_hl > 1e-3,
        );
        let broad_glow = pow(horiz_cos, 3.0)
            * 0.18 * low_sun * (1.0 - smoothstep(0.05, 0.40, elev));
        sky += wow_light.enh_celestial_tint.rgb * (warm_band + broad_glow);
    }

    // 省电模式程序化流云倒影（与天空立体云同向同频，零快照也有流动云影）。
    let vol_c = wow_light.enh_sky_storm.y;
    if (vol_c > 0.001 && elev > 0.03) {
        let t = wow_light.enh_celestial_tint.w;
        let cov = wow_light.enh_sky_storm.w;
        let p = R.xz / (elev + 0.14) * 0.75 + vec2<f32>(0.011, 0.0068) * t;
        let cn = refl_cloud_noise(p) * 0.66
            + refl_cloud_noise(p * 2.15 + vec2<f32>(17.3, 9.2)) * 0.34;
        let thr = mix(0.68, 0.28, clamp(cov, 0.0, 1.0));
        let cmask = smoothstep(thr, thr + 0.25, cn) * smoothstep(0.03, 0.20, elev) * vol_c;
        let cloud_col = mix(hor * 1.05, wow_light.enh_celestial_tint.rgb, 0.28);
        sky = mix(sky, cloud_col, cmask * 0.62);
    }

    // 雷暴闪电脉冲的水面倒影闪白。
    let flash = wow_light.enh_sky_storm.z;
    if (flash > 0.001) {
        let f_cos = max(dot(normalize(R), normalize(wow_light.enh_lightning.xyz)), 0.0);
        sky += vec3<f32>(0.72, 0.85, 1.0) * (flash * (0.24 + 0.76 * pow(f_cos, 3.5)) * 0.65);
    }

    return clamp(sky, vec3<f32>(0.0), vec3<f32>(1.20));
}

// 逐像素交错梯度噪声（将 14 步 SSR 步进转化为自然水纹颗粒，消除阶梯断层）。
fn interleaved_gradient_noise(px: vec2<f32>) -> f32 {
    return fract(52.9829189 * fract(dot(px, vec2<f32>(0.06711056, 0.00583715))));
}

// 移动端轻量 14 步屏幕空间反射（SSR）+ 2 步二分细化：
// 返回 `vec4(ssr_rgb, confidence)`；自动剔除水面前方前景草石误倒影，并在屏幕边缘柔和羽化。
fn trace_water_ssr(
    world_pos: vec3<f32>,
    R: vec3<f32>,
    water_eye_z: f32,
    frag_xy: vec2<f32>,
) -> vec4<f32> {
    let start_world = world_pos + vec3<f32>(0.0, 0.10, 0.0);
    let v_start = (view.view_from_world * vec4<f32>(start_world, 1.0)).xyz;
    let v_dir = normalize((view.view_from_world * vec4<f32>(R, 0.0)).xyz);

    // 限制指向镜头近裁剪面方向的射线长度，避免除零或穿透相机。
    var max_dist = clamp(water_eye_z * 2.5, 55.0, 240.0);
    if (v_dir.z > 0.001) {
        let to_near = max((-v_start.z - 0.40) / v_dir.z, 0.0);
        max_dist = min(max_dist, to_near);
    }
    if (max_dist < 1.5) {
        return vec4<f32>(0.0);
    }

    let jitter = 0.35 + 0.65 * interleaved_gradient_noise(frag_xy);
    var prev_frac = 0.0;
    var hit = false;
    var hit_uv = vec2<f32>(0.5);
    var hit_rgb = vec3<f32>(0.0);
    var last_sky_valid = false;
    var last_sky_uv = vec2<f32>(0.5);
    var last_sky_rgb = vec3<f32>(0.0);

    for (var step_i = 0u; step_i < 14u; step_i = step_i + 1u) {
        let u = (f32(step_i) + jitter) / 14.0;
        let frac = u * u;
        let v_pos = v_start + v_dir * (max_dist * frac);
        let ray_z = -v_pos.z;
        if (ray_z <= 0.25) {
            break;
        }
        let clip = view.clip_from_view * vec4<f32>(v_pos, 1.0);
        if (clip.w <= 0.001) {
            break;
        }
        let ndc = clip.xy / clip.w;
        let uv = vec2<f32>(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
        if (uv.x < 0.002 || uv.x > 0.998 || uv.y < 0.002 || uv.y > 0.998) {
            break;
        }

        let s = textureSampleLevel(scene_snapshot, scene_snapshot_samp, uv, 0.0);
        let scene_z = s.a;
        if (scene_z <= 0.01) {
            prev_frac = frac;
            continue;
        }
        if (scene_z >= 3900.0) {
            last_sky_valid = true;
            last_sky_uv = uv;
            last_sky_rgb = s.rgb;
            prev_frac = frac;
            continue;
        }

        let diff = ray_z - scene_z;
        let max_thick = clamp(ray_z * 0.14, 1.4, 26.0);
        // 关键保护：`scene_z > water_eye_z - 0.35` 拒绝水面前方的草丛/鲜花/角色遮挡误反射到远湖面。
        if (diff > 0.0 && diff < max_thick && scene_z > water_eye_z - 0.35) {
            // 2 步二分细化精准定位对岸石柱、瀑布与小船边界。
            var lo = prev_frac;
            var hi = frac;
            var best_uv = uv;
            var best_rgb = s.rgb;
            for (var r_i = 0u; r_i < 2u; r_i = r_i + 1u) {
                let mid = 0.5 * (lo + hi);
                let vm = v_start + v_dir * (max_dist * mid);
                let rm_z = -vm.z;
                let cm = view.clip_from_view * vec4<f32>(vm, 1.0);
                let nm = cm.xy / max(cm.w, 0.001);
                let uvm = clamp(vec2<f32>(nm.x * 0.5 + 0.5, 0.5 - nm.y * 0.5), vec2<f32>(0.002), vec2<f32>(0.998));
                let sm = textureSampleLevel(scene_snapshot, scene_snapshot_samp, uvm, 0.0);
                let dm = rm_z - sm.a;
                if (sm.a > water_eye_z - 0.35 && sm.a < 3900.0 && dm > 0.0 && dm < max_thick) {
                    hi = mid;
                    best_uv = uvm;
                    best_rgb = sm.rgb;
                } else {
                    lo = mid;
                }
            }
            hit = true;
            hit_uv = best_uv;
            hit_rgb = best_rgb;
            break;
        }
        prev_frac = frac;
    }

    if (hit) {
        let edge_x = smoothstep(0.0, 0.13, min(hit_uv.x, 1.0 - hit_uv.x));
        let edge_top = smoothstep(0.0, 0.16, hit_uv.y);
        let edge_bot = smoothstep(0.0, 0.06, 1.0 - hit_uv.y);
        // 指向镜头的反射射线（镜头背后物体不在屏幕中）平滑衰减。
        let back_fade = 1.0 - smoothstep(0.35, 0.85, v_dir.z);
        let conf = clamp(edge_x * edge_top * edge_bot * back_fade, 0.0, 1.0);
        return vec4<f32>(hit_rgb, conf);
    }

    // 未命中近景实体但射线明确落入已捕获的真实晚霞/云层天穹时，柔和复用真实天色云影。
    if (last_sky_valid) {
        let edge_x = smoothstep(0.0, 0.14, min(last_sky_uv.x, 1.0 - last_sky_uv.x));
        let edge_top = smoothstep(0.0, 0.18, last_sky_uv.y);
        let conf = clamp(edge_x * edge_top * 0.82, 0.0, 0.82);
        return vec4<f32>(last_sky_rgb, conf);
    }

    return vec4<f32>(0.0);
}

// 写实清澈活水主着色（同时输出 RGB 与物理透明 Alpha）：
//   - 有场景快照时：真实像素水深软边 + 水下折射（防越界）+ Beer-Lambert 透射 + 浅水焦散 + 14 步 SSR 实体倒影
//   - 无场景快照时（省电均衡模式）：清澈物理 Alpha + 6 层丝绸细浪 + 四段晚霞反射 + 焦散 + 双瓣 GGX 光带 + 灯火倒影
fn shade_realistic_water(
    vanilla_rgb: vec3<f32>,
    vanilla_alpha: f32,
    shallow_rgb: vec3<f32>,
    deep_rgb: vec3<f32>,
    lit_factor: vec3<f32>,
    world_pos: vec3<f32>,
    frag_xy: vec2<f32>,
    eye_z: f32,
    vtx_depth: f32,
    detail_a: f32,
    is_ocean: bool,
    room_fog: u32,
    water_str: f32,
    refl_str: f32,
) -> vec4<f32> {
    let fog = eval_fog(world_pos, room_fog);
    let vanilla_fogged = mix(fog.rgb, vanilla_rgb, fog.w);

    let to_eye = view.world_position.xyz - world_pos;
    let v_len = max(length(to_eye), 1e-4);
    let V = to_eye / v_len;

    // 潜入水下仰望水面：保持通透清澈的柔和界面，不做刺眼强反射。
    if (V.y <= 0.02) {
        let uw_rgb = mix(vanilla_fogged, mix(fog.rgb, shallow_rgb * lit_factor, fog.w), 0.35 * water_str);
        let uw_alpha = mix(vanilla_alpha, clamp(vanilla_alpha * 0.55, 0.18, 0.65), water_str);
        return vec4<f32>(uw_rgb, uw_alpha);
    }

    let t = wow_light.enh_celestial_tint.w;
    let rain = wow_light.enh_sky_zenith.w;
    let N = realistic_water_normal(world_pos, t, rain, eye_z, detail_a, is_ocean);

    // 读取半分辨率场景快照（仅开启写实倒影时采样，关闭时零纹理读取）。
    let vp_size = max(view.viewport.zw, vec2<f32>(1.0));
    let screen_uv = clamp(
        (frag_xy - view.viewport.xy) / vp_size,
        vec2<f32>(0.001),
        vec2<f32>(0.999),
    );
    var snap_c = vec4<f32>(0.0);
    var has_snap = false;
    if (refl_str > 0.001) {
        snap_c = textureSampleLevel(scene_snapshot, scene_snapshot_samp, screen_uv, 0.0);
        has_snap = snap_c.a > 0.01;
    }

    // 真实水体路径厚度（码）与岸边/半浸岩石柔和消隐系数。
    let vtx_thick = vtx_depth * select(6.5, 18.0, is_ocean);
    let raw_depth = select(vtx_thick, max(snap_c.a - eye_z, 0.0), has_snap);
    let vert_depth = raw_depth * clamp(V.y, 0.22, 1.0);
    let shore_soft = select(
        smoothstep(0.0, select(0.09, 0.05, is_ocean), vtx_depth),
        smoothstep(0.0, 0.46, raw_depth),
        has_snap,
    );

    // 干净的生态水体基色（保留各地区 Light.dbc 色彩基因，去除 2004 白色卡通线污染）。
    let shallow_body = clamp(lit_factor * shallow_rgb * 0.86, vec3<f32>(0.02), vec3<f32>(1.0));
    let deep_body = clamp(lit_factor * deep_rgb * 0.68, vec3<f32>(0.01), vec3<f32>(1.0));
    let body_t = 1.0 - exp(-vert_depth * select(0.42, 0.16, is_ocean));
    let body_color = mix(shallow_body, deep_body, body_t);

    // 物理菲涅尔（水体 IOR = 1.333，F0 ≈ 0.025）：俯视近处极度清澈见底，掠角平滑转为镜面。
    let ndotv = clamp(dot(N, V), 0.0, 1.0);
    let fresnel = 0.025 + 0.975 * pow(1.0 - ndotv, 4.4);

    // 反射方向与天空回退色。
    var R_sky = reflect(-V, N);
    R_sky.y = max(R_sky.y, 0.01);
    let sky_refl = sample_sky_reflection(normalize(R_sky));

    // 叠加真实 14 步屏幕空间实体倒影（对岸石柱、瀑布、小船、峭壁、晚霞云层）。
    var refl_rgb = mix(fog.rgb, sky_refl, fog.w);
    if (has_snap && refl_str > 0.001) {
        let N_ssr = normalize(mix(vec3<f32>(0.0, 1.0, 0.0), N, 0.52));
        var R_ssr = reflect(-V, N_ssr);
        R_ssr.y = max(R_ssr.y, 0.015);
        let ssr = trace_water_ssr(world_pos, normalize(R_ssr), eye_z, frag_xy);
        // 实体倒影已带原场景雾效，仅按极轻比例融入水雾以防远处倒影过锐。
        let ssr_fogged = mix(fog.rgb, ssr.rgb, mix(1.0, fog.w, 0.25));
        refl_rgb = mix(refl_rgb, ssr_fogged, ssr.a * refl_str);
    }

    // 双瓣 GGX 天体丝绸波光（窄尖晶亮闪点 + 宽幅暖粉/金橙水平丝绸光带）。
    var spec_add = vec3<f32>(0.0);
    if (wow_light.enh_celestial.y > 0.02) {
        let L = normalize(wow_light.enh_celestial.xyz);
        let H = normalize(L + V);
        let ndoth = clamp(dot(N, H), 0.0, 1.0);
        let low_sun = 1.0 - smoothstep(0.05, 0.45, L.y);
        let tight = pow(ndoth, 190.0) * (1.15 + 0.35 * low_sun);
        let silk_band = pow(ndoth, 20.0) * (0.16 + 0.20 * low_sun);
        let shimmer = 0.78 + 0.32 * detail_a;
        spec_add += wow_light.enh_celestial_tint.rgb * ((tight + silk_band) * shimmer);
    }

    // 近景火把 / 船头灯笼 / 路灯的水面镜面光柱。
    if (eye_z < 95.0) {
        let near_n = min(u32(wow_light.enh_celestial.w), 20u);
        for (var i = 0u; i < near_n; i = i + 1u) {
            let pos_range = wow_light.points[2u * i];
            if (pos_range.y < world_pos.y - 1.0) {
                continue;
            }
            let to_l = pos_range.xyz - world_pos;
            let d2 = dot(to_l, to_l);
            let max_r = max(pos_range.w * 1.35, 36.0);
            if (d2 >= max_r * max_r) {
                continue;
            }
            let d = sqrt(max(d2, 1e-4));
            let h_l = normalize(to_l / d + V);
            let ndoth_l = clamp(dot(N, h_l), 0.0, 1.0);
            let spec_l = pow(ndoth_l, 72.0) * 0.65 + pow(ndoth_l, 16.0) * 0.16;
            let win = max(1.0 - d2 / (max_r * max_r), 0.0);
            let l_data = wow_light.points[2u * i + 1u];
            let kind_mul = select(1.0, 0.36, l_data.w > 0.5);
            spec_add += l_data.rgb * (spec_l * win * win * kind_mul);
        }
    }
    spec_add *= fog.w;

    // 浅水阳光焦散微光（清澈见底浅滩特有细节）。
    var caustic_add = vec3<f32>(0.0);
    if (wow_light.enh_celestial.y > 0.04 && eye_z < 55.0 && raw_depth < 5.0) {
        let c_env = smoothstep(0.08, 0.55, raw_depth)
            * (1.0 - smoothstep(1.8, 5.0, raw_depth))
            * (1.0 - smoothstep(28.0, 55.0, eye_z))
            * clamp(wow_light.enh_celestial.y * 2.2, 0.0, 1.0);
        let c_val = shallow_caustics(world_pos.xz, t);
        caustic_add = wow_light.enh_celestial_tint.rgb * (c_val * c_env * 0.24 * fog.w);
    }

    // 仅大海浅岸保留极克制的轻柔海浪沫（静湖/河流彻底去掉死板白色描边）。
    var surf_foam = 0.0;
    if (is_ocean && raw_depth < 1.2 && eye_z < 110.0) {
        let shore = 1.0 - smoothstep(0.0, 1.2, raw_depth);
        let wave_line = 0.5 + 0.5 * sin(t * 1.9 - raw_depth * 5.0 + world_pos.x * 0.28 + world_pos.z * 0.28);
        surf_foam = shore * wave_line * (0.20 + 0.35 * detail_a) * (1.0 - smoothstep(55.0, 110.0, eye_z)) * 0.32;
    }

    let eff_mix = clamp(max(water_str, refl_str * 0.70), 0.0, 1.0);
    let body_fogged = mix(fog.rgb, body_color, fog.w);

    if (has_snap && refl_str > 0.001) {
        // ── 完整写实路径：真实水下折射 + Beer-Lambert 吸收 + 实体倒影 + 像素软边 ──
        let refr_amp = clamp(raw_depth * 0.26, 0.0, 1.0)
            * (1.0 - smoothstep(18.0, 90.0, eye_z))
            * (0.016 * refl_str);
        let refr_uv = clamp(screen_uv + N.xz * refr_amp, vec2<f32>(0.002), vec2<f32>(0.998));
        let snap_r = textureSampleLevel(scene_snapshot, scene_snapshot_samp, refr_uv, 0.0);
        // 防越界深度校验：若偏移采样落到水面之上的巨石/草丛/人物，则回退中心像素，绝无假轮廓鬼影。
        let use_refr = snap_r.a > eye_z + 0.02;
        let refr_rgb = select(snap_c.rgb, snap_r.rgb, use_refr);

        // Beer-Lambert 物理分通道吸收（红光最快、绿光其次、蓝光最远）：近岸 90%+ 清澈见底！
        let ext_k = select(vec3<f32>(0.36, 0.23, 0.18), vec3<f32>(0.24, 0.15, 0.11), is_ocean);
        let transmit = exp(-raw_depth * ext_k);
        let underwater = refr_rgb * transmit + body_fogged * (vec3<f32>(1.0) - transmit) + caustic_add * transmit;

        let shallow_fres = mix(0.20, 1.0, smoothstep(0.0, 0.72, raw_depth));
        let refl_w = clamp(fresnel * shallow_fres * mix(0.82, 0.96, refl_str), 0.02, 0.94);
        var real_rgb = mix(underwater, refl_rgb, refl_w) + spec_add * shore_soft;
        if (surf_foam > 0.001) {
            let foam_col = mix(fog.rgb, clamp(lit_factor * 0.95, vec3<f32>(0.2), vec3<f32>(1.0)), fog.w);
            real_rgb = mix(real_rgb, foam_col, surf_foam);
        }
        real_rgb = clamp(real_rgb, vec3<f32>(0.0), vec3<f32>(1.0));
        let real_alpha = shore_soft;
        return vec4<f32>(
            mix(vanilla_fogged, real_rgb, eff_mix),
            mix(vanilla_alpha, real_alpha, eff_mix),
        );
    }

    // ── 零额外 Pass 清澈活水路径（均衡增强 / 省电模式）──
    // 物理透射透明：近岸俯视通透见底（Alpha 仅 0.08~0.25），深水与低掠角自然转为丝绸镜面。
    let body_opacity = 1.0 - exp(-raw_depth * select(0.28, 0.15, is_ocean));
    let shallow_fres = mix(0.28, 1.0, smoothstep(0.0, 1.0, raw_depth));
    let refl_w = clamp(fresnel * shallow_fres * 0.92, 0.04, 0.92);
    let clear_alpha = clamp(max(body_opacity * 0.74, refl_w * 0.90) * shore_soft, 0.0, 0.94);

    let spec_boost = 1.0 / max(clear_alpha, 0.36);
    var clear_rgb = mix(body_fogged + caustic_add * 0.55, refl_rgb, refl_w) + spec_add * min(spec_boost, 2.2);
    if (surf_foam > 0.001) {
        let foam_col = mix(fog.rgb, clamp(lit_factor * 0.95, vec3<f32>(0.2), vec3<f32>(1.0)), fog.w);
        clear_rgb = mix(clear_rgb, foam_col, surf_foam);
    }
    clear_rgb = clamp(clear_rgb, vec3<f32>(0.0), vec3<f32>(1.0));

    return vec4<f32>(
        mix(vanilla_fogged, clear_rgb, eff_mix),
        mix(vanilla_alpha, clear_alpha, eff_mix),
    );
}

@vertex
fn vertex(in: Vertex) -> LiquidVsOut {
    var out: LiquidVsOut;
    let world_from_local = mesh_functions::get_world_from_local(in.instance_index);
    out.world_position =
        mesh_functions::mesh_position_local_to_world(world_from_local, vec4<f32>(in.position, 1.0));
    out.clip_position = position_world_to_clip(out.world_position.xyz);
    out.world_normal = mesh_functions::mesh_normal_local_to_world(in.normal, in.instance_index);
    out.uv = in.uv;
#ifdef VERTEX_COLORS
    out.vcolor = in.color;
#else
    out.vcolor = vec4<f32>(1.0);
#endif
    // Depth coordinate V (0..1) in UV1.x: the swatch row on ADT water, the alpha ramp on WMO.
    out.depth = in.uv_b.x;
    out.secondary_vtx = sun_sheen(out.world_normal, out.world_position.xyz);
    // ADT surfaces carry no `MeshTag`, so they take the scene fog.
    out.room_fog = mesh_functions::get_tag(in.instance_index) & 0x40000000u;
    return out;
}

// ── The ADT depth swatch ─────────────────────────────────────────────────────────────────────
fn swatch_row(shallow: vec4<f32>, deep: vec4<f32>, i: f32, ocean: bool) -> vec4<f32> {
    let c0 = vec4<f32>(round(shallow.rgb * 255.0), floor(shallow.w * 255.0));
    let c1 = vec4<f32>(round(deep.rgb * 255.0), floor(deep.w * 255.0));
    let row = c0 + floor(i * (c1 - c0) / 64.0);
    if ocean && i >= 63.0 {
        return vec4<f32>(floor(row.rgb * 0.9), 255.0) / 255.0;
    }
    return row / 255.0;
}

/// The swatch sampled at depth coord `v`, LINEAR across the two rows it falls between.
fn swatch_at(shallow: vec4<f32>, deep: vec4<f32>, v: f32, ocean: bool) -> vec4<f32> {
    let t = clamp(v * 64.0 - 0.5, 0.0, 63.0);
    let i0 = floor(t);
    return mix(
        swatch_row(shallow, deep, i0, ocean),
        swatch_row(shallow, deep, min(i0 + 1.0, 63.0), ocean),
        t - i0,
    );
}

@fragment
fn fragment(in: LiquidVsOut) -> @location(0) vec4<f32> {
    // The far-clip wall, as terrain and models: discard beyond `fog_params.w` (0 disables it).
    let eye_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
    if (wow_light.fog_params.w > 0.0 && eye_z > wow_light.fog_params.w) {
        discard;
    }

    // The animated frame; `view.mip_bias` is the render-scale LOD compensation, 0 at native.
    let detail = textureSampleBias(
        frames,
        frames_samp,
        apply_scroll(in.uv),
        frame_layer(),
        view.mip_bias,
    );

    // Magma/slime: the sheet is the opaque body, unmodulated and unlit, but fogged.
    if (w.kind.x > 0.5) {
        return vec4<f32>(apply_fog(detail.rgb, in.world_position.xyz, in.room_fog), 1.0);
    }

    let depth = clamp(in.depth, 0.0, 1.0);
    var shallow = wow_light.water_river[0];
    var deep = wow_light.water_river[1];
    let is_ocean = w.kind.y > 0.5;
    if (is_ocean) {
        shallow = wow_light.water_ocean[0];
        deep = wow_light.water_ocean[1];
    }

    let water_str = clamp(wow_light.enh_flags.x, 0.0, 1.0);
    let refl_str = clamp(wow_light.enh_sky_horizon.w, 0.0, 1.0);
    let enhance_active = water_str > 0.001 || refl_str > 0.001;

    // ---- The WMO water arms: opacity is the per-vertex authored byte through the zone's linear
    // alpha ramp, carried in `in.depth`.
    let vtx_alpha = mix(shallow.w, deep.w, depth);
    if (w.path.x > 1.5) {
        // ---- WMO interior: fixed-function whatever the CVars.
        let body = clamp(in.vcolor.rgb + detail.rgb, vec3<f32>(0.0), vec3<f32>(1.0));
        return vec4<f32>(
            apply_fog(body, in.world_position.xyz, in.room_fog),
            clamp(vtx_alpha + detail.a, 0.0, 1.0),
        );
    }
    if (w.path.x > 0.5) {
        // ---- WMO exterior: `Shaders\Pixel\MapObjExtWater0.bls` (运河/喷泉等室外 WMO 水面).
        let n_ext = normalize(in.world_normal);
        let to_light_ext = -normalize(wow_light.light_sun.xyz);
        let lit_ext = clamp(
            wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb
                * max(dot(n_ext, to_light_ext), 0.0),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        );
        let rgb_ext = lit_ext * deep.rgb + detail.rgb + in.secondary_vtx * detail.a;
        if (enhance_active) {
            return shade_realistic_water(
                rgb_ext,
                vtx_alpha,
                shallow.rgb,
                deep.rgb,
                lit_ext,
                in.world_position.xyz,
                in.clip_position.xy,
                eye_z,
                depth,
                detail.a,
                false,
                in.room_fog,
                water_str,
                refl_str,
            );
        }
        return vec4<f32>(apply_fog(rgb_ext, in.world_position.xyz, in.room_fog), vtx_alpha);
    }

    // The ADT arm. `primary`: the lit white vertex.
    let n = normalize(in.world_normal);
    let to_light = -normalize(wow_light.light_sun.xyz);
    let ndotl = max(dot(n, to_light), 0.0);
    let primary = clamp(
        wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb * ndotl,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );

    let secondary = in.secondary_vtx;

    // colorTex: the stage-0 depth swatch.
    let swatch = swatch_at(shallow, deep, depth, is_ocean);

    // The `ocean0_s.bls` combine.
    let rgb = primary * swatch.rgb + detail.rgb + (secondary + vec3<f32>(0.25)) * detail.a;
    let alpha = swatch.w;

    if (enhance_active) {
        return shade_realistic_water(
            rgb,
            alpha,
            shallow.rgb,
            deep.rgb,
            primary,
            in.world_position.xyz,
            in.clip_position.xy,
            eye_z,
            depth,
            detail.a,
            is_ocean,
            in.room_fog,
            water_str,
            refl_str,
        );
    }

    // Raw gamma out; alpha blends in gamma space like the reference's bytes.
    return vec4<f32>(apply_fog(rgb, in.world_position.xyz, in.room_fog), alpha);
}
