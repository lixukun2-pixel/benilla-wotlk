// The model pass for M2, WMO and ground-clutter meshes, lit and fogged in gamma space:
//   M2:           color = clamp01(A + D·I·(4/17)(0.375 + 2μ + 1.875μ²)) × tex × tint, μ = N·L
//   clutter, WMO: color = clamp(ambient + diffuse·max(N·L, 0)) × tex × tint
//   fog:          color = mix(fog_color, color, fog_factor); out = color, raw gamma
// The M2 law is the order-2 SH lobe of `Shaders\Vertex\Model2.bls` (cvar `M2UseShaders`, default
// 1); M2's one FFP light site runs only with that cvar off. Clutter and WMO are the FFP
// light (GL_LIGHTING, GL_LIGHT0, GL_COLOR_MATERIAL); clutter's normal is the terrain normal under
// the tuft, which the reference writes onto the clutter vertex.
// Not built: a specular term (the M2 per-material shininess is only inferred) and the WMO
// per-group authored colour.

#import bevy_pbr::{
    mesh_view_bindings::view,
    mesh_functions,
}
#import benilla_assets::wow_shadow

// bevy_pbr 0.18.1's `forward_io::FragmentOutput`. No depth output: a fragment depth write costs
// the pipeline early-Z, so the sky lane pins its depth in the vertex stage.
struct WowFragOut {
    @location(0) color: vec4<f32>,
}

