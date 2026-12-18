//! M3 multi-touch bridge connecting Bevy `TouchInput` to `anilla-core::TouchRouter`,
//! `benilla_app::SynthBindings`, virtual mouse events, and the Android soft keyboard.
//!
//! - Coexists cleanly with physical Bluetooth/OTG mice & keyboards: emits nothing when untouched.
//! - Disable via `ANILLA_TOUCH=0` (or legacy `ANILLA_M2_TOUCH=0`) in `benilla-config/android-env.txt`.

use std::collections::VecDeque;

use anilla_core::{ClientSnapshot, MouseBtn, Point, SafeInsets, TouchAction, TouchEventPhase, TouchRouter};
use benilla_app::{MobileClientState, SynthBindings};
use bevy::input::mouse::{MouseButtonInput, MouseMotion, MouseScrollUnit, MouseWheel};
use bevy::input::touch::{TouchInput, TouchPhase};
use bevy::input::ButtonState;
use bevy::math::DVec2;
use bevy::prelude::*;
use bevy::window::{AppLifecycle, CursorMoved, PrimaryWindow};

use crate::ime::SoftKeyboardController;

/// Returns whether the mobile touch bridge & HUD should be enabled for this run.
pub(crate) fn touch_enabled() -> bool {
    if std::env::var("ANILLA_TOUCH").as_deref() == Ok("0") {
        return false;
    }
    if std::env::var("ANILLA_M2_TOUCH").as_deref() == Ok("0") {
        return false;
    }
    true
}

pub(crate) struct TouchPlugin;

impl Plugin for TouchPlugin {
    fn build(&self, app: &mut App) {
        if !touch_enabled() {
            info!("anilla-android: touch HUD & bridge disabled via ANILLA_TOUCH=0");
            return;
        }
        let mut bridge = TouchBridge::default();
        if let Some(inset_x) = std::env::var("ANILLA_TOUCH_INSET_X")
            .ok()
            .and_then(|v| v.parse::<f32>().ok())
            .filter(|v| v.is_finite() && *v >= 0.0 && *v <= 240.0)
        {
            bridge.router.insets = SafeInsets {
                left: inset_x,
                right: inset_x,
                ..bridge.router.insets
            };
        }
        app.insert_resource(bridge).add_systems(
            PreUpdate,
            drive_touch_bridge.before(bevy::input::InputSystems),
        );
    }
}

#[derive(Clone, Copy, Debug)]
enum MouseOp {
    MoveTo(Vec2),
    Down(MouseButton),
    Up(MouseButton),
    Motion(Vec2),
    Wheel(f32),
}

#[derive(Resource, Default)]
pub(crate) struct TouchBridge {
    pub(crate) router: TouchRouter,
    queue: VecDeque<MouseOp>,
    cursor_pos: Option<Vec2>,
    left_held: bool,
    right_held: bool,
}

fn to_bevy_btn(btn: MouseBtn) -> MouseButton {
    match btn {
        MouseBtn::Left => MouseButton::Left,
        MouseBtn::Right => MouseButton::Right,
    }
}

fn to_core_phase(phase: TouchPhase) -> TouchEventPhase {
    match phase {
        TouchPhase::Started => TouchEventPhase::Started,
        TouchPhase::Moved => TouchEventPhase::Moved,
        TouchPhase::Ended => TouchEventPhase::Ended,
        TouchPhase::Canceled => TouchEventPhase::Canceled,
    }
}

