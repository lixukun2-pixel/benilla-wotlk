//! Procedural 2D overlay touch HUD rendered on its own `Camera2d` (order 3, `RenderLayers::from_layers(&[120])`).
//!
//! Draws strictly above `PlayerUiCamera` (order 1) and the dev egui camera (order 2) using
//! premultiplied alpha compositing so WoW's gamma-decoded UI and 3D world are untouched.

use std::collections::HashMap;

use anilla_core::{ButtonTone, ClientSnapshot, HudButtonId, HudMode, Point};
use benilla_app::MobileClientState;
use bevy::camera::visibility::RenderLayers;
use bevy::camera::{CameraOutputMode, MsaaWriteback};
use bevy::prelude::*;
use bevy::render::render_resource::BlendState;
use bevy::render::view::Msaa;
use bevy::window::PrimaryWindow;

use crate::hud_art;
use crate::touch::{touch_enabled, TouchBridge};

/// Disjoint render layer dedicated to the mobile touch HUD overlay (well past UI model frames).
const HUD_RENDER_LAYER: usize = 120;
/// Above world (0), player UI (1), and dev egui overlay (2).
const HUD_CAMERA_ORDER: isize = 3;

pub(crate) struct TouchHudPlugin;

impl Plugin for TouchHudPlugin {
    fn build(&self, app: &mut App) {
        if !touch_enabled() {
            return;
        }
        app.add_systems(Startup, spawn_hud)
            .add_systems(Update, sync_hud_visuals);
    }
}

#[derive(Component)]
struct HudOverlayCamera;

#[derive(Component)]
struct HudButtonVisual(HudButtonId);

#[derive(Component)]
struct StickRingVisual;

#[derive(Component)]
struct StickKnobVisual;

fn default_tone(id: HudButtonId) -> ButtonTone {
    match id {
        HudButtonId::Jump
        | HudButtonId::Action1
        | HudButtonId::Action2
        | HudButtonId::Action3
        | HudButtonId::Action4
        | HudButtonId::Menu
        | HudButtonId::RadialBag
        | HudButtonId::RadialQuest => ButtonTone::Gold,
        HudButtonId::Interact
        | HudButtonId::Target
        | HudButtonId::RadialChar
        | HudButtonId::RadialSpell
        | HudButtonId::RadialTalent
        | HudButtonId::RadialLfg => ButtonTone::Steel,
        HudButtonId::AutoRun | HudButtonId::RadialMap => ButtonTone::Emerald,
        HudButtonId::VehicleExit | HudButtonId::RadialEsc => ButtonTone::Crimson,
        HudButtonId::Keyboard | HudButtonId::HudToggle => ButtonTone::Slate,
    }
}

