// FFXGlow, the reference's full-screen glow (`FFXGlow.bls`, `FFXGauss4.bls`):
//   blur = Gauss4(Gauss4(Box4(scene → ¼), horizontal), vertical)
//   out  = lerp(screen, blur, z) + w · blur²
// `w` is the zone's LightParams glow weight, `z` the drunk or underwater haze mix. Tap offsets
// count source texels from texel-centre UVs, with no half-texel shift. The math runs on gamma
// bytes, and every scene read clamps to 1.0 because the float target does not saturate.

#import bevy_core_pipeline::fullscreen_vertex_shader::FullscreenVertexOutput

@group(0) @binding(0) var in_tex: texture_2d<f32>;
@group(0) @binding(1) var in_samp: sampler;
// Combine-pass bindings, unbound in the downsample and blur passes.
@group(0) @binding(2) var blur_tex: texture_2d<f32>;
struct FfxCombine {
    // x = zone glow weight `w` (both combines), y = FFXDeath gate (1 while a ghost, no ramp),
    // z = haze mix, w = deband dither on.
    lane: vec4<f32>,
    // xy = the GlowWave phases `(t mod 3174)/3174` and `(t mod 2805)/2805`, t in ms;
    // z = 阶段一电影级色调映射强度 (0..1), w = 轻量鲜活度强度 (0..1)。
    wave: vec4<f32>,
    // x = Phase 3 轻量 FidelityFX CAS 对比度自适应锐化强度 (0..1),
    // y = Phase 4 丁达尔体积光束合成开关/权重 (>0.001 时叠加 quarter_rays), zw 预留。
    extra: vec4<f32>,
}
@group(0) @binding(3) var<uniform> ffx: FfxCombine;
// The 128×128 wave LUT and its repeat sampler: bound on every combine, sampled only underwater.
@group(0) @binding(4) var wave_tex: texture_2d<f32>;
@group(0) @binding(5) var wave_samp: sampler;
// Phase 4: 1/4 分辨率丁达尔体积光束缓冲，仅在 ffx.extra.y > 0.001 时采样（关闭/背阳/室内零采样）。
@group(0) @binding(6) var rays_tex: texture_2d<f32>;

// Phase 4: 1/4 分辨率丁达尔体积光束生成 Pass 独立 uniform（binding 7，与 combine 零冲突）。
struct FfxGodRays {
    // xy = 主天体屏幕投影 UV, z = 有效体积光束强度 (0..1), w = 天空亮度提取门限
    params: vec4<f32>,
    // rgb = 天体体积光束暖金/月银染色, w = 屏幕空间径向步进密度系数
    color: vec4<f32>,
}
@group(0) @binding(7) var<uniform> rays_u: FfxGodRays;



// Box4, full → ¼: four bilinear taps over a 4×4 footprint, each clamped to 1.0 like
// the reference's byte target; an unclamped super-white would square into a hard glow disc.
@fragment
fn fs_downsample(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    let texel = 1.0 / vec2<f32>(textureDimensions(in_tex));
    let one = vec4<f32>(1.0);
    return (min(textureSample(in_tex, in_samp, in.uv + vec2<f32>(-1.5, -1.5) * texel), one)
        + min(textureSample(in_tex, in_samp, in.uv + vec2<f32>(0.5, -1.5) * texel), one)
        + min(textureSample(in_tex, in_samp, in.uv + vec2<f32>(0.5, 0.5) * texel), one)
        + min(textureSample(in_tex, in_samp, in.uv + vec2<f32>(-1.5, 0.5) * texel), one))
        * 0.25;
}

// Gauss4: taps at ±0.5 and ±2.5 source texels, weights from FFXGauss4.bls.
fn gauss4(uv: vec2<f32>, axis: vec2<f32>) -> vec4<f32> {
    let texel = axis / vec2<f32>(textureDimensions(in_tex));
    return textureSample(in_tex, in_samp, uv - 2.5 * texel) * 0.125
        + textureSample(in_tex, in_samp, uv - 0.5 * texel) * 0.375
        + textureSample(in_tex, in_samp, uv + 0.5 * texel) * 0.375
        + textureSample(in_tex, in_samp, uv + 2.5 * texel) * 0.125;
}

@fragment
fn fs_gauss_h(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    return gauss4(in.uv, vec2<f32>(1.0, 0.0));
}

@fragment
fn fs_gauss_v(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    return gauss4(in.uv, vec2<f32>(0.0, 1.0));
}

