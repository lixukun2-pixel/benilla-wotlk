//! 半分辨率水体前场景快照 Pass：仅在玩家启用「水面写实倒影」且当前视锥内存在水面时运行，
//! 将不透明世界与远侧透明元素（天空、云层、瀑布、灯笼等）的颜色及线性深度打包成单张
//! `Rgba16Float` 纹理供 `liquid.wgsl` 采样；关闭或视锥无水面时零额外 Pass、零深度回写。

use bevy::asset::RenderAssetUsages;
use bevy::core_pipeline::core_3d::graph::{Core3d, Node3d};
use bevy::core_pipeline::core_3d::Transparent3d;
use bevy::core_pipeline::FullscreenShader;
use bevy::ecs::query::QueryItem;
use bevy::image::{ImageAddressMode, ImageFilterMode, ImageSampler, ImageSamplerDescriptor};
use bevy::prelude::*;
use bevy::render::diagnostic::RecordDiagnostics;
use bevy::render::extract_component::{ExtractComponent, ExtractComponentPlugin};
use bevy::render::extract_resource::{ExtractResource, ExtractResourcePlugin};
use bevy::render::render_asset::RenderAssets;
use bevy::render::render_graph::{
    NodeRunError, RenderGraphContext, RenderGraphExt, RenderLabel, ViewNode, ViewNodeRunner,
};
use bevy::render::render_phase::ViewSortedRenderPhases;
use bevy::render::render_resource::binding_types::{
    sampler, texture_2d, texture_depth_2d, texture_depth_2d_multisampled, uniform_buffer_sized,
};
use bevy::render::render_resource::*;
use bevy::render::renderer::{RenderContext, RenderDevice, RenderQueue};
use bevy::render::texture::GpuImage;
use bevy::render::view::{ExtractedView, ViewDepthTexture, ViewTarget};
use bevy::render::{RenderApp, RenderStartup};

use benilla_assets::materials::LiquidMaterial;

use crate::lighting::VisualEnhancement;
use crate::view::WorldCamera;

/// `Transparent3d` 水面排序带分割线：天空、云层、远侧瀑布/灯笼全部低于 `-24000`，
/// 所有水面（`WATER_BIAS = -20000`，含最远 3000 码视距）严格落于 `[-24000, -15000)` 区间。
pub(crate) const WATER_SPLIT_CUTOFF: f32 = -2.4e4;
pub(crate) const WATER_BAND_END: f32 = -1.5e4;

/// 返回已排序 `Transparent3d` 列表中首个水面项的下标；若当前视锥内没有任何水面，返回 `None`。
pub(crate) fn water_split_index(items: &[Transparent3d]) -> Option<usize> {
    let idx = items.partition_point(|item| item.distance < WATER_SPLIT_CUTOFF);
    items
        .get(idx)
        .is_some_and(|item| item.distance < WATER_BAND_END)
        .then_some(idx)
}

/// 绑定在所有 [`LiquidMaterial`] 上的共享半分辨率场景快照句柄。
#[derive(Resource, Clone, ExtractResource)]
pub(crate) struct WaterSnapshotImage {
    pub(crate) handle: Handle<Image>,
}

/// 标记主世界相机，避免头像烘培 / UI 模型相机运行水体场景快照。
#[derive(Component, Clone, Copy, Default, ExtractComponent)]
struct WaterSnapshotView;

/// 构造 `Rgba16Float` 场景快照纹理（全 0 初始化，未写入前 `.a == 0` 供着色器安全回退）。
pub(crate) fn make_snapshot_image(width: u32, height: u32) -> Image {
    let mut image = Image::new_fill(
        Extent3d {
            width: width.max(1),
            height: height.max(1),
            depth_or_array_layers: 1,
        },
        TextureDimension::D2,
        &[0u8; 8],
        TextureFormat::Rgba16Float,
        RenderAssetUsages::default(),
    );
    image.texture_descriptor.usage =
        TextureUsages::TEXTURE_BINDING | TextureUsages::COPY_DST | TextureUsages::RENDER_ATTACHMENT;
    image.sampler = ImageSampler::Descriptor(ImageSamplerDescriptor {
        label: Some("water_scene_snapshot_sampler".to_string()),
        address_mode_u: ImageAddressMode::ClampToEdge,
        address_mode_v: ImageAddressMode::ClampToEdge,
        mag_filter: ImageFilterMode::Linear,
        min_filter: ImageFilterMode::Linear,
        mipmap_filter: ImageFilterMode::Nearest,
        ..Default::default()
    });
    image
}