// Per-material uniforms at binding 100, in `WowModelExt`'s field order (materials.rs).
//   clutter_fade: x = plateau-end view depth (yd, 0.75·far), y = ramp-zero view depth (the ~70 yd
//     detail-doodad horizon), z = the batch marker bits, w = clutter
//   model_flags: x = WMO, y = fade blend twin, z = interior (a WMO interior group, or an interior
//     M2 lit by its SH probe), w = unlit fullbright (M2 UNLIT 0x01 or Mod/Mod2x, or WMO UNLIT on
//     an exterior-group batch; the interior drawer ignores it)
struct ModelParams {
    clutter_fade: vec4<f32>,
    model_flags: vec4<f32>,
    // x = the terrain-shade selector (see the doodad sun), y = the WMO batch order, zw = the
    // UV-scroll seed.
    sun_scale: vec4<f32>,
    // xyz = the animated M2Color tint (identity when static); w = the WMO interior batch class:
    // 0 exterior law, 1 INT, 2 TRANS.
    tint: vec4<f32>,
    // WMO glass, 0 on M2: xyz = the MOMT SIDN (0x10) emissive (gamma /255), w = MOMT WINDOW (0x20).
    sidn: vec4<f32>,
    // Rows of `wow_light.matanim`, 0 = identity: x = UV scroll, y = tint, z = texture-transform
    // affine, w = the UI tile's cell clip.
    anim_slots: vec4<f32>,
    // A WMO batch under its root's MOHD 0x2 (the unified law): xyz = the MOHD ambient (gamma /255),
    // w = 1. Zero elsewhere.
    wmo_unified: vec4<f32>,
    // An M2 batch's pixel combiner (`wow_combine`): x = its shader code + 1, 0 for the one-stage
    // modulate; y = bit 0 stage 1 on the sphere map, bit 1 stage 0 on the second UV set.
    combiner: vec4<f32>,
    // The combiner's stage-1 texture transform: xy = its offset at t = 0, z/w = its UV-scroll and
    // affine rows of `wow_light.matanim`, 0 = identity.
    stage1: vec4<f32>,
    // Linear base_color RGBA (`StandardMaterial::base_color.to_linear()`).
    base_color: vec4<f32>,
    // x = alpha-mask cutoff (>= 0.0 for AlphaMode::Mask, -1.0 otherwise),
    // y = 1.0 when stage-0 texture is bound, else 0.0.
    alpha_params: vec4<f32>,
};
@group(#{MATERIAL_BIND_GROUP}) @binding(0) var<uniform> m: ModelParams;
// Stage-0 base colour texture (fallback white where none).
@group(#{MATERIAL_BIND_GROUP}) @binding(1) var wow_base_texture: texture_2d<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(2) var wow_base_sampler: sampler;
// The combiner's stage-1 texture (white where none).
@group(#{MATERIAL_BIND_GROUP}) @binding(3) var wow_texture2: texture_2d<f32>;
@group(#{MATERIAL_BIND_GROUP}) @binding(4) var wow_sampler2: sampler;

// The shared light buffer (`lighting::global_light`, rows as packed there), updated once per
// frame; terrain.wgsl mirrors the prefix, so a tree and the ground under it fog alike.
struct WowLight {
    light_ambient: vec4<f32>, // rgb ambient; w = the character ambient, a unit's ambient factor
    light_diffuse: vec4<f32>, // rgb sun diffuse; w = clamp-light flag (>0.5 ⇒ saturate)
    light_sun: vec4<f32>,     // xyz sun travel dir (to-light = −xyz); w = directional enable
    light_spec: vec4<f32>,    // terrain's specular (w = its shininess); unread here
    fog_color: vec4<f32>,     // rgb row-7 fog (gamma); w = enable (>0.5)
    fog_params: vec4<f32>,    // x = start, y = end, z = shadow cutoff, w = farclip wall
    // Rows 6-12: the reference's `Model2.bls` order-2 SH probe of the scene light at intensity 1:
    // ambient DC in the c10 `.w` lanes, the sun's bands in c10.xyz, c13 and c16.xyz. Every sun band
    // is linear in the committed colour, so all scale by the intensity (never I²).
    sh_c10_r: vec4<f32>,
    sh_c10_g: vec4<f32>,
    sh_c10_b: vec4<f32>,
    sh_c13_r: vec4<f32>,
    sh_c13_g: vec4<f32>,
    sh_c13_b: vec4<f32>,
    // xyz = the c16 quadratic band (x²−y²) per channel; w = mode 5.
    sh_c16: vec4<f32>,
    _water: array<vec4<f32>, 4>, // rows 13-16: the liquid swatches, unread here
    // x = the SIDN night fraction (1 overnight, 0 by day); yzw = the sun's SH DC at intensity 1.
    grade: vec4<f32>,
    // Rows 18-19: the interior fog, the 4 s camera-in-WMO MFOG crossfade (the scene fog outdoors).
    wmo_fog_color: vec4<f32>,    // rgb interior fog (gamma); w = enable (mirrors fog_color.w)
    wmo_fog_params: vec4<f32>,   // x = start yd, y = end yd; zw unused
    // Row 20 `.x` = the point-light count, rows 21-37 移动端画质增强参数（原版模式全 0），
    // then per light `[pos.xyz, range]`, `[rgb, kind_flag]`.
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
    // The interior-prop SH probes, 7 rows per slot (`MAX_PROP_PROBES` = 8192 slots). Only this
    // shader declares this tail; the other shaders bind the same buffer by its prefix.
    prop_probes: array<vec4<f32>, 57344>,
    // Per rig slot (sizes mirrored in rig_palette.rs): the base bone index into `palettes` and the
    // body's bone count (`wow_rig_row`); 3 rows a bone, `rig_from_joint × inverse_bindpose` from
    // the rig's own origin.
    rig_table: array<u32, 2048>,
    // Per rig slot: the M2 body tint (`model+0x184/188/18c`) packed `0xFFRRGGBB` like the
    // reference's node value (`param | 0xff000000`); 0 is identity.
    rig_tint: array<u32, 2048>,
    // Per rig slot: the world origin its palette rows are measured from.
    rig_origin: array<vec4<f32>, 2048>,
    // The mat-anim rows (size mirrored in mat_anim_table.rs), row 0 zero: a UV-scroll delta (xy),
    // a tint delta (xyz), a texture-transform affine `[cos − 1, sin, sx − 1, sy − 1]` or a UI cell.
    matanim: array<vec4<f32>, 2048>,
    // Per rig slot, the straddle waterline (size mirrored in straddle.rs): x = its world height
    // (Bevy Y), y = the side the near copy keeps (+1 above, −1 below, 0 not straddling).
    water_clip: array<vec2<f32>, 2048>,
    palettes: array<vec4<f32>>,
};
@group(#{MATERIAL_BIND_GROUP}) @binding(5) var<storage, read> wow_light: WowLight;

// The M2 cutout alpha-test reference, 224/255; in sync with `materials::VANILLA_ALPHA_KEY_REF`.
const VANILLA_ALPHA_KEY: f32 = 0.8784314;

// The detail-doodad pass's stage-0 `D3DSAMP_MIPMAPLODBIAS = +0.25`.
const DETAIL_DOODAD_LOD_BIAS: f32 = 0.25;

// Bevy's `VertexOutput` (same fields, locations and defs; no tangents, morphs or visibility
// ranges) plus our interpolants; the fragment rebuilds a `VertexOutput` from it.
struct WowVsOut {
    @builtin(position) position: vec4<f32>,
    @location(0) world_position: vec4<f32>,
    @location(1) world_normal: vec3<f32>,
#ifdef VERTEX_UVS_A
    @location(2) uv: vec2<f32>,
#endif
#ifdef VERTEX_UVS_B
    @location(3) uv_b: vec2<f32>,
#endif
#ifdef VERTEX_COLORS
    @location(5) color: vec4<f32>,
#endif
#ifdef VERTEX_OUTPUT_INSTANCE_INDEX
    @location(6) @interpolate(flat) instance_index: u32,
#endif
    // The lit primary colour ([`wow_lit_primary`]), per vertex as the reference's vertex programs
    // write `result.color`; a unified WMO batch's lit-pass V.
    @location(8) lit_primary: vec3<f32>,
    // The combiner's stage-1 coordinate: the second UV set or the sphere map.
    @location(11) uv2: vec2<f32>,
#ifdef WOW_MERGED_FADE
    // A merged blob's per-placement fade alpha, constant over the placement.
    @location(9) merged_fade: f32,
#endif
#ifdef WOW_MERGED_SLOT
    @location(10) @interpolate(flat) merged_slot: u32,
#endif
}

// Zero-safe normalize. M2s author `(0,0,0)` normals (`Creature\QuirajProphet`) and the reference
// lights them: `Model2.bls` normalizes with `RSQ`/`MUL`, where `0 × INF` is 0, leaving the SH DC
// term. `normalize(0)` is NaN, which clamps to 0 and blacks the batch. Wrapping `normalize`
// rather than `v · inverseSqrt(l2)` keeps every nonzero normal's bits.
fn wow_normalize(v: vec3<f32>) -> vec3<f32> {
    let l2 = dot(v, v);
    return select(vec3<f32>(0.0), normalize(v), l2 > 1e-12);
}

// The point lights at P: the reference commits at most three per draw, the nearest to the
// receiving unit's own position `anchor` (gathers by squared distance, seats
// slots 1-3). Range bounds candidacy only; a selected light falls off as `1/(0.7·d + 0.03·d²)`,
// diffuse only, on the submitted normal (no GL_LIGHT_MODEL_TWO_SIDE). Mirrored in terrain.wgsl.
fn point_light_sum(P: vec3<f32>, N: vec3<f32>, anchor: vec3<f32>) -> vec3<f32> {
    let count = u32(wow_light.point_count.x);
    var sel = array<u32, 3>(0u, 0u, 0u);
    var sd = array<f32, 3>(1e30, 1e30, 1e30);
    for (var i = 0u; i < count; i = i + 1u) {
        let pos_range = wow_light.points[2u * i];
        let dv = pos_range.xyz - anchor;
        let d2 = dot(dv, dv);
        if (d2 > pos_range.w * pos_range.w) {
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

// The centre of the MCNK chunk under P, the light anchor for world-merged clutter, since the
// reference gathers lights per terrain chunk (mirrored in terrain.wgsl). WoW x/y are Bevy −z/−x
// and the grid is symmetric, so snapping Bevy x/z lands on the same cells. The height is the
// vertex's own, not the chunk record's: lights sit near the surface.
fn mcnk_cell_anchor(P: vec3<f32>) -> vec3<f32> {
    let cell = 533.33333 / 16.0;
    let half = 32.0 * 533.33333;
    let ix = floor((half + P.x) / cell);
    let iz = floor((half + P.z) / cell);
    return vec3<f32>((ix + 0.5) * cell - half, P.y, (iz + 0.5) * cell - half);
}

#ifdef WOW_MERGED_FADE
// The doodad fade curve (in sync with `model_fade::doodad_fade_alpha`): alpha =
// 1 − (d − start)/range, d = horizontal distance − radius, over a size-bucketed band.
fn merged_fade_alpha(radius: f32, horiz_dist: f32) -> f32 {
    if (radius > 7.0) {
        return 1.0;
    }
    var start = 150.0;
    var range = 50.0;
    if (radius <= 0.5) {
        start = 40.0;
        range = 10.0;
    } else if (radius <= 2.5) {
        start = 100.0;
        range = 25.0;
    }
    let d = horiz_dist - radius;
    return clamp(1.0 - (d - start) / range, 0.0, 1.0);
}
#endif

// Bevy 0.18's `forward_io::Vertex` at Bevy's locations, plus the palette joints at 10/11 (appended
// by `WowModelExt::specialize` for a mesh with `ATTRIBUTE_WOW_JOINT_INDEX`) and the merged-blob
// attributes at 12/13.
struct WowVertex {
    @builtin(instance_index) instance_index: u32,
#ifdef VERTEX_POSITIONS
    @location(0) position: vec3<f32>,
#endif
#ifdef VERTEX_NORMALS
    @location(1) normal: vec3<f32>,
#endif
#ifdef VERTEX_UVS_A
    @location(2) uv: vec2<f32>,
#endif
#ifdef VERTEX_UVS_B
    @location(3) uv_b: vec2<f32>,
#endif
#ifdef VERTEX_COLORS
    @location(5) color: vec4<f32>,
#endif
#ifdef WOW_RIG_SKIN
    @location(10) joint_indices: vec4<u32>,
    @location(11) joint_weights: vec4<f32>,
#endif
#ifdef WOW_MERGED_FADE
    // The placement fade sphere: xyz = world centre, w = fade radius.
    @location(12) fade_sphere: vec4<f32>,
#endif
#ifdef WOW_MERGED_SLOT
    // The interior-prop SH-probe slot, in place of the per-entity MeshTag payload.
    @location(13) merged_slot: u32,
#endif
}

#ifdef WOW_RIG_SKIN
// A slot's table word holds the base bone (bits 0..=16) and the body's bone count above it; a joint
// with bit 15 names a rider row after the body's bones (model.rs `RIDER_JOINT_BIT`).
fn wow_rig_row(word: u32, joint: u32) -> u32 {
    let base = word & 0x1ffffu;
    return select(base + joint, base + (word >> 17u) + (joint & 0x7fffu), joint >= 0x8000u);
}

fn wow_rig_slot(instance_index: u32) -> u32 {
    return (mesh_functions::get_tag(instance_index) >> 19u) & 0x7ffu;
}

// Blends the four weighted bones' palette rows into `rig_from_local`, which replaces the mesh's
// world matrix like Bevy's `skin_model`; its translation is relative to `rig_origin[slot]`.
fn wow_skin_model(instance_index: u32, indices: vec4<u32>, weights: vec4<f32>) -> mat4x4<f32> {
    let word = wow_light.rig_table[wow_rig_slot(instance_index)];
    let b0 = 3u * wow_rig_row(word, indices.x);
    let b1 = 3u * wow_rig_row(word, indices.y);
    let b2 = 3u * wow_rig_row(word, indices.z);
    let b3 = 3u * wow_rig_row(word, indices.w);
    let r0 = weights.x * wow_light.palettes[b0]
        + weights.y * wow_light.palettes[b1]
        + weights.z * wow_light.palettes[b2]
        + weights.w * wow_light.palettes[b3];
    let r1 = weights.x * wow_light.palettes[b0 + 1u]
        + weights.y * wow_light.palettes[b1 + 1u]
        + weights.z * wow_light.palettes[b2 + 1u]
        + weights.w * wow_light.palettes[b3 + 1u];
    let r2 = weights.x * wow_light.palettes[b0 + 2u]
        + weights.y * wow_light.palettes[b1 + 2u]
        + weights.z * wow_light.palettes[b2 + 2u]
        + weights.w * wow_light.palettes[b3 + 2u];
    // r0/r1/r2 are the affine's rows; a WGSL matrix is column-major.
    return mat4x4<f32>(
        vec4<f32>(r0.x, r1.x, r2.x, 0.0),
        vec4<f32>(r0.y, r1.y, r2.y, 0.0),
        vec4<f32>(r0.z, r1.z, r2.z, 0.0),
        vec4<f32>(r0.w, r1.w, r2.w, 1.0),
    );
}

// bevy_pbr::skinning's inverse-transpose via the adjugate, verbatim.
fn inverse_transpose_3x3m(in: mat3x3<f32>) -> mat3x3<f32> {
    let x = cross(in[1], in[2]);
    let y = cross(in[2], in[0]);
    let z = cross(in[0], in[1]);
    let det = dot(in[2], z);
    return mat3x3<f32>(x / det, y / det, z / det);
}

fn wow_skin_normals(frame_from_local: mat4x4<f32>, normal: vec3<f32>) -> vec3<f32> {
    return wow_normalize(
        inverse_transpose_3x3m(mat3x3<f32>(
            frame_from_local[0].xyz,
            frame_from_local[1].xyz,
            frame_from_local[2].xyz
        )) * normal
    );
}
#endif

// The env stage's generated coordinate, `Diffuse_Env.bls` and `Diffuse_T1_Env.bls`: in view space,
// h = −R + (0, 0, 1) for R = reflect(P̂, N), and uv = h.xy / |h| · ½ + ½. The reference view basis
//Is Bevy's with z negated, so −R there is (−R.x, −R.y, R.z) here.
fn wow_sphere_map(p_view: vec3<f32>, n_view: vec3<f32>) -> vec2<f32> {
    let r = reflect(normalize(p_view), n_view);
    let h = vec3<f32>(-r.x, -r.y, r.z + 1.0);
    return h.xy * inverseSqrt(max(dot(h, h), 1e-12)) * 0.5 + vec2<f32>(0.5, 0.5);
}

// The lit primary colour of one vertex. The reference lights per vertex: an M2's vertex program
// (`Model2.wfx` → `Diffuse_T1.bls`) and a WMO's (`MapObjDiffuse_T1.bls`, `MapObjUDiffuse_T1.bls`)
// write the light sum to `result.color`, clamped there, and the pixel combiners modulate the
// texture by the interpolated `fragment.color.primary`. So the families below run per vertex and
// the fragment keeps the texture, the shadow-map receive and the fog. A zero normal lights with the
// DC terms alone (`wow_normalize`), and its colour interpolates into its lit neighbours.
// `point_diffuse` is the point-light sum; `vc` the vertex colour (`has_vc`), white without one.
// A unified WMO batch (MOHD 0x2) returns its lit pass's V instead of the primary colour.
fn wow_lit_primary(
    world_normal: vec3<f32>,
    point_diffuse: vec3<f32>,
    raw_tag: u32,
    probe_slot: u32,
    vc: vec4<f32>,
    has_vc: bool,
) -> vec3<f32> {
    // The MeshTag fields the light reads (layout at the fragment's tag decode).
    let highlighted = (raw_tag & 0x80000000u) != 0u;
    let fade_tag = raw_tag & 0x3fffffffu;
    let highlight = select(vec3<f32>(0.0), wow_light.light_ambient.rgb, highlighted);
    let interior_prop = m.model_flags.z > 0.5 && m.model_flags.x < 0.5;
    // The body tint by rig slot, 0 = identity: GL_COLOR_MATERIAL's colour, inside the clamp.
    let tint_word = wow_light.rig_tint[(fade_tag >> 19u) & 0x7ffu];
    let inst_tint = select(
        vec3<f32>(
            f32((tint_word >> 16u) & 0xffu),
            f32((tint_word >> 8u) & 0xffu),
            f32(tint_word & 0xffu),
        ) * (1.0 / 255.0),
        vec3<f32>(1.0),
        tint_word == 0u,
    );
    let is_clutter = m.clutter_fade.w > 0.5;
    let L = -normalize(wow_light.light_sun.xyz);
    // The reference never enables GL_LIGHT_MODEL_TWO_SIDE: the submitted normal, unflipped.
    let n_lit = wow_normalize(world_normal);
    let ndotl = max(dot(n_lit, L), 0.0);
    // A unit's part (exterior payload bit 14) takes the character ambient, row 0 `.w`: its ambient
    // times the area's factor, each channel held at 1 (`0x7c1968`).
    let unit_lit = !interior_prop && (fade_tag & 0x4000u) != 0u;
    let character_ambient = select(1.0, wow_light.light_ambient.w, unit_lit);
    let ambient_nl = min(wow_light.light_ambient.rgb * character_ambient, vec3<f32>(1.0));
    let lit_nl = clamp(ambient_nl + wow_light.light_diffuse.rgb * ndotl, vec3<f32>(0.0), vec3<f32>(1.0));
    // The order-2 SH basis, shared by the exterior lobe and the interior probes.
    let quad = vec4<f32>(n_lit.x * n_lit.y, n_lit.y * n_lit.z, n_lit.z * n_lit.z, n_lit.x * n_lit.z);
    let n1 = vec4<f32>(n_lit, 1.0);
    let x2y2 = n_lit.x * n_lit.x - n_lit.y * n_lit.y;
    // Exterior doodads and entities: the header's `Model2.bls` lobe at the per-instance intensity
    // I, `[node+0xa4]` (animator targets 2.5 lit and 0.5 shadowed; 1.0
    // indoors). `sun_scale.x` picks the family:
    //   ≥ 0.85: an entity M2, 2.5 mixed toward 0.5 by the tag's shade byte
    //   0.5..0.85: a doodad (ADT MDDF or WMO MODD, both one doodad-def kind): 1.0, never 2.5
    //   < 0.5: a doodad on MCSH-shadowed ground: 0.5
    // Deviation: `min(I, 1)`. The reference bakes I into the SH unclamped, so a lit
    // entity commits ×2.5 there and ×1.0 here; lifting the cap takes sun-facing surfaces past 1.0.
    // `entity_shade::LIT_T` aims the lit ramp at 1.0 because of it: lift the cap and set `LIT_T`
    // back to 0.0 together.
    let inst_shade = select(f32((fade_tag >> 6u) & 0xffu) / 255.0, 0.0, interior_prop);
    let mat_shade = select(0.0, 1.0, m.sun_scale.x < 0.5);
    let shade_t = max(mat_shade, inst_shade);
    let mid_band = m.sun_scale.x >= 0.5 && m.sun_scale.x < 0.85;
    let intensity = min(select(mix(2.5, 0.5, shade_t), 1.0, mid_band), 1.0);
    // One `intensity` multiply covers every sun band (never I²); the c10 `.w` ambient does not
    // scale. `pack_model_core_rows` packs the same closed form.
    let sun_dc = wow_light.grade.yzw * intensity;
    // The DC lanes carry the scene ambient alone (`pack_model_core_rows`), so a unit's is scaled
    // here, before the sun.
    let ambient_dc = min(
        vec3<f32>(wow_light.sh_c10_r.w, wow_light.sh_c10_g.w, wow_light.sh_c10_b.w) * character_ambient,
        vec3<f32>(1.0),
    );
    let sun_lobe = vec3<f32>(
        ambient_dc.x + sun_dc.x
            + intensity
                * (dot(wow_light.sh_c10_r.xyz, n_lit) + dot(wow_light.sh_c13_r, quad)
                    + wow_light.sh_c16.x * x2y2),
        ambient_dc.y + sun_dc.y
            + intensity
                * (dot(wow_light.sh_c10_g.xyz, n_lit) + dot(wow_light.sh_c13_g, quad)
                    + wow_light.sh_c16.y * x2y2),
        ambient_dc.z + sun_dc.z
            + intensity
                * (dot(wow_light.sh_c10_b.xyz, n_lit) + dot(wow_light.sh_c13_b, quad)
                    + wow_light.sh_c16.z * x2y2),
    );
    // Clamp the sum, never a term: the lobe's own ringing dips to −0.037·C near μ ≈ −0.53, and a
    // per-term clamp would erase it.
    let lit_doodad = clamp(sun_lobe, vec3<f32>(0.0), vec3<f32>(1.0));
    // WMO and clutter take the FFP N·L light with no terrain shade; the lobe needs the directional
    // light on (`light_sun.w`).
    let is_wmo = m.model_flags.x > 0.5;
    let is_interior = m.model_flags.z > 0.5;
    let use_doodad_shade = (wow_light.light_sun.w > 0.5) && !is_clutter && !is_wmo;
    let lit_exterior = select(lit_nl, lit_doodad, use_doodad_shade);
    // WMO interior groups (`groupFlags & 0x48 == 0`) by batch class (`tint.w`): INT (1) is unlit
    // `tex × MOCV`; TRANS (2) is the reference's two passes, lit × MOCV.a + unlit × (1 − MOCV.a),
    // as one lerp; EXT (0) is `lit_nl`. A WINDOW batch (MOMT 0x20) on the interior drawer lights
    // with ambient = diffuse = the Direct/Ambient midpoint, ambient +16/255.
    let trans_a = vc.a;
    let window_mid = 0.5 * (wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb);
    let lit_window = clamp(
        window_mid + vec3<f32>(16.0 / 255.0) + window_mid * ndotl,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
    let lit_int_base = select(lit_nl, lit_window, m.sidn.w > 0.5);
    var lit_wmo_interior = vec3<f32>(1.0);
    if (m.tint.w > 1.5) {
        lit_wmo_interior = mix(vec3<f32>(1.0), lit_int_base, trans_a);
    } else if (m.tint.w < 0.5) {
        lit_wmo_interior = lit_int_base;
    }
    // Interior M2 props (WMO MODD doodads): the prop's MODD colour through a fixed-axis diffuse
    // lobe plus its group's MOLR lights as an order-2 SH probe, folded at spawn by
    // `lighting::prop_probe_coeffs`. Its soft wrap (≈ 0.088·C side-on) is the reference's response,
    // not a max(N·L, 0).
    let probe = 7u * probe_slot;
    let lit_m2_interior = clamp(
        vec3<f32>(
            dot(wow_light.prop_probes[probe + 0u], n1)
                + dot(wow_light.prop_probes[probe + 3u], quad)
                + wow_light.prop_probes[probe + 6u].x * x2y2,
            dot(wow_light.prop_probes[probe + 1u], n1)
                + dot(wow_light.prop_probes[probe + 4u], quad)
                + wow_light.prop_probes[probe + 6u].y * x2y2,
            dot(wow_light.prop_probes[probe + 2u], n1)
                + dot(wow_light.prop_probes[probe + 5u], quad)
                + wow_light.prop_probes[probe + 6u].z * x2y2,
        ),
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
    let lit_interior = select(lit_m2_interior, lit_wmo_interior, is_wmo);
    // The authored-rig lane (`sun_scale.x` ≥ 1.5, glue scenes): the scene's lights are folded into
    // probe slot 0 of the material's own buffer, which `lit_m2_interior` evaluated (tag 0).
    let is_rig = m.sun_scale.x >= 1.5;
    let lit = select(select(lit_exterior, lit_interior, is_interior), lit_m2_interior, is_rig);
    // SIDN night glow: the emissive × the night fraction (ramping 20:30→21:30, 06:00→07:00), a
    // GL_EMISSION term inside the clamped lit sum.
    var sidn_w = 1.0;
    if (is_interior && is_wmo) {
        if (m.tint.w > 1.5) {
            sidn_w = trans_a; // TRANS: weighted by its lit pass
        } else if (m.tint.w > 0.5) {
            sidn_w = 0.0; // INT: unlit, so no emission
        }
    }
    let sidn_e = m.sidn.rgb * (wow_light.grade.x * sidn_w);
    // MOHD 0x2, the unified drawer: `MapObjUDiffuse_T1` writes V(L) = clamp(L·127/255 + M + e/2)
    // (the fragment's unified branch has the whole law); the lit pass's V, from the section's light.
    if (is_wmo && m.wmo_unified.w > 0.5) {
        // No MOCV adds no light: the unified vertex default is black (`0x7c86f7`).
        let mocv = select(vec3<f32>(0.0), vc.rgb, has_vc);
        let e = 0.5 * clamp(m.sidn.rgb * wow_light.grade.x + highlight, vec3<f32>(0.0), vec3<f32>(1.0));
        let lit_dn = clamp(lit_nl + point_diffuse, vec3<f32>(0.0), vec3<f32>(1.0));
        let lit_a = select(lit_dn, lit_window, m.sidn.w > 0.5);
        return clamp(lit_a * (127.0 / 255.0) + mocv + e, vec3<f32>(0.0), vec3<f32>(1.0));
    }
    // The FFP combine: the light sum clamps, `clamp(C·sum + emission)`, with C the
    // GL_COLOR_MATERIAL colour (MOCV on a WMO, the body tint on an M2). A WMO's emission is the
    // byte-saturated `SIDN + highlight` (`0x7ac8bc`, `0x7acbc2`). A WMO batch without MOCV takes the
    // identity tint slot 0.
    if (is_wmo) {
        let c = select(inst_tint, vc.rgb, has_vc);
        return clamp(
            c * (lit + point_diffuse) + clamp(sidn_e + highlight, vec3<f32>(0.0), vec3<f32>(1.0)),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        );
    }
    return clamp(inst_tint * (lit + point_diffuse) + sidn_e + highlight, vec3<f32>(0.0), vec3<f32>(1.0));
}

// 单个角色/坐骑踩草足迹槽的径向拨开位移（含高度差防穿楼与草心防零除）。
fn eval_trample_slot(world: vec3<f32>, slot: vec4<f32>, fallback_dir: vec2<f32>) -> vec2<f32> {
    if (slot.w <= 0.005) {
        return vec2<f32>(0.0);
    }
    if (abs(world.y - slot.y) > 2.2) {
        return vec2<f32>(0.0);
    }
    let diff = world.xz - slot.xz;
    let dist = length(diff);
    let rad = 1.35 + 0.52 * slot.w;
    if (dist >= rad) {
        return vec2<f32>(0.0);
    }
    let push_dir = select(fallback_dir, diff / max(dist, 0.03), dist > 0.03);
    let falloff = 1.0 - dist / rad;
    return push_dir * (falloff * falloff * slot.w * 0.72);
}

// 活体地表草丛 GPU 位移：双频阵风麦浪 + 天气强风联动 + 4 级玩家/坐骑踩草弯折回弹 + 弧长微压。
fn eval_clutter_disp(world: vec3<f32>, h_norm: f32, seed: f32) -> vec3<f32> {
    let h = clamp(h_norm, 0.0, 1.0);
    if (h <= 0.002) {
        return vec3<f32>(0.0);
    }
    let bend = h * sqrt(h);
    let t = wow_light.enh_celestial_tint.w;
    let w_dir = wow_light.enh_wind.xy;
    let w_perp = vec2<f32>(-w_dir.y, w_dir.x);
    let w_str = wow_light.enh_wind.z;
    let gust_env = wow_light.enh_wind.w;

    // 大尺度草原推进风浪（顺风滚过大片草地）+ 横向扰动。
    let wave_coord = dot(world.xz, w_dir) * 0.42 - t * (1.85 + 0.55 * w_str);
    let cross_coord = dot(world.xz, w_perp) * 0.25 + t * 0.55;
    let wave_main = sin(wave_coord + 0.65 * sin(cross_coord));
    let wave_gust = 0.5 + 0.5 * sin(wave_coord * 0.48 - 1.1);
    let along = (0.28 + 0.58 * wave_gust + 0.42 * wave_main) * (0.145 * w_str * gust_env);

    // 高频个体草叶微颤（基于每株草相位 seed，消除同频僵硬感）。
    let flutter_t = t * (3.2 + 1.1 * w_str) + seed * 6.2831853 + dot(world.xz, vec2<f32>(1.7, 2.3));
    let sway_side = sin(flutter_t) * (0.048 * (0.65 + 0.45 * w_str));
    let flutter_along = cos(flutter_t * 1.37 + seed * 3.1) * (0.025 * w_str);
    var disp_xz = w_dir * (along + flutter_along) + w_perp * sway_side;

    // 玩家与坐骑实时踩草 + 3 级历史足迹缓弹尾迹。
    var trample = eval_trample_slot(world, wow_light.enh_trample0, w_dir)
        + eval_trample_slot(world, wow_light.enh_trample1, w_dir)
        + eval_trample_slot(world, wow_light.enh_trample2, w_dir)
        + eval_trample_slot(world, wow_light.enh_trample3, w_dir);
    let t_len = length(trample);
    if (t_len > 0.85) {
        trample = trample * (0.85 / t_len);
    }
    disp_xz += trample;

    let d_len = length(disp_xz);
    if (d_len > 0.95) {
        disp_xz = disp_xz * (0.95 / d_len);
    }
    let horiz = disp_xz * bend;
    // 近似弧长守恒：草杆吹弯/踩倒时顺势微微下压，避免拉长穿帮。
    let drop_y = -min(length(horiz) * 0.42, 0.32 * h);
    return vec3<f32>(horiz.x, drop_y, horiz.y);
}

// Bevy 0.18's `mesh.wgsl` vertex stage plus our skinning and point lights. A `MaterialExtension`
// replaces the whole stage, so this must track Bevy's on upgrades.
@vertex
fn vertex(vertex: WowVertex) -> WowVsOut {
    var out: WowVsOut;

    let mesh_world_from_local = mesh_functions::get_world_from_local(vertex.instance_index);
    // Precision: `frame_from_local` holds the orientation and a small translation, `frame_origin`
    // the ~9 k yd world position, so no f32 product mixes the two (an f32 ULP at 9 k is ~1 mm).
#ifdef WOW_RIG_SKIN
    var frame_from_local = wow_skin_model(
        vertex.instance_index,
        vertex.joint_indices,
        vertex.joint_weights
    );
    let frame_origin = wow_light.rig_origin[wow_rig_slot(vertex.instance_index)].xyz;
#else
    var frame_from_local = mesh_world_from_local;
    let frame_origin = mesh_world_from_local[3].xyz;
    frame_from_local[3] = vec4<f32>(0.0, 0.0, 0.0, 1.0);
#endif

#ifdef VERTEX_NORMALS
#ifdef WOW_RIG_SKIN
    out.world_normal = wow_skin_normals(frame_from_local, vertex.normal);
#else
    out.world_normal = mesh_functions::mesh_normal_local_to_world(
        vertex.normal,
        vertex.instance_index
    );
#endif
#endif
#ifdef VERTEX_POSITIONS
    // Precision: camera-relative to clip space; `clip_from_world × p_world` cancels
    // catastrophically with camera and geometry near 9 k yd. `world_position` is absolute again:
    // lighting and fog need no such precision.
    var p_cam = (frame_from_local * vec4<f32>(vertex.position, 1.0)).xyz
        + (frame_origin - view.world_position);
    var p_world = p_cam + view.world_position;
#ifdef VERTEX_UVS_B
    if (m.clutter_fade.w > 0.5 && wow_light.enh_extra.w > 0.001) {
        let disp = eval_clutter_disp(p_world, vertex.uv_b.x, vertex.uv_b.y);
        p_cam += disp;
        p_world += disp;
    }
#endif
    out.world_position = vec4<f32>(p_world, 1.0);
    let view_rot = mat3x3<f32>(
        view.view_from_world[0].xyz,
        view.view_from_world[1].xyz,
        view.view_from_world[2].xyz,
    );
    out.position = view.clip_from_view * vec4<f32>(view_rot * p_cam, 1.0);
    // WMO batch order (`sun_scale.y`, 0 off WMO): the reference layers coplanar batches by MOBA
    // draw order under depth-write + LEQUAL; Bevy reorders draws, so a later batch must win the
    // reverse-Z GreaterEqual test. Scaling clip z by (1 + n·2⁻²³) raises z/w by n ULPs. Uniform
    // data, not a `DepthBiasState`, which would make every batch index its own pipeline.
    out.position.z *= 1.0 + m.sun_scale.y * 1.1920929e-7;
#ifdef WOW_SKY_DEPTH
    // The WMO-skybox lane (`clutter_fade.z` bit 13): clip z = 0 is reverse-Z infinitely far, so
    // the world always draws over the sky shell (`benilla_world::sky_order`).
    out.position.z = 0.0;
#endif
#ifdef WOW_MERGED_FADE
    // A fully faded placement leaves the clip volume, so its triangles never rasterize.
    let fade_d = distance(view.world_position.xz, vertex.fade_sphere.xz);
    out.merged_fade = merged_fade_alpha(vertex.fade_sphere.w, fade_d);
    if (out.merged_fade <= 0.0) {
        out.position = vec4<f32>(0.0, 0.0, 2.0, 1.0);
    }
#ifdef WOW_MERGED_SLOT
    out.merged_slot = vertex.merged_slot;
#endif
#endif
#endif

    let combiner_flags = u32(m.combiner.y);
#ifdef VERTEX_UVS_A
    out.uv = vertex.uv;
    out.uv2 = vertex.uv;
#ifdef VERTEX_UVS_B
    // A combiner stage on `T2` reads the second UV set (`Diffuse_T2`, `Diffuse_T1_T2`).
    out.uv2 = vertex.uv_b;
    if ((combiner_flags & 2u) != 0u) {
        out.uv = vertex.uv_b;
    }
#endif
    // Env-mapped stages generate their texcoord per vertex (`wow_sphere_map`): stage 0 under
    // `clutter_fade.z` bit 12 (`texture_unit_lookup[texCoordSet] > 2`), a combiner's stage 1 under
    // its bit 0.
#ifdef VERTEX_POSITIONS
#ifdef VERTEX_NORMALS
    let env0 = (u32(m.clutter_fade.z) & 4096u) != 0u;
    let env1 = (combiner_flags & 1u) != 0u;
    if (env0 || env1) {
        let env = wow_sphere_map(view_rot * p_cam, normalize(view_rot * out.world_normal));
        if (env0) {
            out.uv = env;
        }
        if (env1) {
            out.uv2 = env;
        }
    }
#endif
#endif
#else
    out.uv2 = vec2<f32>(0.0);
#endif
#ifdef VERTEX_UVS_B
    out.uv_b = vertex.uv_b;
#endif

#ifdef VERTEX_COLORS
    out.color = vertex.color;
#endif

#ifdef VERTEX_OUTPUT_INSTANCE_INDEX
    out.instance_index = vertex.instance_index;
#endif

    // Point lights: none on WMO surfaces, none here on interior M2 props (their group's MOLR lights
    // are in the SH probe), else the ≤3 nearest to the instance origin (clutter: its MCNK chunk).
    // 阶段一开启逐像素多点光时，顶点阶段跳过点光以避免重复叠加。
    var point_lit = vec3<f32>(0.0);
    if (wow_light.enh_flags.z <= 0.001 && m.model_flags.x < 0.5 && m.model_flags.z < 0.5) {
        var anchor = mesh_world_from_local[3].xyz;
        if (m.clutter_fade.w > 0.5) {
            anchor = mcnk_cell_anchor(out.world_position.xyz);
        }
        point_lit = point_light_sum(out.world_position.xyz, out.world_normal, anchor);
    }
    var vc = vec4<f32>(1.0);
    var has_vc = false;
#ifdef VERTEX_COLORS
    vc = vertex.color;
    has_vc = true;
#endif
#ifdef WOW_MERGED_SLOT
    let probe_slot = vertex.merged_slot;
#else
    let probe_slot = (mesh_functions::get_tag(vertex.instance_index) >> 6u) & 0x1fffu;
#endif
    out.lit_primary = wow_lit_primary(
        out.world_normal,
        point_lit,
        mesh_functions::get_tag(vertex.instance_index),
        probe_slot,
        vc,
        has_vc,
    );
    return out;
}

// What a combiner leaves of the reference's `rgb = mul·P + add` and its alpha, P the primary
// colour (light × M2Color, the batch alpha in P.a). Where the alpha is a product of P.a the batch
// alpha multiplies it afterwards with the fade; where P.a is added (`has_pa`) it is already in.
struct Combined {
    mul: vec3<f32>,
    add: vec3<f32>,
    a: f32,
    has_pa: bool,
}

// The pixel shaders `Combiners_*.bls` by `CombinerShader::code`: one stage `op`, two stages
// `8 + 8·op0 + op1`, the layered shaders 64-66. Ops: 0 Opaque, 1 Mod, 3 Add, 4 Mod2x, 6 Mod2xNA,
// 7 AddNA.
fn wow_combine(code: u32, t0: vec4<f32>, t1: vec4<f32>, pa: f32) -> Combined {
    var c: Combined;
    c.mul = t0.rgb;
    c.add = vec3<f32>(0.0);
    c.a = t0.a;
    c.has_pa = false;
    switch code {
        case 0u: { c.a = 1.0; }
        case 3u: { c.mul = vec3<f32>(1.0); c.add = t0.rgb; c.a = 1.0; }
        case 4u: { c.mul = 2.0 * t0.rgb; c.a = 2.0 * t0.a; }
        // Opaque_Opaque, _Mod, _Add, _Mod2x, _Mod2xNA, _AddNA.
        case 8u: { c.mul = t0.rgb * t1.rgb; c.a = 1.0; }
        case 9u: { c.mul = t0.rgb * t1.rgb; c.a = t1.a; }
        // Opaque_Add: alpha `P.a + t1.a`.
        case 11u: { c.add = t1.rgb; c.a = pa + t1.a; c.has_pa = true; }
        case 12u: { c.mul = 2.0 * t0.rgb * t1.rgb; c.a = 2.0 * t1.a; }
        case 14u: { c.mul = 2.0 * t0.rgb * t1.rgb; c.a = 1.0; }
        case 15u: { c.add = t1.rgb; c.a = 1.0; }
        // Mod_Opaque, _Mod, _Add, _Mod2x, _Mod2xNA, _AddNA.
        case 16u: { c.mul = t0.rgb * t1.rgb; }
        case 17u: { c.mul = t0.rgb * t1.rgb; c.a = t0.a * t1.a; }
        // Mod_Add: alpha `t0.a·P.a + t1.a`.
        case 19u: { c.add = t1.rgb; c.a = t0.a * pa + t1.a; c.has_pa = true; }
        case 20u: { c.mul = 2.0 * t0.rgb * t1.rgb; c.a = 2.0 * t0.a * t1.a; }
        case 22u: { c.mul = 2.0 * t0.rgb * t1.rgb; }
        case 23u: { c.add = t1.rgb; }
        // Add_Mod: `t1·P + t0·t1`, alpha `t1.a·(P.a + t0.a)`.
        case 33u: { c.mul = t1.rgb; c.add = t0.rgb * t1.rgb; c.a = t1.a * (pa + t0.a); c.has_pa = true; }
        // Mod2x_Mod2x.
        case 44u: { c.mul = 4.0 * t0.rgb * t1.rgb; c.a = 4.0 * t0.a * t1.a; }
        // Opaque_Mod2xNA_Alpha: the env doubled over the texel, back to the bare texel by its alpha.
        case 64u: { c.mul = mix(2.0 * t0.rgb * t1.rgb, t0.rgb, t0.a); c.a = 1.0; }
        // Opaque_AddAlpha: the env added, weighted by its own alpha.
        case 65u: { c.add = t1.rgb * t1.a; c.a = 1.0; }
        // Opaque_AddAlpha_Alpha: the same add, held back where the texel's alpha is.
        case 66u: { c.mul = t0.rgb + t1.rgb * t1.a * (1.0 - t0.a); c.a = 1.0; }
        default: {}
    }
    c.a = clamp(c.a, 0.0, 1.0);
    return c;
}

// An M2's unlit program outputs `c28 + c29` (the tint·M2Color term folded into `c29` beside the
// highlight), so the texel modulates `clamp(C·tint + highlight)`, C the M2Color. The constant
// M2Color rides the vertex colour `vc`, which Bevy folded into `base_rgb`; white without one.
fn wow_m2_unlit(
    base_rgb: vec3<f32>,
    vc: vec3<f32>,
    anim_tint: vec3<f32>,
    inst_tint: vec3<f32>,
    highlight: vec3<f32>,
) -> vec3<f32> {
    let unlit_tex = base_rgb / max(vc, vec3<f32>(1.0 / 255.0));
    let unlit_sum = vc * anim_tint * inst_tint + highlight;
    return unlit_tex * clamp(unlit_sum, vec3<f32>(0.0), vec3<f32>(1.0));
}

// The reference's fog curve (every world vertex program, `0x7ecd80`): the linear factor
// `(end - z) / (end - start)` clamped to [0, 1], raised to the rate (row 20; 0 reads as 1). The
// reference raises per vertex and interpolates; per pixel here, which agrees exactly only at rate 1.
fn fog_curve(span: vec2<f32>, rate: f32, eye_z: f32) -> f32 {
    let linear = clamp((span.y - eye_z) / max(span.y - span.x, 0.001), 0.0, 1.0);
    let r = select(1.0, rate, rate > 0.0);
    return select(pow(linear, r), linear, r == 1.0);
}

// 阶段一逐像素多点光源（最多 8 盏近景有效灯；窗外溢光采用柔和面光半径与包裹漫射，室外角色、生物与 WMO 均受光）。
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

// 室外大地游移云影（与 terrain.wgsl / static_gx.wgsl 同源，角色与生物走入云影时与地面同步明暗）。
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

// 阶段一雨天湿润表面（仅室外受光模型/建筑，带微粗糙与物理菲涅尔，排除草丛、室内、自发光与离线角色预览）。
fn apply_wet_model(rgb: vec3<f32>, P: vec3<f32>, N: vec3<f32>, eye_z: f32) -> vec3<f32> {
    let wet = wow_light.enh_flags.w;
    if (wet <= 0.01 || eye_z >= 90.0) {
        return rgb;
    }
    let dist_fade = 1.0 - smoothstep(55.0, 90.0, eye_z);
    let up = select(
        0.08 * smoothstep(-0.05, 0.35, N.y),
        mix(0.08, 0.82, smoothstep(0.35, 0.88, N.y)),
        N.y > 0.35,
    );
    let w_eff = wet * dist_fade * up;
    if (w_eff <= 0.005) {
        return rgb;
    }
    var out_rgb = rgb * mix(1.0, 0.80, w_eff);
    let micro_fade = 1.0 - smoothstep(22.0, 48.0, eye_z);
    let rough_n = vec2<f32>(
        cloud_shadow_noise(P.xz * 3.1 + vec2<f32>(P.y * 1.7, 2.1)) - 0.5,
        cloud_shadow_noise(P.xz * 3.1 + vec2<f32>(9.7, P.y * 1.7)) - 0.5,
    ) * (0.16 * micro_fade);
    let N_wet = wow_normalize(N + vec3<f32>(rough_n.x, 0.0, rough_n.y));
    let V = wow_normalize(view.world_position.xyz - P);
    let ndotv = clamp(dot(N_wet, V), 0.0, 1.0);
    let fresnel = 0.02 + 0.98 * pow(1.0 - ndotv, 4.6);
    out_rgb += wow_light.enh_sky_zenith.rgb * (fresnel * 0.16 * w_eff);
    if (wow_light.enh_celestial.y > 0.04) {
        let L = wow_normalize(wow_light.enh_celestial.xyz);
        let ndotl = max(dot(N, L), 0.0);
        let H = wow_normalize(L + V);
        let spec = pow(max(dot(N_wet, H), 0.0), 48.0);
        let f_c = 0.02 + 0.98 * pow(1.0 - clamp(dot(H, V), 0.0, 1.0), 5.0);
        out_rgb += wow_light.enh_celestial_tint.rgb * (spec * f_c * ndotl * 0.22 * w_eff);
    }
    return clamp(out_rgb, vec3<f32>(0.0), vec3<f32>(1.0));
}

// 阶段一解析高度雾与天体前向散射（叠加动态山谷流雾 + 雨天可调贴地流雾，下雪/沙尘严格不雾）。
fn apply_atmo_fog_model(rgb: vec3<f32>, P: vec3<f32>, base_fog: vec3<f32>, base_factor: f32) -> vec3<f32> {
    if ((wow_light.enh_flags.y <= 0.001 && wow_light.enh_rain_fog.x <= 0.001) || wow_light.enh_atmo2.z > 0.001) {
        return mix(base_fog, rgb, base_factor);
    }
    let to_pos = P - view.world_position.xyz;
    let dist = length(to_pos);
    var factor = base_factor;
    var fog_rgb = base_fog;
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
        let rain_mist = wow_light.enh_atmo2.x;
        let fog_t = wow_light.enh_celestial_tint.w;
        let fog_p = P.xz * 0.013 + vec2<f32>(0.022, 0.014) * fog_t;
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
    var out_rgb = mix(fog_rgb, rgb, factor);
    let g_dens = wow_light.enh_rain_fog.x;
    if (g_dens > 0.001) {
        let g_base = wow_light.enh_rain_fog.y;
        let g_h = max(wow_light.enh_rain_fog.z, 1.2);
        let y_cam = view.world_position.y - g_base;
        let y_px = P.y - g_base;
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
        let mp1 = P.xz * 0.055 - wdir * (ft * 0.42);
        let mp2 = P.xz * 0.125 - (wdir * 0.72 + wperp * 0.35) * (ft * 0.68) + vec2<f32>(11.7, 5.3);
        let wisp = cloud_shadow_noise(mp1) * 0.58 + cloud_shadow_noise(mp2) * 0.42;
        let wisp_mod = mix(0.42, 1.48, smoothstep(0.18, 0.85, wisp));
        let near_g = smoothstep(2.2, 16.0, dist);
        let sigma = (0.018 + 0.068 * g_dens * g_dens) * wisp_mod;
        let g_fog = clamp(1.0 - exp(-sigma * dist * clamp(slab_int, 0.0, 1.65)), 0.0, 0.76 * g_dens)
            * near_g * mix(0.30, 1.0, top_fade);
        let mist_col = mix(fog_rgb, wow_light.enh_sky_horizon.rgb * 0.88 + vec3<f32>(0.022, 0.028, 0.038), 0.22);
        out_rgb = mix(out_rgb, mist_col, g_fog);
    }
    return out_rgb;
}

// 立体冷暖半球补光：给室外背阴模型与角色铠甲暗部补入柔和冷天光与暖土弹射；深邃夜晚自动收敛。
fn eval_hemisphere_fill(albedo: vec3<f32>, N: vec3<f32>, shadow_lit: f32) -> vec3<f32> {
    let str = wow_light.enh_atmo2.y;
    if (str <= 0.001) {
        return vec3<f32>(0.0);
    }
    let to_sun = -wow_normalize(wow_light.light_sun.xyz);
    let ndotl = max(dot(N, to_sun), 0.0);
    let back_w = 1.0 - ndotl * 0.62 * shadow_lit;
    let hemi_t = clamp(N.y * 0.5 + 0.5, 0.0, 1.0);
    let sky_fill = wow_light.enh_sky_zenith.rgb * 0.14;
    let gnd_fill = mix(wow_light.enh_sky_horizon.rgb, vec3<f32>(0.36, 0.29, 0.21), 0.55) * 0.095;
    let night_keep = mix(1.0, mix(0.32, 0.06, wow_light.enh_rain_fog.w), wow_light.grade.x);
    return albedo * mix(gnd_fill, sky_fill, hemi_t) * (back_w * str * night_keep);
}

// 夜间室外 WMO 玻璃窗柔和透光与炉火呼吸（与 static_gx.wgsl 同源，软肩防过曝不刺眼）。
fn apply_window_glass_glow(
    rgb: vec3<f32>,
    base_rgb: vec3<f32>,
    sidn_rgb: vec3<f32>,
    P: vec3<f32>,
    N: vec3<f32>,
) -> vec3<f32> {
    let win_str = wow_light.enh_atmo2.y;
    let night = wow_light.grade.x;
    if (win_str <= 0.001 || night <= 0.01) {
        return rgb;
    }
    if (sidn_rgb.r + sidn_rgb.g + sidn_rgb.b <= 0.05) {
        return rgb;
    }
    let tex_luma = dot(base_rgb, vec3<f32>(0.299, 0.587, 0.114));
    let glass_mask = smoothstep(0.06, 0.58, tex_luma);
    let V = wow_normalize(view.world_position.xyz - P);
    let ndotv = abs(dot(N, V));
    let transmit = 0.42 + 0.48 * pow(ndotv, 1.15);
    let glass_refl = pow(1.0 - ndotv, 3.8) * 0.15;
    let cell_id = floor(P * 0.25);
    let seed = fract(sin(dot(cell_id, vec3<f32>(12.9898, 78.233, 37.719))) * 43758.5453);
    let t = wow_light.enh_celestial_tint.w;
    let flicker = 1.0 + 0.045 * sin(t * 3.3 + seed * 6.2831853)
        + 0.020 * sin(t * 7.8 + seed * 19.3);
    let max_c = max(sidn_rgb.r, max(sidn_rgb.g, sidn_rgb.b));
    let base_hue = sidn_rgb / max(max_c, 0.05);
    let is_warm_or_neutral = sidn_rgb.r >= sidn_rgb.b * 0.85 && sidn_rgb.r >= sidn_rgb.g * 0.72;
    let warm_mix = select(0.14, 0.42, is_warm_or_neutral);
    let warm_col = mix(base_hue, vec3<f32>(1.0, 0.73, 0.34), warm_mix);
    let soften_tint = select(vec3<f32>(0.94, 0.96, 0.96), vec3<f32>(0.96, 0.82, 0.58), is_warm_or_neutral);
    let soft_base = mix(rgb, rgb * soften_tint, 0.42 * win_str * night * glass_mask);
    let headroom = max(vec3<f32>(0.93) - soft_base, vec3<f32>(0.0));
    let raw_glow = warm_col * (0.24 * win_str * night * glass_mask * transmit * flicker);
    let glow = headroom * (raw_glow / (raw_glow + vec3<f32>(0.36)));
    let refl = wow_light.enh_sky_horizon.rgb * (glass_refl * win_str * night);
    return clamp(soft_base + glow + refl, vec3<f32>(0.0), vec3<f32>(1.0));
}

// 水下沉浸焦散光网（仅潜入清水/海水时投射到海底生物、角色与水下静物）。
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
    return net * wow_light.enh_celestial_tint.rgb * (0.44 * uw_str * up * depth_fade * dist_fade * cel_gain);
}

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
fn fragment(in: WowVsOut) -> WowFragOut {
    // The UI model tile's cell clip: the reference gives each `<Model>` pane its widget rect as the
    // viewport; our panes share an atlas, so the tile passes its cell as a mat-anim row
    // (`anim_slots.w`, `[min.x, min.y, max.x, max.y]` in atlas texels) and this is the scissor.
#ifdef WOW_UI_CELL
    let r = wow_light.matanim[u32(m.anim_slots.w)];
    if (in.position.x < r.x || in.position.y < r.y
        || in.position.x > r.z || in.position.y > r.w) {
        discard;
    }
#endif
    // The far-clip wall: discard past `farclip` (`fog_params.w`, 0 = off) by planar eye depth, as
    // terrain.wgsl does. Off on a part wholly inside the wall (`benilla_world::far_wall`) and
    // off-world (the rig lane), where it is inert (`LightBlob::fog_span`).
#ifdef WOW_FAR_WALL
    if (wow_light.fog_params.w > 0.0) {
        let clip_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
        if (clip_z > wow_light.fog_params.w) {
            discard;
        }
    }
#endif
#ifdef WOW_WATER_CLIP
    // The straddle split: a translucent model crossing its water plane draws on each side of the
    // water pass (the far copy has `clutter_fade.z` bit 11) and each copy keeps its half, the
    // reference's `M2UseClipPlanes` plane at the waterline. In sync with `straddle::keeps`.
    let water_clip = wow_light.water_clip[(mesh_functions::get_tag(in.instance_index) >> 19u) & 0x7ffu];
    if (water_clip.y != 0.0) {
        let far_copy = (u32(m.clutter_fade.z) & 2048u) != 0u;
        let keep_side = select(water_clip.y, -water_clip.y, far_copy);
        if (keep_side * (in.world_position.y - water_clip.x) < 0.0) {
            discard;
        }
    }
#endif
    // M2 texture transform (in sync with `tex_anim::uv_transform`):
    // uv' = R((uv + t − p) ⊙ s) + p, p = (½, ½), t = `sun_scale.zw` plus its mat-anim delta,
    // R and s from the affine row `[cos − 1, sin, sx − 1, sy − 1]`.
#ifdef VERTEX_UVS_A
    // An env-mapped coordinate takes no UV animation: the reference excludes an env stage from
    // `textureTransform`.
    var uv0: vec2<f32>;
    if ((u32(m.clutter_fade.z) & 4096u) != 0u) {
        uv0 = in.uv;
    } else {
        let uv_t = in.uv + m.sun_scale.zw + wow_light.matanim[u32(m.anim_slots.x)].xy;
        let affine = wow_light.matanim[u32(m.anim_slots.z)];
        let d = (uv_t - vec2<f32>(0.5, 0.5)) * vec2<f32>(1.0 + affine.z, 1.0 + affine.w);
        let c = 1.0 + affine.x;
        uv0 = vec2<f32>(0.5 + d.x * c - d.y * affine.y, 0.5 + d.x * affine.y + d.y * c);
    }
    let lod_bias = select(view.mip_bias, view.mip_bias + DETAIL_DOODAD_LOD_BIAS, m.clutter_fade.w > 0.5);
    let tex0 = select(
        vec4<f32>(1.0),
        textureSampleBias(wow_base_texture, wow_base_sampler, uv0, lod_bias),
        m.alpha_params.y > 0.5,
    );
#else
    let tex0 = vec4<f32>(1.0);
#endif
    var base_color = m.base_color * tex0;
#ifdef VERTEX_COLORS
    // WMO MOCV alpha is lighting data (the TRANS lerp, the INT glow mask), and the reference's WMO
    // output alpha is tex.a alone.
    if (m.model_flags.x > 0.5) {
        base_color = vec4<f32>(base_color.rgb * in.color.rgb, base_color.a);
    } else {
        base_color = base_color * in.color;
    }
#endif
    // The MeshTag (mesh_tag.rs): bit 31 = highlight, bit 30 = interior fog; payload bits 0-5 = the
    // fade alpha (a zero payload is untagged, opaque), 19-29 = the rig slot, 6-13 = the ground
    // shade (0 lit, 255 MCSH-shadowed) and 14 = a unit's part, or, on an interior-prop material,
    // 6-18 = the SH-probe slot.
    let interior_prop = m.model_flags.z > 0.5 && m.model_flags.x < 0.5;
    let raw_tag = mesh_functions::get_tag(in.instance_index);
    let highlighted = (raw_tag & 0x80000000u) != 0u;
    let interior_fogged = (raw_tag & 0x40000000u) != 0u;
    let fade_tag = raw_tag & 0x3fffffffu;
    let alpha6 = f32(fade_tag & 0x3fu) / 63.0;
    var obj_fade = select(alpha6, 1.0, fade_tag == 0u);
#ifdef WOW_MERGED_FADE
    // A merged blob's per-vertex fade composes where the tag fade does, so it feathers the same.
    obj_fade = obj_fade * in.merged_fade;
#endif
    // The pixel combiner of a 3.3.5a M2 batch (`wow_combine`): the texels recombined over the
    // primary colour, which Bevy's fold leaves as the vertex colour (the material colour is white),
    // its alpha the batch alpha `obj_fade`.
    var combine_add = vec3<f32>(0.0);
    var alpha_has_fade = false;
    let combined = m.combiner.x > 0.5;
#ifdef VERTEX_UVS_A
    if (combined) {
        // Stage 1's own texture transform (the texture setup, `0x81f450`), the stage-0 law on the
        // second coordinate; a sphere-map stage takes none.
        var uv1 = in.uv2;
        if ((u32(m.combiner.y) & 1u) == 0u) {
            let uv_t = in.uv2 + m.stage1.xy + wow_light.matanim[u32(m.stage1.z)].xy;
            let affine = wow_light.matanim[u32(m.stage1.w)];
            let d = (uv_t - vec2<f32>(0.5, 0.5)) * vec2<f32>(1.0 + affine.z, 1.0 + affine.w);
            let c = 1.0 + affine.x;
            uv1 = vec2<f32>(0.5 + d.x * c - d.y * affine.y, 0.5 + d.x * affine.y + d.y * c);
        }
        let t1 = textureSampleBias(wow_texture2, wow_sampler2, uv1, view.mip_bias);
        var p0 = vec3<f32>(1.0);
#ifdef VERTEX_COLORS
        p0 = in.color.rgb;
#endif
        let c = wow_combine(u32(m.combiner.x) - 1u, tex0, t1, obj_fade);
        base_color = vec4<f32>(p0 * c.mul, c.a);
        combine_add = c.add;
        alpha_has_fade = c.has_pa;
    }
#endif
    // The clutter distance fade, the reference's stage-1 ramp: u = (z_eye − 52.5)/17.5 by a
    // camera-space texgen, so the boundary is a view plane, not a sphere; the ramp is
    // a bilinear read of the 64-texel table `4·(63 − col)`. It multiplies the alpha
    // the cutout tests (ALPHAREF `detailDoodadAlpha` = 128).
    if (m.clutter_fade.w > 0.5) {
        let z_eye = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
        let u = (z_eye - m.clutter_fade.x) / max(m.clutter_fade.y - m.clutter_fade.x, 0.001);
        let ramp = clamp((254.0 - 256.0 * u) / 255.0, 0.0, 252.0 / 255.0);
        base_color.a = base_color.a * ramp;
    }

    // The body tint (an aura colouring the whole model), by rig slot, 0 = identity: the material
    // ambient+diffuse colour (gx render state 1, GL_COLOR_MATERIAL), so it multiplies the light sum
    // inside the clamp, never the emission.
    let tint_word = wow_light.rig_tint[(fade_tag >> 19u) & 0x7ffu];
    let inst_tint = select(
        vec3<f32>(
            f32((tint_word >> 16u) & 0xffu),
            f32((tint_word >> 8u) & 0xffu),
            f32(tint_word & 0xffu),
        ) * (1.0 / 255.0),
        vec3<f32>(1.0),
        tint_word == 0u,
    );
    // The blend twin re-applies its source's cutout: the reference scales ALPHAREF with the fade,
    // so the cutoff stays tex.a < 224/255 on the unfaded alpha. Only for a source batch that
    // alpha-tests (bit 10): ALPHAREF keys on the stored blend mode.
#ifdef WOW_TWIN_CUTOUT
    if (base_color.a < VANILLA_ALPHA_KEY) {
        discard;
    }
#endif
    // A single-stage opaque fade twin (bit 15): stage-0 op 0 samples only the texture's rgb and
    // passes the primary alpha (`0x836600`), so it fades at `obj_fade` alone.
    let opaque_fade = (u32(m.clutter_fade.z) & 32768u) != 0u;
    let src_alpha = select(base_color.a, 1.0, opaque_fade && !combined);
    let faded_alpha = select(src_alpha * obj_fade, base_color.a, alpha_has_fade);
    var base = base_color;
    if (m.alpha_params.x >= 0.0) {
        if (base.a < m.alpha_params.x) {
            discard;
        }
        base.a = 1.0;
    }
    // The depth-prime twin (`M2UseZFill`) masks colour writes, so only the discards above shape its
    // depth and its fragment ends here. A compile-time cut, not a runtime return: naga's MSL
    // backend miscompiles a dead tail ("redefinition of '_tmp'").
#ifdef WOW_ZFILL
    var prime: WowFragOut;
    prime.color = vec4<f32>(0.0);
    return prime;
#else

    // A unified TRANS batch's two passes (below), kept apart so each takes its own fog: the lit
    // pass and the MOHD-ambient pass, weighted by MOCV.a (`trans_w`) and 1 − MOCV.a.
    var two_pass = false;
    var pass_lit = vec3<f32>(0.0);
    var pass_amb = vec3<f32>(0.0);
    var trans_w = 1.0;
    // The shadow-map scale the receive applied to `rgb`, re-applied to each pass.
    var shade_k = 1.0;
    var shade_col = vec3<f32>(1.0);
    let highlight = select(vec3<f32>(0.0), wow_light.light_ambient.rgb, highlighted);
    let anim_tint = m.tint.rgb + wow_light.matanim[u32(m.anim_slots.y)].xyz;
#ifdef WOW_UNLIT_M2
    // An unlit M2 batch (`WowModelKey::unlit_m2`): the lit path's every term is discarded below
    // (`select(lit_rgb, unlit_rgb, is_emissive)`, no unified drawer, no shadow), so the pipeline
    // is compiled without it. Same pixels, a fraction of the ALU and registers.
    let is_wmo = false;
#ifdef VERTEX_COLORS
    var rgb = wow_m2_unlit(base.rgb, in.color.rgb, anim_tint, inst_tint, highlight);
#else
    var rgb = wow_m2_unlit(base.rgb, vec3<f32>(1.0), anim_tint, inst_tint, highlight);
#endif
#else
    // --- Lighting: the interpolated vertex light (`wow_lit_primary`) modulates the texel --------
    let is_wmo = m.model_flags.x > 0.5;
    let is_interior = m.model_flags.z > 0.5;
    var trans_a = 1.0;
#ifdef VERTEX_COLORS
    trans_a = in.color.a;
#endif
    // Gamma-space albedo: lighting runs on the authored byte values. `m.tint` plus its mat-anim
    // delta (`anim_tint`, above) is the animated M2Color tint.
    let albedo = base.rgb * anim_tint;
    // An unlit batch replaces the lit path: fullbright, with only the highlight added (below).
    let is_emissive = m.model_flags.w > 0.5;
    // The pixel combiner: `tex × P`, P the clamped primary colour. The WMO branch divides Bevy's
    // MOCV fold back out of the texel, guarded; a dim channel's product is ~0 either way.
    var lit_rgb = albedo * in.lit_primary;
#ifdef VERTEX_COLORS
    if (is_wmo) {
        let vc = in.color.rgb;
        let tex_rgb = base.rgb / max(vc, vec3<f32>(1.0 / 255.0));
        lit_rgb = tex_rgb * m.tint.rgb * in.lit_primary;
        if (is_interior && m.tint.w > 0.5 && m.tint.w < 1.5) {
            // INT: the reference's interior pixel shader, `tex·MOCV.rgb·(1 + 4·MOCV.a)` with only
            // the framebuffer's final clamp.
            lit_rgb = clamp(
                tex_rgb * m.tint.rgb * vc * (1.0 + 4.0 * trans_a),
                vec3<f32>(0.0),
                vec3<f32>(1.0),
            );
        }
    }
#endif
    // The unlit path: an M2's is `wow_m2_unlit`; a WMO keeps the plain modulate.
    var unlit_rgb = albedo * inst_tint;
    if (!is_wmo) {
#ifdef VERTEX_COLORS
        unlit_rgb = wow_m2_unlit(base.rgb, in.color.rgb, anim_tint, inst_tint, highlight);
#else
        unlit_rgb = wow_m2_unlit(base.rgb, vec3<f32>(1.0), anim_tint, inst_tint, highlight);
#endif
    }
    var rgb = select(lit_rgb, unlit_rgb, is_emissive);
    // MOHD 0x2, the unified drawer (`0x7a9380`, `MapObjU.wfx`). Its vertex program
    // `MapObjUDiffuse_T1` adds the MOCV M to the light at 127/255 (c28 = `0xff7f7f7f`, `0x7a8940`)
    // beside the halved emission (c29), V(L) = clamp(L·127/255 + M + e/2), and `MapObjDiffuse`
    // doubles it: out = 2·tex·V. The light by section (`0x7a8b10` modes, `0x7a9a66`): an exterior
    // group's batch the Direct/Ambient N·L, an UNLIT one the bare V = M; an interior group's the
    // MOHD ambient alone, a WINDOW batch the midpoint light. A TRANS batch of any group draws twice:
    // the lit pass (SrcAlphaOpaque, the scene fog, `0x7a9656`) weighted by MOCV.a, the MOHD-ambient
    // pass (InvSrcAlphaAdd, the group's fog, `0x7a96ea`) by 1 − a. Black fog is the fixed-function
    // fallback's alone (`0x7a9877`). The lit pass's V is the vertex's (`wow_lit_primary`).
    if (is_wmo && m.wmo_unified.w > 0.5) {
        // No MOCV adds no light: the unified vertex default is black (`0x7c86f7`).
        var mocv = vec4<f32>(0.0, 0.0, 0.0, 1.0);
        var tex_u = base.rgb;
#ifdef VERTEX_COLORS
        mocv = in.color;
        tex_u = tex0.rgb;
#endif
        let k = 127.0 / 255.0;
        // The emission byte-saturates before the drawer halves it (`0x7a9547`).
        let e = 0.5 * clamp(m.sidn.rgb * wow_light.grade.x + highlight, vec3<f32>(0.0), vec3<f32>(1.0));
        let v_unlit = clamp(mocv.rgb, vec3<f32>(0.0), vec3<f32>(1.0));
        let v_amb = clamp(m.wmo_unified.rgb * k + mocv.rgb + e, vec3<f32>(0.0), vec3<f32>(1.0));
        let v_lit = in.lit_primary;
        if (m.tint.w > 1.5) {
            // Each pass writes its own clamped colour; the blend sums them.
            two_pass = true;
            trans_w = mocv.a;
            pass_lit = clamp(
                2.0 * tex_u * select(v_lit, v_unlit, is_emissive),
                vec3<f32>(0.0),
                vec3<f32>(1.0),
            );
            pass_amb = clamp(2.0 * tex_u * v_amb, vec3<f32>(0.0), vec3<f32>(1.0));
            rgb = mix(pass_amb, pass_lit, trans_w);
        } else {
            let v = select(
                select(v_lit, v_unlit, is_emissive),
                select(v_amb, v_lit, m.sidn.w > 0.5),
                is_interior,
            );
            rgb = clamp(2.0 * tex_u * v, vec3<f32>(0.0), vec3<f32>(1.0));
        }
    }
    // The shadow receive's edge-on ease reads the pixel's normal.
    let n_lit = wow_normalize(in.world_normal);
    // The shadow maps on a lit, non-additive batch (the model and map-object pixel programs): the
    // diffuse colour scaled by 0.7 + 0.3·shadow, the shadow eased off edge-on to the sun. The
    // rig lane is off-world (glue scenes, `<Model>` panes) and the reference's shadow cache is the
    // world's, so its pipeline compiles the receive out: dead code that still costs registers.
#ifndef WOW_RIG_LANE
    if (!is_emissive && (u32(m.clutter_fade.z) & 4u) == 0u) {
        // Detail doodads bind the empty plane `0xd431ac` (`0x874760`).
        let shadow = wow_shadow::model_term_soft(
            in.world_position.xyz,
            is_interior,
            wow_light.sh_c16.w > 0.5,
            select(wow_light.fog_params.z, 1e9, m.clutter_fade.w > 0.5),
            in.position.xy,
            wow_light.enh_atmo2.y,
        );
        if (shadow < 1.0) {
            let eff_shadow = wow_shadow::grazing_fade(shadow, n_lit);
            shade_k = wow_shadow::shadow_scale(eff_shadow);
            shade_col = wow_shadow::shadow_tint(
                eff_shadow,
                wow_light.enh_sky_zenith.rgb,
                wow_light.enh_atmo2.y,
            );
            rgb = rgb * shade_col;
        }
        // 室外动态模型/角色/室外 WMO：游移云影 + 立体补光 + 逐像素多点光 + 雨天湿润/水下焦散 + 单位轮廓光 + 夜间窗光。
        if (!is_interior && (u32(m.clutter_fade.z) & (128u | 256u)) == 0u) {
            let c_shad = eval_cloud_shadow(in.world_position.xyz);
            if (c_shad < 0.999) {
                rgb = rgb * c_shad;
                if (two_pass) {
                    pass_lit = pass_lit * c_shad;
                }
            }
            if (wow_light.enh_atmo2.y > 0.001 && m.clutter_fade.w <= 0.5) {
                let hemi = eval_hemisphere_fill(albedo, n_lit, shadow) * c_shad;
                rgb = clamp(rgb + hemi, vec3<f32>(0.0), vec3<f32>(1.0));
                if (two_pass) {
                    pass_lit = clamp(pass_lit + hemi, vec3<f32>(0.0), vec3<f32>(1.0));
                }
            }
            let enh_eye_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
            if (wow_light.enh_flags.z > 0.001 && enh_eye_z < 75.0) {
                let px_pts = point_light_pixel_sum(in.world_position.xyz, n_lit);
                let add_lit = albedo * px_pts;
                rgb = clamp(rgb + add_lit, vec3<f32>(0.0), vec3<f32>(1.0));
                if (two_pass) {
                    pass_lit = clamp(pass_lit + add_lit, vec3<f32>(0.0), vec3<f32>(1.0));
                }
            }
            if (wow_light.enh_atmo2.z > 0.001) {
                let caust = albedo * eval_underwater_caustics(in.world_position.xyz, n_lit, enh_eye_z) * c_shad;
                rgb = clamp(rgb + caust, vec3<f32>(0.0), vec3<f32>(1.0));
                rgb = apply_underwater_absorb(rgb, in.world_position.xyz, enh_eye_z);
                if (two_pass) {
                    pass_lit = apply_underwater_absorb(
                        clamp(pass_lit + caust, vec3<f32>(0.0), vec3<f32>(1.0)),
                        in.world_position.xyz,
                        enh_eye_z,
                    );
                }
            } else if (wow_light.enh_flags.w > 0.01 && m.clutter_fade.w <= 0.5) {
                rgb = apply_wet_model(rgb, in.world_position.xyz, n_lit, enh_eye_z);
                if (two_pass) {
                    pass_lit = apply_wet_model(pass_lit, in.world_position.xyz, n_lit, enh_eye_z);
                }
            }
            // 室外单位（玩家/NPC/生物/坐骑，MeshTag bit 14）克制逆光轮廓光，提升电影主体立体感。
            if (!interior_prop && (raw_tag & 16384u) != 0u && !is_wmo && m.clutter_fade.w <= 0.5
                && wow_light.enh_atmo2.y > 0.001 && wow_light.enh_celestial.y > 0.03) {
                let v_to_eye = wow_normalize(view.world_position.xyz - in.world_position.xyz);
                let cel_dir = wow_normalize(wow_light.enh_celestial.xyz);
                let fres = pow(1.0 - clamp(dot(n_lit, v_to_eye), 0.0, 1.0), 3.2);
                let back = pow(clamp(dot(-v_to_eye, cel_dir) * 0.5 + 0.5, 0.0, 1.0), 1.6);
                let up_bias = smoothstep(-0.35, 0.45, n_lit.y);
                let storm_clear = clamp(1.0 - 0.60 * wow_light.enh_extra.z, 0.20, 1.0);
                let rim = fres * back * up_bias * storm_clear * c_shad * shade_k * wow_light.enh_atmo2.y * 0.26;
                rgb = clamp(rgb + wow_light.enh_celestial_tint.rgb * rim, vec3<f32>(0.0), vec3<f32>(1.0));
            }
            // 室外 WMO 夜间玻璃窗菲涅尔透光与炉火呼吸（与 static_gx.wgsl 同源）。
            if (is_wmo && wow_light.enh_atmo2.y > 0.001) {
                rgb = apply_window_glass_glow(rgb, base.rgb, m.sidn.rgb, in.world_position.xyz, n_lit);
                if (two_pass) {
                    pass_lit = apply_window_glass_glow(pass_lit, base.rgb, m.sidn.rgb, in.world_position.xyz, n_lit);
                }
            }
#ifdef VERTEX_UVS_B
            // 活体草叶逆光透射（Subsurface Backlight）：迎着太阳/月亮看草丛时叶尖透出温暖通透微光。
            if (m.clutter_fade.w > 0.5 && wow_light.enh_extra.w > 0.001 && wow_light.enh_celestial.y > 0.03) {
                let tip = smoothstep(0.18, 0.92, clamp(in.uv_b.x, 0.0, 1.0));
                if (tip > 0.005) {
                    let v_to_eye = wow_normalize(view.world_position.xyz - in.world_position.xyz);
                    let cel_dir = wow_normalize(wow_light.enh_celestial.xyz);
                    let back_cos = max(dot(-v_to_eye, cel_dir), 0.0);
                    let storm_clear = clamp(1.0 - 0.65 * wow_light.enh_extra.z, 0.15, 1.0);
                    let sss = pow(back_cos, 3.0) * tip * wow_light.enh_extra.w * storm_clear * c_shad * shade_k * 0.56;
                    let sss_tint = mix(wow_light.enh_celestial_tint.rgb, vec3<f32>(0.92, 1.0, 0.62), 0.30);
                    rgb = clamp(rgb + albedo * sss_tint * sss, vec3<f32>(0.0), vec3<f32>(1.0));
                }
            }
#endif
        }
    }
#endif
#endif // WOW_UNLIT_M2
    // An M2 Mod or Mod2x batch draws the bare texel: the reference zeroes its tint·M2Color term and
    // forces the primary colour to the blend identity, so neither the
    // animated M2Color nor the body tint reaches it. Its alpha still does, through the lerp below.
    let is_mod = (u32(m.clutter_fade.z) & 128u) != 0u;
    let is_mod2x = (u32(m.clutter_fade.z) & 256u) != 0u;
    if ((is_mod || is_mod2x) && !is_wmo) {
        rgb = base.rgb;
    }

    // Linear fog by planar eye depth, as in terrain.wgsl. Per-batch colour policy (`clutter_fade.z`
    // bits 4-6, the M2 state setter): 0 scene, 1 black (additive), 2 white (Mod),
    // 3 grey (Mod2x), 4 unfogged (render flag 0x02). Tag bit 30, not the static `model_flags.z`,
    // selects the interior triple: WMO content by the per-group gate on the pushes
    //An entity M2 by its node's classification (`[node+0xc]`).
    // The combiner's added term follows the primary colour; the result clamps like the
    // reference's fixed-point output.
    if (combined) {
        rgb = clamp(rgb + combine_add, vec3<f32>(0.0), vec3<f32>(1.0));
    }
    var fog_color = wow_light.fog_color;
    var fog_span = wow_light.fog_params.xy;
    var fog_rate = wow_light.point_count.z;
    if (interior_fogged) {
        fog_color = wow_light.wmo_fog_color;
        fog_span = wow_light.wmo_fog_params.xy;
        fog_rate = wow_light.point_count.w;
    }
    let fog_policy = (u32(m.clutter_fade.z) >> 4u) & 7u;
    if (fog_color.w > 0.5 && fog_policy != 4u) {
        let eye_z = -(view.view_from_world * vec4<f32>(in.world_position.xyz, 1.0)).z;
        let factor = fog_curve(fog_span, fog_rate, eye_z);
        var fog_rgb = fog_color.xyz;
        if (fog_policy == 1u) { fog_rgb = vec3<f32>(0.0); }
        else if (fog_policy == 2u) { fog_rgb = vec3<f32>(1.0); }
        else if (fog_policy == 3u) { fog_rgb = vec3<f32>(0.50196078); }
        let use_atmo = !interior_fogged && fog_policy == 0u;
        if (use_atmo) {
            rgb = apply_atmo_fog_model(rgb, in.world_position.xyz, fog_rgb, factor);
        } else {
            rgb = mix(fog_rgb, rgb, factor);
        }
        if (two_pass) {
            // The lit pass always takes the scene fog (mode 2), the ambient pass the group's.
            let lit_factor = fog_curve(wow_light.fog_params.xy, wow_light.point_count.z, eye_z);
            if (wow_light.enh_flags.y > 0.001 || wow_light.enh_atmo2.y > 0.001) {
                let fogged_amb = select(
                    mix(fog_rgb, pass_amb * shade_col, factor),
                    apply_atmo_fog_model(pass_amb * shade_col, in.world_position.xyz, fog_rgb, factor),
                    use_atmo,
                );
                let fogged_lit = select(
                    mix(wow_light.fog_color.xyz, pass_lit * shade_col, lit_factor),
                    apply_atmo_fog_model(pass_lit * shade_col, in.world_position.xyz, wow_light.fog_color.xyz, lit_factor),
                    fog_policy == 0u,
                );
                rgb = mix(fogged_amb, fogged_lit, trans_w);
            } else {
                rgb = mix(
                    mix(fog_rgb, pass_amb * shade_k, factor),
                    mix(wow_light.fog_color.xyz, pass_lit * shade_k, lit_factor),
                    trans_w,
                );
            }
        }
    }


    var out: WowFragOut;
    // Output alpha is tex × fade. Opaque intent (`clutter_fade.z` bit 3) pins it to 1: a no-op
    // under correct pipeline state, and a guard for macOS/Metal with an extra camera, where an
    // opaque draw can bind a blending pipeline and show the BLP's garbage alpha.
    let opaque_intent = (u32(m.clutter_fade.z) & 8u) != 0u;
    // Additive (`clutter_fade.z` bit 2, the bit `specialize` keys the (ONE, ONE) blend on): the
    // alpha weight folds into the colour here, in gamma, as the reference weights its source.
    let is_additive = (u32(m.clutter_fade.z) & 4u) != 0u;
    var out_rgb = rgb;
    if (is_additive) {
        out_rgb = out_rgb * faded_alpha;
    }
    // Mod (bit 7) and Mod2x (bit 8) read no source alpha, so the fade rides the colour as in the
    // reference: texenv preset 5, `mix(prev.rgb, tex.rgb, prev.a)`, with the primary colour forced
    // to the blend identity (white, or 0.5 grey for Mod2x) and prev.a the instance alpha. The fog
    // above commutes with this because its white and grey are that identity.
    if (is_mod || is_mod2x) {
        let identity = select(vec3<f32>(1.0), vec3<f32>(0.5), is_mod2x);
        out_rgb = mix(identity, out_rgb, obj_fade);
    }
    // Raw gamma out: blending happens in gamma like the reference's byte framebuffer; the frame
    // decodes once, in the FFXGlow combine.
    out.color = vec4<f32>(out_rgb, select(faded_alpha, 1.0, opaque_intent));
    return out;
#endif // WOW_ZFILL
}
