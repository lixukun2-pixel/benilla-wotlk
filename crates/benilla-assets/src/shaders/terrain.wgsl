// Terrain splat shader: a custom vertex and fragment stage on Bevy's StandardMaterial. Blends up to
// four tiled layers by a per-chunk alpha map, lit as the reference's fixed-function terrain:
//   diffuse  = clamp(ambient (row 1) + diffuse (row 0)·max(N·L, 0) + Σ point·att·N·L), evaluated
//     and clamped per vertex (GL T&L), Gouraud-interpolated, modulated 1× into the texture;
//   specular = clamp(row 9 · max(N·H, 0)^20) per vertex (local viewer), times the sheen mask (the
//     `_s` texture's per-texel alpha, blended like the colour), added after the modulate.
// Evaluated per pixel, or unmasked, the near-white row 9 would wash lit ground to cream.
//
// Bevy's `VertexOutput` has no slot for the interpolated specular, so the vertex transform and IO
// struct are our own and `main_pass_post_lighting_processing` is dropped; fog is in-shader.

#import bevy_pbr::{
    mesh_functions,
    view_transformations::position_world_to_clip,
    mesh_view_bindings::view,
}
#import benilla_assets::wow_shadow

// Bevy's `forward_io::Vertex` at Bevy's locations, the attributes every terrain cell carries, plus
// a vertex-colour map's MCCV at 14 (appended by `TerrainExtension::specialize`).
struct TerrainVertex {
    @builtin(instance_index) instance_index: u32,
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) uv_b: vec2<f32>,
    @location(5) color: vec4<f32>,
#ifdef TERRAIN_MCCV
    @location(14) mccv: vec4<f32>,
#endif
}