/// 在 `setup_liquid` 之前初始化 1×1 占位快照纹理（关闭倒影时零显存浪费）。
pub(super) fn init_water_snapshot(
    mut commands: Commands,
    images: Option<ResMut<Assets<Image>>>,
) {
    let Some(mut images) = images else {
        return;
    };
    let handle = images.add(make_snapshot_image(1, 1));
    commands.insert_resource(WaterSnapshotImage { handle });
}

/// 每帧同步主世界相机的深度采样权限与半分辨率快照尺寸；关闭或尺寸未变时零写入。
#[allow(clippy::too_many_arguments)]
fn sync_water_snapshot(
    mut commands: Commands,
    enhance: Option<Res<VisualEnhancement>>,
    snapshot: Option<Res<WaterSnapshotImage>>,
    images: Option<ResMut<Assets<Image>>>,
    materials: Option<ResMut<Assets<LiquidMaterial>>>,
    mut cam_q: Query<(Entity, &Camera, &mut Camera3d, Option<&WaterSnapshotView>), With<WorldCamera>>,
    mut last_cam_state: Local<Option<(Entity, bool)>>,
    mut last_size: Local<(u32, u32)>,
) {
    let want_refl = enhance.is_some_and(|e| e.water_reflection > 0.001);
    let want_copy = std::env::var_os("WOW_DEPTH").is_some();

    let mut target_size = (1u32, 1u32);
    for (entity, camera, mut cam3d, marker) in &mut cam_q {
        if marker.is_none() {
            commands.entity(entity).insert(WaterSnapshotView);
        }
        if want_refl {
            if let Some(vp) = camera.physical_viewport_size() {
                target_size = ((vp.x / 2).max(8), (vp.y / 2).max(8));
            }
        }
        // 原版或默认未启用倒影时，不主动改动 `Camera3d::depth_texture_usages`，避免干扰 `WOW_DEPTH` 等工具。
        match *last_cam_state {
            None if !want_refl => {
                *last_cam_state = Some((entity, false));
            }
            Some((prev_e, prev_refl)) if prev_e == entity && prev_refl == want_refl => {}
            _ => {
                *last_cam_state = Some((entity, want_refl));
                let mut usage = TextureUsages::RENDER_ATTACHMENT;
                if want_refl {
                    usage |= TextureUsages::TEXTURE_BINDING;
                }
                if want_copy {
                    usage |= TextureUsages::COPY_SRC;
                }
                cam3d.depth_texture_usages = usage.into();
            }
        }
    }

    if *last_size == (0, 0) && !want_refl {
        *last_size = (1, 1);
        return;
    }
    if *last_size == target_size {
        return;
    }
    let (Some(snapshot), Some(mut images)) = (snapshot, images) else {
        return;
    };
    if let Some(image) = images.get_mut(&snapshot.handle) {
        *image = make_snapshot_image(target_size.0, target_size.1);
        *last_size = target_size;
        // 触发少量水面材质（约十余个）在下一帧重新绑定指向新纹理视图的 BindGroup。
        if let Some(mut materials) = materials {
            let _ = materials.iter_mut().count();
        }
    }
}

// ---------------------------------------------------------------- render world

#[derive(Debug, Hash, PartialEq, Eq, Clone, RenderLabel)]
struct WaterSnapshotLabel;

#[derive(Resource)]
struct WaterSnapshotPipelines {
    layout_1x: BindGroupLayoutDescriptor,
    layout_ms: BindGroupLayoutDescriptor,
    pipeline_1x: CachedRenderPipelineId,
    pipeline_ms: CachedRenderPipelineId,
    sampler: Sampler,
    proj_buf: Buffer,
}

