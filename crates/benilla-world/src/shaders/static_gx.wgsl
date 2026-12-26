// The retained static-world pass: `wow_model.wgsl`'s shading for statics that never fade or
// animate (ADT doodads, WMO groups, interior M2 props), with per-vertex flag words and a per-item
// record in place of materials. `StaticGx::divert` admits opaque and alpha-tested batches with no
// env map and no depth flags. The light prefix, helpers and lighting lanes copy `wow_model.wgsl`'s
// and must stay in sync: naga_oil cannot import functions that use another module's bindings.

// Group 0 follows bevy's mesh view numbering for what it shares (the view at 0, the lights at 1,
// the directional shadow maps at 5 and 6), so the shadow-map receive imports as on the entity path.
#import bevy_pbr::mesh_view_bindings::view
#import benilla_assets::wow_shadow

// Prefix of lighting::global_light's buffer; field order in sync with it and wow_model.wgsl.
struct WowLight {
    light_ambient: vec4<f32>,
    light_diffuse: vec4<f32>,
    light_sun: vec4<f32>,
    light_spec: vec4<f32>,
    fog_color: vec4<f32>,
    fog_params: vec4<f32>,
    sh_c10_r: vec4<f32>,
    sh_c10_g: vec4<f32>,
    sh_c10_b: vec4<f32>,
    sh_c13_r: vec4<f32>,
    sh_c13_g: vec4<f32>,
    sh_c13_b: vec4<f32>,
    sh_c16: vec4<f32>,
    _water: array<vec4<f32>, 4>,
    grade: vec4<f32>,
    wmo_fog_color: vec4<f32>,
    wmo_fog_params: vec4<f32>,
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
    // lighting::prop_probes: 8192 slots of 7 rows; the buffer's later regions are not mirrored.
    prop_probes: array<vec4<f32>, 57344>,
}
@group(0) @binding(32) var<storage, read> wow_light: WowLight;

// Per-cell state (static_gx/render.rs `cell_layout`).
struct GxCell {
    origin: vec4<f32>, // xyz = the bake's recentring origin
}
@group(1) @binding(0) var<uniform> cell: GxCell;
// The per-item records, indexed by the vertex word's low 16 bits: x the texture-array layer | the
// WMO batch order << 16 (0 on cells), y a unified WMO item's MOHD ambient r|g<<8|b<<16 with bit 24
// set (MOHD 0x2), z the MOMT SIDN colour r|g<<8|b<<16 in gamma bytes, w flags:
// bit 0 exile kill, bits 1..=13 the interior-prop probe slot, bit 14 interior fog.
@group(1) @binding(1) var<storage, read> recs: array<vec4<u32>>;
@group(1) @binding(2) var tex_array: texture_2d_array<f32>;
// Repeat and clamp model-albedo samplers: trilinear, aniso 8, the same as the entity path's.
@group(1) @binding(3) var samp_repeat: sampler;
@group(1) @binding(4) var samp_clamp: sampler;

// Vertex word bits; keep in sync with static_gx/mod.rs WORD_*.
const WORD_WRAP_X: u32 = 65536u;    // 1 << 16
const WORD_WRAP_Y: u32 = 131072u;   // 1 << 17
const WORD_UNLIT: u32 = 262144u;    // 1 << 18
const WORD_FOG_OFF: u32 = 524288u;  // 1 << 19
const WORD_SHADE_LIT: u32 = 1048576u; // 1 << 20: ShadeSel::Lit, which no static carries
const WORD_TEXTURED: u32 = 2097152u;  // 1 << 21
// The WMO lane: the entity path's per-material facts as bits.
const WORD_WMO: u32 = 4194304u;        // 1 << 22: model_flags.x, a WMO surface
const WORD_INTERIOR: u32 = 8388608u;   // 1 << 23: model_flags.z, an interior group
const WORD_CLASS_INT: u32 = 16777216u; // 1 << 24: tint.w == 1, an INT batch
const WORD_CLASS_TRANS: u32 = 33554432u; // 1 << 25: tint.w == 2, a TRANS batch
const WORD_WINDOW: u32 = 67108864u;    // 1 << 26: sidn.w, the WINDOW midpoint light
const WORD_HAS_VC: u32 = 134217728u;   // 1 << 27: the batch authors vertex colours
// INTERIOR without WMO is an interior M2 prop, the entity shader's `interior_prop =
// flags.z && !flags.x`: probe lighting, interior fog, no point lights.
const WORD_MATTE: u32 = 268435456u;    // 1 << 28: ShadeSel::Matte, fixed intensity 1.0
const WORD_FOLIAGE: u32 = 536870912u;  // 1 << 29: 室外树冠/枝叶/灌木微风与透光标记

// The alpha-test cutout reference 224/255, as wow_model.wgsl's VANILLA_ALPHA_KEY.
const VANILLA_ALPHA_KEY: f32 = 0.8784314;

