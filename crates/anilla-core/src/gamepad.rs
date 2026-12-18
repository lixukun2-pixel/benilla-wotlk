//! Pure-Rust 4-layer gamepad mapper (Base / LT / RT / LT+RT) for WoW 3.3.5a.

use crate::bindings;

/// Logical digital buttons mapped across 4 trigger layers.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum PadButton {
    South,    // A / Cross
    East,     // B / Circle
    West,     // X / Square
    North,    // Y / Triangle
    LeftBumper,
    RightBumper,
    DPadUp,
    DPadDown,
    DPadLeft,
    DPadRight,
    Start,
    Select,
    LeftThumb,
    RightThumb,
}

impl PadButton {
    pub const ALL: [Self; 14] = [
        Self::South,
        Self::East,
        Self::West,
        Self::North,
        Self::LeftBumper,
        Self::RightBumper,
        Self::DPadUp,
        Self::DPadDown,
        Self::DPadLeft,
        Self::DPadRight,
        Self::Start,
        Self::Select,
        Self::LeftThumb,
        Self::RightThumb,
    ];
}

/// Active modifier layer selected by L2 / R2 analog triggers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PadLayer {
    Base,
    LeftTrigger,
    RightTrigger,
    BothTriggers,
}

impl PadLayer {
    pub fn from_triggers(lt: bool, rt: bool) -> Self {
        match (lt, rt) {
            (false, false) => Self::Base,
            (true, false) => Self::LeftTrigger,
            (false, true) => Self::RightTrigger,
            (true, true) => Self::BothTriggers,
        }
    }
}

/// Snapshot of a controller's analog axes and button presses for one frame.
#[derive(Clone, Copy, Debug, Default)]
pub struct PadSnapshot {
    pub left_x: f32,
    pub left_y: f32,
    pub right_x: f32,
    pub right_y: f32,
    pub left_trigger: bool,
    pub right_trigger: bool,
    pub pressed_mask: u16,
}

impl PadSnapshot {
    pub fn set_button(&mut self, btn: PadButton, down: bool) {
        let bit = 1u16 << (btn as u16);
        if down {
            self.pressed_mask |= bit;
        } else {
            self.pressed_mask &= !bit;
        }
    }

    pub fn is_down(self, btn: PadButton) -> bool {
        (self.pressed_mask & (1u16 << (btn as u16))) != 0
    }
}