fn init_snapshot_pipelines(
    mut commands: Commands,
    render_device: Res<RenderDevice>,
    fullscreen_shader: Res<FullscreenShader>,
    asset_server: Res<AssetServer>,
    pipeline_cache: Res<PipelineCache>,
) {
    let shader: Handle<Shader> =
        asset_server.load("embedded://benilla_world/shaders/water_snapshot.wgsl");
    let make_layout = |label: &'static str, multisampled: bool| {
        let depth_entry = if multisampled {
            texture_depth_2d_multisampled()
        } else {
            texture_depth_2d()
        };
        BindGroupLayoutDescriptor::new(
            label,
            &BindGroupLayoutEntries::sequential(
                ShaderStages::FRAGMENT,
                (
                    texture_2d(TextureSampleType::Float { filterable: true }),
                    sampler(SamplerBindingType::Filtering),
                    depth_entry,
                    uniform_buffer_sized(false, Some(std::num::NonZero::new(16).unwrap())),
                ),
            ),
        )
    };
    let layout_1x = make_layout("water_snapshot_layout_1x", false);
    let layout_ms = make_layout("water_snapshot_layout_ms", true);
    let make_pipeline = |label: &'static str,
                         layout: &BindGroupLayoutDescriptor,
                         multisampled: bool|
     -> RenderPipelineDescriptor {
        RenderPipelineDescriptor {
            label: Some(label.into()),
            layout: vec![layout.clone()],
            vertex: fullscreen_shader.to_vertex_state(),
            fragment: Some(FragmentState {
                shader: shader.clone(),
                shader_defs: if multisampled {
                    vec!["MULTISAMPLED".into()]
                } else {
                    vec![]
                },
                entry_point: Some("fs_snapshot".into()),
                targets: vec![Some(ColorTargetState {
                    format: ViewTarget::TEXTURE_FORMAT_HDR,
                    blend: None,
                    write_mask: ColorWrites::ALL,
                })],
            }),
            ..default()
        }
    };
    let pipeline_1x = pipeline_cache.queue_render_pipeline(make_pipeline(
        "water_snapshot_1x",
        &layout_1x,
        false,
    ));
    let pipeline_ms = pipeline_cache.queue_render_pipeline(make_pipeline(
        "water_snapshot_ms",
        &layout_ms,
        true,
    ));
    let sampler = render_device.create_sampler(&SamplerDescriptor {
        label: Some("water_snapshot_color_sampler"),
        min_filter: FilterMode::Linear,
        mag_filter: FilterMode::Linear,
        address_mode_u: AddressMode::ClampToEdge,
        address_mode_v: AddressMode::ClampToEdge,
        ..Default::default()
    });
    let proj_buf = render_device.create_buffer(&BufferDescriptor {
        label: Some("water_snapshot_proj"),
        size: 16,
        usage: BufferUsages::UNIFORM | BufferUsages::COPY_DST,
        mapped_at_creation: false,
    });
    commands.insert_resource(WaterSnapshotPipelines {
        layout_1x,
        layout_ms,
        pipeline_1x,
        pipeline_ms,
        sampler,
        proj_buf,
    });
}

#[derive(Default)]
struct WaterSnapshotNode;

impl ViewNode for WaterSnapshotNode {
    type ViewQuery = (
        &'static ExtractedView,
        &'static ViewTarget,
        &'static ViewDepthTexture,
        &'static WaterSnapshotView,
    );

