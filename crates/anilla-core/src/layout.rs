//! Screen-space mobile HUD layout model (logical pixels, origin at top-left, +Y down).

use crate::bindings;

/// 2D point or offset in logical screen pixels.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub x: f32,
    pub y: f32,
}

impl Point {
    pub const ZERO: Self = Self { x: 0.0, y: 0.0 };

    pub const fn new(x: f32, y: f32) -> Self {
        Self { x, y }
    }

    pub fn distance(self, other: Self) -> f32 {
        let dx = self.x - other.x;
        let dy = self.y - other.y;
        (dx * dx + dy * dy).sqrt()
    }

    pub fn length(self) -> f32 {
        (self.x * self.x + self.y * self.y).sqrt()
    }

    pub fn sub(self, other: Self) -> Self {
        Self::new(self.x - other.x, self.y - other.y)
    }

    pub fn add(self, other: Self) -> Self {
        Self::new(self.x + other.x, self.y + other.y)
    }
}

/// Safe-area margins (in logical pixels) to keep touch controls clear of camera cutouts and gesture bars.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SafeInsets {
    pub left: f32,
    pub right: f32,
    pub top: f32,
    pub bottom: f32,
}

impl Default for SafeInsets {
    fn default() -> Self {
        // Sensible landscape phone defaults (left/right camera notch + bottom gesture pill).
        Self {
            left: 34.0,
            right: 34.0,
            top: 16.0,
            bottom: 20.0,
        }
    }
}

/// Overall HUD display state.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum HudMode {
    /// Login / realm select / character select / loading screen: only soft-keyboard button shown.
    #[default]
    Glue,
    /// Active in-world gameplay HUD.
    InWorld,
    /// In-world HUD with the 3.3.5a radial panel menu expanded.
    RadialOpen,
    /// User collapsed gameplay buttons to a minimal corner strip (e.g. while using keyboard/mouse).
    Minimized,
}

/// Every touch HUD button identity.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum HudButtonId {
    Jump,
    Interact,
    Target,
    AutoRun,
    Action1,
    Action2,
    Action3,
    Action4,
    VehicleExit,
    Menu,
    Keyboard,
    HudToggle,
    RadialBag,
    RadialChar,
    RadialSpell,
    RadialTalent,
    RadialQuest,
    RadialMap,
    RadialLfg,
    RadialEsc,
}

impl HudButtonId {
    /// Every possible button ID in stable draw order.
    pub const ALL: [Self; 20] = [
        Self::Jump,
        Self::Interact,
        Self::Target,
        Self::AutoRun,
        Self::Action1,
        Self::Action2,
        Self::Action3,
        Self::Action4,
        Self::VehicleExit,
        Self::Menu,
        Self::Keyboard,
        Self::HudToggle,
        Self::RadialBag,
        Self::RadialChar,
        Self::RadialSpell,
        Self::RadialTalent,
        Self::RadialQuest,
        Self::RadialMap,
        Self::RadialLfg,
        Self::RadialEsc,
    ];

