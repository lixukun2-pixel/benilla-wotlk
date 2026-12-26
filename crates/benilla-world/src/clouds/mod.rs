//! The procedural sky clouds: as in the reference, one coverage field feeds both the glare's cloud
//! occlusion and the visible dome, so the cloud over the sun is the cloud that dims it.
//!
//! Capture mode freezes the field's clock and rebuilds only when the density changes, so captures
//! stay byte-identical whatever the frame timing.

use bevy::pbr::MaterialPlugin;
use bevy::prelude::*;

use crate::lighting::{StormVisualState, VisualEnhancement, WowLighting};
use crate::weather::WeatherState;
use benilla_assets::AssetSet;

mod kernel;
mod layer;

pub use layer::CloudMaterial;
mod tables;

pub use kernel::{occ1_moon, occ1_sun};

/// The live cloud coverage field.
#[derive(Resource)]
pub struct CloudCoverage {
    kernel: kernel::CloudKernel,
    /// Whether the init rebuild ran; the bands scroll after it.
    primed: bool,
    frozen: bool,
    last_density: f32,
    last_frame: Option<kernel::CloudFrame>,
}

impl Default for CloudCoverage {
    fn default() -> Self {
        CloudCoverage {
            kernel: kernel::CloudKernel::default(),
            primed: false,
            frozen: std::env::var_os("WOW_CAPTURE").is_some(),
            last_density: 0.0,
            last_frame: None,
        }
    }
}

impl CloudCoverage {
    /// Coverage in [0, 1] toward camera-relative `d` (Bevy frame, +Y up).
    pub fn coverage(&self, d: Vec3) -> f32 {
        self.kernel.coverage(d)
    }
}

pub struct CloudsPlugin;

impl Plugin for CloudsPlugin {
    fn build(&self, app: &mut App) {
        app.add_plugins(MaterialPlugin::<layer::CloudMaterial>::default())
            .init_resource::<CloudCoverage>()
            .add_systems(Startup, layer::setup_cloud_layer.after(AssetSet::Open))
            .add_systems(
                Update,
                (
                    // Off the last render's viewer liquid, as day and night reads it (`0x780620`),
                    // and after the lighting resolve, so a surfacing rebuild takes the air's
                    // density and palette rather than the water's.
                    tick_clouds
                        .before(crate::liquid::SubmersionVerdict)
                        .in_set(crate::lighting::LightingConsumeSet),
                    // After the skybox resolve, off the last render's viewer liquid, so the dome
                    // hides in the same frame as the rest of the sky.
                    layer::apply_cloud_visibility
                        .after(crate::skybox::SkyboxResolve)
                        .before(crate::liquid::SubmersionVerdict)
                        // Day and night (`0x7816f0` at `0x783394`): the sky's parts, shown off its resolve.
                        .in_set(crate::lighting::LightingConsumeSet),
                ),
            )
            // Camera-anchored after transform propagation, like the sky dome.
            .add_systems(
                PostUpdate,
                layer::follow_cloud_dome.in_set(crate::schedule::SkyDraw::Clouds),
            );
    }
}