    fn run<'w>(
        &self,
        _graph: &mut RenderGraphContext,
        render_context: &mut RenderContext<'w>,
        (extracted_view, view_target, depth, _marker): QueryItem<'w, '_, Self::ViewQuery>,
        world: &'w World,
    ) -> Result<(), NodeRunError> {
        // 倒影关闭时直接跳过，零开销。
        if !world
            .get_resource::<VisualEnhancement>()
            .is_some_and(|e| e.water_reflection > 0.001)
        {
            return Ok(());
        }
        // 当前视锥内无水面时也直接跳过，不在陆地/洞穴浪费带宽。
        let has_water = world
            .get_resource::<ViewSortedRenderPhases<Transparent3d>>()
            .and_then(|p| p.get(&extracted_view.retained_view_entity))
            .is_some_and(|p| water_split_index(&p.items).is_some());
        if !has_water {
            return Ok(());
        }
        // 深度纹理权限变更首帧可能尚未重建，安全跳过（快照保持全 0 供着色器无缝回退）。
        if !depth.texture.usage().contains(TextureUsages::TEXTURE_BINDING) {
            return Ok(());
        }
        let Some(snap_res) = world.get_resource::<WaterSnapshotImage>() else {
            return Ok(());
        };
        let gpu_images = world.resource::<RenderAssets<GpuImage>>();
        let Some(snap_gpu) = gpu_images.get(snap_res.handle.id()) else {
            return Ok(());
        };
        if snap_gpu.size.width <= 1 || snap_gpu.size.height <= 1 {
            return Ok(());
        }
        let Some(pipelines) = world.get_resource::<WaterSnapshotPipelines>() else {
            return Ok(());
        };
        let pipeline_cache = world.resource::<PipelineCache>();
        let multisampled = depth.texture.sample_count() > 1;
        let (pipe_id, layout_desc) = if multisampled {
            (pipelines.pipeline_ms, &pipelines.layout_ms)
        } else {
            (pipelines.pipeline_1x, &pipelines.layout_1x)
        };
        let Some(pipeline) = pipeline_cache.get_render_pipeline(pipe_id) else {
            return Ok(());
        };

        let proj: [f32; 4] = [
            extracted_view.clip_from_view.z_axis.z,
            extracted_view.clip_from_view.w_axis.z,
            0.0,
            0.0,
        ];
        world
            .resource::<RenderQueue>()
            .write_buffer(&pipelines.proj_buf, 0, bytemuck::cast_slice(&proj));

        let layout = pipeline_cache.get_bind_group_layout(layout_desc);
        let bind = render_context.render_device().create_bind_group(
            "water_scene_snapshot_bg",
            &layout,
            &BindGroupEntries::sequential((
                view_target.main_texture_view(),
                &pipelines.sampler,
                depth.view(),
                pipelines.proj_buf.as_entire_binding(),
            )),
        );

        let diagnostics = render_context.diagnostic_recorder();
        let mut pass = render_context
            .command_encoder()
            .begin_render_pass(&RenderPassDescriptor {
                label: Some("water_scene_snapshot"),
                color_attachments: &[Some(RenderPassColorAttachment {
                    view: &snap_gpu.texture_view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: Operations::default(),
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
            });
        let span = diagnostics.pass_span(&mut pass, "water_scene_snapshot");
        pass.set_pipeline(pipeline);
        pass.set_bind_group(0, &bind, &[]);
        pass.draw(0..3, 0..1);
        span.end(&mut pass);
        Ok(())
    }
}

pub(super) fn register(app: &mut App) {
    app.add_plugins((
        ExtractResourcePlugin::<WaterSnapshotImage>::default(),
        ExtractComponentPlugin::<WaterSnapshotView>::default(),
    ))
    .add_systems(
        Startup,
        init_water_snapshot.before(super::surface::setup_liquid),
    )
    .add_systems(
        PostUpdate,
        sync_water_snapshot.in_set(crate::schedule::WorldWork::Render),
    );
    let Some(render_app) = app.get_sub_app_mut(RenderApp) else {
        return;
    };
    render_app
        .add_systems(RenderStartup, init_snapshot_pipelines)
        .add_render_graph_node::<ViewNodeRunner<WaterSnapshotNode>>(Core3d, WaterSnapshotLabel)
        .add_render_graph_edges(
            Core3d,
            (
                Node3d::MainOpaquePass,
                WaterSnapshotLabel,
                Node3d::MainTransparentPass,
            ),
        );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn water_split_band_matches_sky_order_rungs() {
        assert!(crate::sky_order::FAR_SIDE_BIAS < WATER_SPLIT_CUTOFF);
        assert!(
            crate::sky_order::WATER_BIAS + crate::sky_order::WORLD_VIEW_Z_FLOOR
                > WATER_SPLIT_CUTOFF
        );
        assert!(crate::sky_order::WATER_BIAS < WATER_BAND_END);
        assert!(
            crate::sky_order::FOAM_BIAS + crate::sky_order::WORLD_VIEW_Z_FLOOR > WATER_BAND_END
        );
    }
}