// ---- mirrored law (wow_model.wgsl) ----

fn wow_normalize(v: vec3<f32>) -> vec3<f32> {
    let l2 = dot(v, v);
    return select(vec3<f32>(0.0), normalize(v), l2 > 1e-12);
}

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

// ---- the pass ----

struct GxVertex {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) word: u32,
    @location(4) anchor: vec3<f32>,
    // MOCV or the baked constant tint; white where the batch authors none (WORD_HAS_VC).
    @location(5) color: vec4<f32>,
}

struct GxVsOut {
    @builtin(position) position: vec4<f32>,
    @location(0) world_position: vec4<f32>,
    @location(1) world_normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) @interpolate(flat) word: u32,
    // The lit primary colour (`gx_lit_primary`), per vertex as wow_model.wgsl's `lit_primary`.
    @location(4) lit_primary: vec3<f32>,
    @location(5) color: vec4<f32>,
}

// 室外静态树冠与灌木的 GPU 微风摇曳 + 低矮灌木擦身拨开（根部锚点锚定，零新增顶点属性）。
fn eval_foliage_sway(world: vec3<f32>, anchor: vec3<f32>) -> vec3<f32> {
    let rel = world - anchor;
    let h_rel = max(rel.y, 0.0);
    let h_weight = smoothstep(0.08, 1.35, h_rel);
    if (h_weight <= 0.002) {
        return vec3<f32>(0.0);
    }
    let r_xz = length(rel.xz);
    let reach = clamp(0.45 + r_xz * 0.22 + h_rel * 0.06, 0.45, 1.55);
    let weight = h_weight * reach;

    let t = wow_light.enh_celestial_tint.w;
    let w_dir = wow_light.enh_wind.xy;
    let w_perp = vec2<f32>(-w_dir.y, w_dir.x);
    let w_str = wow_light.enh_wind.z;
    let gust = wow_light.enh_wind.w;

    // 整冠低频主摇曳（以树根锚点锁相，保证同一棵树枝叶连贯自然不撕裂）。
    let tree_phase = dot(anchor.xz, w_dir) * 0.14 - t * (0.95 + 0.28 * w_str);
    let canopy_sway = (0.22 + 0.78 * sin(tree_phase)) * (0.095 * w_str * gust);
    // 外层枝叶细颤（轻柔高频叶动）。
    let leaf_phase = dot(world, vec3<f32>(1.15, 0.85, 1.35)) + t * (2.6 + 0.85 * w_str);
    let leaf_side = sin(leaf_phase) * (0.032 * (0.6 + 0.4 * w_str));
    let leaf_up = cos(leaf_phase * 1.23 + 0.7) * (0.020 * (0.6 + 0.4 * w_str));
    var disp_xz = (w_dir * canopy_sway + w_perp * leaf_side) * weight;

    // 矮灌木/蕨类擦身轻拨（仅距根部 < 2.6 yd 生效）。
    if (h_rel < 2.6) {
        let bush_w = (1.0 - smoothstep(1.2, 2.6, h_rel)) * h_weight;
        let s0 = wow_light.enh_trample0;
        if (s0.w > 0.005 && abs(world.y - s0.y) < 2.2) {
            let d = world.xz - s0.xz;
            let dist = length(d);
            let rad = 1.55 + 0.45 * s0.w;
            if (dist < rad) {
                let pdir = select(w_dir, d / max(dist, 0.04), dist > 0.04);
                let f = 1.0 - dist / rad;
                disp_xz += pdir * (f * f * s0.w * 0.38 * bush_w);
            }
        }
        let s1 = wow_light.enh_trample1;
        if (s1.w > 0.005 && abs(world.y - s1.y) < 2.2) {
            let d = world.xz - s1.xz;
            let dist = length(d);
            let rad = 1.45 + 0.40 * s1.w;
            if (dist < rad) {
                let pdir = select(w_dir, d / max(dist, 0.04), dist > 0.04);
                let f = 1.0 - dist / rad;
                disp_xz += pdir * (f * f * s1.w * 0.30 * bush_w);
            }
        }
    }

    let d_len = length(disp_xz);
    if (d_len > 0.55) {
        disp_xz = disp_xz * (0.55 / d_len);
    }
    let dy = leaf_up * h_weight - min(d_len * 0.18, 0.14);
    return vec3<f32>(disp_xz.x, dy, disp_xz.y);
}