    /// Short crisp ASCII/glyph label rendered inside the button medallion.
    pub const fn label(self) -> &'static str {
        match self {
            Self::Jump => "JMP",
            Self::Interact => "USE",
            Self::Target => "TAB",
            Self::AutoRun => "RUN",
            Self::Action1 => "1",
            Self::Action2 => "2",
            Self::Action3 => "3",
            Self::Action4 => "4",
            Self::VehicleExit => "EXIT",
            Self::Menu => "MENU",
            Self::Keyboard => "KB",
            Self::HudToggle => "HUD",
            Self::RadialBag => "BAG",
            Self::RadialChar => "CHR",
            Self::RadialSpell => "SPL",
            Self::RadialTalent => "TAL",
            Self::RadialQuest => "QST",
            Self::RadialMap => "MAP",
            Self::RadialLfg => "LFG",
            Self::RadialEsc => "ESC",
        }
    }

    /// WoW `Bindings.xml` command invoked by this button (`None` for local HUD toggles).
    pub const fn command(self) -> Option<&'static str> {
        match self {
            Self::Jump => Some(bindings::JUMP),
            Self::Interact => Some(bindings::INTERACT_TARGET),
            Self::Target => Some(bindings::TARGET_NEAREST_ENEMY),
            Self::AutoRun => Some(bindings::TOGGLE_AUTORUN),
            Self::Action1 => Some(bindings::ACTION_BUTTONS[0]),
            Self::Action2 => Some(bindings::ACTION_BUTTONS[1]),
            Self::Action3 => Some(bindings::ACTION_BUTTONS[2]),
            Self::Action4 => Some(bindings::ACTION_BUTTONS[3]),
            Self::VehicleExit => Some(bindings::VEHICLE_EXIT),
            Self::Menu | Self::Keyboard | Self::HudToggle => None,
            Self::RadialBag => Some(bindings::TOGGLE_BACKPACK),
            Self::RadialChar => Some(bindings::TOGGLE_CHARACTER),
            Self::RadialSpell => Some(bindings::TOGGLE_SPELLBOOK),
            Self::RadialTalent => Some(bindings::TOGGLE_TALENTS),
            Self::RadialQuest => Some(bindings::TOGGLE_QUEST_LOG),
            Self::RadialMap => Some(bindings::TOGGLE_WORLD_MAP),
            Self::RadialLfg => Some(bindings::TOGGLE_LFG),
            Self::RadialEsc => Some(bindings::TOGGLE_GAME_MENU),
        }
    }

    /// True if holding the button keeps the WoW binding held until finger release (`runOnUp`).
    pub const fn is_hold(self) -> bool {
        matches!(
            self,
            Self::Jump | Self::Action1 | Self::Action2 | Self::Action3 | Self::Action4
        )
    }

    /// True for buttons inside the collapsible 3.3.5a radial menu.
    pub const fn is_radial(self) -> bool {
        matches!(
            self,
            Self::RadialBag
                | Self::RadialChar
                | Self::RadialSpell
                | Self::RadialTalent
                | Self::RadialQuest
                | Self::RadialMap
                | Self::RadialLfg
                | Self::RadialEsc
        )
    }
}

/// Visual accent palette for procedural button rendering.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ButtonTone {
    /// Warm gold rim — primary movement / jump / skills.
    Gold,
    /// Steel blue rim — targeting / interaction / radial panels.
    Steel,
    /// Emerald rim — auto-run & positive toggles.
    Emerald,
    /// Crimson rim — urgent vehicle exit / ESC.
    Crimson,
    /// Subtle slate — compact utility pills (KB / HUD / MENU).
    Slate,
}

/// Resolved geometry for one visible HUD button.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ButtonSpec {
    pub id: HudButtonId,
    pub center: Point,
    pub radius: f32,
    pub tone: ButtonTone,
}

impl ButtonSpec {
    /// Generous circular hit test (`1.15x` radius) for comfortable thumb tapping.
    pub fn contains(self, p: Point) -> bool {
        self.center.distance(p) <= self.radius * 1.15
    }
}

