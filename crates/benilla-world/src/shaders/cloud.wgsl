// The cloud dome:原版 CPU 128² 云层与全 GPU 双层立体体积云（高空卷云 + 中空立体积云 + 穿云银边
// + 雷暴云内爆闪）无缝混合。Depth is pinned at vertex (`sky_vertex.wgsl`); no frag_depth write.

#import bevy_pbr::{
    forward_io::VertexOutput,
    mesh_view_bindings::view,
}

@group(#{MATERIAL_BIND_GROUP}) @binding(100) var cloud_tex: texture_2d<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(101) var cloud_samp: sampler;

struct CloudEnh {
    enh_params: vec4<f32>, // x=volumetric_clouds, y=eff_cloud_cov, z=anim_clock, w=storm_bcc
    cel_dir: vec4<f32>,    // xyz=主天体方向, w=1太阳/0月亮
    cel_tint: vec4<f32>,   // rgb=主天体光色, w=深邃夜晚压暗
    cloud_sun: vec4<f32>,  // rgb=Light.dbc云顶光色, w=闪电脉冲亮度
    cloud_base: vec4<f32>, // rgb=Light.dbc云底暗色, w=风速倍率
    fog_color: vec4<f32>,  // rgb=有效雾色
    flash_dir: vec4<f32>,  // xyz=闪电爆发方向
};
@group(#{MATERIAL_BIND_GROUP}) @binding(102) var<uniform> c: CloudEnh;

fn hash21(p: vec2<f32>) -> f32 {
    var p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + vec3<f32>(33.33));
    return fract((p3.x + p3.y) * p3.z);
}

fn vnoise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = hash21(i);
    let b = hash21(i + vec2<f32>(1.0, 0.0));
    let c0 = hash21(i + vec2<f32>(0.0, 1.0));
    let d = hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c0, d, u.x), u.y);
}

// 4 阶旋转 FBM，用于立体积云团与形态侵蚀。
fn fbm4(p_in: vec2<f32>) -> f32 {
    var p = p_in;
    var sum = 0.0;
    var amp = 0.52;
    let rot = mat2x2<f32>(0.80, -0.60, 0.60, 0.80);
    for (var i = 0u; i < 4u; i = i + 1u) {
        sum += amp * vnoise(p);
        p = rot * p * 2.06 + vec2<f32>(17.3, 9.2);
        amp *= 0.50;
    }
    return sum;
}

// 轻量 2 阶 FBM，用于太阳方向前向光学厚度估算（Cheap Light March）与高空卷云。
fn fbm2(p_in: vec2<f32>) -> f32 {
    let rot = mat2x2<f32>(0.80, -0.60, 0.60, 0.80);
    let n0 = vnoise(p_in);
    let n1 = vnoise(rot * p_in * 2.08 + vec2<f32>(17.3, 9.2));
    return n0 * 0.66 + n1 * 0.34;
}

// Henyey-Greenstein 近似前向散射相位函数（穿云银边/金边）。
fn hg_phase(cos_t: f32, g: f32) -> f32 {
    let g2 = g * g;
    let denom = max(1.0 + g2 - 2.0 * g * cos_t, 0.06);
    return (1.0 - g2) / (4.0 * 3.14159265 * pow(denom, 1.5));
}