@group(#{MATERIAL_BIND_GROUP}) @binding(100) var layer_array: texture_2d_array<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(104) var alpha_array: texture_2d_array<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(105) var splat_samp: sampler;
@group(#{MATERIAL_BIND_GROUP}) @binding(110) var shadow_array: texture_2d_array<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(111) var env_cubes: texture_cube_array<f32>;

// Per-tile Vec4 uniforms, packed into one buffer (binding 106); the field order must match the Rust
// `TerrainExtension`. params.x = layer tiling factor; params.y = 1 on a big-alpha map; zw unused.
struct TerrainParams {
    params: vec4<f32>,
};
@group(#{MATERIAL_BIND_GROUP}) @binding(106) var<uniform> t: TerrainParams;

// The shared global light (`lighting::global_light`), updated in place once a frame; this mirrors
// its row layout, which must match.
struct WowLight {
    light_ambient: vec4<f32>, // rgb = row 1 ambient; w = the character ambient (unread here).
    light_diffuse: vec4<f32>, // rgb = row 0 sun diffuse; w = clamp-light flag (>0.5 ⇒ saturate).
    light_sun: vec4<f32>,     // xyz = world-space sun travel direction (to-light = −xyz); w unused.
    light_spec: vec4<f32>,    // rgb = row 9 specular color; w = shininess (20). rgb == 0 disables.
    fog_color: vec4<f32>,     // rgb = row 7 fog (raw, gamma 0..1); w = enable (>0.5 ⇒ blend).
    fog_params: vec4<f32>,    // x = fog_start yd; y = fog_end yd; z = shadow cutoff; w = farclip wall.
    _sh: array<vec4<f32>, 6>, // rows 6-11: model SH coefficients, unread by terrain.
    sh_c16: vec4<f32>,        // row 12: xyz = the models' c16 quad band; w = mode 5.
    _water: array<vec4<f32>, 4>, // rows 13-16: liquid swatches, unread by terrain.
    grade: vec4<f32>,         // row 17: reserved, layout only.
    _wmo_fog: vec4<f32>,      // row 18: interior fog, unread by terrain.
    // Row 19: xy interior fog, unread here; z = `specular` (Terrain Highlights) on; w = 1 at
    // Terrain Texture Low, the half-size alpha and shadow maps (`global_light::build_light_data`).
    terrain_opts: vec4<f32>,
    // The dynamic point-light table (`global_light::build_light_data`): row 20 `.x` = live count,
    // rows 21-37 移动端画质增强参数（原版模式全 0），then two rows per light.
    point_count: vec4<f32>,
    enh_flags: vec4<f32>,
    enh_fog: vec4<f32>,
    enh_celestial: vec4<f32>,
    enh_sky_horizon: vec4<f32>,
    enh_sky_zenith: vec4<f32>,
    enh_celestial_tint: vec4<f32>,
    enh_sky_storm: vec4<f32>,
    enh_lightning: vec4<f32>,
    enh_extra: vec4<f32>,
    enh_wind: vec4<f32>,
    enh_trample0: vec4<f32>,
    enh_trample1: vec4<f32>,
    enh_trample2: vec4<f32>,
    enh_trample3: vec4<f32>,
    enh_atmo2: vec4<f32>,
    enh_underwater: vec4<f32>,
    enh_rain_fog: vec4<f32>,
    points: array<vec4<f32>, 512>,
};
@group(#{MATERIAL_BIND_GROUP}) @binding(90) var<storage, read> wow_light: WowLight;

// The vertex-to-fragment payload; `specular` is clamped per vertex, then Gouraud-interpolated.
struct TerrainVsOut {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) world_position: vec4<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) uv_b: vec2<f32>,
    @location(4) color: vec4<f32>,
    @location(5) specular: vec3<f32>,
    // The Gouraud diffuse, summed and clamped per vertex as GL T&L does: an over-gamut light (a
    // carried torch is (1.4, 0.87, 0.40)) saturates one vertex and falls off linearly from it,
    // where clamping per pixel would pin a wide plateau at white.
    @location(6) primary: vec3<f32>,
    // A reflection base layer's cube lookup, generated per vertex as the reference's texgen is.
    @location(7) env_dir: vec3<f32>,
    // 世界空间法线（供阶段一逐像素点光源与雨天湿润表面使用）。
    @location(8) world_normal: vec3<f32>,
}

// Terrain's point-light candidacy half-width (yd): `w + 10`, `w` being the chunk's bounding-sphere
// radius `sqrt(2·16.666666² + (zExtent/2)²)`, 23.570166 on flat ground.
// This takes the flat `w` everywhere, so steep chunks gather slightly narrower than the reference;
// the lights that differ are 33 yd out or more, where att ≈ 0.02.
const TERRAIN_REACH: f32 = 33.570166;

// Terrain Texture Low: a chunk's 64² alpha or shadow map as the reference's half-size copy, which
// keeps texels 0, 2, …, 60 and 63 of rows 0, 2, …, 60 and 63 (`0x7b8c70` and its siblings: the
// last column after the stride loop's `x++`, the last row after the extra row skip at
// `y == size − 4`). An unfixed map's texel 63 is its fixed-up copy of 62, which `0x7b8620` reads
// instead, so 63 serves both. Sampled as the device's bilinear clamp-to-edge read of that 32² copy
// at the full map's coordinates. Level 0 is the arrays' only mip.
fn half_map(tex: texture_2d_array<f32>, uv: vec2<f32>, layer: i32) -> vec4<f32> {
    let p = uv * 32.0 - 0.5;
    let base = floor(p);
    let f = p - base;
    // Clamp-to-edge clamps each tap on its own: below the first texel centre (`base` −1) both
    // taps are texel 0, not texels 0 and 1, which drew a seam strip along every chunk's near edges.
    let i0 = clamp(vec2<i32>(base), vec2<i32>(0), vec2<i32>(31));
    let i1 = clamp(vec2<i32>(base) + vec2<i32>(1), vec2<i32>(0), vec2<i32>(31));
    let src = vec4<i32>(
        select(i0.x * 2, 63, i0.x == 31),
        select(i1.x * 2, 63, i1.x == 31),
        select(i0.y * 2, 63, i0.y == 31),
        select(i1.y * 2, 63, i1.y == 31),
    );
    let t00 = textureLoad(tex, vec2<i32>(src.x, src.z), layer, 0);
    let t10 = textureLoad(tex, vec2<i32>(src.y, src.z), layer, 0);
    let t01 = textureLoad(tex, vec2<i32>(src.x, src.w), layer, 0);
    let t11 = textureLoad(tex, vec2<i32>(src.y, src.w), layer, 0);
    return mix(mix(t00, t10, f.x), mix(t01, t11, f.x), f.y);
}

// The dynamic point-light term. The reference commits at most three point lights per draw, the
// nearest by squared distance to the receiving unit, into GL slots 1-3; terrain's unit is the MCNK
// chunk, so `anchor` is its cell centre. Candidacy is a 20-yd spatial-hash sweep over
// `[floor((c - w - 10)/20), floor((c + w + 10)/20)]`, a Chebyshev box (`w` is `chunk+0x68`,
// copied) of half-width `w + 10`, at least `TERRAIN_REACH`. A committed light is
// diffuse only (the ambient and specular slots are zeroed), falls off as
// `1/(0.7·d + 0.03·d²)` on the vertex normal, and has no distance cutoff. The M2 lane in
// wow_model.wgsl uses the packed per-light range: the lanes differ on purpose.
fn point_light_sum(P: vec3<f32>, N: vec3<f32>, anchor: vec3<f32>) -> vec3<f32> {
    let count = u32(wow_light.point_count.x);
    var sel = array<u32, 3>(0u, 0u, 0u);
    var sd = array<f32, 3>(1e30, 1e30, 1e30);
    for (var i = 0u; i < count; i = i + 1u) {
        let pos_range = wow_light.points[2u * i];
        let dv = pos_range.xyz - anchor;
        let d2 = dot(dv, dv);
        // The hash sweep is horizontal (the grid keys on WoW x/y = Bevy z/x) and has no vertical
        // bound; ranking below is the full 3-D distance, as the reference does.
        if (max(abs(dv.x), abs(dv.z)) > TERRAIN_REACH) {
            continue;
        }
        if (d2 < sd[0]) {
            sd[2] = sd[1]; sel[2] = sel[1];
            sd[1] = sd[0]; sel[1] = sel[0];
            sd[0] = d2; sel[0] = i;
        } else if (d2 < sd[1]) {
            sd[2] = sd[1]; sel[2] = sel[1];
            sd[1] = d2; sel[1] = i;
        } else if (d2 < sd[2]) {
            sd[2] = d2; sel[2] = i;
        }
    }
    var sum = vec3<f32>(0.0);
    for (var s = 0u; s < 3u; s = s + 1u) {
        if (sd[s] > 9.9e29) {
            break;
        }
        let pos_range = wow_light.points[2u * sel[s]];
        let to_light = pos_range.xyz - P;
        let d = length(to_light);
        let atten = 1.0 / (0.7 * d + 0.03 * d * d);
        let nl = max(dot(N, to_light / max(d, 1e-4)), 0.0);
        sum += wow_light.points[2u * sel[s] + 1u].rgb * (atten * nl);
    }
    return sum;
}

// The MCNK chunk cell centre under a world point: the reference's light anchor, the chunk's world
// AABB centre at chunk `+0x5c..0x64`. The grid is fixed world-wide (chunk
// 533.33333/16 yd, half-extent 32 tiles) and symmetric, and WoW x/y are Bevy −z/−x, so snapping
// Bevy x/z lands on the same cells; wow_model.wgsl mirrors it for clutter.
// The anchor height is the vertex's own y, not the chunk's mid-height `(minH + maxH)/2`, so on
// relief one chunk's vertices can select different lights: the per-chunk constant is not plumbed
// to the vertex stage. On flat ground the two agree.
fn mcnk_cell_anchor(P: vec3<f32>) -> vec3<f32> {
    let cell = 533.33333 / 16.0;
    let half = 32.0 * 533.33333;
    let ix = floor((half + P.x) / cell);
    let iz = floor((half + P.z) / cell);
    return vec3<f32>((ix + 0.5) * cell - half, P.y, (iz + 0.5) * cell - half);
}

// WoW axes from Bevy's: x north is −z, y west is −x, z up is y.
fn to_wow(b: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(-b.z, -b.x, b.y);
}

// The cube lookup of an MCLY `0x400` base layer, which `Terrain0_env.bls` samples as a CUBE: GL
// reflection-map texgen `reflect(normalize(P − eye), N)` in the reference's eye space, world-aligned
// with the camera at the origin, then the layer texture matrix (`0x7d06b0`): x and y swapped, the
// camera-to-chunk-origin offset added, scaled by −geoToTex, of which a cube reads only the sign.
// The origin is the chunk's NW corner, from its UV; its height is the vertex's, where the reference
// keeps the MCNK base, which is the surface on the flat ice these layers paint.
fn env_cube_dir(world: vec3<f32>, normal: vec3<f32>, uv: vec2<f32>) -> vec3<f32> {
    let chunk_yd = 533.33333 / 16.0;
    let p = to_wow(world);
    let eye = to_wow(view.world_position.xyz);
    let r = reflect(normalize(p - eye), to_wow(normal));
    let origin = vec3<f32>(p.x + uv.y * chunk_yd, p.y + uv.x * chunk_yd, p.z);
    let q = r + eye - origin;
    return -vec3<f32>(q.y, q.x, q.z);
}

@vertex
fn vertex(in: TerrainVertex) -> TerrainVsOut {
    var out: TerrainVsOut;
    let world_from_local = mesh_functions::get_world_from_local(in.instance_index);
    out.world_position =
        mesh_functions::mesh_position_local_to_world(world_from_local, vec4<f32>(in.position, 1.0));
    out.clip_position = position_world_to_clip(out.world_position.xyz);
    // Pack planar eye-Z in world_position.w so the fragment skips two mat4x4 multiplies.
    out.world_position.w = -(view.view_from_world * vec4<f32>(out.world_position.xyz, 1.0)).z;
    let world_normal = mesh_functions::mesh_normal_local_to_world(in.normal, in.instance_index);
    out.uv = in.uv;
    out.uv_b = in.uv_b;
    out.color = in.color;

    // Sun specular per vertex: white material, row-9 colour, shininess `light_spec.w` (20), local
    // viewer; clamped here, then Gouraud-interpolated.
    let n = normalize(world_normal);
    out.world_normal = n;
    out.env_dir = env_cube_dir(out.world_position.xyz, n, in.uv);
    let l = -normalize(wow_light.light_sun.xyz); // to-light (the sun travels along +light_sun)
    let v = normalize(view.world_position.xyz - out.world_position.xyz); // to-eye (local viewer)
    let h = normalize(l + v);
    let ndoth = max(dot(n, h), 0.0);
    out.specular = clamp(wow_light.light_spec.rgb * pow(ndoth, wow_light.light_spec.w), vec3<f32>(0.0), vec3<f32>(1.0));

    // The whole diffuse sum on the MCNR normal, clamped per vertex: ambient, sun N·L, and the
    // chunk's three nearest point lights with their over-gamut colours raw.
    // 阶段一开启逐像素多点光时，顶点阶段跳过点光以避免重复叠加。
    let ndotl = max(dot(n, l), 0.0);
    var points = vec3<f32>(0.0);
    if (wow_light.enh_flags.z <= 0.001) {
        points = point_light_sum(out.world_position.xyz, n, mcnk_cell_anchor(out.world_position.xyz));
    }
    out.primary = clamp(
        wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb * ndotl + points,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
#ifdef TERRAIN_MCCV
    // `Terrain.bls` permutation 4 scales the clamped sum by the MCCV colour where permutation 0
    // takes 0.5, and the fragment doubles both: 127 is neutral, below darkens, above brightens.
    out.primary *= in.mccv.rgb * 2.0;
#endif
    return out;
}

// The reference's fog curve (every world vertex program, `0x7ecd80`): the linear factor
// `(end - z) / (end - start)` clamped to [0, 1], raised to the rate (row 20; 0 reads as 1). The
// reference raises per vertex and interpolates; per pixel here, which agrees exactly only at rate 1.
fn fog_curve(span: vec2<f32>, rate: f32, eye_z: f32) -> f32 {
    let linear = clamp((span.y - eye_z) / max(span.y - span.x, 0.001), 0.0, 1.0);
    let r = select(1.0, rate, rate > 0.0);
    return select(pow(linear, r), linear, r == 1.0);
}

// 阶段一逐像素多点光源（最多 8 盏近景有效灯；窗外溢光采用柔和面光半径与包裹漫射，火把保持真实点光）。
fn point_light_pixel_sum(P: vec3<f32>, N: vec3<f32>) -> vec3<f32> {
    let near_n = min(u32(wow_light.enh_celestial.w), 32u);
    var sum = vec3<f32>(0.0);
    var hit = 0u;
    for (var i = 0u; i < near_n; i = i + 1u) {
        let pos_range = wow_light.points[2u * i];
        let to_light = pos_range.xyz - P;
        let d2 = dot(to_light, to_light);
        let r = max(pos_range.w, 12.0);
        if (d2 >= r * r) {
            continue;
        }
        let d = sqrt(max(d2, 1e-4));
        let win = max(1.0 - d2 / (r * r), 0.0);
        let l_data = wow_light.points[2u * i + 1u];
        let nl_raw = dot(N, to_light / d);
        if (l_data.w > 0.5) {
            // 窗外溢光：柔和核心半径 + 半包裹漫射，铺洒地面温润匀称不出现刺眼死白光斑。
            let nl_soft = clamp((nl_raw + 0.28) / 1.28, 0.0, 1.0);
            if (nl_soft > 0.005) {
                let atten_w = (win * win) / (1.85 + 0.55 * d + 0.042 * d2);
                sum += l_data.rgb * (atten_w * nl_soft);
                hit = hit + 1u;
                if (hit >= 8u) {
                    break;
                }
            }
        } else {
            let nl = max(nl_raw, 0.0);
            if (nl > 0.0) {
                let atten = (win * win) / (0.65 * d + 0.035 * d2 + 0.15);
                sum += l_data.rgb * (atten * nl);
                hit = hit + 1u;
                if (hit >= 8u) {
                    break;
                }
            }
        }
    }
    return sum;
}

// 大地游移云影（与天空立体云同源慢速漂移，仅室外白昼生效，不压暗近景火把/点光）。
fn cloud_shadow_hash(p: vec2<f32>) -> f32 {
    var p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + vec3<f32>(33.33));
    return fract((p3.x + p3.y) * p3.z);
}

fn cloud_shadow_noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(cloud_shadow_hash(i), cloud_shadow_hash(i + vec2<f32>(1.0, 0.0)), u.x),
        mix(cloud_shadow_hash(i + vec2<f32>(0.0, 1.0)), cloud_shadow_hash(i + vec2<f32>(1.0, 1.0)), u.x),
        u.y,
    );
}