/// Advances the coverage field (a full rebuild first, then the 10 Hz band scroll) and re-uploads
/// its texels when they change, as the reference does per regen.
#[allow(clippy::too_many_arguments)]
fn tick_clouds(
    mut cov: ResMut<CloudCoverage>,
    light: Res<WowLighting>,
    enhance: Option<Res<VisualEnhancement>>,
    storm: Option<Res<StormVisualState>>,
    weather: Option<Res<WeatherState>>,
    time: Res<Time>,
    clock: Option<Res<layer::CloudLayer>>,
    mut images: ResMut<Assets<Image>>,
    mut materials: ResMut<Assets<layer::CloudMaterial>>,
    underwater: Res<crate::liquid::Underwater>,
    mut was_submerged: Local<bool>,
) {
    // Surfacing forces a full rebuild: the reference's wet→dry edge calls the cloud regen with 1,
    // which selects the full rebuild; a band scroll would bring the clouds back over 0.4 s. Going
    // under needs nothing, since the sky pass is skipped while submerged.
    let submerged = underwater.0.any();
    let surfaced = *was_submerged && !submerged;
    *was_submerged = submerged;
    let density = light.cloud_density;
    let frame = kernel::CloudFrame {
        sun: light.cloud_colors[0],
        slope: light.cloud_colors[1],
        gbase: light.cloud_colors[2],
        bcc: light.storm_bcc,
        glow_dir: light.cloud_glow_dir,
        glow_track: light.cloud_glow_track,
    };
    static CLOUD_DUMP: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    let cloud_dump = *CLOUD_DUMP.get_or_init(|| std::env::var_os("WOW_CLOUD_DUMP").is_some());
    if surfaced && cloud_dump {
        eprintln!("[cloud] surfaced -> full rebuild (C {density:.3})");
    }
    if cloud_dump && cov.last_frame != Some(frame) {
        eprintln!(
            "[cloud] C {density:.3} sun {:?} slope {:?} gbase {:?} bcc {:.2} glow_dir {:?} track {:.2}",
            frame.sun, frame.slope, frame.gbase, frame.bcc, frame.glow_dir, frame.glow_track
        );
    }
    let changed = if !cov.primed || surfaced || (cov.frozen && density != cov.last_density) {
        cov.primed = true;
        cov.last_density = density;
        cov.last_frame = Some(frame);
        cov.kernel.rebuild(density, &frame);
        true
    } else if cov.frozen {
        // Frozen clock: coverage stays put; recolor only when the color inputs move.
        if cov.last_frame != Some(frame) {
            cov.last_frame = Some(frame);
            cov.kernel.recolor(&frame);
            true
        } else {
            false
        }
    } else {
        cov.kernel.tick(time.delta_secs(), density, &frame)
    };

    let enh = enhance
        .as_deref()
        .map_or(VisualEnhancement::VANILLA, |e| e.sanitized());
    let storm_flash = if enh.is_vanilla() {
        0.0
    } else {
        storm.as_deref().map_or(0.0, |s| s.flash_intensity)
    };
    let flash_dir = storm.as_deref().map_or(Vec3::Y, |s| s.lightning_dir);
    let storm_boost = weather.as_deref().is_some_and(|w| w.thunderstorm_mode);
    let enh_active = enh.volumetric_clouds > 0.001 || storm_flash > 0.001;

    if let Some(layer) = clock.as_ref() {
        if changed {
            if let Some(image) = images.get_mut(&layer.image) {
                image
                    .data
                    .as_mut()
                    .expect("cpu-side cloud image")
                    .copy_from_slice(cov.kernel.rgba().as_flattened());
                // Touch the material: a modified Image gets a new GPU texture, and a stale bind
                // group keeps sampling the first upload.
                materials.get_mut(&layer.material);
            }
        }
        // 同步 GPU 立体云与雷暴云内爆闪参数；原版且无闪电时零写入。
        let (enh_params, cel_dir, cel_tint, cloud_sun, cloud_base, fog_color, fdir_v) =
            if enh_active {
                let sun_up = light.celestial_dir.y > 0.02;
                let dir = if sun_up {
                    light.celestial_dir.normalize_or(Vec3::Y)
                } else {
                    light.moon_dir_white.normalize_or(Vec3::Y)
                };
                let tint = if sun_up {
                    light.celestial_tint
                } else {
                    [0.62, 0.76, 0.96]
                };
                let nd = (enh.night_darken * light.sidn_night).clamp(0.0, 1.0);
                let nd_deep = nd * (0.65 + 0.35 * nd);
                let eff_cov = light
                    .cloud_density
                    .max(light.storm_bcc * 0.85)
                    .max(if storm_boost { 0.88 } else { 0.0 })
                    .clamp(0.0, 1.0);
                let anim_t = if cov.frozen {
                    0.0
                } else {
                    (time.elapsed_secs_f64() % 3600.0) as f32
                };
                let wind_mul = 1.0 + 1.4 * light.storm_bcc + if storm_boost { 0.6 } else { 0.0 };
                let fog_dim = 1.0 - 0.72 * nd_deep;
                (
                    Vec4::new(enh.volumetric_clouds, eff_cov, anim_t, light.storm_bcc),
                    Vec4::new(dir.x, dir.y, dir.z, if sun_up { 1.0 } else { 0.0 }),
                    Vec4::new(tint[0], tint[1], tint[2], nd),
                    Vec4::new(
                        light.cloud_colors[0][0],
                        light.cloud_colors[0][1],
                        light.cloud_colors[0][2],
                        storm_flash,
                    ),
                    Vec4::new(
                        light.cloud_colors[2][0],
                        light.cloud_colors[2][1],
                        light.cloud_colors[2][2],
                        wind_mul,
                    ),
                    Vec4::new(
                        light.fog_color[0] * fog_dim,
                        light.fog_color[1] * fog_dim,
                        light.fog_color[2] * fog_dim,
                        0.0,
                    ),
                    Vec4::new(flash_dir.x, flash_dir.y, flash_dir.z, 0.0),
                )
            } else {
                (
                    Vec4::ZERO,
                    Vec4::Y,
                    Vec4::ONE,
                    Vec4::ONE,
                    Vec4::ZERO,
                    Vec4::ZERO,
                    Vec4::Y,
                )
            };

        benilla_assets::write_gated(
            &mut materials,
            &layer.material,
            |m| {
                m.extension.enh_params != enh_params
                    || m.extension.cel_dir != cel_dir
                    || m.extension.cel_tint != cel_tint
                    || m.extension.cloud_sun != cloud_sun
                    || m.extension.cloud_base != cloud_base
                    || m.extension.fog_color != fog_color
                    || m.extension.flash_dir != fdir_v
            },
            |m| {
                m.extension.enh_params = enh_params;
                m.extension.cel_dir = cel_dir;
                m.extension.cel_tint = cel_tint;
                m.extension.cloud_sun = cloud_sun;
                m.extension.cloud_base = cloud_base;
                m.extension.fog_color = fog_color;
                m.extension.flash_dir = fdir_v;
            },
        );
    }
}
