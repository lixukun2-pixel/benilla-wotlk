//! Minimal M2 touch-to-mouse bridge so on-device verification works even without Bluetooth
//! keyboard/mouse (full iNilla-style HUD, stick, radial menu and gamepad arrive in M3):
//!
//! - Single-finger tap (< 16 logical px move, < 450 ms): 3-frame left click (`MoveTo -> Down -> Up`),
//!   matching iNilla's hover-then-click cadence so FrameXML buttons and world targets respond cleanly.
//! - Single-finger long press (held >= 450 ms without moving): right click (interact / loot / talk).
//! - Single-finger drag (>= 16 logical px): hold left button + emit `MouseMotion` and `CursorMoved`
//!   (rotates character preview / camera orbit / drags UI sliders).
//! - Two-finger pinch: emits `MouseWheel` notches to zoom the world camera in/out.
//! - Coexists cleanly with physical Bluetooth/OTG mice: emits nothing while no touch is active.
//!
//! Disable via `ANILLA_M2_TOUCH=0` in `benilla-config/android-env.txt`.

use std::collections::{HashMap, VecDeque};

use bevy::input::mouse::{MouseButtonInput, MouseMotion, MouseScrollUnit, MouseWheel};
use bevy::input::touch::{TouchInput, TouchPhase};
use bevy::input::ButtonState;
use bevy::math::DVec2;
use bevy::prelude::*;
use bevy::window::{AppLifecycle, CursorMoved, PrimaryWindow};

const DRAG_SLOP_PX: f32 = 16.0;
const LONG_PRESS_SECS: f64 = 0.45;
const PINCH_STEP_PX: f32 = 20.0;

pub(crate) struct TouchPlugin;