// Phase 4: 按需 1/4 分辨率屏幕空间丁达尔体积光束（18-step IGN 抖动径向散射）。
// 从当前屏幕像素向太阳/明月投影 UV 做指数衰减步进，透过树冠、山脊、塔尖与拱门缝隙形成电影级耶稣光；
// 不读 3D 深度缓冲，100% 保留移动端 Tile GPU 的 `StoreOp::Discard` 省电路径。
@fragment
fn fs_god_rays(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    let sun_uv = rays_u.params.xy;
    let strength = rays_u.params.z;
    let threshold = rays_u.params.w;
    let ray_color = rays_u.color.rgb;
    let density = rays_u.color.w;
    if strength <= 0.001 {
        return vec4<f32>(0.0);
    }

    let dims = vec2<f32>(textureDimensions(in_tex));
    let aspect = dims.x / max(dims.y, 1.0);
    let delta_uv = in.uv - sun_uv;
    let dist_aspect = length(vec2<f32>(delta_uv.x * aspect, delta_uv.y));
    let cone = 1.0 - smoothstep(0.18, 1.15, dist_aspect);
    if cone <= 0.002 {
        return vec4<f32>(0.0);
    }

    const STEPS: u32 = 18u;
    let march_vec = delta_uv * min(1.0, 0.92 / max(length(delta_uv), 0.001));
    let step_uv = march_vec * (density / f32(STEPS));
    let jitter = fract(52.9829189 * fract(dot(in.position.xy, vec2<f32>(0.06711056, 0.00583715))));
    var sample_uv = in.uv - step_uv * jitter;

    var illum_decay = 1.0;
    var accum = vec3<f32>(0.0);
    let one = vec3<f32>(1.0);
    let zero = vec3<f32>(0.0);
    for (var i = 0u; i < STEPS; i = i + 1u) {
        sample_uv -= step_uv;
        let in_bounds = step(0.0, sample_uv.x) * step(sample_uv.x, 1.0)
            * step(0.0, sample_uv.y) * step(sample_uv.y, 1.0);
        let safe_uv = clamp(sample_uv, vec2<f32>(0.001), vec2<f32>(0.999));
        let s = clamp(textureSampleLevel(in_tex, in_samp, safe_uv, 0.0).rgb, zero, one);
        let luma = dot(s, vec3<f32>(0.299, 0.587, 0.114));
        let max_c = max(s.r, max(s.g, s.b));
        let sky_bright = smoothstep(threshold, min(threshold + 0.36, 0.98), max(luma, max_c * 0.92));
        let step_dist = length(vec2<f32>((sample_uv.x - sun_uv.x) * aspect, sample_uv.y - sun_uv.y));
        let radial_w = exp(-step_dist * 2.1);
        accum += s * (sky_bright * radial_w * illum_decay * in_bounds);
        illum_decay *= 0.925;
    }

    let raw = (accum / f32(STEPS)) * (1.80 * cone);
    let luma_raw = dot(raw, vec3<f32>(0.3333));
    let shaft = mix(raw, vec3<f32>(luma_raw) * ray_color, 0.58) * strength;
    return vec4<f32>(clamp(shaft, zero, vec3<f32>(0.85)), 1.0);
}