fn eval_cloud_shadow(world_pos: vec3<f32>) -> f32 {
    let str = wow_light.enh_extra.x;
    if (str <= 0.001) {
        return 1.0;
    }
    let t = wow_light.enh_celestial_tint.w;
    let cov = wow_light.enh_sky_storm.w;
    let wind = vec2<f32>(0.0085, 0.0052) * t;
    let p = world_pos.xz * 0.0085 + wind;
    let n = cloud_shadow_noise(p) * 0.68
        + cloud_shadow_noise(p * 2.15 + vec2<f32>(11.3, 5.7)) * 0.32;
    let thr = mix(0.66, 0.34, clamp(cov, 0.0, 1.0));
    let mask = smoothstep(thr, thr + 0.24, n);
    return 1.0 - mask * 0.26 * str;
}

// 雨天水洼微涟漪斜率（近景 32 码内柔和打碎倒影，避免像涂油光滑塑料）。
fn wet_rain_ripple(xz: vec2<f32>, t: f32) -> vec2<f32> {
    let cell = xz * 0.95;
    let id = floor(cell);
    let f = fract(cell) - vec2<f32>(0.5);
    let h = cloud_shadow_hash(id);
    let cyc = fract(t * 1.45 + h);
    let d = length(f);
    let ring = d - cyc * 0.44;
    let pulse = exp(-ring * ring * 95.0) * (1.0 - cyc);
    let dir = f / max(d, 1e-3);
    return dir * (ring * 3.8 * pulse);
}