@vertex
fn vertex(v: GxVertex) -> GxVsOut {
    var out: GxVsOut;
    // Exile kill bit (record w bit 0): every vertex of the item collapses to one point, so its
    // triangles are zero-area and rasterize nothing; triangles never span items.
    if ((recs[v.word & 0xffffu].w & 1u) != 0u) {
        out.position = vec4<f32>(0.0, 0.0, 2.0, 1.0);
        out.world_position = vec4<f32>(0.0);
        out.world_normal = vec3<f32>(0.0, 1.0, 0.0);
        out.uv = vec2<f32>(0.0);
        out.word = v.word;
        out.lit_primary = vec3<f32>(0.0);
        out.color = vec4<f32>(1.0);
        return out;
    }
    // Camera-relative for f32 precision: the recentred vertex plus (cell origin - camera).
    var p_cam = v.position + (cell.origin.xyz - view.world_position);
    var world = v.position + cell.origin.xyz;
    if ((v.word & WORD_FOLIAGE) != 0u && wow_light.enh_extra.w > 0.001) {
        let sway = eval_foliage_sway(world, v.anchor);
        p_cam += sway;
        world += sway;
    }
    let view_rot = mat3x3<f32>(
        view.view_from_world[0].xyz,
        view.view_from_world[1].xyz,
        view.view_from_world[2].xyz,
    );
    let view_pos = view_rot * p_cam;
    // Pack planar eye-Z in world_position.w so the fragment skips a mat4x4 multiply.
    out.world_position = vec4<f32>(world, -view_pos.z);
    out.position = view.clip_from_view * vec4<f32>(view_pos, 1.0);
    // Authored MOBA batch order (record x high half, 0 on cells): a later coplanar batch wins
    // reverse-Z GreaterEqual in any draw order, because the draw sort does not keep authored order.
    out.position.z *= 1.0 + f32(recs[v.word & 0xffffu].x >> 16u) * 1.1920929e-7;
    out.world_normal = v.normal;
    out.uv = v.uv;
    out.word = v.word;
    out.color = v.color;
    // Up to 3 nearest point lights, chosen from the placement origin. WMO surfaces take none,
    // as in the reference; interior props neither: the probe holds their group's MOLR lights.
    // 阶段一开启逐像素多点光时，顶点阶段跳过点光，改由片元阶段统一处理（含室外 WMO 墙面）。
    var point_lit = vec3<f32>(0.0);
    if (wow_light.enh_flags.z <= 0.001 && (v.word & (WORD_WMO | WORD_INTERIOR)) == 0u) {
        point_lit = point_light_sum(world, v.normal, v.anchor);
    }
    out.lit_primary = gx_lit_primary(v.word, recs[v.word & 0xffffu], v.normal, point_lit, v.color);
    return out;
}