fn srgb_to_linear(c: vec3<f32>) -> vec3<f32> {
    let lo = c / 12.92;
    let hi = pow((c + vec3<f32>(0.055)) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

// Deviation, opt-in (`WOW_DITHER=1`): a dither against banding, which the reference's 8-bit
// framebuffer lacks. The hash is Bevy's `screen_space_dither`, copied here because Bevy applies
// it only in the tonemapping pass that `Tonemapping::None` skips.
fn screen_space_dither(frag_coord: vec2<f32>) -> vec3<f32> {
    var dither = vec3<f32>(dot(vec2<f32>(171.0, 231.0), frag_coord)).xxx;
    dither = fract(dither.rgb / vec3<f32>(103.0, 71.0, 97.0));
    return (dither - vec3<f32>(0.5)) / 255.0;
}

// The combine's exit: dither in gamma space, where the present-encode rounds, then the frame's
// one decode, which the sRGB present-encode reverses byte-exactly; none under `GAMMA_OUT`.
fn combine_out(outg: vec3<f32>, alpha: f32, frag_coord: vec2<f32>) -> vec4<f32> {
    let dithered = clamp(
        outg + screen_space_dither(frag_coord) * step(0.5, ffx.lane.w),
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
#ifdef GAMMA_OUT
    // The UI camera's ground pass stores premultiplied bytes like `ui_quad.wgsl`; the lane decodes.
    return vec4<f32>(dithered * alpha, alpha);
#else
    return vec4<f32>(srgb_to_linear(dithered), alpha);
#endif
}

// 阶段一轻量电影级色调映射（Narkowicz ACES Filmic 拟合）与独立色彩鲜活度。
// 仅在 3D 世界底图合成中执行，ACES 与鲜活度各自独立可自由混搭。
fn apply_filmic_grade(gamma_rgb: vec3<f32>, strength: f32, vibrance: f32) -> vec3<f32> {
    let g = clamp(gamma_rgb, vec3<f32>(0.0), vec3<f32>(1.0));
    var out_g = g;
    if strength > 0.001 {
        let lin = pow(g, vec3<f32>(2.2)) * 1.12;
        let a = 2.51;
        let b = 0.03;
        let c = 2.43;
        let d = 0.59;
        let e = 0.14;
        let mapped = clamp((lin * (a * lin + b)) / (lin * (c * lin + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
        let aces_g = pow(mapped, vec3<f32>(1.0 / 2.2));
        out_g = mix(g, aces_g, clamp(strength, 0.0, 1.0));
    }
    // 温和鲜活度：优先提亮低饱和色，避免原本鲜艳的草地/装备过饱和。
    if vibrance > 0.001 {
        let luma = dot(out_g, vec3<f32>(0.299, 0.587, 0.114));
        let max_c = max(out_g.r, max(out_g.g, out_g.b));
        let min_c = min(out_g.r, min(out_g.g, out_g.b));
        let sat = max_c - min_c;
        let boost = vibrance * (1.0 - sat);
        out_g = clamp(mix(vec3<f32>(luma), out_g, 1.0 + boost), vec3<f32>(0.0), vec3<f32>(1.0));
    }
    return out_g;
}

// 轻量 5-tap 十字邻域 FidelityFX CAS（Contrast Adaptive Sharpening）：
// 寄生于既有合成 Pass（零额外 Pass / 零额外 RT），高对比锯齿边缘自动降权防白边过冲，
// 显著恢复移动端 75% 缩放与 DRS 动态分辨率下的 3D 远景、铠甲、石砖与草叶清晰度。
fn apply_cas_sharpen(uv: vec2<f32>, center_rgb: vec3<f32>, strength: f32) -> vec3<f32> {
    let texel = 1.0 / vec2<f32>(textureDimensions(in_tex));
    let one = vec3<f32>(1.0);
    let zero = vec3<f32>(0.0);
    let b = clamp(textureSample(in_tex, in_samp, uv + vec2<f32>(0.0, -texel.y)).rgb, zero, one);
    let d = clamp(textureSample(in_tex, in_samp, uv + vec2<f32>(-texel.x, 0.0)).rgb, zero, one);
    let f = clamp(textureSample(in_tex, in_samp, uv + vec2<f32>(texel.x, 0.0)).rgb, zero, one);
    let h = clamp(textureSample(in_tex, in_samp, uv + vec2<f32>(0.0, texel.y)).rgb, zero, one);

    // 用绿色通道近似亮度计算局部对比包络，避免彩边振铃。
    let mn = min(center_rgb.g, min(min(b.g, d.g), min(f.g, h.g)));
    let mx = max(center_rgb.g, max(max(b.g, d.g), max(f.g, h.g)));
    let amp = clamp(min(mn, 1.0 - mx) / max(mx, 1e-4), 0.0, 1.0);
    let peak = mix(0.0, -0.145, clamp(strength, 0.0, 1.0));
    let w = sqrt(amp) * peak;
    let inv_w = 1.0 / (1.0 + 4.0 * w);
    let sharp = (center_rgb + (b + d + f + h) * w) * inv_w;
    // 严格夹紧在邻域软包络内，彻底杜绝亮边光环与黑晕。
    let mn_rgb = min(center_rgb, min(min(b, d), min(f, h)));
    let mx_rgb = max(center_rgb, max(max(b, d), max(f, h)));
    return clamp(sharp, max(mn_rgb - vec3<f32>(0.04), zero), min(mx_rgb + vec3<f32>(0.04), one));
}

// Both combines, at the plain or the warped UV; `frag_coord` stays unwarped for the dither.
fn combine_body(uv: vec2<f32>, frag_coord: vec2<f32>) -> vec4<f32> {
    let scene = textureSample(in_tex, in_samp, uv);
    // Clamped like the downsample taps: the screen term must saturate before the glow add.
    var sg = clamp(scene.rgb, vec3<f32>(0.0), vec3<f32>(1.0));
    let bg = max(textureSample(blur_tex, in_samp, uv).rgb, vec3<f32>(0.0));
    // Scene alpha passes through; only the transparent-clear create booth reads it.
    if ffx.lane.y > 0.0 {
        // FFXDeath replaces the glow while a ghost, unhazed (one pass slot). The
        // 0.144 blue weight is as shipped; the tint is packed.
        let glowed = sg + ffx.lane.x * bg * bg;
        let luma = clamp(dot(glowed, vec3<f32>(0.299, 0.587, 0.144)), 0.0, 1.0);
        let p = clamp(4.0 * luma * (1.0 - luma), 0.0, 1.0);
        let ghost_tint = vec3<f32>(83.0, 147.0, 168.0) / 255.0; //
        let outg = min(vec3<f32>(luma) + ghost_tint * p, vec3<f32>(1.0));
        return combine_out(outg, scene.a, frag_coord);
    }
    if ffx.extra.x > 0.001 {
        sg = apply_cas_sharpen(uv, sg, ffx.extra.x);
    }
    // The haze fades toward the blur before the glow add; z is the larger of the drunk fraction
    // and 84/255 while submerged.
    let hazed = mix(sg, min(bg, vec3<f32>(1.0)), ffx.lane.z);
    var outg = min(hazed + ffx.lane.x * bg * bg, vec3<f32>(1.0));
    if ffx.extra.y > 0.001 {
        let rays = max(textureSample(rays_tex, in_samp, uv).rgb, vec3<f32>(0.0));
        // 柔和胶片滤色叠加：置于 ACES 之前让光柱高光自然滚降，绝不刺眼死白。
        outg = clamp(outg + rays * (1.0 - outg * 0.52), vec3<f32>(0.0), vec3<f32>(1.0));
    }
    if ffx.wave.z > 0.001 || ffx.wave.w > 0.001 {
        outg = apply_filmic_grade(outg, ffx.wave.z, ffx.wave.w);
    }
    return combine_out(outg, scene.a, frag_coord);
}

@fragment
fn fs_combine(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    return combine_body(in.uv, in.position.xy);
}

// FFXGlowWave, the warp the reference runs instead of FFXGlow while the eye is in any liquid
//The same combine, both texcoords displaced by a 128×128 sine LUT. The
// reference's per-vertex wave texcoord is affine in the screen UV, so per fragment
// is exact: uv' = uv · R(10°) · S(W/128, 0.88·H/128) · T(p1, p2), fixed to screen pixels.
const WAVE_ROT_RAD: f32 = 0.174532925; // 10°, the reference's rotation row
const WAVE_LUT_EDGE: f32 = 128.0; // the LUT is 128×128 texels
const WAVE_V_SCALE: f32 = 0.88; //The v axis only; u's scale is 1.0
const WAVE_AMPLITUDE_PX: f32 = 3.0; // full-res pixels, both samples

// The warp's screen-UV offset in UV units; `screen` is the full-res scene size in pixels.
fn wave_offset(uv: vec2<f32>, screen: vec2<f32>) -> vec2<f32> {
    let c = cos(WAVE_ROT_RAD);
    let s = sin(WAVE_ROT_RAD);
    let scale = vec2<f32>(screen.x, WAVE_V_SCALE * screen.y) / WAVE_LUT_EDGE;
    let tex = vec2<f32>(c * uv.x - s * uv.y, s * uv.x + c * uv.y) * scale + ffx.wave.xy;
    // Sampled, not evaluated: the reference's sine is a filtered LUT. The sampler must repeat,
    // as the texcoord spans about 10 cycles; the unbias matches the shipped ps_2_0 shader.
    let d = (textureSample(wave_tex, wave_samp, tex).rg - vec2<f32>(0.5)) * 2.0;
    return d * WAVE_AMPLITUDE_PX / screen;
}

@fragment
fn fs_combine_wave(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    let screen = vec2<f32>(textureDimensions(in_tex));
    return combine_body(in.uv + wave_offset(in.uv, screen), in.position.xy);
}
