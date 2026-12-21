//! Pure-Rust mobile controls core for `aNilla-WotLK` (WoW 3.3.5a).
//!
//! Zero Bevy dependencies so layout math, multi-touch gesture arbitration, and 4-layer gamepad
//! mapping stay fast to test and cleanly decoupled from the rendering/platform shell.

pub mod bindings;
pub mod gamepad;
pub mod gesture;
pub mod layout;

pub use gamepad::{GamepadMapper, PadAction, PadButton, PadLayer, PadSnapshot};
pub use gesture::{
    AoeAimVisual, ClientSnapshot, MouseBtn, StickVisual, TouchAction, TouchEventPhase, TouchRouter,
};
pub use layout::{
    ButtonSpec, ButtonTone, EditBoxSpec, HudButtonId, HudGroup, HudLayout, HudMode, HudOffsets,
    Point, Rect, SafeInsets, StickGeometry, CONTEXT_MAIN_ACTION_SLOT, MAX_HUD_SCALE,
    MIN_HUD_SCALE, MOBILE_ACTION_SLOT_COUNT,
};