fn spawn_hud(mut commands: Commands, mut images: ResMut<Assets<Image>>) {
    // Use dynamic `from_layers` (not const `RenderLayers::layer`) because layer 120 exceeds
    // Bevy's inline 64-layer const storage bound while staying well clear of benilla's 0..=62.
    let layer = RenderLayers::from_layers(&[HUD_RENDER_LAYER]);

    // Match `debug_panel::spawn_egui_camera`: `Msaa::Off` to share the 2D target depth texture
    // cleanly, transparent clear, and premultiplied blit over the decoded swapchain.
    commands.spawn((
        Name::new("anilla touch-HUD camera"),
        HudOverlayCamera,
        Camera2d,
        Msaa::Off,
        layer.clone(),
        Camera {
            order: HUD_CAMERA_ORDER,
            output_mode: CameraOutputMode::Write {
                blend_state: Some(BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                clear_color: ClearColorConfig::None,
            },
            clear_color: ClearColorConfig::Custom(Color::NONE),
            msaa_writeback: MsaaWriteback::Off,
            ..default()
        },
    ));

    // Pre-spawn one reusable Sprite per HUD button so runtime frames do zero allocations.
    for id in HudButtonId::ALL {
        let tex = images.add(hud_art::make_button_image(id.label(), default_tone(id)));
        commands.spawn((
            HudButtonVisual(id),
            Sprite {
                image: tex,
                custom_size: Some(Vec2::splat(64.0)),
                color: Color::WHITE,
                ..default()
            },
            Transform::from_xyz(0.0, 0.0, if id.is_radial() { 20.0 } else { 10.0 }),
            Visibility::Hidden,
            layer.clone(),
        ));
    }

    // Floating virtual joystick ring + thumb knob.
    let ring_tex = images.add(hud_art::make_stick_ring_image());
    commands.spawn((
        StickRingVisual,
        Sprite {
            image: ring_tex,
            custom_size: Some(Vec2::splat(152.0)),
            color: Color::WHITE,
            ..default()
        },
        Transform::from_xyz(0.0, 0.0, 5.0),
        Visibility::Hidden,
        layer.clone(),
    ));

    let knob_tex = images.add(hud_art::make_stick_knob_image());
    commands.spawn((
        StickKnobVisual,
        Sprite {
            image: knob_tex,
            custom_size: Some(Vec2::splat(64.0)),
            color: Color::WHITE,
            ..default()
        },
        Transform::from_xyz(0.0, 0.0, 6.0),
        Visibility::Hidden,
        layer,
    ));
}

fn screen_to_cam2d(p: Point, win_w: f32, win_h: f32, z: f32) -> Vec3 {
    Vec3::new(p.x - win_w * 0.5, win_h * 0.5 - p.y, z)
}

fn sync_hud_visuals(
    bridge: Option<Res<TouchBridge>>,
    mobile: Option<Res<MobileClientState>>,
    windows: Query<&Window, With<PrimaryWindow>>,
    mut cam_q: Query<&mut Camera, With<HudOverlayCamera>>,
    mut btn_q: Query<
        (&HudButtonVisual, &mut Transform, &mut Sprite, &mut Visibility),
        (Without<StickRingVisual>, Without<StickKnobVisual>),
    >,
    mut ring_q: Query<
        (&mut Transform, &mut Sprite, &mut Visibility),
        (With<StickRingVisual>, Without<StickKnobVisual>, Without<HudButtonVisual>),
    >,
    mut knob_q: Query<
        (&mut Transform, &mut Sprite, &mut Visibility),
        (With<StickKnobVisual>, Without<StickRingVisual>, Without<HudButtonVisual>),
    >,
) {
    let (Some(bridge), Ok(win)) = (bridge, windows.single()) else {
        return;
    };
    let w = win.width();
    let h = win.height();
    if w <= 1.0 || h <= 1.0 {
        return;
    }

    let m = mobile.as_deref().copied().unwrap_or_default();
    let snap = ClientSnapshot {
        in_world: m.in_world,
        loading: m.loading,
        typing: m.typing,
        over_ui: m.over_ui,
        autorun: m.autorun,
        in_vehicle: m.in_vehicle,
    };

    let mode = bridge.router.hud_mode(snap);
    let specs = bridge.router.layout(w, h, snap);
    let spec_map: HashMap<HudButtonId, anilla_core::ButtonSpec> =
        specs.into_iter().map(|s| (s.id, s)).collect();
    let pressed = bridge.router.pressed_buttons();
    let stick = bridge.router.stick_visual();

    let mut any_visible = false;

    for (btn, mut tf, mut sprite, mut vis) in &mut btn_q {
        if let Some(spec) = spec_map.get(&btn.0) {
            any_visible = true;
            *vis = Visibility::Visible;
            let is_pressed = pressed.contains(&btn.0);
            let is_lit = (btn.0 == HudButtonId::AutoRun && m.autorun)
                || (btn.0 == HudButtonId::Menu && mode == HudMode::RadialOpen)
                || (btn.0 == HudButtonId::Keyboard && m.typing);

            let scale = if is_pressed { 0.90 } else { 1.0 };
            let diam = spec.radius * 2.0 * scale;
            sprite.custom_size = Some(Vec2::splat(diam));
            sprite.color = if is_pressed {
                Color::srgba(1.25, 1.25, 1.25, 1.0)
            } else if is_lit {
                Color::srgba(1.18, 1.12, 0.85, 0.98)
            } else {
                Color::srgba(1.0, 1.0, 1.0, 0.84)
            };
            let z = if btn.0.is_radial() { 20.0 } else { 10.0 };
            tf.translation = screen_to_cam2d(spec.center, w, h, z);
        } else if *vis != Visibility::Hidden {
            *vis = Visibility::Hidden;
        }
    }

    if stick.active {
        any_visible = true;
        if let Ok((mut tf, mut sprite, mut vis)) = ring_q.single_mut() {
            *vis = Visibility::Visible;
            sprite.custom_size = Some(Vec2::splat(stick.radius * 2.0));
            tf.translation = screen_to_cam2d(stick.origin, w, h, 5.0);
        }
        if let Ok((mut tf, mut sprite, mut vis)) = knob_q.single_mut() {
            *vis = Visibility::Visible;
            sprite.custom_size = Some(Vec2::splat(stick.radius * 0.82));
            tf.translation = screen_to_cam2d(stick.knob, w, h, 6.0);
        }
    } else {
        if let Ok((_, _, mut vis)) = ring_q.single_mut() {
            if *vis != Visibility::Hidden {
                *vis = Visibility::Hidden;
            }
        }
        if let Ok((_, _, mut vis)) = knob_q.single_mut() {
            if *vis != Visibility::Hidden {
                *vis = Visibility::Hidden;
            }
        }
    }

    // Sleep the overlay camera when nothing is visible so hidden state costs zero GPU work.
    if let Ok(mut cam) = cam_q.single_mut() {
        if cam.is_active != any_visible {
            cam.is_active = any_visible;
        }
    }
}