// 写实雨天湿润路面：
//   - 平坦路面形成自然多尺度不规则水洼，坡面保持湿润粗石质感；
//   - 石板/泥土双尺度微法线扰动 + 水洼雨滴涟漪打碎反射，彻底消除虚假宽塑料光斑；
//   - 真实距离衰减 + 掠角菲涅尔 + 区分火把（碎金微光）与窗户（柔和低眩光漫反光）。
fn apply_wet_terrain(rgb: vec3<f32>, P: vec3<f32>, N: vec3<f32>, eye_z: f32) -> vec3<f32> {
    let wet = wow_light.enh_flags.w;
    if (wet <= 0.01 || eye_z >= 90.0) {
        return rgb;
    }
    let dist_fade = 1.0 - smoothstep(55.0, 90.0, eye_z);
    let up = smoothstep(0.40, 0.88, N.y);
    let flat_road = smoothstep(0.66, 0.94, N.y);
    let w_eff = wet * dist_fade * mix(0.10, 1.0, up);
    if (w_eff <= 0.005) {
        return rgb;
    }
    // 非周期多尺度水洼分布（仅平坦路面易积水，避免规则正弦条纹与斜坡积水）。
    let pn0 = cloud_shadow_noise(P.xz * 0.11 + vec2<f32>(3.1, 7.4));
    let pn1 = cloud_shadow_noise(P.xz * 0.29 - vec2<f32>(5.7, 2.3));
    let puddle_raw = pn0 * 0.65 + pn1 * 0.35;
    let puddle = smoothstep(0.40, 0.78, puddle_raw) * flat_road;
    // 吸湿变暗：水洼和潮湿石板吸水后固有色变深沉，对比更真实。
    var out_rgb = rgb * mix(1.0, 0.70, w_eff * mix(0.45, 0.92, puddle));

    // 程序化石板微凹凸法线 + 水洼细微雨滴涟漪（远距平滑淡出防闪烁）。
    let micro_fade = 1.0 - smoothstep(24.0, 52.0, eye_z);
    let g_scale = mix(0.24, 0.045, puddle) * micro_fade;
    let nx0 = cloud_shadow_noise(P.xz * 2.4 + vec2<f32>(0.15, 0.0)) - cloud_shadow_noise(P.xz * 2.4 - vec2<f32>(0.15, 0.0));
    let nz0 = cloud_shadow_noise(P.xz * 2.4 + vec2<f32>(0.0, 0.15)) - cloud_shadow_noise(P.xz * 2.4 - vec2<f32>(0.0, 0.15));
    let nx1 = cloud_shadow_noise(P.xz * 5.8 + vec2<f32>(11.3, 4.7)) - 0.5;
    let nz1 = cloud_shadow_noise(P.xz * 5.8 + vec2<f32>(2.9, 17.1)) - 0.5;
    var slope = vec2<f32>(nx0 * 1.45 + nx1 * 0.55, nz0 * 1.45 + nz1 * 0.55) * g_scale;
    let rain = wow_light.enh_sky_zenith.w;
    if (rain > 0.02 && puddle > 0.10 && eye_z < 34.0) {
        let r_fade = (1.0 - smoothstep(18.0, 34.0, eye_z)) * rain * puddle;
        let t = wow_light.enh_celestial_tint.w;
        slope += wet_rain_ripple(P.xz, t) * (0.042 * r_fade);
    }
    let N_wet = normalize(vec3<f32>(N.x + slope.x, max(N.y, 0.25), N.z + slope.y));

    let to_eye = view.world_position.xyz - P;
    let V = to_eye / max(length(to_eye), 1e-4);
    let ndotv = clamp(dot(N_wet, V), 0.0, 1.0);
    // 物理水膜菲涅尔（F0 ≈ 0.02）：俯视脚下克制显露石材本色，前望掠角显现真实湿润天光反光。
    let fresnel = 0.02 + 0.98 * pow(1.0 - ndotv, 4.6);
    out_rgb += wow_light.enh_sky_zenith.rgb * (fresnel * 0.22 * w_eff * mix(0.18, 0.95, puddle));

    // 天体湿润微反射（受粗糙度与微法线自然打碎，不形成生硬塑料光斑）。
    if (wow_light.enh_celestial.y > 0.04) {
        let L = normalize(wow_light.enh_celestial.xyz);
        let ndotl_c = max(dot(N, L), 0.0);
        let hc_raw = L + V;
        let H = hc_raw / max(length(hc_raw), 1e-4);
        let spec_c = pow(max(dot(N_wet, H), 0.0), mix(36.0, 110.0, puddle));
        let f_c = 0.02 + 0.98 * pow(1.0 - clamp(dot(H, V), 0.0, 1.0), 5.0);
        out_rgb += wow_light.enh_celestial_tint.rgb * (spec_c * f_c * ndotl_c * 0.28 * w_eff * mix(0.28, 0.95, puddle));
    }

    // 近距火把/路灯/窗户在湿石板路与水洼上的写实破碎反光（真实距离衰减 + 掠角菲涅尔 + 软压缩防过曝）。
    if (eye_z < 42.0) {
        let near_n = min(u32(wow_light.enh_celestial.w), 12u);
        var spec_accum = vec3<f32>(0.0);
        for (var i = 0u; i < near_n; i = i + 1u) {
            let pos_range = wow_light.points[2u * i];
            let to_l = pos_range.xyz - P;
            // 仅路面以上、真正照到当前地面的光源才投射倒影，绝不隔坡/地底穿帮。
            if (to_l.y <= 0.25) {
                continue;
            }
            let max_r = min(max(pos_range.w, 10.0), 22.0);
            let d2 = dot(to_l, to_l);
            if (d2 >= max_r * max_r) {
                continue;
            }
            let d = sqrt(max(d2, 1e-4));
            let L_dir = to_l / d;
            let ndotl = dot(N, L_dir);
            if (ndotl <= 0.04) {
                continue;
            }
            let hl_raw = L_dir + V;
            let H = hl_raw / max(length(hl_raw), 1e-4);
            let ndoth = max(dot(N_wet, H), 0.0);
            let hdotv = clamp(dot(H, V), 0.0, 1.0);
            // 仅低掠角显现明显水光，垂直俯视路面不会出现失真白团。
            let F_l = 0.03 + 0.97 * pow(1.0 - hdotv, 4.5);
            let win = max(1.0 - d2 / (max_r * max_r), 0.0);
            let atten = (win * win) / (1.0 + 0.28 * d + 0.085 * d2);
            let l_data = wow_light.points[2u * i + 1u];
            if (l_data.w > 0.5) {
                // 窗户为大面积漫射光源：仅在水洼处呈现极柔和低眩光暖晕倒影，绝不拉出刺眼塑料光束。
                let spec_w = pow(ndoth, mix(16.0, 36.0, puddle)) * 0.14
                    + pow(ndoth, mix(7.0, 14.0, puddle)) * 0.04;
                spec_accum += l_data.rgb * (spec_w * F_l * atten * ndotl * w_eff * mix(0.18, 0.82, puddle));
            } else {
                // 火把/灯笼点光源：水洼内碎裂波光闪烁 + 湿石板细粒高光，沿视线自然延伸。
                let spec_t = mix(
                    pow(ndoth, 52.0) * 0.26,
                    pow(ndoth, 135.0) * 0.72 + pow(ndoth, 28.0) * 0.10,
                    puddle,
                );
                spec_accum += l_data.rgb * (spec_t * F_l * atten * (0.25 + 0.75 * ndotl) * w_eff * mix(0.30, 1.0, puddle));
            }
        }
        // 电影软压缩：多灯叠加时保留温润金琥珀色相，绝不炸成惨白斑块。
        let wet_spec = spec_accum / (vec3<f32>(1.0) + spec_accum * 1.15);
        out_rgb += wet_spec;
    }
    return clamp(out_rgb, vec3<f32>(0.0), vec3<f32>(1.0));
}

