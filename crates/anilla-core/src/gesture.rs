//! Multi-touch gesture router: floating left joystick, HUD buttons, world camera steering,
//! tap-to-click, long-press right-click, and two-finger pinch zoom.

use std::collections::{HashMap, HashSet};

use crate::bindings;
use crate::layout::{self, ButtonSpec, HudButtonId, HudMode, Point, SafeInsets};

const STICK_SLOP_PX: f32 = 14.0;
const POINTER_DRAG_SLOP_PX: f32 = 16.0;
const LONG_PRESS_SECS: f64 = 0.45;
const PINCH_STEP_PX: f32 = 22.0;

/// Raw touch phase fed from the platform layer.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TouchEventPhase {
    Started,
    Moved,
    Ended,
    Canceled,
}

/// Mouse button emitted by the touch router.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MouseBtn {
    Left,
    Right,
}

/// Snapshot of WoW client state read each frame by the router.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ClientSnapshot {
    pub in_world: bool,
    pub loading: bool,
    pub typing: bool,
    pub over_ui: bool,
    pub autorun: bool,
    pub in_vehicle: bool,
}

/// Visual state of the floating virtual joystick.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct StickVisual {
    pub active: bool,
    pub origin: Point,
    pub knob: Point,
    pub radius: f32,
}