impl Plugin for TouchPlugin {
    fn build(&self, app: &mut App) {
        if std::env::var("ANILLA_M2_TOUCH").as_deref() == Ok("0") {
            info!("anilla-android: M2 touch bridge disabled via ANILLA_M2_TOUCH=0");
            return;
        }
        app.init_resource::<TouchBridge>().add_systems(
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

#[derive(Clone, Copy, Debug)]
struct PrimaryFinger {
    id: u64,
    start_pos: Vec2,
    last_pos: Vec2,
    start_secs: f64,
    dragging: bool,
    long_pressed: bool,
}

#[derive(Resource, Default)]
struct TouchBridge {
    fingers: HashMap<u64, Vec2>,
    primary: Option<PrimaryFinger>,
    pinch_last_dist: Option<f32>,
    pinch_accum: f32,
    queue: VecDeque<MouseOp>,
    cursor_pos: Option<Vec2>,
    left_held: bool,
    right_held: bool,
}

impl TouchBridge {
    fn release_held(&mut self) {
        if self.left_held {
            self.queue.push_back(MouseOp::Up(MouseButton::Left));
        }
        if self.right_held {
            self.queue.push_back(MouseOp::Up(MouseButton::Right));
        }
    }

    fn reset_gestures(&mut self) {
        self.fingers.clear();
        self.primary = None;
        self.pinch_last_dist = None;
        self.pinch_accum = 0.0;
        self.release_held();
    }
}

fn drive_touch_bridge(
    mut bridge: ResMut<TouchBridge>,
    time: Res<Time<Real>>,
    mut touches: MessageReader<TouchInput>,
    mut lifecycle: MessageReader<AppLifecycle>,
    mut windows: Query<(Entity, &mut Window), With<PrimaryWindow>>,
    mut moved: MessageWriter<CursorMoved>,
    mut buttons: MessageWriter<MouseButtonInput>,
    mut motion: MessageWriter<MouseMotion>,
    mut wheel: MessageWriter<MouseWheel>,
) {
    for ev in lifecycle.read() {
        if matches!(ev, AppLifecycle::WillSuspend | AppLifecycle::Suspended) {
            bridge.reset_gestures();
        }
    }

    let now = time.elapsed_secs_f64();

    // 1. Ingest all raw touch events this frame.
    for ev in touches.read() {
        match ev.phase {
            TouchPhase::Started => {
                bridge.fingers.insert(ev.id, ev.position);
                if bridge.fingers.len() == 1 {
                    bridge.primary = Some(PrimaryFinger {
                        id: ev.id,
                        start_pos: ev.position,
                        last_pos: ev.position,
                        start_secs: now,
                        dragging: false,
                        long_pressed: false,
                    });
                    bridge.pinch_last_dist = None;
                    bridge.pinch_accum = 0.0;
                    // Move cursor on finger-down so UI hover / world pick updates ahead of release.
                    bridge.queue.push_back(MouseOp::MoveTo(ev.position));
                } else {
                    // Entering multi-touch (pinch): cancel single-finger drag cleanly.
                    if bridge.primary.is_some_and(|p| p.dragging) {
                        bridge.queue.push_back(MouseOp::Up(MouseButton::Left));
                    }
                    bridge.primary = None;
                    bridge.pinch_last_dist = two_finger_distance(&bridge.fingers);
                    bridge.pinch_accum = 0.0;
                }
            }
            TouchPhase::Moved => {
                bridge.fingers.insert(ev.id, ev.position);
                if bridge.fingers.len() >= 2 {
                    if let Some(dist) = two_finger_distance(&bridge.fingers) {
                        if let Some(prev) = bridge.pinch_last_dist {
                            bridge.pinch_accum += dist - prev;
                            while bridge.pinch_accum.abs() >= PINCH_STEP_PX {
                                let step = bridge.pinch_accum.signum();
                                bridge.pinch_accum -= step * PINCH_STEP_PX;
                                bridge.queue.push_back(MouseOp::Wheel(step));
                            }
                        }
                        bridge.pinch_last_dist = Some(dist);
                    }
                } else if let Some(mut p) = bridge.primary {
                    if p.id == ev.id {
                        let delta = ev.position - p.last_pos;
                        p.last_pos = ev.position;
                        if !p.dragging
                            && !p.long_pressed
                            && ev.position.distance(p.start_pos) >= DRAG_SLOP_PX
                        {
                            p.dragging = true;
                            bridge.queue.push_back(MouseOp::MoveTo(p.start_pos));
                            bridge.queue.push_back(MouseOp::Down(MouseButton::Left));
                        }
                        if p.dragging {
                            bridge.queue.push_back(MouseOp::MoveTo(ev.position));
                            if delta.length_squared() > 0.0 {
                                bridge.queue.push_back(MouseOp::Motion(delta));
                            }
                        }
                        bridge.primary = Some(p);
                    }
                }
            }
            TouchPhase::Ended => {
                bridge.fingers.remove(&ev.id);
                if let Some(p) = bridge.primary {
                    if p.id == ev.id {
                        if p.dragging {
                            bridge.queue.push_back(MouseOp::MoveTo(ev.position));
                            bridge.queue.push_back(MouseOp::Up(MouseButton::Left));
                        } else if !p.long_pressed {
                            // Clean single-finger tap: 3-frame MoveTo -> Down -> Up.
                            bridge.queue.push_back(MouseOp::MoveTo(ev.position));
                            bridge.queue.push_back(MouseOp::Down(MouseButton::Left));
                            bridge.queue.push_back(MouseOp::Up(MouseButton::Left));
                        }
                        bridge.primary = None;
                    }
                }
                if bridge.fingers.len() < 2 {
                    bridge.pinch_last_dist = None;
                    bridge.pinch_accum = 0.0;
                }
            }
            TouchPhase::Canceled => {
                bridge.fingers.remove(&ev.id);
                if bridge.primary.is_some_and(|p| p.id == ev.id) {
                    if bridge.primary.is_some_and(|p| p.dragging) {
                        bridge.queue.push_back(MouseOp::Up(MouseButton::Left));
                    }
                    bridge.primary = None;
                }
                if bridge.fingers.is_empty() {
                    bridge.reset_gestures();
                }
            }
        }
    }

    // 2. Check for stationary single-finger long press -> right click.
    if let Some(mut p) = bridge.primary {
        if !p.dragging && !p.long_pressed && (now - p.start_secs) >= LONG_PRESS_SECS {
            p.long_pressed = true;
            bridge.primary = Some(p);
            bridge.queue.push_back(MouseOp::MoveTo(p.last_pos));
            bridge.queue.push_back(MouseOp::Down(MouseButton::Right));
            bridge.queue.push_back(MouseOp::Up(MouseButton::Right));
        }
    }

    // 3. Drain queued virtual mouse operations (at most one move or button edge per frame so
    //    `just_pressed`, `just_released`, and hover updates each get their own frame).
    if bridge.queue.is_empty() {
        return;
    }
    let Ok((window_entity, mut window)) = windows.single_mut() else {
        return;
    };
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

fn two_finger_distance(fingers: &HashMap<u64, Vec2>) -> Option<f32> {
    let mut iter = fingers.values();
    let a = *iter.next()?;
    let b = *iter.next()?;
    Some(a.distance(b))
}