// 立体冷暖半球补光：给背阴地形坡面补入克制的冷天光与暖土弹射；深邃夜晚自动压暗不冲淡暗部。
fn eval_hemisphere_fill(albedo: vec3<f32>, N: vec3<f32>, shadow_lit: f32) -> vec3<f32> {
    let str = wow_light.enh_atmo2.y;
    if (str <= 0.001) {
        return vec3<f32>(0.0);
    }
    let to_sun = -normalize(wow_light.light_sun.xyz);
    let ndotl = max(dot(N, to_sun), 0.0);
    let back_w = 1.0 - ndotl * 0.62 * shadow_lit;
    let hemi_t = clamp(N.y * 0.5 + 0.5, 0.0, 1.0);
    let sky_fill = wow_light.enh_sky_zenith.rgb * 0.13;
    let gnd_fill = mix(wow_light.enh_sky_horizon.rgb, vec3<f32>(0.36, 0.29, 0.21), 0.55) * 0.085;
    let night_keep = mix(1.0, mix(0.32, 0.06, wow_light.enh_rain_fog.w), wow_light.grade.x);
    return albedo * mix(gnd_fill, sky_fill, hemi_t) * (back_w * str * night_keep);
}

// 水下沉浸焦散光网（Luxvelum "Water Under Water"）：仅潜入清水/海水时在海底投下随水深衰减的动态光网。
fn eval_underwater_caustics(P: vec3<f32>, N: vec3<f32>, eye_z: f32) -> vec3<f32> {
    let uw_str = wow_light.enh_atmo2.z;
    if (uw_str <= 0.001 || eye_z >= 64.0) {
        return vec3<f32>(0.0);
    }
    let depth = wow_light.enh_atmo2.w - P.y;
    if (depth <= 0.02) {
        return vec3<f32>(0.0);
    }
    let up = smoothstep(-0.10, 0.40, N.y);
    if (up <= 0.005) {
        return vec3<f32>(0.0);
    }
    let cel = wow_light.enh_celestial.xyz;
    let t = wow_light.enh_celestial_tint.w;
    let proj = P.xz - cel.xz * (min(depth, 24.0) / max(cel.y, 0.38));
    let p1 = proj * 0.62 + vec2<f32>(t * 0.58, -t * 0.42);
    let p2 = vec2<f32>(proj.x * 0.54 - proj.y * 0.48, proj.x * 0.48 + proj.y * 0.54)
        + vec2<f32>(-t * 0.49, t * 0.63);
    let w1 = sin(p1.x + sin(p1.y * 1.15 + t * 0.45)) * cos(p1.y - cos(p1.x * 1.10 - t * 0.35));
    let w2 = sin(p2.x - cos(p2.y * 1.20 - t * 0.50)) * cos(p2.y + sin(p2.x * 1.05 + t * 0.40));
    let c_main = pow(clamp(1.0 - abs(w1 + w2 * 0.85), 0.0, 1.0), 4.2);
    let c_b = pow(clamp(1.0 - abs(w1 * 0.96 + w2 * 0.90 + 0.09), 0.0, 1.0), 4.5);
    let depth_fade = exp(-depth * 0.085);
    let dist_fade = 1.0 - smoothstep(26.0, 64.0, eye_z);
    let cel_gain = clamp(cel.y * 1.8 + 0.25, 0.20, 1.0)
        * clamp(1.0 - 0.55 * wow_light.enh_extra.z, 0.25, 1.0);
    let net = vec3<f32>(c_main * 0.92, c_main * 1.04, mix(c_main, c_b, 0.55) * 1.12);
    return net * wow_light.enh_celestial_tint.rgb * (0.48 * uw_str * up * depth_fade * dist_fade * cel_gain);
}