// The lit primary colour of one vertex: wow_model.wgsl's `wow_lit_primary` (which cites the
// reference's vertex programs) over this pass's flag words. The fragment modulates the texel by it.
// A unified WMO item (MOHD 0x2) gets its lit pass's V instead.
fn gx_lit_primary(
    word: u32,
    rec: vec4<u32>,
    normal: vec3<f32>,
    point_lit: vec3<f32>,
    color: vec4<f32>,
) -> vec3<f32> {
    // Both faces light from the submitted normal (no GL_LIGHT_MODEL_TWO_SIDE in the reference).
    // A zero normal lights with the DC terms alone.
    let n_lit = wow_normalize(normal);
    let L = -normalize(wow_light.light_sun.xyz);
    let ndotl = max(dot(n_lit, L), 0.0);
    let lit_nl = clamp(
        wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb * ndotl,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
    let has_vc = (word & WORD_HAS_VC) != 0u;
    let vc = select(vec4<f32>(1.0), color, has_vc);
    let window = (word & WORD_WINDOW) != 0u;
    // WINDOW (MOMT 0x20), interior drawer only: GL_LIGHT0 becomes the Direct/Ambient
    // midpoint pair, ambient +16/255 saturating.
    let window_mid = 0.5 * (wow_light.light_ambient.rgb + wow_light.light_diffuse.rgb);
    let lit_window = clamp(
        window_mid + vec3<f32>(16.0 / 255.0) + window_mid * ndotl,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
    let sidn_rgb = vec3<f32>(
        f32(rec.z & 0xffu),
        f32((rec.z >> 8u) & 0xffu),
        f32((rec.z >> 16u) & 0xffu),
    ) / 255.0;
    if ((word & WORD_WMO) != 0u) {
        if ((rec.y & 16777216u) != 0u) {
            // A unified WMO item (MOHD 0x2): the lit pass's V(L) = clamp(L·127/255 + M + e/2).
            // No MOCV adds no light.
            let mocv = select(vec3<f32>(0.0), color.rgb, has_vc);
            let e = 0.5 * sidn_rgb * wow_light.grade.x;
            let lit_dn = clamp(lit_nl + point_lit, vec3<f32>(0.0), vec3<f32>(1.0));
            let lit_a = select(lit_dn, lit_window, window);
            return clamp(lit_a * (127.0 / 255.0) + mocv + e, vec3<f32>(0.0), vec3<f32>(1.0));
        }
        // ---- WMO surfaces: wow_model.wgsl's is_wmo branch ----
        let interior = (word & WORD_INTERIOR) != 0u;
        let class_int = (word & WORD_CLASS_INT) != 0u;
        let class_trans = (word & WORD_CLASS_TRANS) != 0u;
        let trans_a = vc.a; // 1.0 where no MOCV is authored
        let lit_int_base = select(lit_nl, lit_window, window);
        // Interior batch classes: INT is unlit (the bake is the room's light), TRANS lerps lit
        // to bake by MOCV alpha, EXT is plain lit_nl. Exterior groups take lit_nl at sun scale 1,
        // no terrain shade and no SH lobe (prog 198/VS 151).
        var lit_wmo_interior = vec3<f32>(1.0);
        if (class_trans) {
            lit_wmo_interior = mix(vec3<f32>(1.0), lit_int_base, trans_a);
        } else if (!class_int) {
            lit_wmo_interior = lit_int_base;
        }
        let lit_wmo = select(lit_nl, lit_wmo_interior, interior);
        // SIDN night glow (MOMT 0x10): authored emissive × night fraction, an emission term
        // inside the clamp and never MOCV-multiplied; zero on INT, MOCV-alpha weighted on TRANS.
        var sidn_w = 1.0;
        if (interior) {
            if (class_trans) {
                sidn_w = trans_a;
            } else if (class_int) {
                sidn_w = 0.0;
            }
        }
        let sidn_e = sidn_rgb * (wow_light.grade.x * sidn_w);
        // GL_COLOR_MATERIAL: MOCV multiplies the lit terms inside the clamp; emission adds beside.
        return clamp(vc.rgb * (lit_wmo + point_lit) + sidn_e, vec3<f32>(0.0), vec3<f32>(1.0));
    }
    let quad = vec4<f32>(n_lit.x * n_lit.y, n_lit.y * n_lit.z, n_lit.z * n_lit.z, n_lit.x * n_lit.z);
    let x2y2 = n_lit.x * n_lit.x - n_lit.y * n_lit.y;
    if ((word & WORD_INTERIOR) != 0u) {
        // ---- interior M2 props: wow_model.wgsl's interior-prop branch ----
        // The spawn-folded SH probe (MODD ambient, fixed-axis diffuse, the group's MOLR lobes);
        // its soft wrap is the reference's, not a hard max(N·L, 0).
        let probe = 7u * ((rec.w >> 1u) & 0x1fffu);
        let n1 = vec4<f32>(n_lit, 1.0);
        let lit_prop = clamp(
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
        return clamp(lit_prop + point_lit, vec3<f32>(0.0), vec3<f32>(1.0));
    }
    // ---- exterior ADT doodads and exterior MODD props ----
    // Model2.bls order-2 SH sun lobe at intensity 0.5 Shaded (MCSH), 1.0 Matte, 2.5 Lit.
    // Deviation: the `min(I, 1)` cap, as in wow_model.wgsl, since lifting it takes sun-facing
    // surfaces past 1.0; Matte keeps its own bit so it stays 1.0 if the cap goes.
    let shade_t = select(1.0, 0.0, (word & WORD_SHADE_LIT) != 0u);
    let intensity = min(select(mix(2.5, 0.5, shade_t), 1.0, (word & WORD_MATTE) != 0u), 1.0);
    let sun_dc = wow_light.grade.yzw * intensity;
    let sun_lobe = vec3<f32>(
        wow_light.sh_c10_r.w + sun_dc.x
            + intensity
                * (dot(wow_light.sh_c10_r.xyz, n_lit) + dot(wow_light.sh_c13_r, quad)
                    + wow_light.sh_c16.x * x2y2),
        wow_light.sh_c10_g.w + sun_dc.y
            + intensity
                * (dot(wow_light.sh_c10_g.xyz, n_lit) + dot(wow_light.sh_c13_g, quad)
                    + wow_light.sh_c16.y * x2y2),
        wow_light.sh_c10_b.w + sun_dc.z
            + intensity
                * (dot(wow_light.sh_c10_b.xyz, n_lit) + dot(wow_light.sh_c13_b, quad)
                    + wow_light.sh_c16.z * x2y2),
    );
    let lit_doodad = clamp(sun_lobe, vec3<f32>(0.0), vec3<f32>(1.0));
    // Sun disabled (light_sun.w) falls back to the FFP matte, like the entity path.
    let lit = select(lit_nl, lit_doodad, wow_light.light_sun.w > 0.5);
    // FFP combine: the light sum saturates first, then the texture modulates it.
    return clamp(lit + point_lit, vec3<f32>(0.0), vec3<f32>(1.0));
}

// The reference's fog curve (every world vertex program, `0x7ecd80`): the linear factor
// `(end - z) / (end - start)` clamped to [0, 1], raised to the rate (row 20; 0 reads as 1). The
// reference raises per vertex and interpolates; per pixel here, which agrees exactly only at rate 1.
fn fog_curve(span: vec2<f32>, rate: f32, eye_z: f32) -> f32 {
    let linear = clamp((span.y - eye_z) / max(span.y - span.x, 0.001), 0.0, 1.0);
    let r = select(1.0, rate, rate > 0.0);
    return select(pow(linear, r), linear, r == 1.0);
}

// 阶段一逐像素多点光源（最多 8 盏近景有效灯，窗外溢光采用柔和面光半径与包裹漫射，室外 WMO 墙面与静物共同受光）。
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

// 室外大地游移云影（与 terrain.wgsl / wow_model.wgsl 同源，保证地面、建筑与树木云影无缝同步）。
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

// 阶段一雨天湿润表面（仅室外建筑/屋顶/石阶/地物；带微粗糙扰动与物理菲涅尔，消除塑料油光）。
fn apply_wet_static(rgb: vec3<f32>, P: vec3<f32>, N: vec3<f32>, eye_z: f32) -> vec3<f32> {
    let wet = wow_light.enh_flags.w;
    if (wet <= 0.01 || eye_z >= 90.0) {
        return rgb;
    }
    let dist_fade = 1.0 - smoothstep(55.0, 90.0, eye_z);
    let up = select(
        0.10 * smoothstep(-0.05, 0.35, N.y),
        mix(0.10, 0.92, smoothstep(0.35, 0.88, N.y)),
        N.y > 0.35,
    );
    let w_eff = wet * dist_fade * up;
    if (w_eff <= 0.005) {
        return rgb;
    }
    var out_rgb = rgb * mix(1.0, 0.76, w_eff);
    let micro_fade = 1.0 - smoothstep(22.0, 48.0, eye_z);
    let rough_n = vec2<f32>(
        cloud_shadow_noise(P.xz * 3.1 + vec2<f32>(P.y * 1.7, 2.1)) - 0.5,
        cloud_shadow_noise(P.xz * 3.1 + vec2<f32>(9.7, P.y * 1.7)) - 0.5,
    ) * (0.18 * micro_fade);
    let N_wet = wow_normalize(N + vec3<f32>(rough_n.x, 0.0, rough_n.y));
    let V = wow_normalize(view.world_position.xyz - P);
    let ndotv = clamp(dot(N_wet, V), 0.0, 1.0);
    let fresnel = 0.02 + 0.98 * pow(1.0 - ndotv, 4.6);
    out_rgb += wow_light.enh_sky_zenith.rgb * (fresnel * 0.18 * w_eff);
    if (wow_light.enh_celestial.y > 0.04) {
        let L = wow_normalize(wow_light.enh_celestial.xyz);
        let ndotl = max(dot(N, L), 0.0);
        let H = wow_normalize(L + V);
        let spec = pow(max(dot(N_wet, H), 0.0), 54.0);
        let f_c = 0.02 + 0.98 * pow(1.0 - clamp(dot(H, V), 0.0, 1.0), 5.0);
        out_rgb += wow_light.enh_celestial_tint.rgb * (spec * f_c * ndotl * 0.24 * w_eff);
    }
    return clamp(out_rgb, vec3<f32>(0.0), vec3<f32>(1.0));
}

// 阶段一解析高度雾与天体前向散射（叠加动态山谷流雾 + 雨天可调贴地流雾，下雪/沙尘严格不雾）。
fn apply_atmo_fog_gx(rgb: vec3<f32>, P: vec3<f32>, base_fog: vec3<f32>, base_factor: f32) -> vec3<f32> {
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

// 立体冷暖半球补光：给背阴建筑立面、山岩与木结构补入克制天光冷色与大地暖色弹射；深邃夜晚自动收敛。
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

// 夜间 WMO 玻璃窗柔和透光与炉火呼吸：采用高光软肩压缩与温润琥珀调和，彻底消除刺眼惨白光板。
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
    // 先把原版易发白的冷硬窗面柔和暖化，再通过高光余量软肩叠加，保留玻璃层次绝不死白过曝。
    let soften_tint = select(vec3<f32>(0.94, 0.96, 0.96), vec3<f32>(0.96, 0.82, 0.58), is_warm_or_neutral);
    let soft_base = mix(rgb, rgb * soften_tint, 0.42 * win_str * night * glass_mask);
    let headroom = max(vec3<f32>(0.93) - soft_base, vec3<f32>(0.0));
    let raw_glow = warm_col * (0.24 * win_str * night * glass_mask * transmit * flicker);
    let glow = headroom * (raw_glow / (raw_glow + vec3<f32>(0.36)));
    let refl = wow_light.enh_sky_horizon.rgb * (glass_refl * win_str * night);
    return clamp(soft_base + glow + refl, vec3<f32>(0.0), vec3<f32>(1.0));
}

// 水下沉浸焦散光网（仅潜入清水/海水时投射到海底礁石、沉船与水下建筑）。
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
    return net * wow_light.enh_celestial_tint.rgb * (0.46 * uw_str * up * depth_fade * dist_fade * cel_gain);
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
fn fragment(in: GxVsOut) -> @location(0) vec4<f32> {
    let eye_z = in.world_position.w;
    // The hard farclip wall: per-pixel planar eye-Z, compiled out (`GX_FAR_WALL`) for opaque
    // regions wholly inside farclip so tile GPUs keep hardware hidden-surface removal.
#ifdef GX_FAR_WALL
    if (wow_light.fog_params.w > 0.0 && eye_z > wow_light.fog_params.w) {
        discard;
    }
#endif
    let rec = recs[in.word & 0xffffu];
    // Explicit gradients computed once in uniform control flow, scaled by render-scale mip_bias,
    // so only the active wrap mode samples `tex_array` (1× instead of 3×).
    let lod_scale = exp2(view.mip_bias);
    let uv_ddx = dpdx(in.uv) * lod_scale;
    let uv_ddy = dpdy(in.uv) * lod_scale;
    var base = vec4<f32>(1.0);
    if ((in.word & WORD_TEXTURED) != 0u) {
        let layer = i32(rec.x & 0xffffu);
        let wrap_x = (in.word & WORD_WRAP_X) != 0u;
        let wrap_y = (in.word & WORD_WRAP_Y) != 0u;
        if (wrap_x && wrap_y) {
            base = textureSampleGrad(tex_array, samp_repeat, in.uv, layer, uv_ddx, uv_ddy);
        } else if (!wrap_x && !wrap_y) {
            base = textureSampleGrad(tex_array, samp_clamp, in.uv, layer, uv_ddx, uv_ddy);
        } else {
            let dims = vec2<f32>(textureDimensions(tex_array).xy);
            let inset = 0.5 / dims;
            let uv_mixed = vec2<f32>(
                select(clamp(in.uv.x, inset.x, 1.0 - inset.x), in.uv.x, wrap_x),
                select(clamp(in.uv.y, inset.y, 1.0 - inset.y), in.uv.y, wrap_y),
            );
            base = textureSampleGrad(tex_array, samp_repeat, uv_mixed, layer, uv_ddx, uv_ddy);
        }
    }
#ifdef GX_CUTOUT
    if (base.a < VANILLA_ALPHA_KEY) {
        discard;
    }
#endif
    // A colour-less batch takes a constant 1.0, not interpolated white: interpolating a constant
    // attribute gives 1.0±ε, and base × 0.99999994 rounds about half the pixels one byte down.
    let has_vc = (in.word & WORD_HAS_VC) != 0u;
    let vc = select(vec4<f32>(1.0), in.color, has_vc);
    let folded = select(base.rgb, base.rgb * vc.rgb, has_vc);
    // The pixel combiner: the texel modulated by the interpolated vertex light (`gx_lit_primary`).
    var rgb = folded * in.lit_primary;
    if ((in.word & WORD_WMO) != 0u) {
        // The entity path's algebra: (tex×vc)/max(vc, 1/255) is not tex in floats; keep it.
        let tex_rgb = folded / max(vc.rgb, vec3<f32>(1.0 / 255.0));
        rgb = tex_rgb * in.lit_primary;
        let interior = (in.word & WORD_INTERIOR) != 0u;
        if (interior && (in.word & WORD_CLASS_INT) != 0u && has_vc) {
            // INT self-illumination, the reference's interior pixel shader (literal 4.0):
            // tex·MOCV·(1 + 4·MOCV.a), clamped once. A colour-less INT batch keeps tex × lit.
            rgb = clamp(
                tex_rgb * vc.rgb * (1.0 + 4.0 * vc.a),
                vec3<f32>(0.0),
                vec3<f32>(1.0),
            );
        }
    }
    // Unlit (M2 UNLIT 0x01, WMO UNLIT on an exterior group): texture × vertex colour, no light.
    if ((in.word & WORD_UNLIT) != 0u) {
        rgb = folded;
    }
    // A unified WMO item (MOHD 0x2): wow_model.wgsl's unified branch, which documents the law.
    // `base` is the bare texel here; no MOCV adds no light.
    // A TRANS item's two passes, kept apart for their own fogs (wow_model.wgsl's `two_pass`).
    var two_pass = false;
    var pass_lit = vec3<f32>(0.0);
    var pass_amb = vec3<f32>(0.0);
    var trans_w = 1.0;
    var shade_k = 1.0;
    var shade_col = vec3<f32>(1.0);
    let unified = rec.y;
    if ((in.word & WORD_WMO) != 0u && (unified & 16777216u) != 0u) {
        let mocv = select(vec4<f32>(0.0, 0.0, 0.0, 1.0), in.color, has_vc);
        let amb = vec3<f32>(
            f32(unified & 0xffu),
            f32((unified >> 8u) & 0xffu),
            f32((unified >> 16u) & 0xffu),
        ) / 255.0;
        let sidn_rgb = vec3<f32>(
            f32(rec.z & 0xffu),
            f32((rec.z >> 8u) & 0xffu),
            f32((rec.z >> 16u) & 0xffu),
        ) / 255.0;
        let k = 127.0 / 255.0;
        let e = 0.5 * sidn_rgb * wow_light.grade.x;
        let window = (in.word & WORD_WINDOW) != 0u;
        let unlit = (in.word & WORD_UNLIT) != 0u;
        let v_unlit = clamp(mocv.rgb, vec3<f32>(0.0), vec3<f32>(1.0));
        let v_amb = clamp(amb * k + mocv.rgb + e, vec3<f32>(0.0), vec3<f32>(1.0));
        // The lit pass's V, per vertex (`gx_lit_primary`).
        let v_lit = in.lit_primary;
        if ((in.word & WORD_CLASS_TRANS) != 0u) {
            two_pass = true;
            trans_w = mocv.a;
            pass_lit = clamp(
                2.0 * base.rgb * select(v_lit, v_unlit, unlit),
                vec3<f32>(0.0),
                vec3<f32>(1.0),
            );
            pass_amb = clamp(2.0 * base.rgb * v_amb, vec3<f32>(0.0), vec3<f32>(1.0));
            rgb = mix(pass_amb, pass_lit, trans_w);
        } else {
            let v = select(
                select(v_lit, v_unlit, unlit),
                select(v_amb, v_lit, window),
                (in.word & WORD_INTERIOR) != 0u,
            );
            rgb = clamp(2.0 * base.rgb * v, vec3<f32>(0.0), vec3<f32>(1.0));
        }
    }
    // The shadow maps on a lit item, wow_model.wgsl's receive (`benilla_world::ext_shadow`); its
    // edge-on ease reads the pixel's normal.
    if ((in.word & WORD_UNLIT) == 0u) {
        let n_lit = wow_normalize(in.world_normal);
        let shadow = wow_shadow::model_term_soft(
            in.world_position.xyz,
            (in.word & WORD_INTERIOR) != 0u,
            wow_light.sh_c16.w > 0.5,
            wow_light.fog_params.z,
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
        // 室外静物与室外 WMO 墙面：游移云影 + 立体冷暖半球补光 + 逐像素多点光 + 雨天湿润 / 水下焦散 + 夜间窗光。
        if ((in.word & WORD_INTERIOR) == 0u) {
            let c_shad = eval_cloud_shadow(in.world_position.xyz);
            if (c_shad < 0.999) {
                rgb = rgb * c_shad;
                if (two_pass) {
                    pass_lit = pass_lit * c_shad;
                }
            }
            if (wow_light.enh_atmo2.y > 0.001 && (in.word & WORD_FOLIAGE) == 0u) {
                let hemi = eval_hemisphere_fill(base.rgb, n_lit, shadow) * c_shad;
                rgb = clamp(rgb + hemi, vec3<f32>(0.0), vec3<f32>(1.0));
                if (two_pass) {
                    pass_lit = clamp(pass_lit + hemi, vec3<f32>(0.0), vec3<f32>(1.0));
                }
            }
            if (wow_light.enh_flags.z > 0.001 && eye_z < 75.0) {
                let px_pts = point_light_pixel_sum(in.world_position.xyz, n_lit);
                let add_lit = base.rgb * px_pts;
                rgb = clamp(rgb + add_lit, vec3<f32>(0.0), vec3<f32>(1.0));
                if (two_pass) {
                    pass_lit = clamp(pass_lit + add_lit, vec3<f32>(0.0), vec3<f32>(1.0));
                }
            }
            if (wow_light.enh_atmo2.z > 0.001) {
                let caust = base.rgb * eval_underwater_caustics(in.world_position.xyz, n_lit, eye_z) * c_shad;
                rgb = clamp(rgb + caust, vec3<f32>(0.0), vec3<f32>(1.0));
                rgb = apply_underwater_absorb(rgb, in.world_position.xyz, eye_z);
                if (two_pass) {
                    pass_lit = apply_underwater_absorb(
                        clamp(pass_lit + caust, vec3<f32>(0.0), vec3<f32>(1.0)),
                        in.world_position.xyz,
                        eye_z,
                    );
                }
            } else if (wow_light.enh_flags.w > 0.01) {
                rgb = apply_wet_static(rgb, in.world_position.xyz, n_lit, eye_z);
                if (two_pass) {
                    pass_lit = apply_wet_static(pass_lit, in.world_position.xyz, n_lit, eye_z);
                }
            }
            // 室外 WMO 夜间玻璃窗菲涅尔透光与炉火呼吸（室内与白天零开销）。
            if ((in.word & WORD_WMO) != 0u && rec.z != 0u && wow_light.enh_atmo2.y > 0.001) {
                let sidn_rgb = vec3<f32>(
                    f32(rec.z & 0xffu),
                    f32((rec.z >> 8u) & 0xffu),
                    f32((rec.z >> 16u) & 0xffu),
                ) / 255.0;
                rgb = apply_window_glass_glow(rgb, base.rgb, sidn_rgb, in.world_position.xyz, n_lit);
                if (two_pass) {
                    pass_lit = apply_window_glass_glow(pass_lit, base.rgb, sidn_rgb, in.world_position.xyz, n_lit);
                }
            }
            // 室外树冠/灌木逆光叶脉透射（迎着太阳/月亮仰望林冠时叶缘泛出通透微光）。
            if ((in.word & WORD_FOLIAGE) != 0u && wow_light.enh_extra.w > 0.001 && wow_light.enh_celestial.y > 0.03) {
                let v_to_eye = wow_normalize(view.world_position.xyz - in.world_position.xyz);
                let cel_dir = wow_normalize(wow_light.enh_celestial.xyz);
                let back_cos = max(dot(-v_to_eye, cel_dir), 0.0);
                let storm_clear = clamp(1.0 - 0.65 * wow_light.enh_extra.z, 0.15, 1.0);
                let sss = pow(back_cos, 3.4) * wow_light.enh_extra.w * storm_clear * c_shad * shade_k * 0.36;
                let sss_tint = mix(wow_light.enh_celestial_tint.rgb, vec3<f32>(0.90, 1.0, 0.62), 0.28);
                rgb = clamp(rgb + base.rgb * sss_tint * sss, vec3<f32>(0.0), vec3<f32>(1.0));
            }
        }
    }
    // Planar eye-Z fog; other fog modes belong to blends never admitted here. The interior triple
    // keys on the per-frame record bit, not `WORD_INTERIOR`: the client sets it per group under
    //.
    let is_room_fog = (rec.w & 16384u) != 0u;
    var fog_color = wow_light.fog_color;
    var fog_span = wow_light.fog_params.xy;
    var fog_rate = wow_light.point_count.z;
    if (is_room_fog) {
        fog_color = wow_light.wmo_fog_color;
        fog_span = wow_light.wmo_fog_params.xy;
        fog_rate = wow_light.point_count.w;
    }
    if (fog_color.w > 0.5 && (in.word & WORD_FOG_OFF) == 0u) {
        let factor = fog_curve(fog_span, fog_rate, eye_z);
        if (is_room_fog) {
            rgb = mix(fog_color.xyz, rgb, factor);
        } else {
            rgb = apply_atmo_fog_gx(rgb, in.world_position.xyz, fog_color.xyz, factor);
        }
        if (two_pass) {
            // The lit pass always takes the scene fog (mode 2), the ambient pass the item's.
            let lit_factor = fog_curve(wow_light.fog_params.xy, wow_light.point_count.z, eye_z);
            if (wow_light.enh_flags.y > 0.001 || wow_light.enh_atmo2.y > 0.001) {
                let fogged_amb = select(
                    apply_atmo_fog_gx(pass_amb * shade_col, in.world_position.xyz, fog_color.xyz, factor),
                    mix(fog_color.xyz, pass_amb * shade_col, factor),
                    is_room_fog,
                );
                let fogged_lit = apply_atmo_fog_gx(
                    pass_lit * shade_col,
                    in.world_position.xyz,
                    wow_light.fog_color.xyz,
                    lit_factor,
                );
                rgb = mix(fogged_amb, fogged_lit, trans_w);
            } else {
                rgb = mix(
                    mix(fog_color.xyz, pass_amb * shade_k, factor),
                    mix(wow_light.fog_color.xyz, pass_lit * shade_k, lit_factor),
                    trans_w,
                );
            }
        }
    }
    // Gamma-space output; alpha pinned 1.0, every draw here is opaque.
    return vec4<f32>(rgb, 1.0);
}

// ---- the shadow-map caster pass (`benilla_world::ext_shadow`, `ShadowMapSL.bls`) ----
// Every admitted static is an opaque or alpha-key batch, all casters of the reference's
// (`0x834660`); depth only, into each cascade the node binds as the view.

struct GxShadowOut {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) @interpolate(flat) word: u32,
}

@vertex
fn vertex_shadow(v: GxVertex) -> GxShadowOut {
    var out: GxShadowOut;
    out.uv = v.uv;
    out.word = v.word;
    if ((recs[v.word & 0xffffu].w & 1u) != 0u) {
        out.position = vec4<f32>(0.0, 0.0, 2.0, 1.0);
        return out;
    }
    out.position = view.clip_from_world * vec4<f32>(v.position + cell.origin.xyz, 1.0);
    return out;
}

// The alpha-key test of a cutout batch, the main pass's own.
@fragment
fn fragment_shadow(in: GxShadowOut) {
    if ((in.word & WORD_TEXTURED) != 0u) {
        let layer = i32(recs[in.word & 0xffffu].x & 0xffffu);
        let a = textureSampleLevel(tex_array, samp_repeat, in.uv, layer, 0.0).a;
        if (a < VANILLA_ALPHA_KEY) {
            discard;
        }
    }
}
