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
// The ADT water alpha is the swatch's own: the LUT texture binds only behind
//Which never holds one (its one store, is 0).
// Deviation: this is the `specular`/`pixelShaders` = 1 leg the reference install runs; both CVars
//Default to 0, where water has no program, no specular, a plain ADD
// combine and no blend. An active ARB program bypasses the texture environment.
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
    // 21-26: 阶段一零额外 Pass 画质增强参数（原版模式全 0）。
    enh_flags: vec4<f32>,          // 21 x = 活水, y = 大气强度, z = 逐像素点光, w = 湿润度
    enh_fog: vec4<f32>,            // 22 x = 高度雾密度, y = 衰减 k, z = 基准海拔, w = 天体散射
    enh_celestial: vec4<f32>,      // 23 xyz = 主天体方向, w = 85yd 近景光源数
    enh_sky_horizon: vec4<f32>,    // 24 rgb = 地平线天色, w = 深邃夜晚
    enh_sky_zenith: vec4<f32>,     // 25 rgb = 高空天色, w = 降雨涟漪强度
    enh_celestial_tint: vec4<f32>, // 26 rgb = 天体波光/散射色, w = 动画时钟秒
    points: array<vec4<f32>, 512>, // 27+ 动态点光源表（供夜间水面灯光倒影）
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
    // No `N·L > 0` specular gate: the sun stays between +20° and +37° (the day-night sun
    // direction), so N·L on the flat up normal is always > 0. Shininess is water's own (6.0) and
    // material specular is white (`SetRenderState(3, 0xffffffff)`). The reference's specular light
    // colour (the light object's `+0x48` to `glLightfv(GL_SPECULAR)`) is not pinned; row 9 stands
    // in for it.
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
    // Magma/slime scroll (liquid nibbles 6/7): the reference's stage-0 texture matrix (
    // pushed) translates v by `fmod(t, 10) · 0.1` (rate, period
    //), continuously; its phase is machine uptime, so only rate and period match.
    // REPEAT wrapping hides the reset.
    return vec2<f32>(uv.x, uv.y + w.anim.z * fract(anim_time() / 10.0));
}

// The reference's fog curve (every world vertex program, `0x7ecd80`): the linear factor
// `(end - z) / (end - start)` clamped to [0, 1], raised to the rate (row 20; 0 reads as 1). The
// reference raises per vertex and interpolates; per pixel here, which agrees exactly only at rate 1.
fn fog_curve(span: vec2<f32>, rate: f32, eye_z: f32) -> f32 {
    let linear = clamp((span.y - eye_z) / max(span.y - span.x, 0.001), 0.0, 1.0);
    let r = select(1.0, rate, rate > 0.0);
    return select(pow(linear, r), linear, r == 1.0);
}

// Planar eye-Z fog in gamma space through `fog_curve`, as terrain.wgsl; GL_FOG defaults on and
// no liquid pass turns it off. Block 1 (`+0x70/74/78`) is the scene fog; block 2
// (`+0x80/84/88`) is the interior haze, eased toward the MFOG or zone target over about 4 s
//. Only the WMO geometry pass and the WMO liquid pass
//Submit block 2, under the room gate: `w.kind.z` is its
// static half (`MOGI & 0x48`), `room_fog` the per-frame half.
fn apply_fog(rgb: vec3<f32>, world_pos: vec3<f32>, room_fog: u32) -> vec3<f32> {
    var fog_color = wow_light.fog_color;
    var fog_span = wow_light.fog_params.xy;
    var fog_rate = wow_light.point_count.z;
    let is_interior_fog = w.kind.z > 0.5 && room_fog != 0u;
    if (is_interior_fog) {
        fog_color = wow_light.wmo_fog_color;
        fog_span = wow_light.wmo_fog_params.xy;
        fog_rate = wow_light.point_count.w;
    }
    // The interior WMO arm is fixed-function there, with no vertex program: its fog stays linear.
    if (w.kind.z > 0.5) {
        fog_rate = 1.0;
    }
    if (fog_color.w <= 0.5) {
        return rgb;
    }
    let eye_z = -(view.view_from_world * vec4<f32>(world_pos, 1.0)).z;
    var factor = fog_curve(fog_span, fog_rate, eye_z);
    var out_fog_rgb = fog_color.xyz;
    // 阶段一大气增强：室外水面叠加独立的解析指数高度雾与天体前向散射。
    if (wow_light.enh_flags.y > 0.001 && !is_interior_fog) {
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
    }
    return mix(out_fog_rgb, rgb, factor);
}

