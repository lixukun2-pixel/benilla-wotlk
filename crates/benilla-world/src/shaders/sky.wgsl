// The sky-dome gradient (`SkyExt`): the five Light.dbc SkyColor stops at the reference's ring
// elevations, then the fog colour at and below the horizon, interpolated per fragment by elevation.
// Depth is the far pin in `sky_vertex.wgsl`; this writes colour only (no frag_depth, early-Z kept).
#import bevy_pbr::{
    forward_io::VertexOutput,
    mesh_view_bindings::view,
}

struct SkyColors {
    sky0: vec4<f32>, // zenith (90°)
    sky1: vec4<f32>, // 16.8°
    sky2: vec4<f32>, // 9.8°
    sky3: vec4<f32>, // 3.7°
    sky4: vec4<f32>, // 1.8°
    fog: vec4<f32>,  // horizon (0°) and below: LightIntBand row 7
    warp: vec4<f32>, // x = dawn/dusk warp strength S (0 = off), y = sun azimuth (rad), zw reserved
    // 电影氛围天空增强参数（原版模式全 0，严格走原版路径）。
    enh_celestial: vec4<f32>, // xyz = 主天体方向，w = sky_atmosphere (0..1)
    enh_tint: vec4<f32>,      // rgb = 主天体色温，w = 银河可见度
    enh_storm: vec4<f32>,     // xyz = 闪电爆发方向，w = 闪电总脉冲强度 (0..1)
    enh_storm2: vec4<f32>,    // x = 锯齿电弧可见度，y = 电弧种子，z = storm_bcc，w = 深邃夜晚压暗
};
@group(#{MATERIAL_BIND_GROUP}) @binding(100) var<uniform> sky: SkyColors;

// Glow `g` for a sun-relative azimuth phase, sampled linearly as the reference's warp samples its
// six-keyframe wrap-around table; 0.125 is the sun bearing.
fn azimuth_glow(phase: f32) -> f32 {
    let p = fract(phase);
    if (p < 0.125) { return mix(0.0, 1.0, (p + 0.125) / 0.25); } // wrap 0.875(g0)→1.125(g1)
    else if (p < 0.375) { return mix(1.0, 0.0, (p - 0.125) / 0.25); }
    else if (p < 0.5) { return mix(0.0, -0.5, (p - 0.375) / 0.125); }
    else if (p < 0.625) { return mix(-0.5, -0.7, (p - 0.5) / 0.125); }
    else if (p < 0.75) { return mix(-0.7, -0.5, (p - 0.625) / 0.125); }
    else if (p < 0.875) { return mix(-0.5, 0.0, (p - 0.75) / 0.125); }
    else { return mix(0.0, 1.0, (p - 0.875) / 0.25); } // wrap 0.875(g0)→1.125(g1)
}

// One mid-ring's warped colour for glow `g`: `S^2` is the prepass S nested in the per-segment S,
// and 0.7 is the reference's fixed constant.
fn warp_one(base: vec3<f32>, g: f32, s: f32) -> vec3<f32> {
    let s2 = s * s;
    if (g >= 0.0) {
        return mix(base, sky.sky1.rgb, (1.0 - g) * s2);
    }
    return mix(mix(base, sky.sky1.rgb, s), sky.sky0.rgb, 0.7 * (-g) * s2);
}

fn hash21(p: vec2<f32>) -> f32 {
    var p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + vec3<f32>(33.33));
    return fract((p3.x + p3.y) * p3.z);
}