/// Action emitted by [`TouchRouter`] for the Bevy/Android bridge to execute.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum TouchAction {
    SynthPress(&'static str),
    SynthRelease(&'static str),
    SynthTap(&'static str),
    MouseMove(Point),
    MouseDown(MouseBtn),
    MouseUp(MouseBtn),
    MouseMotion(Point),
    MouseWheel(f32),
    ToggleSoftKeyboard,
}

#[derive(Clone, Copy, Debug)]
struct StickFinger {
    id: u64,
    origin: Point,
    current: Point,
    start_secs: f64,
    engaged: bool,
}

#[derive(Clone, Copy, Debug)]
struct PointerFinger {
    id: u64,
    start_pos: Point,
    last_pos: Point,
    start_secs: f64,
    dragging: bool,
    drag_button: MouseBtn,
    long_pressed: bool,
}

/// Stateful pure-Rust multi-touch router supporting simultaneous stick + camera + HUD buttons.
pub struct TouchRouter {
    pub insets: SafeInsets,
    hud_minimized: bool,
    radial_open: bool,
    button_fingers: HashMap<u64, HudButtonId>,
    stick: Option<StickFinger>,
    stick_held: [bool; 4], // [Fwd, Back, StrafeLeft, StrafeRight]
    pointer_fingers: HashMap<u64, Point>,
    primary_pointer: Option<PointerFinger>,
    pinch_last_dist: Option<f32>,
    pinch_accum: f32,
    held_mouse: Option<MouseBtn>,
    last_screen: (f32, f32),
    last_in_world: bool,
}

impl Default for TouchRouter {
    fn default() -> Self {
        Self {
            insets: SafeInsets::default(),
            hud_minimized: false,
            radial_open: false,
            button_fingers: HashMap::new(),
            stick: None,
            stick_held: [false; 4],
            pointer_fingers: HashMap::new(),
            primary_pointer: None,
            pinch_last_dist: None,
            pinch_accum: 0.0,
            held_mouse: None,
            last_screen: (1600.0, 900.0),
            last_in_world: false,
        }
    }
}

impl TouchRouter {
    /// Current resolved HUD display mode.
    pub fn hud_mode(&self, client: ClientSnapshot) -> HudMode {
        if !client.in_world || client.loading {
            HudMode::Glue
        } else if self.hud_minimized {
            HudMode::Minimized
        } else if self.radial_open {
            HudMode::RadialOpen
        } else {
            HudMode::InWorld
        }
    }

    /// Current layout of visible HUD buttons.
    pub fn layout(&self, screen_w: f32, screen_h: f32, client: ClientSnapshot) -> Vec<ButtonSpec> {
        layout::compute_layout(
            screen_w,
            screen_h,
            self.insets,
            self.hud_mode(client),
            client.in_vehicle,
        )
    }

    /// Set of HUD buttons currently held down by fingers (for press highlight).
    pub fn pressed_buttons(&self) -> HashSet<HudButtonId> {
        self.button_fingers.values().copied().collect()
    }

    /// Floating joystick visual geometry for rendering.
    pub fn stick_visual(&self) -> StickVisual {
        let radius = layout::stick_radius(self.last_screen.1);
        match self.stick {
            Some(s) if s.engaged => {
                let delta = s.current.sub(s.origin);
                let len = delta.length();
                let clamped = if len > radius && len > 0.001 {
                    let k = radius / len;
                    Point::new(s.origin.x + delta.x * k, s.origin.y + delta.y * k)
                } else {
                    s.current
                };
                StickVisual {
                    active: true,
                    origin: s.origin,
                    knob: clamped,
                    radius,
                }
            }
            _ => StickVisual {
                active: false,
                origin: Point::ZERO,
                knob: Point::ZERO,
                radius,
            },
        }
    }

    /// Sync world transitions and evaluate timers (long-press right-click).
    pub fn tick(
        &mut self,
        now_secs: f64,
        screen_w: f32,
        screen_h: f32,
        client: ClientSnapshot,
        out: &mut Vec<TouchAction>,
    ) {
        self.last_screen = (screen_w, screen_h);
        if self.last_in_world && (!client.in_world || client.loading) {
            self.radial_open = false;
            self.release_stick(out);
        }
        self.last_in_world = client.in_world && !client.loading;

        if let Some(mut p) = self.primary_pointer {
            if !p.dragging && !p.long_pressed && (now_secs - p.start_secs) >= LONG_PRESS_SECS {
                p.long_pressed = true;
                self.primary_pointer = Some(p);
                out.push(TouchAction::MouseMove(p.last_pos));
                out.push(TouchAction::MouseDown(MouseBtn::Right));
                out.push(TouchAction::MouseUp(MouseBtn::Right));
            }
        }
    }

    /// Process one raw touch event.
    pub fn on_touch(
        &mut self,
        phase: TouchEventPhase,
        id: u64,
        pos: Point,
        now_secs: f64,
        screen_w: f32,
        screen_h: f32,
        client: ClientSnapshot,
        out: &mut Vec<TouchAction>,
    ) {
        self.last_screen = (screen_w, screen_h);
        let buttons = self.layout(screen_w, screen_h, client);

        match phase {
            TouchEventPhase::Started => {
                // 1. HUD buttons always claim taps first (reverse order so radial items win).
                if let Some(spec) = buttons.iter().rev().find(|b| b.contains(pos)) {
                    self.button_fingers.insert(id, spec.id);
                    if spec.id.is_hold() {
                        if let Some(cmd) = spec.id.command() {
                            out.push(TouchAction::SynthPress(cmd));
                        }
                    }
                    return;
                }

                // Tapping outside radial buttons closes the radial overlay cleanly.
                if self.radial_open {
                    self.radial_open = false;
                }

                // 2. Left floating joystick zone (in-world, HUD visible, no existing stick finger).
                let mode = self.hud_mode(client);
                if matches!(mode, HudMode::InWorld | HudMode::RadialOpen)
                    && self.stick.is_none()
                    && layout::in_stick_zone(pos, screen_w, screen_h, self.insets)
                {
                    self.stick = Some(StickFinger {
                        id,
                        origin: pos,
                        current: pos,
                        start_secs: now_secs,
                        engaged: false,
                    });
                    return;
                }

                // 3. Free-area pointer (tap click / long-press right-click / drag orbit / pinch).
                self.pointer_fingers.insert(id, pos);
                if self.pointer_fingers.len() == 1 {
                    let drag_button = if client.in_world && !client.loading && !client.over_ui {
                        MouseBtn::Right
                    } else {
                        MouseBtn::Left
                    };
                    self.primary_pointer = Some(PointerFinger {
                        id,
                        start_pos: pos,
                        last_pos: pos,
                        start_secs: now_secs,
                        dragging: false,
                        drag_button,
                        long_pressed: false,
                    });
                    self.pinch_last_dist = None;
                    self.pinch_accum = 0.0;
                    // Move cursor ahead of tap/drag so UI hover & world pick update first.
                    out.push(TouchAction::MouseMove(pos));
                } else {
                    if let Some(btn) = self.held_mouse.take() {
                        out.push(TouchAction::MouseUp(btn));
                    }
                    self.primary_pointer = None;
                    self.pinch_last_dist = two_finger_dist(&self.pointer_fingers);
                    self.pinch_accum = 0.0;
                }
            }
            TouchEventPhase::Moved => {
                if self.button_fingers.contains_key(&id) {
                    return;
                }
                if let Some(mut s) = self.stick {
                    if s.id == id {
                        s.current = pos;
                        if !s.engaged && pos.distance(s.origin) >= STICK_SLOP_PX {
                            s.engaged = true;
                        }
                        self.stick = Some(s);
                        if s.engaged {
                            self.update_stick_bindings(s, screen_h, out);
                        }
                        return;
                    }
                }
                if self.pointer_fingers.contains_key(&id) {
                    self.pointer_fingers.insert(id, pos);
                    if self.pointer_fingers.len() >= 2 {
                        if let Some(dist) = two_finger_dist(&self.pointer_fingers) {
                            if let Some(prev) = self.pinch_last_dist {
                                self.pinch_accum += dist - prev;
                                while self.pinch_accum.abs() >= PINCH_STEP_PX {
                                    let step = self.pinch_accum.signum();
                                    self.pinch_accum -= step * PINCH_STEP_PX;
                                    out.push(TouchAction::MouseWheel(step));
                                }
                            }
                            self.pinch_last_dist = Some(dist);
                        }
                    } else if let Some(mut p) = self.primary_pointer {
                        if p.id == id {
                            let delta = pos.sub(p.last_pos);
                            p.last_pos = pos;
                            if !p.dragging
                                && !p.long_pressed
                                && pos.distance(p.start_pos) >= POINTER_DRAG_SLOP_PX
                            {
                                p.dragging = true;
                                out.push(TouchAction::MouseMove(p.start_pos));
                                out.push(TouchAction::MouseDown(p.drag_button));
                                self.held_mouse = Some(p.drag_button);
                            }
                            if p.dragging {
                                if p.drag_button == MouseBtn::Left {
                                    out.push(TouchAction::MouseMove(pos));
                                }
                                if delta.x != 0.0 || delta.y != 0.0 {
                                    out.push(TouchAction::MouseMotion(delta));
                                }
                            }
                            self.primary_pointer = Some(p);
                        }
                    }
                }
            }
            TouchEventPhase::Ended => {
                if let Some(btn_id) = self.button_fingers.remove(&id) {
                    self.finish_button(btn_id, false, out);
                    return;
                }
                if let Some(s) = self.stick {
                    if s.id == id {
                        self.stick = None;
                        if s.engaged {
                            self.release_stick(out);
                        } else if (now_secs - s.start_secs) < LONG_PRESS_SECS {
                            // Short tap inside left zone acts as a clean left click (clicks WoW UI).
                            out.push(TouchAction::MouseMove(pos));
                            out.push(TouchAction::MouseDown(MouseBtn::Left));
                            out.push(TouchAction::MouseUp(MouseBtn::Left));
                        } else {
                            // Stationary long press in left zone acts as right click.
                            out.push(TouchAction::MouseMove(pos));
                            out.push(TouchAction::MouseDown(MouseBtn::Right));
                            out.push(TouchAction::MouseUp(MouseBtn::Right));
                        }
                        return;
                    }
                }
                if self.pointer_fingers.remove(&id).is_some() {
                    if let Some(p) = self.primary_pointer {
                        if p.id == id {
                            if p.dragging {
                                if p.drag_button == MouseBtn::Left {
                                    out.push(TouchAction::MouseMove(pos));
                                }
                                if let Some(btn) = self.held_mouse.take() {
                                    out.push(TouchAction::MouseUp(btn));
                                }
                            } else if !p.long_pressed {
                                out.push(TouchAction::MouseMove(pos));
                                out.push(TouchAction::MouseDown(MouseBtn::Left));
                                out.push(TouchAction::MouseUp(MouseBtn::Left));
                            }
                            self.primary_pointer = None;
                        }
                    }
                    if self.pointer_fingers.len() < 2 {
                        self.pinch_last_dist = None;
                        self.pinch_accum = 0.0;
                    }
                }
            }
            TouchEventPhase::Canceled => {
                if let Some(btn_id) = self.button_fingers.remove(&id) {
                    self.finish_button(btn_id, true, out);
                    return;
                }
                if self.stick.is_some_and(|s| s.id == id) {
                    self.stick = None;
                    self.release_stick(out);
                    return;
                }
                self.pointer_fingers.remove(&id);
                if self.primary_pointer.is_some_and(|p| p.id == id) {
                    if let Some(btn) = self.held_mouse.take() {
                        out.push(TouchAction::MouseUp(btn));
                    }
                    self.primary_pointer = None;
                }
                if self.pointer_fingers.is_empty() {
                    self.pinch_last_dist = None;
                    self.pinch_accum = 0.0;
                }
            }
        }
    }

    /// Release all held gestures and synthetic bindings (e.g. Android `Suspended` lifecycle).
    pub fn reset_all(&mut self, out: &mut Vec<TouchAction>) {
        let held_buttons: Vec<HudButtonId> = self.button_fingers.drain().map(|(_, b)| b).collect();
        for b in held_buttons {
            self.finish_button(b, true, out);
        }
        self.stick = None;
        self.release_stick(out);
        self.pointer_fingers.clear();
        self.primary_pointer = None;
        self.pinch_last_dist = None;
        self.pinch_accum = 0.0;
        if let Some(btn) = self.held_mouse.take() {
            out.push(TouchAction::MouseUp(btn));
        }
    }

    fn finish_button(&mut self, id: HudButtonId, canceled: bool, out: &mut Vec<TouchAction>) {
        if id.is_hold() {
            if let Some(cmd) = id.command() {
                out.push(TouchAction::SynthRelease(cmd));
            }
            return;
        }
        if canceled {
            return;
        }
        match id {
            HudButtonId::Menu => {
                self.radial_open = !self.radial_open;
            }
            HudButtonId::HudToggle => {
                self.hud_minimized = !self.hud_minimized;
                if self.hud_minimized {
                    self.radial_open = false;
                    self.release_stick(out);
                }
            }
            HudButtonId::Keyboard => {
                out.push(TouchAction::ToggleSoftKeyboard);
            }
            other => {
                if let Some(cmd) = other.command() {
                    out.push(TouchAction::SynthTap(cmd));
                }
                if other.is_radial() {
                    self.radial_open = false;
                }
            }
        }
    }

    fn update_stick_bindings(
        &mut self,
        stick: StickFinger,
        screen_h: f32,
        out: &mut Vec<TouchAction>,
    ) {
        let radius = layout::stick_radius(screen_h).max(1.0);
        let delta = stick.current.sub(stick.origin);
        let nx = (delta.x / radius).clamp(-1.0, 1.0);
        let ny = (delta.y / radius).clamp(-1.0, 1.0);
        let mag = (nx * nx + ny * ny).sqrt();

        let want = if mag < 0.22 {
            [false; 4]
        } else {
            // Note: screen Y is down, so up-drag (ny < 0) is MOVEFORWARD.
            [ny <= -0.35, ny >= 0.35, nx <= -0.38, nx >= 0.38]
        };
        self.apply_stick_bits(want, out);
    }

    fn release_stick(&mut self, out: &mut Vec<TouchAction>) {
        self.apply_stick_bits([false; 4], out);
    }

    fn apply_stick_bits(&mut self, want: [bool; 4], out: &mut Vec<TouchAction>) {
        const CMDS: [&str; 4] = [
            bindings::MOVE_FORWARD,
            bindings::MOVE_BACKWARD,
            bindings::STRAFE_LEFT,
            bindings::STRAFE_RIGHT,
        ];
        for i in 0..4 {
            if want[i] != self.stick_held[i] {
                self.stick_held[i] = want[i];
                if want[i] {
                    out.push(TouchAction::SynthPress(CMDS[i]));
                } else {
                    out.push(TouchAction::SynthRelease(CMDS[i]));
                }
            }
        }
    }
}

fn two_finger_dist(fingers: &HashMap<u64, Point>) -> Option<f32> {
    let mut it = fingers.values();
    let a = *it.next()?;
    let b = *it.next()?;
    Some(a.distance(b))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn in_world_client() -> ClientSnapshot {
        ClientSnapshot {
            in_world: true,
            ..Default::default()
        }
    }

    #[test]
    fn left_zone_tap_clicks_and_drag_moves_forward() {
        let mut r = TouchRouter::default();
        let mut out = Vec::new();
        let c = in_world_client();

        // Short tap in left zone -> left click (doesn't swallow WoW UI clicks).
        r.on_touch(
            TouchEventPhase::Started,
            1,
            Point::new(150.0, 600.0),
            1.0,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        r.on_touch(
            TouchEventPhase::Ended,
            1,
            Point::new(154.0, 602.0),
            1.1,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        assert!(out.contains(&TouchAction::MouseDown(MouseBtn::Left)));
        assert!(out.contains(&TouchAction::MouseUp(MouseBtn::Left)));

        // Drag upward in left zone -> engages stick and holds MOVEFORWARD.
        out.clear();
        r.on_touch(
            TouchEventPhase::Started,
            2,
            Point::new(200.0, 620.0),
            2.0,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        r.on_touch(
            TouchEventPhase::Moved,
            2,
            Point::new(200.0, 560.0),
            2.05,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        assert_eq!(out, vec![TouchAction::SynthPress(bindings::MOVE_FORWARD)]);

        out.clear();
        r.on_touch(
            TouchEventPhase::Ended,
            2,
            Point::new(200.0, 560.0),
            2.2,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        assert_eq!(out, vec![TouchAction::SynthRelease(bindings::MOVE_FORWARD)]);
    }

    #[test]
    fn simultaneous_stick_and_jump_button_work_together() {
        let mut r = TouchRouter::default();
        let mut out = Vec::new();
        let c = in_world_client();
        let jump = r
            .layout(1600.0, 900.0, c)
            .into_iter()
            .find(|b| b.id == HudButtonId::Jump)
            .unwrap();

        r.on_touch(
            TouchEventPhase::Started,
            10,
            Point::new(200.0, 620.0),
            1.0,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        r.on_touch(
            TouchEventPhase::Moved,
            10,
            Point::new(200.0, 550.0),
            1.05,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        r.on_touch(
            TouchEventPhase::Started,
            11,
            jump.center,
            1.1,
            1600.0,
            900.0,
            c,
            &mut out,
        );
        assert!(out.contains(&TouchAction::SynthPress(bindings::MOVE_FORWARD)));
        assert!(out.contains(&TouchAction::SynthPress(bindings::JUMP)));
    }
}