// 阶段一活水增强：三波叠加程序化法线 + 可选雨滴涟漪（纯 ALU，零额外纹理采样）。
fn living_water_normal(world_pos: vec3<f32>, t: f32, rain: f32, eye_z: f32, detail_a: f32) -> vec3<f32> {
    let p = world_pos.xz;
    let speed = 1.0 + 0.55 * rain;
    let amp_boost = 1.0 + 0.35 * rain;

    let d1 = vec2<f32>(0.86, 0.51);
    let d2 = vec2<f32>(-0.34, 0.94);
    let d3 = vec2<f32>(0.47, -0.88);

    var slope = vec2<f32>(0.0);
    slope += d1 * (cos(dot(p, d1) * 0.42 + t * 1.35 * speed) * 0.045 * 0.42);
    slope += d2 * (cos(dot(p, d2) * 0.78 + t * 1.85 * speed) * 0.032 * 0.78);
    slope += d3 * (cos(dot(p, d3) * 1.48 + t * 2.40 * speed) * 0.018 * 1.48);
    slope *= amp_boost;
    // 借用原版波纹贴图细节增加高频微起伏。
    slope += vec2<f32>(detail_a - 0.5, 0.5 - detail_a) * 0.055;

    // 降雨涟漪：近距 38 码内生成随机相位扩散同心圆环斜率。
    if (rain > 0.02 && eye_z < 38.0) {
        let cell_uv = p * 0.65;
        let id = floor(cell_uv);
        let f = fract(cell_uv) - vec2<f32>(0.5);
        let h = fract(sin(dot(id, vec2<f32>(127.1, 311.7))) * 43758.5453);
        let cycle = fract(t * 1.15 + h);
        let rad = cycle * 0.46;
        let dist_c = length(f);
        let ring = dist_c - rad;
        let fade_r = (1.0 - smoothstep(22.0, 38.0, eye_z)) * rain * (1.0 - cycle);
        let pulse = exp(-ring * ring * 95.0) * fade_r;
        let dir = f / max(dist_c, 1e-3);
        slope += dir * (ring * 14.0 * pulse);
    }

    // 远距平滑衰减波幅，避免手机屏幕高对比摩尔纹闪烁。
    let wave_fade = clamp(1.0 - eye_z / 180.0, 0.14, 1.0);
    return normalize(vec3<f32>(-slope.x * wave_fade, 1.0, -slope.y * wave_fade));
}