fn vnoise2(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = hash21(i);
    let b = hash21(i + vec2<f32>(1.0, 0.0));
    let c = hash21(i + vec2<f32>(0.0, 1.0));
    let d = hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn fbm3(p_in: vec2<f32>) -> f32 {
    var p = p_in;
    var v = 0.0;
    var a = 0.52;
    let rot = mat2x2<f32>(0.80, -0.60, 0.60, 0.80);
    for (var i = 0u; i < 3u; i = i + 1u) {
        v += a * vnoise2(p);
        p = rot * p * 2.07 + vec2<f32>(13.7, 29.3);
        a *= 0.5;
    }
    return v;
}

// 夜间淡雅银河带：沿倾斜银道面叠加星云光带、暗尘裂隙与细密背景星尘。
fn eval_milky_way(dir: vec3<f32>, vis: f32) -> vec3<f32> {
    if (vis <= 0.005 || dir.y <= 0.03) {
        return vec3<f32>(0.0);
    }
    // 倾斜银道坐标系（与水平面成 ~54° 夹角，视觉构图自然跨过夜空）。
    let g_up = normalize(vec3<f32>(0.52, 0.58, 0.62));
    let g_right = normalize(cross(vec3<f32>(0.0, 1.0, 0.0), g_up));
    let g_fwd = cross(g_up, g_right);
    let lat = dot(dir, g_up);
    let lon = atan2(dot(dir, g_fwd), dot(dir, g_right));

    let band = exp(-lat * lat * 15.0);
    if (band < 0.01) {
        return vec3<f32>(0.0);
    }
    let uv = vec2<f32>(lon * 2.2, lat * 6.0);
    let n_main = fbm3(uv + vec2<f32>(1.7, 0.3));
    let n_rift = fbm3(uv * 2.1 + vec2<f32>(9.4, -4.1));
    let dust_rift = smoothstep(0.42, 0.72, n_rift) * exp(-lat * lat * 75.0);
    let cloud = max(n_main - dust_rift * 0.62, 0.0) * band;

    // 银河内部极微细星尘闪烁点。
    let star_grid = floor(vec2<f32>(lon * 115.0, lat * 115.0));
    let star_h = hash21(star_grid);
    let micro_star = smoothstep(0.968, 0.999, star_h) * band * 0.55;

    let horizon_fade = smoothstep(0.03, 0.24, dir.y);
    let nebula_col = mix(vec3<f32>(0.34, 0.48, 0.72), vec3<f32>(0.68, 0.74, 0.88), n_main);
    let core_glow = vec3<f32>(0.74, 0.72, 0.82) * micro_star;
    return (nebula_col * cloud * 0.26 + core_glow) * horizon_fade * vis;
}

// 雷暴天际锯齿电弧（纯片元数学折线，仅主闪瞬间执行，零额外几何）。
fn eval_lightning_bolt(dir: vec3<f32>, flash_dir: vec3<f32>, bolt_alpha: f32, seed: f32) -> f32 {
    let y_top = clamp(flash_dir.y + 0.08, 0.28, 0.62);
    if (bolt_alpha <= 0.005 || dir.y <= 0.005 || dir.y > y_top + 0.05) {
        return 0.0;
    }
    let f_len = length(flash_dir.xz);
    let d_len = length(dir.xz);
    if (f_len < 1e-4 || d_len < 1e-4) {
        return 0.0;
    }
    let f_horiz = vec3<f32>(flash_dir.x / f_len, 0.0, flash_dir.z / f_len);
    let d_horiz = vec3<f32>(dir.x / d_len, 0.0, dir.z / d_len);
    let side_vec = vec3<f32>(-f_horiz.z, 0.0, f_horiz.x);
    let fwd_dot = dot(d_horiz, f_horiz);
    if (fwd_dot < 0.94) {
        return 0.0;
    }
    let dx = dot(d_horiz, side_vec);
    let t = clamp(dir.y / max(y_top, 0.1), 0.0, 1.0);
    // 多频分段锯齿抖动主干。
    let zig = (vnoise2(vec2<f32>(t * 11.0 + seed, seed * 0.37)) - 0.5) * 0.065
        + (vnoise2(vec2<f32>(t * 27.0 + seed * 1.9, seed * 0.71)) - 0.5) * 0.022;
    let dist_main = abs(dx - zig);
    let core = exp(-dist_main * 520.0);
    let halo = exp(-dist_main * 95.0) * 0.38;

    // 侧向细支叉（中上段分出）。
    let b_t = clamp((0.68 - t) / 0.38, 0.0, 1.0);
    let branch_sign = select(-1.0, 1.0, fract(seed * 0.17) > 0.5);
    let b_off = zig + branch_sign * b_t * 0.065
        + (vnoise2(vec2<f32>(t * 23.0 + seed * 2.3, 5.1)) - 0.5) * 0.02;
    let dist_branch = abs(dx - b_off);
    let b_mask = (1.0 - smoothstep(0.60, 0.68, t)) * smoothstep(0.24, 0.34, t);
    let branch = (exp(-dist_branch * 680.0) * 0.70 + exp(-dist_branch * 130.0) * 0.22) * b_mask;

    let v_env = smoothstep(0.005, 0.04, dir.y) * (1.0 - smoothstep(y_top - 0.06, y_top + 0.03, dir.y));
    return (core + halo + branch) * v_env * bolt_alpha;
}

@fragment
fn fragment(in: VertexOutput) -> @location(0) vec4<f32> {
    let dir = normalize(in.world_position.xyz - view.world_position.xyz);
    let elev = degrees(asin(clamp(dir.y, -1.0, 1.0))); // −90..90, 0 = horizon

    // Dawn/dusk warp: only the four mid rings, never the apex or the fog rim, and
    // never brighter. The reference bakes it per vertex at 24 azimuth segments and interpolates,
    // hence the lerp of two segments; `+ 0.125` puts the sun bearing at glow phase 0.125.
    var s1 = sky.sky1.rgb;
    var s2c = sky.sky2.rgb;
    var s3 = sky.sky3.rgb;
    var s4 = sky.sky4.rgb;
    let warp_s = sky.warp.x;
    if (warp_s > 0.0) {
        let az = fract((atan2(dir.z, dir.x) - sky.warp.y) / 6.2831853 + 0.125);
        let seg = az * 24.0; // 24 azimuth segments, like the dome vertices
        let s0 = floor(seg);
        let f = seg - s0;
        let g0 = azimuth_glow(s0 / 24.0);
        let g1 = azimuth_glow((s0 + 1.0) / 24.0);
        s1 = mix(warp_one(sky.sky1.rgb, g0, warp_s), warp_one(sky.sky1.rgb, g1, warp_s), f);
        s2c = mix(warp_one(sky.sky2.rgb, g0, warp_s), warp_one(sky.sky2.rgb, g1, warp_s), f);
        s3 = mix(warp_one(sky.sky3.rgb, g0, warp_s), warp_one(sky.sky3.rgb, g1, warp_s), f);
        s4 = mix(warp_one(sky.sky4.rgb, g0, warp_s), warp_one(sky.sky4.rgb, g1, warp_s), f);
    }

    let atmo_str = clamp(sky.enh_celestial.w, 0.0, 1.0);
    let storm_flash = clamp(sky.enh_storm.w, 0.0, 1.0);
    let night_dim = clamp(sky.enh_storm2.w, 0.0, 1.0);

    // Elevation gradient, linear between rings like the reference's Gouraud-shaded dome.
    var col: vec3<f32>;
    if (elev <= 0.0) {
        col = sky.fog.rgb; // horizon and below = fog colour (row 7), unwarped
    } else if (elev < 1.8) {
        let t = elev / 1.8;
        col = mix(sky.fog.rgb, s4, mix(t, t * t * (3.0 - 2.0 * t), atmo_str));
    } else if (elev < 3.7) {
        let t = (elev - 1.8) / (3.7 - 1.8);
        col = mix(s4, s3, mix(t, t * t * (3.0 - 2.0 * t), atmo_str));
    } else if (elev < 9.8) {
        let t = (elev - 3.7) / (9.8 - 3.7);
        col = mix(s3, s2c, mix(t, t * t * (3.0 - 2.0 * t), atmo_str));
    } else if (elev < 16.8) {
        let t = (elev - 9.8) / (16.8 - 9.8);
        col = mix(s2c, s1, mix(t, t * t * (3.0 - 2.0 * t), atmo_str));
    } else {
        let t = (elev - 16.8) / (90.0 - 16.8);
        col = mix(s1, sky.sky0.rgb, mix(t, t * t * (3.0 - 2.0 * t), atmo_str));
    }

    // 深邃夜晚天穹同步压暗（采用渐进深邃曲线，与地面 `night_darken` 匹配，100% 呈现深沉静谧夜空）。
    if (night_dim > 0.001) {
        let nd_deep = night_dim * (0.65 + 0.35 * night_dim);
        let zenith_w = smoothstep(0.0, 0.45, max(dir.y, 0.0));
        let dim_rgb = vec3<f32>(
            1.0 - mix(0.72, 0.82, zenith_w) * nd_deep,
            1.0 - mix(0.68, 0.78, zenith_w) * nd_deep,
            1.0 - mix(0.58, 0.68, zenith_w) * nd_deep,
        );
        col = col * dim_rgb;
    }

    // 物理大气散射：主天体双层日/月晕 + 暮光反日带（Belt of Venus）+ 夜空淡银河。
    if (atmo_str > 0.001 && dir.y > -0.02) {
        let cel_dir = normalize(sky.enh_celestial.xyz);
        let storm_clear = clamp(1.0 - 0.72 * sky.enh_storm2.z, 0.12, 1.0);
        let above_hor = smoothstep(-0.02, 0.06, dir.y);
        if (cel_dir.y > -0.08) {
            let cos_t = max(dot(dir, cel_dir), 0.0);
            let low_body = 1.0 - smoothstep(0.02, 0.45, max(cel_dir.y, 0.0));
            let horizon_band = 1.0 - smoothstep(0.06, 0.52, max(dir.y, 0.0));
            let mie_wide = pow(cos_t, 5.0) * (0.14 + 0.24 * low_body) * horizon_band;
            let mie_tight = pow(cos_t, 44.0) * (0.24 + 0.22 * low_body);
            col += sky.enh_tint.rgb * ((mie_wide + mie_tight) * atmo_str * storm_clear * above_hor);

            // 晨昏反日紫红/暮蓝带（低太阳、背向太阳的地平线柔和过渡）。
            if (low_body > 0.15 && sky.enh_tint.w < 0.25) {
                let anti = max(dot(dir, normalize(vec3<f32>(-cel_dir.x, 0.08, -cel_dir.z))), 0.0);
                let venus_band = smoothstep(0.01, 0.08, dir.y)
                    * (1.0 - smoothstep(0.10, 0.26, dir.y))
                    * pow(anti, 2.2)
                    * low_body * atmo_str * storm_clear;
                let venus_col = vec3<f32>(0.58, 0.42, 0.62);
                col = mix(col, max(col, venus_col), clamp(venus_band * 0.36, 0.0, 0.36));
            }
        }
        // 夜空淡雅银河带。
        if (sky.enh_tint.w > 0.005) {
            col += eval_milky_way(dir, sky.enh_tint.w);
        }
    }

    // 雷暴天穹电光爆闪 + 主闪锯齿电弧。
    if (storm_flash > 0.001 && dir.y > -0.02) {
        let f_dir = normalize(sky.enh_storm.xyz);
        let cos_f = max(dot(dir, f_dir), 0.0);
        let sheet = (0.16 + 0.58 * pow(cos_f, 3.5) + 0.35 * pow(cos_f, 16.0)) * storm_flash;
        let hor_gate = smoothstep(-0.02, 0.05, dir.y);
        col += vec3<f32>(0.68, 0.80, 1.0) * (sheet * 0.52 * hor_gate);
        if (sky.enh_storm2.x > 0.005) {
            let bolt = eval_lightning_bolt(dir, f_dir, sky.enh_storm2.x, sky.enh_storm2.y);
            col += vec3<f32>(0.86, 0.93, 1.0) * (bolt * 1.15);
        }
    }

    // Raw gamma out: the reference draws the sky as raw DBC bytes, sRGB off.
    let rgb = clamp(col, vec3<f32>(0.0), vec3<f32>(1.0));
    return vec4<f32>(rgb, 1.0);
}
