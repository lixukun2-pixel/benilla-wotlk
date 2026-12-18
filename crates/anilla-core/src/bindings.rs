//! Canonical WoW 3.3.5a (build 12340) `Bindings.xml` command names driven by touch and gamepad.

pub const MOVE_FORWARD: &str = "MOVEFORWARD";
pub const MOVE_BACKWARD: &str = "MOVEBACKWARD";
pub const STRAFE_LEFT: &str = "STRAFELEFT";
pub const STRAFE_RIGHT: &str = "STRAFERIGHT";
pub const JUMP: &str = "JUMP";
pub const SIT_OR_STAND: &str = "SITORSTAND";
pub const TOGGLE_AUTORUN: &str = "TOGGLEAUTORUN";
pub const TOGGLE_SHEATH: &str = "TOGGLESHEATH";

pub const TARGET_NEAREST_ENEMY: &str = "TARGETNEARESTENEMY";
pub const ASSIST_TARGET: &str = "ASSISTTARGET";
pub const INTERACT_TARGET: &str = "INTERACTTARGET";
pub const FOCUS_TARGET: &str = "FOCUSTARGET";

pub const ACTION_BUTTONS: [&str; 12] = [
    "ACTIONBUTTON1",
    "ACTIONBUTTON2",
    "ACTIONBUTTON3",
    "ACTIONBUTTON4",
    "ACTIONBUTTON5",
    "ACTIONBUTTON6",
    "ACTIONBUTTON7",
    "ACTIONBUTTON8",
    "ACTIONBUTTON9",
    "ACTIONBUTTON10",
    "ACTIONBUTTON11",
    "ACTIONBUTTON12",
];

// 3.3.5a Wrath of the Lich King vehicle & interface panels.
pub const VEHICLE_EXIT: &str = "VEHICLEEXIT";
pub const TOGGLE_BACKPACK: &str = "TOGGLEBACKPACK";
pub const TOGGLE_CHARACTER: &str = "TOGGLECHARACTER0";
pub const TOGGLE_SPELLBOOK: &str = "TOGGLESPELLBOOK";
pub const TOGGLE_TALENTS: &str = "TOGGLETALENTS";
pub const TOGGLE_QUEST_LOG: &str = "TOGGLEQUESTLOG";
pub const TOGGLE_WORLD_MAP: &str = "TOGGLEWORLDMAP";
pub const TOGGLE_ACHIEVEMENT: &str = "TOGGLEACHIEVEMENT";
pub const TOGGLE_LFG: &str = "TOGGLELFGPARENT";
pub const TOGGLE_GAME_MENU: &str = "TOGGLEGAMEMENU";

pub const CAMERA_ZOOM_IN: &str = "CAMERAZOOMIN";
pub const CAMERA_ZOOM_OUT: &str = "CAMERAZOOMOUT";
