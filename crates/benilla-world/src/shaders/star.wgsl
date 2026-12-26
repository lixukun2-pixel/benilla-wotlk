// Night-sky stars (`Stars.m2`): white `Stars.blp` dots blended as premultiplied in gamma space,
// enhanced with multi-magnitude brightness, subtle star temperatures and gentle asynchronous
// twinkling when `sky_atmosphere > 0`. Depth is pinned in `sky_vertex.wgsl`; no frag_depth write.

#import bevy_pbr::{
    pbr_fragment::pbr_input_from_standard_material,
    forward_io::VertexOutput,
    mesh_view_bindings::view,
}

@group(#{MATERIAL_BIND_GROUP}) @binding(100) var<uniform> star_enh: vec4<f32>;

fn star_hash(p: vec3<f32>) -> f32 {
    var q = fract(p * 0.1031);
    q += dot(q, q.yzx + vec3<f32>(33.33));
    return fract((q.x + q.y) * q.z);
}

@fragment
fn fragment(in: VertexOutput, @builtin(front_facing) is_front: bool) -> @location(0) vec4<f32> {
    let pbr_input = pbr_input_from_standard_material(in, is_front);
    let a = pbr_input.material.base_color.a; // texel alpha × the per-frame `base_color` alpha
    let enh = clamp(star_enh.x, 0.0, 1.0);
    if (enh <= 0.001 || a <= 0.001) {
        return vec4<f32>(vec3<f32>(a), a); // premultiplied white, raw gamma (vanilla)
    }

    let dir = normalize(in.world_position.xyz - view.world_position.xyz);
    let cell = floor(dir * 64.0);
    let h1 = star_hash(cell);
    let h2 = star_hash(cell + vec3<f32>(19.7, 7.3, 41.1));
    let t = star_enh.y;
    // 温和异步闪烁 + 多星等层次（亮星稳重微闪，暗星柔美点缀），暴风雨云厚时自动收敛。
    let twinkle = 0.74 + 0.26 * sin(t * (1.8 + 2.6 * h1) + h2 * 6.2831853);
    let mag = mix(0.62, 1.25, h1 * h1);
    let storm_fade = clamp(1.0 - 0.82 * star_enh.z, 0.08, 1.0);
    let out_a = clamp(a * mix(1.0, mag * twinkle * storm_fade, enh), 0.0, 1.0);

    // 微妙真实天文星色：冰蓝白（O/B 型）、纯白（A/F 型）与淡暖金（K/M 型）。
    var tint = vec3<f32>(1.0);
    if (h2 < 0.35) {
        tint = vec3<f32>(0.80, 0.90, 1.0);
    } else if (h2 > 0.72) {
        tint = vec3<f32>(1.0, 0.91, 0.76);
    }
    let rgb = mix(vec3<f32>(1.0), tint, enh * 0.75);
    return vec4<f32>(rgb * out_a, out_a);
}
