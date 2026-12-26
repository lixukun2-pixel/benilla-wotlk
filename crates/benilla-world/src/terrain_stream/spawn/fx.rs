//! A placed model's point lights, particle emitters and ribbon trails, baked at its placement.

use benilla_assets::coords::wow_to_bevy;
use benilla_assets::{ModelEmitter, ModelLight, ModelSubmesh};
use benilla_formats::WmoLight;
use bevy::prelude::*;

use crate::lighting::{WindowSpillLight, WorldPointLight};
use crate::particles;

/// Unit intensity in the `PointLight` convention, which the packer's `/(4π)` undoes to exactly
/// `diffuse_color × diffuse_intensity`; `wow_model.wgsl` applies the falloff `1/(0.7d + 0.03d²)`.
const POINT_LIGHT_INTENSITY: f32 = 4.0 * std::f32::consts::PI;
/// The ≤3-nearest selection radius (yd) around the lit unit's anchor, not a cutoff (a GL light has
/// none; att(48 yd) ≈ 0.01), wide enough to reach a hall's fixtures ~20 yd from its centre.
const POINT_LIGHT_RANGE: f32 = 48.0;

/// The [`WorldPointLight`] for an authored M2 or WMO MOLT light, `color` its linear RGB. As in the
/// reference it lights terrain, M2s and WMO walls, each taking its unit's ≤3 nearest, diffuse only.
pub fn point_light(color: [f32; 3], intensity_scale: f32) -> WorldPointLight {
    WorldPointLight {
        color,
        intensity: POINT_LIGHT_INTENSITY * intensity_scale.max(0.0),
        range: POINT_LIGHT_RANGE,
    }
}

fn spawn_point_light(
    commands: &mut Commands,
    world: Vec3,
    color: [f32; 3],
    intensity_scale: f32,
    // The light's rooms inside a building, `None` outdoors: a torch prop in a culled room is not
    // in the reference's scene that frame, so it lights nothing.
    room: Option<crate::wmo_portal::WmoGroupVis>,
    out: &mut Vec<Entity>,
) {
    let mut e = commands.spawn((
        point_light(color, intensity_scale),
        Transform::from_translation(world),
    ));
    if let Some(room) = room {
        e.insert(crate::lighting::LightRooms(room));
    }
    out.push(e.id());
}

/// Spawns a light for each casting M2 point light (`type == 1`) at its rest position, since a
/// placed prop never animates its light bone; `room` comes off the placement's [`emitter_fade`].
pub(super) fn spawn_lights_for(
    commands: &mut Commands,
    lights: &[ModelLight],
    transform: Transform,
    room: Option<&crate::wmo_portal::WmoGroupVis>,
    out: &mut Vec<Entity>,
) {
    for l in lights.iter().map(|l| &l.def) {
        if !l.casts() {
            continue; // directional lights feed the ambient; a static `0` visibility key is dark
        }
        let world = transform.transform_point(wow_to_bevy(l.position));
        spawn_point_light(
            commands,
            world,
            l.diffuse_color,
            l.diffuse_intensity,
            room.cloned(),
            out,
        );
    }
}

/// Spawns a light for each omni MOLT light (`type == 0`) under the M2 falloff, which the disk
/// `attenStart`/`attenEnd` do not shape. A light belongs to the rooms whose MOLR names it; one that
/// no group names is ungated.
pub(super) fn spawn_wmo_lights_for(
    commands: &mut Commands,
    lights: &[WmoLight],
    group_light_refs: &[Vec<u16>],
    instance: Option<Entity>,
    transform: Transform,
    out: &mut Vec<Entity>,
) {
    for (i, l) in lights.iter().enumerate() {
        if !l.is_omni() {
            continue; // spot/directional/ambient MOLT types are not point sources
        }
        let i = i as u16;
        let groups: std::sync::Arc<[u16]> = group_light_refs
            .iter()
            .enumerate()
            .filter(|(_, refs)| refs.contains(&i))
            .map(|(g, _)| g as u16)
            .collect();
        let world = transform.transform_point(wow_to_bevy(l.position));
        spawn_point_light(
            commands,
            world,
            l.color,
            l.intensity,
            instance
                .filter(|_| !groups.is_empty())
                .map(|instance| crate::wmo_portal::WmoGroupVis { instance, groups }),
            out,
        );
    }
}