// 水下物理光谱选择吸收与深水纵深雾：红光优先衰减，远处平稳化入清透青蓝。
fn apply_underwater_absorb(rgb: vec3<f32>, P: vec3<f32>, eye_z: f32) -> vec3<f32> {
    let uw_str = wow_light.enh_atmo2.z;
    if (uw_str <= 0.001) {
        return rgb;
    }
    let depth = max(wow_light.enh_atmo2.w - P.y, 0.0);
    let sub_gate = smoothstep(-0.15, 0.35, depth);
    if (sub_gate <= 0.005) {
        return rgb;
    }
    let d = max(eye_z, 0.0);
    let absorb = exp(-d * vec3<f32>(0.028, 0.011, 0.006) * uw_str * sub_gate);
    let deep_fog = clamp(1.0 - exp(-d * (0.014 + 0.0012 * min(depth, 20.0)) * uw_str), 0.0, 0.62) * sub_gate;
    let tinted = rgb * mix(vec3<f32>(1.0), absorb, 0.72);
    return mix(tinted, wow_light.enh_underwater.rgb, deep_fog);
}

@fragment
fn fragment(in: TerrainVsOut) -> @location(0) vec4<f32> {
    let eye_z = in.world_position.w;
    // The far-clip wall: the reference clips the detailed world per pixel at its far plane
    // (`farclip`, about 777 yd). Discard beyond `fog_params.w` (0 disables) on planar eye-Z.
    if (wow_light.fog_params.w > 0.0 && eye_z > wow_light.fog_params.w) {
        discard;
    }

    // Per-chunk array indices baked per vertex, COLOR the 4 layers and UV1.x the alpha; constant
    // across a chunk, so they interpolate back to the integer.
    let li = vec4<i32>(round(in.color));
    let ai = i32(round(in.uv_b.x));

    let tiled = in.uv * t.params.x;
    // Compute explicit gradients once in uniform control flow, scaled by render-scale mip_bias,
    // so only non-zero splat layers sample `layer_array`.
    let lod_scale = exp2(view.mip_bias);
    let ddx = dpdx(tiled) * lod_scale;
    let ddy = dpdy(tiled) * lod_scale;

    // The alpha and shadow maps (one untiled 64² grid per chunk) share the layers' repeat sampler,
    // so a linear footprint at a chunk edge would wrap to the far edge; a half-texel inset clamps.
    let auv = clamp(in.uv, vec2<f32>(0.5 / 64.0), vec2<f32>(1.0 - 0.5 / 64.0));
    let low = wow_light.terrain_opts.w > 0.5;
    var a: vec4<f32>;
    if (low) {
        a = half_map(alpha_array, auv, ai);
    } else {
        a = textureSampleLevel(alpha_array, splat_samp, auv, ai, 0.0);
    }

    // `.a` is the `_s` texture's sheen mask, 0 without an `_s`. A negative base index names a
    // reflection cube (`-1 - index`); `t.params.z` is uniform per tile so tiles without cubes
    // skip the cubemap sample completely.
    var s0 = textureSampleGrad(layer_array, splat_samp, tiled, max(li.x, 0), ddx, ddy);
    if (t.params.z > 0.5) {
        let env0 =
            textureSampleBias(env_cubes, splat_samp, in.env_dir, max(-li.x - 1, 0), view.mip_bias);
        s0 = select(s0, env0, li.x < 0);
    }

    // The splat. On a big-alpha map the layers are a weighted sum: the base pass scales layer 0 by
    // `1 − saturate(a.r + a.g + a.b)` and each later pass adds its layer times its own weight
    // (`GxBlend_NoAlphaAdd`, `0x7d13f0`). Otherwise each layer lerps over the result so far
    // (`GxBlend_Alpha`, `0x7d1ad0`). The `.a` sheen mask blends with the colour's weights (the
    // fragment program's `secondary · texture[0].w`).
    var texel: vec4<f32>;
    if (t.params.y > 0.5) {
        let base_w = 1.0 - saturate(a.r + a.g + a.b);
        texel = s0 * base_w;
        if (a.r > 0.0) {
            texel += textureSampleGrad(layer_array, splat_samp, tiled, li.y, ddx, ddy) * a.r;
        }
        if (a.g > 0.0) {
            texel += textureSampleGrad(layer_array, splat_samp, tiled, li.z, ddx, ddy) * a.g;
        }
        if (a.b > 0.0) {
            texel += textureSampleGrad(layer_array, splat_samp, tiled, li.w, ddx, ddy) * a.b;
        }
    } else {
        texel = s0;
        if (a.r > 0.0) {
            texel = mix(texel, textureSampleGrad(layer_array, splat_samp, tiled, li.y, ddx, ddy), a.r);
        }
        if (a.g > 0.0) {
            texel = mix(texel, textureSampleGrad(layer_array, splat_samp, tiled, li.z, ddx, ddy), a.g);
        }
        if (a.b > 0.0) {
            texel = mix(texel, textureSampleGrad(layer_array, splat_samp, tiled, li.w, ddx, ddy), a.b);
        }
    }
    let color = texel.rgb;
    let specmask = texel.a;

    let primary = in.primary;

    // MCSH baked shadow. With `pixelShaders` and `specular` on, terrain is one pass through
    // `terrainp_s.bls`, which reads the MCSH bit from the blend texture's alpha (1 lit, 0 shadowed)
    // and uses it twice, below; with them off the reference draws a separate ambient-tint overlay.
    // Our `shadow_array` is 255 shadowed, 0 lit; a chunk with no MCSH map (`uv_b.y < 0`) is lit.
    var shadow_lit = 1.0;
    let si = in.uv_b.y;
    if (si >= 0.0) {
        var mcsh: f32;
        if (low) {
            mcsh = half_map(shadow_array, auv, i32(round(si))).r;
        } else {
            mcsh = textureSampleLevel(shadow_array, splat_samp, auv, i32(round(si)), 0.0).r;
        }
        shadow_lit = 1.0 - mcsh;
    }
    // The shadow maps' receive, without the model programs' grazing fade.
    if (wow_light.enh_atmo2.y > 0.001) {
        shadow_lit = wow_shadow::terrain_term_soft(
            in.world_position.xyz,
            shadow_lit,
            wow_light.sh_c16.w > 0.5,
            in.clip_position.xy,
            wow_light.enh_atmo2.y,
        );
    } else {
        shadow_lit = wow_shadow::terrain_term(
            in.world_position.xyz,
            shadow_lit,
            wow_light.sh_c16.w > 0.5,
        );
    }

    // The `terrainp_s.bls` combine, then an LDR clamp:
    //   diffuse  = tex · primary · (0.3·shadow + 0.7)   (a flat −30% in shadow, no tint)
    //   specular = sheen · mask · shadow                 (none in shadow)
    let c_shad = eval_cloud_shadow(in.world_position.xyz);
    let shadow_col = wow_shadow::shadow_tint(
        shadow_lit,
        wow_light.enh_sky_zenith.rgb,
        wow_light.enh_atmo2.y,
    );
    let n_px = normalize(in.world_normal);
    var diffuse_term = color * primary * shadow_col * c_shad;
    if (wow_light.enh_atmo2.y > 0.001) {
        diffuse_term += eval_hemisphere_fill(color, n_px, shadow_lit) * c_shad;
    }
    if (wow_light.enh_flags.z > 0.001 && eye_z < 75.0) {
        let px_pts = point_light_pixel_sum(in.world_position.xyz, n_px);
        diffuse_term += color * px_pts;
    }
    if (wow_light.enh_atmo2.z > 0.001) {
        diffuse_term += color * eval_underwater_caustics(in.world_position.xyz, n_px, eye_z) * c_shad;
    }
    // Terrain Highlights off draws no sheen (the map's specular flag, `0x7bd8a0`).
    let spec_term = in.specular * specmask * shadow_lit * wow_light.terrain_opts.z * c_shad;
    var tuned = clamp(diffuse_term + spec_term, vec3<f32>(0.0), vec3<f32>(1.0));
    if (wow_light.enh_atmo2.z <= 0.001) {
        tuned = apply_wet_terrain(tuned, in.world_position.xyz, n_px, eye_z);
    } else {
        tuned = apply_underwater_absorb(tuned, in.world_position.xyz, eye_z);
    }

    // Gamma-space fog on planar eye-Z, as the reference computes `fogcoord`, not radial distance,
    // through its curve ([`fog_curve`]).
    if (wow_light.fog_color.w > 0.5) {
        var factor = fog_curve(wow_light.fog_params.xy, wow_light.point_count.z, eye_z);
        var fog_rgb = wow_light.fog_color.xyz;
        var g_fog = 0.0;
        var mist_col = fog_rgb;
        if ((wow_light.enh_flags.y > 0.001 || wow_light.enh_rain_fog.x > 0.001) && wow_light.enh_atmo2.z <= 0.001) {
            let to_pos = in.world_position.xyz - view.world_position.xyz;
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
                // 两层世界空间缓慢平流山谷流雾 + 雨天动态积雾前移柔和覆盖。
                let rain_mist = wow_light.enh_atmo2.x;
                let fog_t = wow_light.enh_celestial_tint.w;
                let fog_p = in.world_position.xz * 0.013 + vec2<f32>(0.022, 0.014) * fog_t;
                let flow_n = cloud_shadow_noise(fog_p) * 0.62
                    + cloud_shadow_noise(fog_p * 2.1 - vec2<f32>(0.018, -0.015) * fog_t + vec2<f32>(7.3, 13.1)) * 0.38;
                let flow_mod = mix(0.76, 1.32, flow_n);
                let near_gate = smoothstep(mix(18.0, 9.0, rain_mist), mix(65.0, 44.0, rain_mist), dist);
                let h_fog = clamp(
                    1.0 - exp(-wow_light.enh_fog.x * flow_mod * dist * height_int),
                    0.0,
                    mix(0.68, 0.78, rain_mist),
                ) * near_gate;
                factor = factor * (1.0 - h_fog);
                if (rain_mist > 0.01) {
                    fog_rgb = mix(fog_rgb, wow_light.enh_sky_horizon.rgb, 0.16 * rain_mist * h_fog);
                }
            }
            if (wow_light.enh_fog.w > 0.001) {
                let v_dir = to_pos / max(dist, 1e-4);
                let cos_t = max(dot(v_dir, wow_light.enh_celestial.xyz), 0.0);
                let mie = pow(cos_t, 6.0) * wow_light.enh_fog.w;
                fog_rgb = mix(fog_rgb, wow_light.enh_celestial_tint.rgb, clamp(mie, 0.0, 0.55));
            }
            // 雨天贴地流雾：紧贴路面缓慢飘移，浓淡与高度受面板双滑块独立调节，下雪与沙尘严格为 0。
            let g_dens = wow_light.enh_rain_fog.x;
            if (g_dens > 0.001) {
                let g_base = wow_light.enh_rain_fog.y;
                let g_h = max(wow_light.enh_rain_fog.z, 1.2);
                let y_cam = view.world_position.y - g_base;
                let y_px = in.world_position.y - g_base;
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
                let mp1 = in.world_position.xz * 0.055 - wdir * (ft * 0.42);
                let mp2 = in.world_position.xz * 0.125 - (wdir * 0.72 + wperp * 0.35) * (ft * 0.68) + vec2<f32>(11.7, 5.3);
                let wisp = cloud_shadow_noise(mp1) * 0.58 + cloud_shadow_noise(mp2) * 0.42;
                let wisp_mod = mix(0.42, 1.48, smoothstep(0.18, 0.85, wisp));
                let near_g = smoothstep(2.2, 16.0, dist);
                let sigma = (0.018 + 0.068 * g_dens * g_dens) * wisp_mod;
                g_fog = clamp(1.0 - exp(-sigma * dist * clamp(slab_int, 0.0, 1.65)), 0.0, 0.76 * g_dens)
                    * near_g * mix(0.30, 1.0, top_fade);
                mist_col = mix(fog_rgb, wow_light.enh_sky_horizon.rgb * 0.88 + vec3<f32>(0.022, 0.028, 0.038), 0.22);
            }
        }
        tuned = mix(fog_rgb, tuned, factor);
        if (g_fog > 0.001) {
            tuned = mix(tuned, mist_col, g_fog);
        }
    }

    // Raw gamma out: the framebuffer holds gamma bytes and blends in gamma like the reference's;
    // the frame's one decode is the FFXGlow combine.
    return vec4<f32>(tuned, 1.0);
}
