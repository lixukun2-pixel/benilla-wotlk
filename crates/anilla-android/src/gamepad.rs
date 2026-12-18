//! 4-layer Bluetooth/USB gamepad bridge (powered by `anilla-core::GamepadMapper`).
//!
//! - Left stick: 8-direction WoW movement (`MOVEFORWARD` / `MOVEBACKWARD` / `STRAFELEFT` / `STRAFERIGHT`).
//! - Right stick: smooth camera + character steering (holds right mouse + emits `MouseMotion`).
//! - L2 / R2 triggers switch between 4 layers (Base / LT / RT / LT+RT) covering ActionButton 1..12,
//!   Jump, Interact, Tab-Target, AutoRun, Focus, 3.3.5a Vehicle Exit, LFG, Map, Bags, Quest, and Esc.
//! - Disable via `ANILLA_GAMEPAD=0` in `benilla-config/android-env.txt`.

use anilla_core::{GamepadMapper, PadAction, PadButton, PadSnapshot};
use benilla_app::{MobileClientState, SynthBindings};
use bevy::input::mouse::{MouseButtonInput, MouseMotion};
use bevy::input::ButtonState;
use bevy::prelude::*;
use bevy::window::{AppLifecycle, PrimaryWindow};

pub(crate) struct GamepadBridgePlugin;

impl Plugin for GamepadBridgePlugin {
    fn build(&self, app: &mut App) {
        if std::env::var("ANILLA_GAMEPAD").as_deref() == Ok("0") {
            info!("anilla-android: gamepad bridge disabled via ANILLA_GAMEPAD=0");
            return;
        }
        app.init_resource::<GamepadState>().add_systems(
            PreUpdate,
            drive_gamepad.before(bevy::input::InputSystems),
        );
    }
}

#[derive(Resource, Default)]
struct GamepadState {
    mapper: GamepadMapper,
    had_pad: bool,
    right_held: bool,
}

fn drive_gamepad(
    mut state: ResMut<GamepadState>,
    time: Res<Time<Real>>,
    mobile: Option<Res<MobileClientState>>,
    mut synth: Option<ResMut<SynthBindings>>,
    gamepads: Query<&Gamepad>,
    mut lifecycle: MessageReader<AppLifecycle>,
    windows: Query<Entity, With<PrimaryWindow>>,
    mut buttons: MessageWriter<MouseButtonInput>,
    mut motion: MessageWriter<MouseMotion>,
) {
    let Ok(window_entity) = windows.single() else {
        return;
    };

    let mut actions = Vec::new();
    let mut suspended = false;
    for ev in lifecycle.read() {
        if matches!(ev, AppLifecycle::WillSuspend | AppLifecycle::Suspended) {
            suspended = true;
        }
    }

    let in_world = mobile.is_some_and(|m| m.in_world && !m.loading && !m.typing);
    let pad = gamepads.iter().next();

    if suspended || !in_world || pad.is_none() {
        if state.had_pad || state.right_held {
            state.mapper.reset(&mut actions);
            state.had_pad = false;
            apply_actions(
                &actions,
                window_entity,
                &mut state.right_held,
                synth.as_deref_mut(),
                &mut buttons,
                &mut motion,
            );
        }
        return;
    }

    let pad = pad.unwrap();
    state.had_pad = true;

    let mut snap = PadSnapshot {
        left_x: pad.get(GamepadAxis::LeftStickX).unwrap_or(0.0),
        left_y: pad.get(GamepadAxis::LeftStickY).unwrap_or(0.0),
        right_x: pad.get(GamepadAxis::RightStickX).unwrap_or(0.0),
        right_y: pad.get(GamepadAxis::RightStickY).unwrap_or(0.0),
        left_trigger: pad.pressed(GamepadButton::LeftTrigger2)
            || pad.get(GamepadButton::LeftTrigger2).unwrap_or(0.0) >= 0.45,
        right_trigger: pad.pressed(GamepadButton::RightTrigger2)
            || pad.get(GamepadButton::RightTrigger2).unwrap_or(0.0) >= 0.45,
        pressed_mask: 0,
    };

    const MAP: [(GamepadButton, PadButton); 14] = [
        (GamepadButton::South, PadButton::South),
        (GamepadButton::East, PadButton::East),
        (GamepadButton::West, PadButton::West),
        (GamepadButton::North, PadButton::North),
        (GamepadButton::LeftTrigger, PadButton::LeftBumper),
        (GamepadButton::RightTrigger, PadButton::RightBumper),
        (GamepadButton::DPadUp, PadButton::DPadUp),
        (GamepadButton::DPadDown, PadButton::DPadDown),
        (GamepadButton::DPadLeft, PadButton::DPadLeft),
        (GamepadButton::DPadRight, PadButton::DPadRight),
        (GamepadButton::Start, PadButton::Start),
        (GamepadButton::Select, PadButton::Select),
        (GamepadButton::LeftThumb, PadButton::LeftThumb),
        (GamepadButton::RightThumb, PadButton::RightThumb),
    ];
    for (bevy_btn, core_btn) in MAP {
        if pad.pressed(bevy_btn) {
            snap.set_button(core_btn, true);
        }
    }

    state.mapper.update(snap, time.delta_secs(), &mut actions);
    apply_actions(
        &actions,
        window_entity,
        &mut state.right_held,
        synth.as_deref_mut(),
        &mut buttons,
        &mut motion,
    );
}

fn apply_actions(
    actions: &[PadAction],
    window: Entity,
    right_held: &mut bool,
    mut synth: Option<&mut SynthBindings>,
    buttons: &mut MessageWriter<MouseButtonInput>,
    motion: &mut MessageWriter<MouseMotion>,
) {
    for &act in actions {
        match act {
            PadAction::SynthPress(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.press(cmd);
                }
            }
            PadAction::SynthRelease(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.release(cmd);
                }
            }
            PadAction::SynthTap(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.tap(cmd);
                }
            }
            PadAction::CameraOrbit { dx, dy } => {
                if !*right_held {
                    *right_held = true;
                    buttons.write(MouseButtonInput {
                        button: MouseButton::Right,
                        state: ButtonState::Pressed,
                        window,
                    });
                }
                motion.write(MouseMotion {
                    delta: Vec2::new(dx, dy),
                });
            }
            PadAction::CameraOrbitEnd => {
                if *right_held {
                    *right_held = false;
                    buttons.write(MouseButtonInput {
                        button: MouseButton::Right,
                        state: ButtonState::Released,
                        window,
                    });
                }
            }
        }
    }
}