/// Compute active touch HUD button geometry for the current screen size and mode.
pub fn compute_layout(
    screen_w: f32,
    screen_h: f32,
    insets: SafeInsets,
    mode: HudMode,
    in_vehicle: bool,
) -> Vec<ButtonSpec> {
    if screen_w <= 1.0 || screen_h <= 1.0 {
        return Vec::new();
    }
    // Scale proportionally to screen height, normalized to a 900 px landscape baseline.
    let s = (screen_h / 900.0).clamp(0.55, 1.65);
    let util_r = 25.0 * s;
    let util_y = insets.top + util_r + 10.0 * s;
    // Keep top-right utility strip clear of WoW's top-right Minimap (~210 px wide at 900p).
    let util_right = screen_w - insets.right - 225.0 * s;

    let mut out = Vec::with_capacity(20);

    // Keyboard pill is always available (login credentials, character creation, in-world chat).
    if mode == HudMode::Glue {
        out.push(ButtonSpec {
            id: HudButtonId::Keyboard,
            center: Point::new(screen_w - insets.right - util_r - 12.0 * s, util_y),
            radius: util_r,
            tone: ButtonTone::Slate,
        });
        return out;
    }

    // Compact utility strip (top-right, left of minimap).
    out.push(ButtonSpec {
        id: HudButtonId::HudToggle,
        center: Point::new(util_right, util_y),
        radius: util_r,
        tone: ButtonTone::Slate,
    });
    out.push(ButtonSpec {
        id: HudButtonId::Keyboard,
        center: Point::new(util_right - 60.0 * s, util_y),
        radius: util_r,
        tone: ButtonTone::Slate,
    });

    if mode == HudMode::Minimized {
        return out;
    }

    out.push(ButtonSpec {
        id: HudButtonId::Menu,
        center: Point::new(util_right - 120.0 * s, util_y),
        radius: util_r,
        tone: ButtonTone::Gold,
    });

    // Bottom-right ergonomic thumb cluster (cleared above the WoW bottom-right bag/micro bar).
    let anchor_x = screen_w - insets.right - 74.0 * s;
    let anchor_y = screen_h - insets.bottom - 128.0 * s;

    let jump_r = 44.0 * s;
    let secondary_r = 35.0 * s;
    let skill_r = 34.0 * s;

    out.push(ButtonSpec {
        id: HudButtonId::Jump,
        center: Point::new(anchor_x, anchor_y),
        radius: jump_r,
        tone: ButtonTone::Gold,
    });
    out.push(ButtonSpec {
        id: HudButtonId::Interact,
        center: Point::new(anchor_x - 102.0 * s, anchor_y + 16.0 * s),
        radius: secondary_r,
        tone: ButtonTone::Steel,
    });
    out.push(ButtonSpec {
        id: HudButtonId::Target,
        center: Point::new(anchor_x - 178.0 * s, anchor_y - 24.0 * s),
        radius: secondary_r,
        tone: ButtonTone::Steel,
    });

    // Skills 1..4 arranged in a natural right-thumb arc around Jump.
    out.push(ButtonSpec {
        id: HudButtonId::Action1,
        center: Point::new(anchor_x - 108.0 * s, anchor_y - 78.0 * s),
        radius: skill_r,
        tone: ButtonTone::Gold,
    });
    out.push(ButtonSpec {
        id: HudButtonId::Action2,
        center: Point::new(anchor_x - 62.0 * s, anchor_y - 148.0 * s),
        radius: skill_r,
        tone: ButtonTone::Gold,
    });
    out.push(ButtonSpec {
        id: HudButtonId::Action3,
        center: Point::new(anchor_x + 12.0 * s, anchor_y - 188.0 * s),
        radius: skill_r,
        tone: ButtonTone::Gold,
    });
    out.push(ButtonSpec {
        id: HudButtonId::Action4,
        center: Point::new(anchor_x - 146.0 * s, anchor_y - 156.0 * s),
        radius: skill_r,
        tone: ButtonTone::Gold,
    });

    // Left-side Auto-Run pill tucked comfortably above the floating joystick zone.
    out.push(ButtonSpec {
        id: HudButtonId::AutoRun,
        center: Point::new(insets.left + 48.0 * s, screen_h * 0.44),
        radius: 30.0 * s,
        tone: ButtonTone::Emerald,
    });

    // Dynamic 3.3.5a Vehicle Exit button (only shown while seated in a vehicle).
    if in_vehicle {
        out.push(ButtonSpec {
            id: HudButtonId::VehicleExit,
            center: Point::new(anchor_x - 194.0 * s, anchor_y - 106.0 * s),
            radius: 34.0 * s,
            tone: ButtonTone::Crimson,
        });
    }

    // 3.3.5a 8-way radial panel wheel when MENU is open.
    if mode == HudMode::RadialOpen {
        let cx = screen_w * 0.54;
        let cy = screen_h * 0.48;
        let ring_r = 128.0 * s;
        let item_r = 34.0 * s;
        let items: [(HudButtonId, ButtonTone); 8] = [
            (HudButtonId::RadialBag, ButtonTone::Gold),
            (HudButtonId::RadialChar, ButtonTone::Steel),
            (HudButtonId::RadialSpell, ButtonTone::Steel),
            (HudButtonId::RadialTalent, ButtonTone::Steel),
            (HudButtonId::RadialQuest, ButtonTone::Gold),
            (HudButtonId::RadialMap, ButtonTone::Emerald),
            (HudButtonId::RadialLfg, ButtonTone::Steel),
            (HudButtonId::RadialEsc, ButtonTone::Crimson),
        ];
        for (i, (id, tone)) in items.into_iter().enumerate() {
            let angle = -std::f32::consts::FRAC_PI_2
                + (i as f32) * (std::f32::consts::TAU / 8.0);
            out.push(ButtonSpec {
                id,
                center: Point::new(cx + ring_r * angle.cos(), cy + ring_r * angle.sin()),
                radius: item_r,
                tone,
            });
        }
    }

    out
}

/// Returns whether a touch start position sits inside the left floating joystick zone.
pub fn in_stick_zone(p: Point, screen_w: f32, screen_h: f32, insets: SafeInsets) -> bool {
    p.x >= insets.left * 0.5
        && p.x <= screen_w * 0.36
        && p.y >= screen_h * 0.24
        && p.y <= screen_h - insets.bottom - 18.0
}

/// Recommended floating joystick outer ring radius in logical pixels.
pub fn stick_radius(screen_h: f32) -> f32 {
    let s = (screen_h / 900.0).clamp(0.55, 1.65);
    76.0 * s
}