@fragment
fn fragment(in: VertexOutput) -> @location(0) vec4<f32> {
    let texel = textureSample(cloud_tex, cloud_samp, in.uv);
    var orig_a = texel.a;
#ifdef VERTEX_COLORS
    orig_a *= in.color.a; // the dome's rim fade (ring alphas)
#endif
    let vol_str = clamp(c.enh_params.x, 0.0, 1.0);
    let flash = clamp(c.cloud_sun.w, 0.0, 1.0);
    if (vol_str <= 0.001 && flash <= 0.001) {
        // 原版 100% 路径，零额外算力。
        return vec4<f32>(texel.rgb * orig_a, orig_a);
    }

    let dir = normalize(in.world_position.xyz - view.world_position.xyz);
    if (dir.y <= 0.006) {
        return vec4<f32>(0.0);
    }
    var orig_rgb = texel.rgb;
    if (flash > 0.001) {
        let f_dir = normalize(c.flash_dir.xyz);
        let f_cos = max(dot(dir, f_dir), 0.0);
        orig_rgb = clamp(orig_rgb + vec3<f32>(0.72, 0.84, 1.0) * (flash * (0.25 + 0.75 * pow(f_cos, 3.0))), vec3<f32>(0.0), vec3<f32>(1.0));
    }
    if (vol_str <= 0.001) {
        return vec4<f32>(orig_rgb * orig_a, orig_a);
    }

    let cov = clamp(c.enh_params.y, 0.0, 1.0);
    let t = c.enh_params.z;
    let storm_bcc = clamp(c.enh_params.w, 0.0, 1.0);
    let nd = clamp(c.cel_tint.w, 0.0, 1.0);
    let wind_mul = max(c.cloud_base.w, 1.0);
    let wind_dir = vec2<f32>(0.011, 0.0068) * wind_mul;

    // 透视平面投影：高空卷云层 + 中空立体积云层（与大地云影共享风向与基础比例）。
    let p_mid = dir.xz / (dir.y + 0.13) * 0.78 + wind_dir * t;
    let p_hi = dir.xz / (dir.y + 0.25) * 0.55 + wind_dir * (t * 0.65);

    // 1. 中空立体积云形态与边缘侵蚀。
    let base_n = fbm4(p_mid);
    let detail_n = fbm2(p_mid * 2.75 - wind_dir * (t * 0.45));
    let threshold = mix(0.68, 0.22, clamp(cov * 1.08, 0.0, 1.0));
    let shape = clamp((base_n - threshold) / max(1.0 - threshold, 0.15), 0.0, 1.0);
    let eroded = clamp(shape - (1.0 - detail_n) * 0.28 * (1.0 - shape), 0.0, 1.0);
    let cum_density = smoothstep(0.0, 0.85, eroded);

    // 2. 高空稀薄丝缕卷云（晴天与黄昏增添辽阔层次，暴风厚云时减弱）。
    let cirrus_p = vec2<f32>(p_hi.x * 1.9 + p_hi.y * 0.5, p_hi.y * 0.65 - p_hi.x * 0.3);
    let cir_n = fbm2(cirrus_p) * fbm2(cirrus_p * 1.8 + vec2<f32>(4.2, -2.7));
    let cirrus_a = smoothstep(0.28, 0.68, cir_n) * 0.30 * (1.0 - 0.80 * storm_bcc) * clamp(0.35 + cov * 0.9, 0.0, 1.0);

    // 3. 沿主天体方向前向光学厚度估算（云腹暗部 + 迎光亮面 + 穿云银边）。
    let L = normalize(c.cel_dir.xyz);
    let sun_up = c.cel_dir.w;
    let march_off = L.xz * 0.24 / (max(dir.y, 0.08) + 0.16);
    let occ_n = fbm2(p_mid + march_off);
    let occ_thick = clamp((occ_n - threshold + 0.08) / max(1.0 - threshold, 0.15), 0.0, 1.2);
    let beer = exp(-occ_thick * mix(1.85, 2.70, storm_bcc));
    // Powder 暗边近似：薄云边缘更蓬松透亮，厚云中心更有体积压迫感。
    let powder = 1.0 - 0.55 * exp(-cum_density * 3.8);
    let cos_l = max(dot(dir, L), 0.0);
    let silver = clamp(hg_phase(cos_l, 0.72) * 0.42 + pow(cos_l, 8.0) * 0.35, 0.0, 1.6);
    let storm_clear = clamp(1.0 - 0.65 * storm_bcc, 0.15, 1.0);

    // 色彩尊重地区 Light.dbc 云调色盘，并在深邃夜晚平滑压暗成深沉月云。
    let nd_deep = nd * (0.65 + 0.35 * nd);
    let night_scale = mix(1.0, 0.22, nd_deep);
    let lit_col = mix(c.cloud_sun.rgb, c.cel_tint.rgb, 0.35) * mix(0.68, 1.08, sun_up) * night_scale;
    let dark_base = max(c.cloud_base.rgb * 0.72, c.fog_color.rgb * 0.52) * mix(0.85, 0.55, storm_bcc) * night_scale;
    let light_energy = clamp(beer * (0.55 + 0.55 * powder) + silver * (1.0 - cum_density * 0.55) * storm_clear, 0.08, 1.55);
    var vol_rgb = mix(dark_base, lit_col, clamp(light_energy, 0.0, 1.0));
    // 太阳/月亮低空穿云镶金/银边高光。
    let rim_glow = silver * (1.0 - smoothstep(0.35, 0.95, cum_density)) * storm_clear * mix(0.35, 0.65, sun_up);
    vol_rgb += c.cel_tint.rgb * (rim_glow * night_scale);

    // 雷暴云内爆闪（Sheet Lightning）：闪电从厚云内部爆亮穿透。
    if (flash > 0.001) {
        let f_dir = normalize(c.flash_dir.xyz);
        let f_cos = max(dot(dir, f_dir), 0.0);
        let in_cloud = (0.30 + 0.95 * pow(f_cos, 4.0) + 0.65 * pow(f_cos, 18.0)) * (0.45 + 0.55 * cum_density);
        vol_rgb += vec3<f32>(0.74, 0.86, 1.0) * (flash * in_cloud * 0.85);
    }

    // 合并卷云与积云，并沿地平线平滑溶入雾色避免天际硬边。
    let cirrus_col = mix(lit_col, c.cel_tint.rgb, 0.35) * mix(0.90, 1.05, sun_up);
    let total_a_raw = clamp(cum_density * mix(0.86, 0.96, storm_bcc) + cirrus_a * (1.0 - cum_density * 0.8), 0.0, 0.97);
    let combined_rgb = mix(cirrus_col, vol_rgb, clamp(cum_density / max(total_a_raw, 0.001), 0.0, 1.0));
    let hor_fade = smoothstep(0.015, 0.20, dir.y);
    let fog_blend = smoothstep(0.02, 0.22, dir.y);
    let final_vol_rgb = clamp(mix(c.fog_color.rgb, combined_rgb, fog_blend), vec3<f32>(0.0), vec3<f32>(1.0));
    let final_vol_a = total_a_raw * hor_fade;

    let out_rgb = mix(orig_rgb, final_vol_rgb, vol_str);
    let out_a = mix(orig_a, final_vol_a, vol_str);
    // Premultiplied gamma blend; the RGB is raw gamma.
    return vec4<f32>(out_rgb * out_a, out_a);
}