/// 单个 WMO 建筑最多生成的窗外暖光外溢灯数量上限（按窗户面积降序挑选，避免主城爆灯）。
const MAX_WINDOW_SPILL_PER_WMO: usize = 12;
/// 室外窗户簇合并半径（码）：相邻紧挨的窗格自动合并为一盏柔和窗外暖光。
const WINDOW_CLUSTER_RADIUS: f32 = 4.8;
/// 窗外暖光沿窗面法线向室外推出的距离（码），略远离窗棂以柔和漫射墙面与门前路面，避免死白光斑。
const WINDOW_SPILL_OUTSET: f32 = 1.45;
/// 窗外暖光有效照明半径（码），柔和扩散、自然衰减不抢火把主次。
const WINDOW_SPILL_RANGE: f32 = 16.5;

#[derive(Clone, Debug)]
struct WindowCluster {
    pos_sum: Vec3,
    normal_sum: Vec3,
    color_sum: Vec3,
    weight_sum: f32,
}

/// 窗外暖光聚类所需的最小子网格几何视图（解耦测试与完整资产结构）。
struct WindowSubmeshView<'a> {
    interior: bool,
    sidn: Option<[u8; 3]>,
    positions: &'a [[f32; 3]],
    normals: &'a [[f32; 3]],
    indices: &'a [u32],
}

/// 从室外 WMO `SIDN` 窗户子网格中聚类提取窗外暖光坐标、线性色与光强。
/// 纯函数，零 ECS 依赖，供生成阶段调用与单元测试验证。
fn extract_wmo_window_spill_lights<'a>(
    submeshes: impl IntoIterator<Item = WindowSubmeshView<'a>>,
    transform: Transform,
) -> Vec<(Vec3, [f32; 3], f32)> {
    let mut clusters: Vec<WindowCluster> = Vec::new();
    let cluster_r2 = WINDOW_CLUSTER_RADIUS * WINDOW_CLUSTER_RADIUS;

    for sub in submeshes {
        // 仅提取室外建筑立面且带有显著 `MOMT SIDN` 夜间自发光的窗户表面。
        if sub.interior {
            continue;
        }
        let Some(sidn) = sub.sidn else {
            continue;
        };
        let sidn_sum = u32::from(sidn[0]) + u32::from(sidn[1]) + u32::from(sidn[2]);
        if sidn_sum < 24 {
            continue;
        }
        if sub.positions.is_empty() {
            continue;
        }
        let has_normals = sub.normals.len() == sub.positions.len();
        let col_vec = Vec3::new(
            f32::from(sidn[0]) / 255.0,
            f32::from(sidn[1]) / 255.0,
            f32::from(sidn[2]) / 255.0,
        );

        // 遍历窗户三角形（或回退到顶点数）：按面积加权统计每扇窗群的质心与外法线。
        let mut add_sample = |world_pos: Vec3, world_n: Vec3, area: f32| {
            let w = area.max(0.02);
            for c in &mut clusters {
                let center = c.pos_sum / c.weight_sum;
                if center.distance_squared(world_pos) <= cluster_r2 {
                    // 仅当朝向大致同侧（点积 > 0.25）或法线未知时合并，避免把转角两面墙合进墙里。
                    let cn = c.normal_sum.normalize_or_zero();
                    if cn == Vec3::ZERO || world_n == Vec3::ZERO || cn.dot(world_n) > 0.25 {
                        c.pos_sum += world_pos * w;
                        c.normal_sum += world_n * w;
                        c.color_sum += col_vec * w;
                        c.weight_sum += w;
                        return;
                    }
                }
            }
            if clusters.len() < 64 {
                clusters.push(WindowCluster {
                    pos_sum: world_pos * w,
                    normal_sum: world_n * w,
                    color_sum: col_vec * w,
                    weight_sum: w,
                });
            }
        };

        if sub.indices.len() >= 3 {
            for tri in sub.indices.as_chunks::<3>().0 {
                let (i0, i1, i2) = (tri[0] as usize, tri[1] as usize, tri[2] as usize);
                if i0 >= sub.positions.len()
                    || i1 >= sub.positions.len()
                    || i2 >= sub.positions.len()
                {
                    continue;
                }
                let p0 = transform.transform_point(wow_to_bevy(sub.positions[i0]));
                let p1 = transform.transform_point(wow_to_bevy(sub.positions[i1]));
                let p2 = transform.transform_point(wow_to_bevy(sub.positions[i2]));
                let cross = (p1 - p0).cross(p2 - p0);
                let area = cross.length() * 0.5;
                if area < 1e-4 {
                    continue;
                }
                let center = (p0 + p1 + p2) * (1.0 / 3.0);
                let n = if has_normals {
                    let n_avg = wow_to_bevy(sub.normals[i0])
                        + wow_to_bevy(sub.normals[i1])
                        + wow_to_bevy(sub.normals[i2]);
                    (transform.rotation * n_avg).normalize_or_zero()
                } else {
                    cross.normalize_or_zero()
                };
                add_sample(center, n, area);
            }
        } else {
            for (vi, p) in sub.positions.iter().enumerate() {
                let wp = transform.transform_point(wow_to_bevy(*p));
                let wn = if has_normals {
                    (transform.rotation * wow_to_bevy(sub.normals[vi])).normalize_or_zero()
                } else {
                    Vec3::ZERO
                };
                add_sample(wp, wn, 0.25);
            }
        }
    }

    // 过滤微小噪点并按窗户总面积降序保留最具视觉代表性的窗群。
    clusters.retain(|c| c.weight_sum >= 0.15);
    clusters.sort_by(|a, b| b.weight_sum.total_cmp(&a.weight_sum));
    clusters.truncate(MAX_WINDOW_SPILL_PER_WMO);

    clusters
        .into_iter()
        .map(|c| {
            let center = c.pos_sum / c.weight_sum;
            let mut n = c.normal_sum.normalize_or_zero();
            if n.length_squared() < 0.01 {
                n = Vec3::Y * 0.5;
            }
            // 沿窗面外法线推出并略微偏向窗台下方，让暖光同时铺洒在门廊与窗前地面。
            let pos = center + n * WINDOW_SPILL_OUTSET;
            let raw_col = c.color_sum / c.weight_sum;
            let max_c = raw_col.max_element().max(0.05);
            // 保留原版建筑色相（暴风城暖黄/幽暗城幽绿/达拉然紫金），微偏柔和暖琥珀以消除生硬白光感。
            let norm_col = (raw_col / max_c).lerp(Vec3::new(1.0, 0.74, 0.38), 0.26);
            // 大窗户略明亮，小阁楼窗更柔和；整体控制克制，配合片元柔和面光衰减呈现温润烛火晕染。
            let size_gain = (0.64 + 0.32 * (c.weight_sum / 6.0).clamp(0.0, 1.0)).clamp(0.64, 0.96);
            (pos, norm_col.to_array(), size_gain * 0.62)
        })
        .collect()
}

