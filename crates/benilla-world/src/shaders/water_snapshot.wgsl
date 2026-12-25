// 半分辨率水体前场景快照：将不透明世界 + 天空/云层/远侧瀑布灯笼的已解析颜色 (.rgb)
// 与反向 Z 深度缓冲线性化后的视线深度 (.a，单位码) 打包到单张 Rgba16Float 纹理，
// 供 liquid.wgsl 实现像素级入水软边、水下折射与屏幕空间实体倒影 (SSR)。

#import bevy_core_pipeline::fullscreen_vertex_shader::FullscreenVertexOutput

struct SnapshotProj {
    // x = clip_from_view[2][2]（无限远反向 Z 为 0），y = clip_from_view[3][2]（near）。
    proj: vec4<f32>,
}

@group(0) @binding(0) var scene_tex: texture_2d<f32>;
@group(0) @binding(1) var scene_samp: sampler;
#ifdef MULTISAMPLED
@group(0) @binding(2) var depth_tex: texture_depth_multisampled_2d;
#else
@group(0) @binding(2) var depth_tex: texture_depth_2d;
#endif
@group(0) @binding(3) var<uniform> params: SnapshotProj;

@fragment
fn fs_snapshot(in: FullscreenVertexOutput) -> @location(0) vec4<f32> {
    let color = clamp(
        textureSample(scene_tex, scene_samp, in.uv).rgb,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
    let dims = vec2<i32>(textureDimensions(depth_tex));
    let px = clamp(
        vec2<i32>(in.uv * vec2<f32>(dims)),
        vec2<i32>(0),
        dims - vec2<i32>(1),
    );
    // 单点取精确深度（不跨物体轮廓平均，避免产生虚假空中深度墙导致折射/倒影光晕）。
    let raw_d = textureLoad(depth_tex, px, 0);
    var eye_z = 4096.0;
    if (raw_d > 1e-6) {
        let denom = max(raw_d + params.proj.x, 1e-6);
        eye_z = clamp(params.proj.y / denom, 0.05, 4096.0);
    }
    return vec4<f32>(color, eye_z);
}