// 阶段一活水合成：菲涅尔天空反射 + 日月波光闪烁 + 近景夜间灯火倒影 + 岸边轻柔水沫。
fn shade_living_water(
    base_rgb: vec3<f32>,
    world_pos: vec3<f32>,
    eye_z: f32,
    depth: f32,
    detail_a: f32,
    is_ocean: bool,
) -> vec3<f32> {
    let to_eye = view.world_position.xyz - world_pos;
    let v_len = max(length(to_eye), 1e-4);
    let V = to_eye / v_len;
    // 潜入水下仰望水面时不做强天空反射，避免水底画面发白刺眼。
    if (V.y <= 0.02) {
        return base_rgb;
    }

    let t = wow_light.enh_celestial_tint.w;
    let rain = wow_light.enh_sky_zenith.w;
    let N = living_water_normal(world_pos, t, rain, eye_z, detail_a);

    // 菲涅尔天空反射（Schlick 近似），浅水区减弱反射以保留水底通透感。
    let ndotv = clamp(dot(N, V), 0.0, 1.0);
    let fresnel = 0.04 + 0.96 * pow(1.0 - ndotv, 4.0);
    let R = reflect(-V, N);
    let sky_refl = mix(
        wow_light.enh_sky_horizon.rgb,
        wow_light.enh_sky_zenith.rgb,
        clamp(R.y * 1.45, 0.0, 1.0),
    );
    let depth_refl = smoothstep(0.0, 0.35, depth);
    let refl_w = fresnel * mix(0.24, 0.78, depth_refl);
    var rgb = mix(base_rgb, sky_refl, refl_w);

    // 太阳 / 月亮波光闪烁（仅天体在地平线以上时生效）。
    if (wow_light.enh_celestial.y > 0.03) {
        let L = normalize(wow_light.enh_celestial.xyz);
        let H = normalize(L + V);
        let ndoth = max(dot(N, H), 0.0);
        let glitter = pow(ndoth, 140.0) * 1.10 + pow(ndoth, 24.0) * 0.20;
        let shimmer = 0.65 + 0.55 * detail_a;
        rgb += wow_light.enh_celestial_tint.rgb * (glitter * shimmer);
    }

    // 近景火把 / 路灯在水面的镜面倒影光柱。
    if (eye_z < 90.0) {
        let near_n = min(u32(wow_light.enh_celestial.w), 20u);
        for (var i = 0u; i < near_n; i = i + 1u) {
            let pos_range = wow_light.points[2u * i];
            if (pos_range.y < world_pos.y - 1.0) {
                continue;
            }
            let to_l = pos_range.xyz - world_pos;
            let d2 = dot(to_l, to_l);
            let max_r = max(pos_range.w * 1.25, 34.0);
            if (d2 >= max_r * max_r) {
                continue;
            }
            let d = sqrt(max(d2, 1e-4));
            let h_l = normalize(to_l / d + V);
            let spec_l = pow(max(dot(N, h_l), 0.0), 48.0);
            let win = max(1.0 - d2 / (max_r * max_r), 0.0);
            let l_rgb = wow_light.points[2u * i + 1u].rgb;
            rgb += l_rgb * (spec_l * win * win * 0.55);
        }
    }

    // 岸边轻柔拍岸水沫（利用原版顶点水深通道，海洋略宽于河流）。
    let foam_edge = select(0.14, 0.20, is_ocean);
    if (depth < foam_edge) {
        let shore = 1.0 - smoothstep(0.0, foam_edge, depth);
        let wave_line = 0.5 + 0.5 * sin(t * 2.1 - depth * 30.0 + world_pos.x * 0.35 + world_pos.z * 0.35);
        let foam_a = shore * (0.28 + 0.42 * wave_line * detail_a) * clamp(1.0 - eye_z / 120.0, 0.0, 1.0);
        let foam_lit = clamp(wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb * 0.75, vec3<f32>(0.18), vec3<f32>(1.0));
        rgb = mix(rgb, foam_lit, foam_a * 0.55);
    }

    return clamp(rgb, vec3<f32>(0.0), vec3<f32>(1.0));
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
//
//Fills an 8×64 texture, each row the same across its 8 columns, with an exact
// byte-space integer accumulator, `row(i) = c0 + floor(i * (c1 - c0) / 64)` for i = 0..63, so
// row 63 stops short of the deep endpoint. On the ocean (selector 0) the last row's HSV value is
// scaled by 0.9, which `floor(0.9 * byte)` reproduces within 1/255,
// and its alpha is forced to 255. Sampling is LINEAR, no mip, clamped
// (flags `0x201`), so V maps to texel `V*64 - 0.5` and the ocean darkening ramps over the last
// 1/64 of V. The WMO arms use the 256-entry ramp instead, which a plain lerp
// reproduces.
fn swatch_row(shallow: vec4<f32>, deep: vec4<f32>, i: f32, ocean: bool) -> vec4<f32> {
    // RGB endpoints are bytes already, so they round back exactly; alpha
    // endpoints are `LightParams` floats the reference quantizes with `floor(v*255)`.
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
    if (wow_light.fog_params.w > 0.0) {
        let clip_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
        if (clip_z > wow_light.fog_params.w) {
            discard;
        }
    }

    // The animated frame; `view.mip_bias` is the render-scale LOD compensation, 0 at native.
    let detail = textureSampleBias(
        frames,
        frames_samp,
        apply_scroll(in.uv),
        frame_layer(),
        view.mip_bias,
    );

    // Magma/slime: the sheet is the opaque body, unmodulated (the ADT vertex has no colour, the WMO
    // one is `0xffffffff`) and unlit (lighting off on both paths), but fogged.
    if (w.kind.x > 0.5) {
        return vec4<f32>(apply_fog(detail.rgb, in.world_position.xyz, in.room_fog), 1.0);
    }

    // V, from the authored depth byte CPU-side: clamp(byte/42) on river/lake (LUT,
    //Saturating near 5 yd), clamp(byte/255) on ocean (LUT,
    //), both built. One V indexes colour and alpha alike.
    let depth = clamp(in.depth, 0.0, 1.0);
    var shallow = wow_light.water_river[0];
    var deep = wow_light.water_river[1];
    if (w.kind.y > 0.5) {
        shallow = wow_light.water_ocean[0];
        deep = wow_light.water_ocean[1];
    }
    // ---- The WMO water arms: opacity is the per-vertex authored byte through the zone's linear
    // alpha ramp, carried in `in.depth`.
    let vtx_alpha = mix(shallow.w, deep.w, depth);
    if (w.path.x > 1.5) {
        // ---- WMO interior: fixed-function whatever the CVars,
        // lighting off (`0x0e = 0`), fog on (`0x0f = 1`), combine preset `(0x1f, 3)`:
        //     rgb = clamp(Cf + Ct)      alpha = clamp(Af + At)
        // Cf is the pool's raw `MOMT.diffColor`; the vertex has no normal, so no sun and no sheen.
        // Preset 3 is `GL_ADD` through `GL_COMBINE` on both channels (`COMBINE_ALPHA` at
        //), so the ripple adds to the pool's opacity rather than multiplying it.
        let body = clamp(in.vcolor.rgb + detail.rgb, vec3<f32>(0.0), vec3<f32>(1.0));
        return vec4<f32>(
            apply_fog(body, in.world_position.xyz, in.room_fog),
            clamp(vtx_alpha + detail.a, 0.0, 1.0),
        );
    }
    if (w.path.x > 0.5) {
        // ---- WMO exterior: `Shaders\Pixel\MapObjExtWater0.bls`,
        // the shader leg of the gate:
        //     rgb = primary.rgb + detail.rgb + secondary·detail.a      alpha = primary.a
        // No `+0.25`, which is the ADT program's own. Lighting is on (`0x0e` never set), so
        // primary = band · clamp(ambient + diffuse·max(N·L, 0)), the band one flat colour for
        // every nibble: the deep river row, `LightIntBand` sub-17 (`water_river[1]`), an immediate
        // in the reference's code. A day-night slot is not a sub: the reference moves sub-8 out to
        // `+0x4c`, so the kernel's slot 16 is sub-17.
        let n_ext = normalize(in.world_normal);
        let to_light_ext = -normalize(wow_light.light_sun.xyz);
        let primary_ext = clamp(
            wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb
                * max(dot(n_ext, to_light_ext), 0.0),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        ) * deep.rgb;
        var rgb_ext = primary_ext + detail.rgb + in.secondary_vtx * detail.a;
        if (wow_light.enh_flags.x > 0.001) {
            let eye_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
            let living = shade_living_water(rgb_ext, in.world_position.xyz, eye_z, depth, detail.a, false);
            rgb_ext = mix(rgb_ext, living, clamp(wow_light.enh_flags.x, 0.0, 1.0));
        }
        // Alpha is `fragment.color.primary` alone: the bound program bypasses the texture
        // environment, so the interior arm's `+ At` does not apply.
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
    let swatch = swatch_at(shallow, deep, depth, w.kind.y > 0.5);

    // The `ocean0_s.bls` combine.
    var rgb = primary * swatch.rgb + detail.rgb + (secondary + vec3<f32>(0.25)) * detail.a;
    if (wow_light.enh_flags.x > 0.001) {
        let eye_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
        let living = shade_living_water(rgb, in.world_position.xyz, eye_z, depth, detail.a, w.kind.y > 0.5);
        rgb = mix(rgb, living, clamp(wow_light.enh_flags.x, 0.0, 1.0));
    }

    // `colorTex.a`, over the same V as the colour: deeper water is more opaque.
    let alpha = swatch.w;

    rgb = apply_fog(rgb, in.world_position.xyz, in.room_fog);

    // Raw gamma out; alpha blends in gamma space like the reference's bytes.
    return vec4<f32>(rgb, alpha);
}