/// 为 WMO 室外 `SIDN` 窗户簇生成夜间自动点亮的窗外暖光（挂载 [`WindowSpillLight`]，
/// 随 WMO 卸载一同销毁；原版模式与白天在 `global_light` 中零开销直接跳过）。
pub(super) fn spawn_wmo_window_lights_for(
    commands: &mut Commands,
    submeshes: &[ModelSubmesh],
    transform: Transform,
    out: &mut Vec<Entity>,
) {
    let views = submeshes.iter().map(|s| WindowSubmeshView {
        interior: s.interior,
        sidn: s.sidn,
        positions: &s.geometry.positions,
        normals: &s.geometry.normals,
        indices: &s.geometry.indices,
    });
    for (world, color, intensity_scale) in extract_wmo_window_spill_lights(views, transform) {
        let e = commands.spawn((
            WorldPointLight {
                color,
                intensity: POINT_LIGHT_INTENSITY * intensity_scale,
                range: WINDOW_SPILL_RANGE,
            },
            Transform::from_translation(world),
            WindowSpillLight,
        ));
        out.push(e.id());
    }
}

/// A placed model's one draw-set gate, shared by its mesh, emitters, ribbons, lights and anim host.
/// `fade` is `(radius, size, model-space centre)`; `None` or empty `groups` means no room gate.
pub(super) fn emitter_fade(
    transform: Transform,
    fade: (f32, f32, Vec3),
    instance: Option<Entity>,
    groups: Option<&std::sync::Arc<[u16]>>,
) -> particles::EmitterFade {
    let room = instance.zip(groups.filter(|g| !g.is_empty()));
    particles::EmitterFade {
        instance,
        room: room.map(|(instance, groups)| crate::wmo_portal::WmoGroupVis {
            instance,
            groups: groups.clone(),
        }),
        size: fade.1,
        ..particles::EmitterFade::sphere(fade.0, transform.transform_point(fade.2))
    }
}