/// Action emitted by [`GamepadMapper`].
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PadAction {
    SynthPress(&'static str),
    SynthRelease(&'static str),
    SynthTap(&'static str),
    CameraOrbit { dx: f32, dy: f32 },
    CameraOrbitEnd,
}

/// Resolves the 3.3.5a WoW binding command for a `(PadLayer, PadButton)` pair.
pub const fn binding_for(layer: PadLayer, button: PadButton) -> Option<(&'static str, bool)> {
    // `(command, is_hold)`
    match (layer, button) {
        // ── Base layer: combat movement & primary skills ──
        (PadLayer::Base, PadButton::South) => Some((bindings::JUMP, true)),
        (PadLayer::Base, PadButton::East) => Some((bindings::INTERACT_TARGET, false)),
        (PadLayer::Base, PadButton::West) => Some((bindings::ACTION_BUTTONS[0], true)),
        (PadLayer::Base, PadButton::North) => Some((bindings::ACTION_BUTTONS[1], true)),
        (PadLayer::Base, PadButton::LeftBumper) => Some((bindings::TARGET_NEAREST_ENEMY, false)),
        (PadLayer::Base, PadButton::RightBumper) => Some((bindings::ACTION_BUTTONS[2], true)),
        (PadLayer::Base, PadButton::DPadUp) => Some((bindings::ACTION_BUTTONS[3], true)),
        (PadLayer::Base, PadButton::DPadDown) => Some((bindings::TOGGLE_AUTORUN, false)),
        (PadLayer::Base, PadButton::DPadLeft) => Some((bindings::TOGGLE_WORLD_MAP, false)),
        (PadLayer::Base, PadButton::DPadRight) => Some((bindings::TOGGLE_BACKPACK, false)),
        (PadLayer::Base, PadButton::Start) => Some((bindings::TOGGLE_GAME_MENU, false)),
        (PadLayer::Base, PadButton::Select) => Some((bindings::TOGGLE_QUEST_LOG, false)),
        (PadLayer::Base, PadButton::LeftThumb) => Some((bindings::TOGGLE_AUTORUN, false)),
        (PadLayer::Base, PadButton::RightThumb) => Some((bindings::SIT_OR_STAND, true)),

        // ── LT layer: actions 5..8 + character/spell/talent/LFG ──
        (PadLayer::LeftTrigger, PadButton::South) => Some((bindings::ACTION_BUTTONS[4], true)),
        (PadLayer::LeftTrigger, PadButton::East) => Some((bindings::ACTION_BUTTONS[5], true)),
        (PadLayer::LeftTrigger, PadButton::West) => Some((bindings::ACTION_BUTTONS[6], true)),
        (PadLayer::LeftTrigger, PadButton::North) => Some((bindings::ACTION_BUTTONS[7], true)),
        (PadLayer::LeftTrigger, PadButton::DPadUp) => Some((bindings::TOGGLE_CHARACTER, false)),
        (PadLayer::LeftTrigger, PadButton::DPadDown) => Some((bindings::TOGGLE_SPELLBOOK, false)),
        (PadLayer::LeftTrigger, PadButton::DPadLeft) => Some((bindings::TOGGLE_TALENTS, false)),
        (PadLayer::LeftTrigger, PadButton::DPadRight) => Some((bindings::TOGGLE_LFG, false)),

        // ── RT layer: actions 9..12 + focus/vehicle/assist ──
        (PadLayer::RightTrigger, PadButton::South) => Some((bindings::ACTION_BUTTONS[8], true)),
        (PadLayer::RightTrigger, PadButton::East) => Some((bindings::ACTION_BUTTONS[9], true)),
        (PadLayer::RightTrigger, PadButton::West) => Some((bindings::ACTION_BUTTONS[10], true)),
        (PadLayer::RightTrigger, PadButton::North) => Some((bindings::ACTION_BUTTONS[11], true)),
        (PadLayer::RightTrigger, PadButton::DPadUp) => Some((bindings::FOCUS_TARGET, false)),
        (PadLayer::RightTrigger, PadButton::DPadDown) => Some((bindings::VEHICLE_EXIT, false)),
        (PadLayer::RightTrigger, PadButton::DPadLeft) => Some((bindings::ASSIST_TARGET, false)),
        (PadLayer::RightTrigger, PadButton::DPadRight) => Some((bindings::TOGGLE_ACHIEVEMENT, false)),

        // ── LT+RT layer: camera zoom & sheath ──
        (PadLayer::BothTriggers, PadButton::DPadUp) => Some((bindings::CAMERA_ZOOM_IN, false)),
        (PadLayer::BothTriggers, PadButton::DPadDown) => Some((bindings::CAMERA_ZOOM_OUT, false)),
        (PadLayer::BothTriggers, PadButton::North) => Some((bindings::TOGGLE_SHEATH, false)),
        (PadLayer::BothTriggers, PadButton::East) => Some((bindings::VEHICLE_EXIT, false)),
        _ => None,
    }
}

/// Stateful 4-layer gamepad mapper that tracks latched holds across layer changes.
#[derive(Default)]
pub struct GamepadMapper {
    move_held: [bool; 4],
    latched: [Option<&'static str>; 14],
    prev_mask: u16,
    camera_active: bool,
}

impl GamepadMapper {
    /// Advance mapper by one frame (`dt_secs` scales right-stick camera turn speed).
    pub fn update(&mut self, snap: PadSnapshot, dt_secs: f32, out: &mut Vec<PadAction>) {
        // 1. Left stick -> 8-way WoW movement (stick +Y is up = MOVEFORWARD).
        let mag = (snap.left_x * snap.left_x + snap.left_y * snap.left_y).sqrt();
        let want_move = if mag < 0.25 {
            [false; 4]
        } else {
            [
                snap.left_y >= 0.35,
                snap.left_y <= -0.35,
                snap.left_x <= -0.38,
                snap.left_x >= 0.38,
            ]
        };
        const MOVE_CMDS: [&str; 4] = [
            bindings::MOVE_FORWARD,
            bindings::MOVE_BACKWARD,
            bindings::STRAFE_LEFT,
            bindings::STRAFE_RIGHT,
        ];
        for i in 0..4 {
            if want_move[i] != self.move_held[i] {
                self.move_held[i] = want_move[i];
                if want_move[i] {
                    out.push(PadAction::SynthPress(MOVE_CMDS[i]));
                } else {
                    out.push(PadAction::SynthRelease(MOVE_CMDS[i]));
                }
            }
        }

        // 2. Right stick -> smooth camera turn.
        let rmag = (snap.right_x * snap.right_x + snap.right_y * snap.right_y).sqrt();
        if rmag >= 0.20 {
            let speed = 520.0 * dt_secs.clamp(0.0, 0.05);
            self.camera_active = true;
            out.push(PadAction::CameraOrbit {
                dx: snap.right_x * speed,
                dy: -snap.right_y * speed,
            });
        } else if self.camera_active {
            self.camera_active = false;
            out.push(PadAction::CameraOrbitEnd);
        }

        // 3. 4-layer digital buttons (releases always unwind the press-time latched command).
        let layer = PadLayer::from_triggers(snap.left_trigger, snap.right_trigger);
        for btn in PadButton::ALL {
            let idx = btn as usize;
            let now = snap.is_down(btn);
            let prev = (self.prev_mask & (1u16 << idx)) != 0;
            if now && !prev {
                if let Some((cmd, hold)) = binding_for(layer, btn) {
                    if hold {
                        self.latched[idx] = Some(cmd);
                        out.push(PadAction::SynthPress(cmd));
                    } else {
                        out.push(PadAction::SynthTap(cmd));
                    }
                }
            } else if !now && prev {
                if let Some(cmd) = self.latched[idx].take() {
                    out.push(PadAction::SynthRelease(cmd));
                }
            }
        }
        self.prev_mask = snap.pressed_mask;
    }

    /// Release all held movement, buttons, and camera look (e.g. controller disconnect / suspend).
    pub fn reset(&mut self, out: &mut Vec<PadAction>) {
        const MOVE_CMDS: [&str; 4] = [
            bindings::MOVE_FORWARD,
            bindings::MOVE_BACKWARD,
            bindings::STRAFE_LEFT,
            bindings::STRAFE_RIGHT,
        ];
        for i in 0..4 {
            if self.move_held[i] {
                self.move_held[i] = false;
                out.push(PadAction::SynthRelease(MOVE_CMDS[i]));
            }
        }
        for slot in &mut self.latched {
            if let Some(cmd) = slot.take() {
                out.push(PadAction::SynthRelease(cmd));
            }
        }
        self.prev_mask = 0;
        if self.camera_active {
            self.camera_active = false;
            out.push(PadAction::CameraOrbitEnd);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trigger_layer_release_unwinds_press_time_command() {
        let mut m = GamepadMapper::default();
        let mut out = Vec::new();

        // Hold LT + press South -> ACTIONBUTTON5 press.
        let mut snap = PadSnapshot {
            left_trigger: true,
            ..Default::default()
        };
        snap.set_button(PadButton::South, true);
        m.update(snap, 0.016, &mut out);
        assert_eq!(out, vec![PadAction::SynthPress(bindings::ACTION_BUTTONS[4])]);

        // Release LT first, then release South -> must still release ACTIONBUTTON5, not JUMP!
        out.clear();
        snap.left_trigger = false;
        snap.set_button(PadButton::South, false);
        m.update(snap, 0.016, &mut out);
        assert_eq!(
            out,
            vec![PadAction::SynthRelease(bindings::ACTION_BUTTONS[4])]
        );
    }
}