fn drive_touch_bridge(
    mut bridge: ResMut<TouchBridge>,
    time: Res<Time<Real>>,
    mobile: Option<Res<MobileClientState>>,
    mut synth: Option<ResMut<SynthBindings>>,
    mut ime: Option<ResMut<SoftKeyboardController>>,
    mut touches: MessageReader<TouchInput>,
    mut lifecycle: MessageReader<AppLifecycle>,
    mut windows: Query<(Entity, &mut Window), With<PrimaryWindow>>,
    mut moved: MessageWriter<CursorMoved>,
    mut buttons: MessageWriter<MouseButtonInput>,
    mut motion: MessageWriter<MouseMotion>,
    mut wheel: MessageWriter<MouseWheel>,
) {
    let Ok((window_entity, mut window)) = windows.single_mut() else {
        return;
    };
    let win_w = window.width();
    let win_h = window.height();

    let m = mobile.as_deref().copied().unwrap_or_default();
    let snap = ClientSnapshot {
        in_world: m.in_world,
        loading: m.loading,
        typing: m.typing,
        over_ui: m.over_ui,
        autorun: m.autorun,
        in_vehicle: m.in_vehicle,
    };

    let mut actions = Vec::new();

    for ev in lifecycle.read() {
        if matches!(ev, AppLifecycle::WillSuspend | AppLifecycle::Suspended) {
            bridge.router.reset_all(&mut actions);
            if let Some(s) = synth.as_deref_mut() {
                s.release_all();
            }
        }
    }

    let now = time.elapsed_secs_f64();

    // 1. Feed all raw multi-touch events into the pure-Rust router.
    for ev in touches.read() {
        bridge.router.on_touch(
            to_core_phase(ev.phase),
            ev.id,
            Point::new(ev.position.x, ev.position.y),
            now,
            win_w,
            win_h,
            snap,
            &mut actions,
        );
    }

    // 2. Run router timers (long-press right-click, world exit cleanup).
    bridge.router.tick(now, win_w, win_h, snap, &mut actions);

    // 3. Route emitted actions to SynthBindings, IME, or the virtual mouse queue.
    for act in actions {
        match act {
            TouchAction::SynthPress(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.press(cmd);
                }
            }
            TouchAction::SynthRelease(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.release(cmd);
                }
            }
            TouchAction::SynthTap(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.tap(cmd);
                }
            }
            TouchAction::ToggleSoftKeyboard => {
                if let Some(ime) = ime.as_deref_mut() {
                    ime.request_toggle();
                }
            }
            TouchAction::MouseMove(p) => {
                bridge.queue.push_back(MouseOp::MoveTo(Vec2::new(p.x, p.y)));
            }
            TouchAction::MouseDown(btn) => {
                bridge.queue.push_back(MouseOp::Down(to_bevy_btn(btn)));
            }
            TouchAction::MouseUp(btn) => {
                bridge.queue.push_back(MouseOp::Up(to_bevy_btn(btn)));
            }
            TouchAction::MouseMotion(d) => {
                bridge.queue.push_back(MouseOp::Motion(Vec2::new(d.x, d.y)));
            }
            TouchAction::MouseWheel(y) => {
                bridge.queue.push_back(MouseOp::Wheel(y));
            }
        }
    }

    // 4. Drain queued virtual mouse operations (at most one move or button edge per frame so
    //    `just_pressed`, `just_released`, and hover updates each get their own frame).
    if bridge.queue.is_empty() {
        return;
    }

    let scale = f64::from(window.resolution.scale_factor());
    let mut moved_this_frame = false;
    let mut clicked_this_frame = false;

    while let Some(op) = bridge.queue.front().copied() {
        match op {
            MouseOp::MoveTo(p) => {
                if clicked_this_frame {
                    break;
                }
                let delta = bridge.cursor_pos.map(|old| p - old);
                if bridge.cursor_pos != Some(p) {
                    window.set_physical_cursor_position(Some(DVec2::new(
                        f64::from(p.x) * scale,
                        f64::from(p.y) * scale,
                    )));
                    moved.write(CursorMoved {
                        window: window_entity,
                        position: p,
                        delta,
                    });
                    bridge.cursor_pos = Some(p);
                    moved_this_frame = true;
                }
            }
            MouseOp::Down(btn) | MouseOp::Up(btn) => {
                if moved_this_frame || clicked_this_frame {
                    break;
                }
                let down = matches!(op, MouseOp::Down(_));
                let held = match btn {
                    MouseButton::Left => &mut bridge.left_held,
                    MouseButton::Right => &mut bridge.right_held,
                    _ => {
                        bridge.queue.pop_front();
                        continue;
                    }
                };
                if *held != down {
                    *held = down;
                    buttons.write(MouseButtonInput {
                        button: btn,
                        state: if down {
                            ButtonState::Pressed
                        } else {
                            ButtonState::Released
                        },
                        window: window_entity,
                    });
                    clicked_this_frame = true;
                }
            }
            MouseOp::Motion(d) => {
                if clicked_this_frame && !(bridge.left_held || bridge.right_held) {
                    break;
                }
                motion.write(MouseMotion { delta: d });
            }
            MouseOp::Wheel(y) => {
                wheel.write(MouseWheel {
                    unit: MouseScrollUnit::Line,
                    x: 0.0,
                    y,
                    window: window_entity,
                });
            }
        }
        bridge.queue.pop_front();
    }
}