/// Spawns a model's emitters into `out`. With an anim `host` each rides its bone's anchor, which
/// holds a bone that never animates at its rest pivot, so riding is exact for every emitter.
pub(super) fn spawn_emitters_for(
    commands: &mut Commands,
    emitters: &[ModelEmitter],
    transform: Transform,
    host: Option<&super::assemble::PlacementHost>,
    fade: &particles::EmitterFade,
    out: &mut Vec<Entity>,
) {
    let arm = host.and_then(|h| h.arm);
    for em in emitters {
        let owner = host
            .and_then(|h| h.anchor(em.def.bone))
            .map(|a| (a, em.bone_pivot));
        if let Some(e) = particles::spawn_emitter(
            commands,
            em,
            transform,
            particles::EmitterFrames {
                owner,
                anchor: None, // anchor at the placement: an animated bone never drags the cloud
                // An animated doodad's rig goes only when its placement unloads, the model's end,
                // so the pool is freed rather than left draining at the old spot.
                on_owner_loss: particles::OwnerLoss::Free,
                ..default()
            },
            // A placed doodad re-rolls its variation every play window, so its emitters read the
            // slot and clip time off the host's live player, as the reference's animate kernel does
            // for every model.
            match arm {
                Some(root) => particles::EmitClock::Host(root),
                None => particles::EmitClock::Pinned,
            },
        ) {
            commands.entity(e).insert(fade.clone());
            out.push(e);
        }
    }
}

/// Spawns a model's ribbon trails, each riding its host bone's anchor or, on a static placement,
/// `fallback_owner`; a trail despawns with its owner, so none joins a despawn list.
pub(super) fn spawn_ribbons_for(
    commands: &mut Commands,
    ribbons: &[benilla_assets::ModelRibbon],
    transform: Transform,
    host: Option<&super::assemble::PlacementHost>,
    fallback_owner: Option<Entity>,
    // The emitters' gate, carried because a joint or submesh owner states no fade sphere or rooms.
    fade: &particles::EmitterFade,
) {
    let arm = host.and_then(|h| h.arm);
    for rb in ribbons {
        let (owner, use_pivot) = match host.and_then(|h| h.anchor(rb.def.bone)) {
            Some(a) => (a, true),
            None => match fallback_owner {
                Some(e) => (e, false),
                None => continue, // nothing to ride (an entity-less placement)
            },
        };
        // The `+0xc0` enable gate reads the live sequence, as the emitters do; an unanimated
        // placement has no clock and rests in `Stand`.
        crate::ribbons::spawn_ribbon(
            commands,
            rb,
            owner,
            use_pivot,
            transform.scale.max_element(),
            arm.map_or(
                crate::ribbons::RibbonSeq::Fixed(0),
                crate::ribbons::RibbonSeq::Host,
            ),
            // No model-alpha source: a placed prop / effect instance is always drawn.
            None,
            Some(fade.clone()),
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn window_spill_clusters_exterior_sidn_and_skips_interior() {
        // 两扇相邻室外窗户（距 < 4.8 yd，同法线）应合并为 1 盏；远端窗独立成第 2 盏；室内窗跳过。
        let quad = |x: f32| {
            [
                [x, 0.0, 2.0],
                [x + 1.5, 0.0, 2.0],
                [x + 1.5, 0.0, 4.0],
                [x, 0.0, 4.0],
            ]
        };
        let q0 = quad(0.0);
        let q1 = quad(2.0);
        let q2 = quad(14.0);
        let q3 = quad(8.0);
        let n_out = [[0.0, -1.0, 0.0]; 4];
        let idx = [0u32, 1, 2, 0, 2, 3];
        let views = [
            WindowSubmeshView {
                interior: false,
                sidn: Some([255, 200, 100]),
                positions: &q0,
                normals: &n_out,
                indices: &idx,
            },
            WindowSubmeshView {
                interior: false,
                sidn: Some([255, 200, 100]),
                positions: &q1,
                normals: &n_out,
                indices: &idx,
            },
            WindowSubmeshView {
                interior: false,
                sidn: Some([120, 255, 160]),
                positions: &q2,
                normals: &n_out,
                indices: &idx,
            },
            WindowSubmeshView {
                interior: true,
                sidn: Some([255, 200, 100]),
                positions: &q0,
                normals: &n_out,
                indices: &idx,
            },
            WindowSubmeshView {
                interior: false,
                sidn: None,
                positions: &q3,
                normals: &n_out,
                indices: &idx,
            },
        ];
        let out = extract_wmo_window_spill_lights(views, Transform::IDENTITY);
        assert_eq!(out.len(), 2, "two exterior clusters expected, got {out:?}");
        // 第一簇面积更大（2 扇合并），排在前面，且被沿外法线推出 1.15 yd（wow -Y => bevy +X）。
        assert!(
            (out[0].0.x - WINDOW_SPILL_OUTSET).abs() < 0.05,
            "pushed outward along normal: {:?}",
            out[0].0
        );
        assert!(out[0].1[0] > out[0].1[2], "warm gold hue preserved");
        assert!(out[1].1[1] > out[1].1[0], "green hue preserved");
    }
}
