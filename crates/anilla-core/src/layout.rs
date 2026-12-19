//! 移动端触控 HUD 屏幕空间布局引擎（逻辑像素，左上角为原点，+Y 向下）。
//!
//! 严格对应终稿 V2 规格：
//! - 第一步：左下角常驻双层暗金摇杆（仅外环 1.15× 内接管），无固定奔跑键；上推 2 秒触发自动奔跑。
//! - 第二步：隐藏原版底栏，仅留最底边纤细经验进度条；右下整合大圆 + 左下 TAB / 右上盟友 / 右下跳跃；
//!   选中目标（或拖放放置物品）时弹出双层 12 格动作条（内弧 4 + 外弧 8）；摇杆右侧弧形 4 键按住切 2~5 条；
//!   切条右侧 3×2 常驻第 6 条前 6 格（槽 61~66）。
//! - 第三步：无 KB 软键盘按钮；小地图右下贴边竖排缩小版齿轮（Menu）与简笔画眼睛（HUD 显隐）；
//!   点击齿轮弹出缩小版 10 项原版图标圆形菜单（原版微型菜单去知识库 9 项 + 打开全部背包）。
//! - 第四步 + 追加：方案 A 底中紧凑聊天区（带展开/收起、打字气泡、无软键盘语音小喇叭）；
//!   圆形 10 格宠物动作条（中心宠物头像 + 下方 2 迷你键 + 外圈 8 圆）；
//!   ESC「编辑 HUD」全屏网格编辑（支持全部 9 个模块含玩家/目标框体自由移动与持久化锁定）。

use std::f32::consts::PI;

use crate::bindings;

/// 屏幕逻辑像素 2D 坐标或位移。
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

/// 逻辑像素矩形区域（左上角 + 宽高）。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self { x, y, w, h }
    }

    pub fn contains(self, p: Point) -> bool {
        p.x >= self.x && p.x <= self.x + self.w && p.y >= self.y && p.y <= self.y + self.h
    }

    pub fn center(self) -> Point {
        Point::new(self.x + self.w * 0.5, self.y + self.h * 0.5)
    }
}

/// 安全区内边距（逻辑像素，避开挖孔屏与底部手势条）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SafeInsets {
    pub left: f32,
    pub right: f32,
    pub top: f32,
    pub bottom: f32,
}

impl Default for SafeInsets {
    fn default() -> Self {
        Self {
            left: 34.0,
            right: 34.0,
            top: 14.0,
            bottom: 14.0,
        }
    }
}

/// HUD 当前全局展示模式。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum HudMode {
    /// 登录 / 选人 / 加载界面：不显示游戏 HUD 与 KB 悬浮按钮。
    #[default]
    Glue,
    /// 进入世界正常游玩。
    InWorld,
    /// 展开缩小版 10 项原版图标圆形菜单。
    RadialOpen,
    /// 点击眼睛隐藏全部触控 HUD，仅保留贴边斜线眼睛键一键恢复。
    Minimized,
    /// 新建角色片头过场动画或全屏电影播放中：禁用常规 HUD，仅在右上角显示一颗 ESC 跳过键。
    Cinematic,
    /// ESC 菜单「编辑 HUD」触发的全屏网格自由拖动模式。
    EditLayout,
}

/// 可在「编辑 HUD」模式下独立拖动并持久化保存的 9 个模块分组。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum HudGroup {
    Joystick,
    Bar6,
    CombatCluster,
    PetWheel,
    ChatBar,
    XpBar,
    PlayerFrame,
    TargetFrame,
    MinimapCluster,
}

impl HudGroup {
    pub const ALL: [Self; 9] = [
        Self::Joystick,
        Self::Bar6,
        Self::CombatCluster,
        Self::PetWheel,
        Self::ChatBar,
        Self::XpBar,
        Self::PlayerFrame,
        Self::TargetFrame,
        Self::MinimapCluster,
    ];

    pub const fn key(self) -> &'static str {
        match self {
            Self::Joystick => "joystick",
            Self::Bar6 => "bar6",
            Self::CombatCluster => "combat",
            Self::PetWheel => "petbar",
            Self::ChatBar => "chat",
            Self::XpBar => "xpbar",
            Self::PlayerFrame => "player",
            Self::TargetFrame => "target",
            Self::MinimapCluster => "minimap",
        }
    }

    pub const fn index(self) -> usize {
        match self {
            Self::Joystick => 0,
            Self::Bar6 => 1,
            Self::CombatCluster => 2,
            Self::PetWheel => 3,
            Self::ChatBar => 4,
            Self::XpBar => 5,
            Self::PlayerFrame => 6,
            Self::TargetFrame => 7,
            Self::MinimapCluster => 8,
        }
    }

    pub fn from_key(k: &str) -> Option<Self> {
        match k {
            "joystick" => Some(Self::Joystick),
            "bar6" => Some(Self::Bar6),
            "combat" => Some(Self::CombatCluster),
            "petbar" => Some(Self::PetWheel),
            "chat" => Some(Self::ChatBar),
            "xpbar" => Some(Self::XpBar),
            "player" => Some(Self::PlayerFrame),
            "target" => Some(Self::TargetFrame),
            "minimap" => Some(Self::MinimapCluster),
            _ => None,
        }
    }
}

/// 9 个 HUD 模块的用户自定义偏移（900p 基准逻辑像素，随实际分辨率等比缩放）。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct HudOffsets {
    pub deltas: [Point; 9],
}

impl HudOffsets {
    pub fn get(&self, group: HudGroup) -> Point {
        self.deltas[group.index()]
    }

    pub fn get_scaled(&self, group: HudGroup, scale: f32) -> Point {
        let d = self.deltas[group.index()];
        Point::new(d.x * scale, d.y * scale)
    }

    pub fn set(&mut self, group: HudGroup, delta_base: Point) {
        self.deltas[group.index()] = delta_base;
    }

    pub fn reset(&mut self) {
        self.deltas = [Point::ZERO; 9];
    }

    /// 序列化为简洁易读的文本配置（存入 `benilla-config/hud-layout.txt`）。
    pub fn serialize(&self) -> String {
        let mut out = String::from("# aNilla-WotLK HUD layout offsets (900p baseline)\n");
        for g in HudGroup::ALL {
            let p = self.get(g);
            out.push_str(&format!("{}={:.1},{:.1}\n", g.key(), p.x, p.y));
        }
        out
    }

    /// 从文本配置反序列化，忽略损坏或未知行。
    pub fn deserialize(text: &str) -> Self {
        let mut out = Self::default();
        for raw in text.lines() {
            let line = raw.trim().trim_start_matches('\u{feff}');
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let Some((k, v)) = line.split_once('=') else {
                continue;
            };
            let Some(group) = HudGroup::from_key(k.trim()) else {
                continue;
            };
            let Some((xs, ys)) = v.split_once(',') else {
                continue;
            };
            if let (Ok(x), Ok(y)) = (xs.trim().parse::<f32>(), ys.trim().parse::<f32>()) {
                if x.is_finite() && y.is_finite() {
                    out.set(group, Point::new(x.clamp(-1400.0, 1400.0), y.clamp(-850.0, 850.0)));
                }
            }
        }
        out
    }
}

/// 所有触控 HUD 按钮唯一标识。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum HudButtonId {
    // ── 小地图右下角贴边竖排双小键 ──
    Menu,
    HudToggle,

    // ── 摇杆右侧弧形 4 个按住切条按钮（2~5 条） ──
    PageHold2,
    PageHold3,
    PageHold4,
    PageHold5,

    // ── 第 6 条动作条拆出前 6 格（3×2 常驻：槽 61..=66） ──
    Bar6Slot(u8),

    // ── 选中目标 / 拖放时弹出的双层 12 格动作条（0..4 内弧，4..12 外弧） ──
    ActionArcSlot(u8),

    // ── 右下核心整合大圆 + 3 颗卫星键 + 载具退出 ──
    ContextMain,
    TargetEnemy,
    TargetFriend,
    Jump,
    VehicleExit,

    // ── 圆形 10 格宠物动作条（中心宠物头像 + 下方 2 迷你 + 外圈 8 圆） ──
    PetCenter,
    PetSlot(u8),

    // ── 缩小版 10 项原版图标圆形菜单（去知识库，含开全部背包） + 中心关闭 ──
    RadialChar,
    RadialSpell,
    RadialTalent,
    RadialAchieve,
    RadialQuest,
    RadialAllBags,
    RadialSocial,
    RadialPvp,
    RadialLfg,
    RadialEsc,
    RadialClose,

    // ── 底中方案 A 聊天区顶栏 3 键（展开/收起、打字气泡、无软键盘小喇叭语音） ──
    ChatExpand,
    ChatType,
    ChatVoice,

    // ── 编辑 HUD 模式顶部工具条 3 键 ──
    EditSnapToggle,
    EditReset,
    EditLockSave,

    // ── 片头过场动画专用右上角 ESC 跳过键（仅片头动画内显示，进游戏后隐藏） ──
    CinematicEsc,
}

impl HudButtonId {
    /// 按稳定绘制顺序枚举全部可能生成的 HUD 按钮实体。
    pub fn all() -> Vec<Self> {
        let mut v = Vec::with_capacity(60);
        v.push(Self::Menu);
        v.push(Self::HudToggle);
        v.push(Self::PageHold2);
        v.push(Self::PageHold3);
        v.push(Self::PageHold4);
        v.push(Self::PageHold5);
        for i in 0..6 {
            v.push(Self::Bar6Slot(i));
        }
        for i in 0..12 {
            v.push(Self::ActionArcSlot(i));
        }
        v.push(Self::ContextMain);
        v.push(Self::TargetEnemy);
        v.push(Self::TargetFriend);
        v.push(Self::Jump);
        v.push(Self::VehicleExit);
        v.push(Self::PetCenter);
        for i in 0..10 {
            v.push(Self::PetSlot(i));
        }
        v.push(Self::RadialChar);
        v.push(Self::RadialSpell);
        v.push(Self::RadialTalent);
        v.push(Self::RadialAchieve);
        v.push(Self::RadialQuest);
        v.push(Self::RadialAllBags);
        v.push(Self::RadialSocial);
        v.push(Self::RadialPvp);
        v.push(Self::RadialLfg);
        v.push(Self::RadialEsc);
        v.push(Self::RadialClose);
        v.push(Self::ChatExpand);
        v.push(Self::ChatType);
        v.push(Self::ChatVoice);
        v.push(Self::EditSnapToggle);
        v.push(Self::EditReset);
        v.push(Self::EditLockSave);
        v.push(Self::CinematicEsc);
        v
    }

    /// 绑定命令（无直接绑定的按钮由路由器或专用指令处理）。
    pub const fn command(self) -> Option<&'static str> {
        match self {
            Self::Jump => Some(bindings::JUMP),
            Self::TargetEnemy => Some(bindings::TARGET_NEAREST_ENEMY),
            Self::TargetFriend => Some(bindings::TARGET_NEAREST_FRIEND),
            Self::VehicleExit => Some(bindings::VEHICLE_EXIT),
            Self::RadialChar => Some(bindings::TOGGLE_CHARACTER),
            Self::RadialSpell => Some(bindings::TOGGLE_SPELLBOOK),
            Self::RadialTalent => Some(bindings::TOGGLE_TALENTS),
            Self::RadialAchieve => Some(bindings::TOGGLE_ACHIEVEMENT),
            Self::RadialQuest => Some(bindings::TOGGLE_QUEST_LOG),
            Self::RadialAllBags => Some(bindings::OPEN_ALL_BAGS),
            Self::RadialSocial => Some(bindings::TOGGLE_SOCIAL),
            Self::RadialPvp => Some(bindings::TOGGLE_PVP),
            Self::RadialLfg => Some(bindings::TOGGLE_LFG),
            Self::RadialEsc => Some(bindings::TOGGLE_GAME_MENU),
            _ => None,
        }
    }

    /// 按住类绑定按钮（手指按住期间保持 `SynthPress`，抬起释放）。
    pub const fn is_hold_binding(self) -> bool {
        matches!(self, Self::Jump)
    }

    /// 是否为左侧按住切换动作条页按钮，返回目标页码 `2..=5`。
    pub const fn page_hold_target(self) -> Option<u8> {
        match self {
            Self::PageHold2 => Some(2),
            Self::PageHold3 => Some(3),
            Self::PageHold4 => Some(4),
            Self::PageHold5 => Some(5),
            _ => None,
        }
    }

    /// 是否属于缩小版 10 项圆形菜单。
    pub const fn is_radial(self) -> bool {
        matches!(
            self,
            Self::RadialChar
                | Self::RadialSpell
                | Self::RadialTalent
                | Self::RadialAchieve
                | Self::RadialQuest
                | Self::RadialAllBags
                | Self::RadialSocial
                | Self::RadialPvp
                | Self::RadialLfg
                | Self::RadialEsc
                | Self::RadialClose
        )
    }

    /// 是否属于编辑模式顶部工具栏。
    pub const fn is_edit_toolbar(self) -> bool {
        matches!(
            self,
            Self::EditSnapToggle | Self::EditReset | Self::EditLockSave
        )
    }

    /// 若为动作条槽位，按当前激活页（`1..=5`）返回 1-based WoW 动作条槽号（`1..=66`）。
    pub const fn wow_action_slot(self, active_page: u8) -> Option<u8> {
        match self {
            Self::ActionArcSlot(idx) if idx < 12 => {
                let p = if active_page >= 1 && active_page <= 5 {
                    active_page
                } else {
                    1
                };
                Some((p - 1) * 12 + idx + 1)
            }
            Self::Bar6Slot(idx) if idx < 6 => Some(61 + idx),
            _ => None,
        }
    }
}

/// 按钮边框/强调色调。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ButtonTone {
    Gold,
    Steel,
    Emerald,
    Crimson,
    Slate,
}

/// 单个可见 HUD 按钮的几何描述。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ButtonSpec {
    pub id: HudButtonId,
    pub center: Point,
    pub radius: f32,
    pub tone: ButtonTone,
}

impl ButtonSpec {
    /// 宽容的 `1.15×` 圆形触控命中检测。
    pub fn contains(self, p: Point) -> bool {
        self.center.distance(p) <= self.radius * 1.15
    }
}

/// 常驻左下角摇杆几何信息。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct StickGeometry {
    pub center: Point,
    pub radius: f32,
    /// 摇杆正上方 2 秒蓄力弹出 `Auto Run` 图标的位置。
    pub autorun_badge_center: Point,
    pub autorun_badge_radius: f32,
}

impl StickGeometry {
    /// 仅外环 `1.15×` 范围内才接管摇杆触控，外环之外 100% 透传原版 UI。
    pub fn contains_hit(self, p: Point) -> bool {
        self.center.distance(p) <= self.radius * 1.15
    }
}

/// 编辑模式下各模块的可拖动高亮包围盒。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EditBoxSpec {
    pub group: HudGroup,
    pub rect: Rect,
}

/// 单帧完整 HUD 几何快照（供手势路由、渲染层及 Lua 原版框体偏移同步共用）。
#[derive(Clone, Debug)]
pub struct HudLayout {
    pub scale: f32,
    pub stick: StickGeometry,
    pub chat_rect: Rect,
    pub xp_bar_rect: Rect,
    pub minimap_hit_center: Point,
    pub minimap_hit_radius: f32,
    pub buttons: Vec<ButtonSpec>,
    pub edit_boxes: Vec<EditBoxSpec>,
}

/// 按 900p 基准计算等比缩放因子。
pub fn hud_scale(screen_h: f32) -> f32 {
    (screen_h / 900.0).clamp(0.55, 1.65)
}

/// 默认常驻摇杆外环半径。
pub fn stick_radius(screen_h: f32) -> f32 {
    102.0 * hud_scale(screen_h)
}

/// 计算当前帧全部 HUD 按钮、摇杆、聊天区、经验条及编辑框体几何。
#[allow(clippy::too_many_arguments)]
pub fn compute_layout(
    screen_w: f32,
    screen_h: f32,
    insets: SafeInsets,
    mode: HudMode,
    offsets: &HudOffsets,
    has_target: bool,
    cursor_carrying: bool,
    has_pet: bool,
    in_vehicle: bool,
    chat_expanded: bool,
) -> HudLayout {
    let s = hud_scale(screen_h);
    let mut buttons = Vec::with_capacity(56);
    let mut edit_boxes = Vec::with_capacity(9);

    // ── 1. 底边纤细经验进度条 ──
    let xp_off = offsets.get_scaled(HudGroup::XpBar, s);
    let xp_h = 14.0 * s;
    let xp_w = (screen_w - insets.left - insets.right).max(200.0 * s);
    let xp_bar_rect = Rect::new(
        insets.left + xp_off.x,
        screen_h - xp_h - 4.0 * s + xp_off.y,
        xp_w,
        xp_h,
    );

    // ── 2. 左下常驻摇杆 + 左侧弧形 2~5 切条 ──
    let stick_off = offsets.get_scaled(HudGroup::Joystick, s);
    let stick_r = stick_radius(screen_h);
    let stick_center = Point::new(
        insets.left + 128.0 * s + stick_off.x,
        screen_h - insets.bottom - 134.0 * s + stick_off.y,
    );
    let stick = StickGeometry {
        center: stick_center,
        radius: stick_r,
        autorun_badge_center: Point::new(stick_center.x, stick_center.y - stick_r - 58.0 * s),
        autorun_badge_radius: 30.0 * s,
    };

    // ── 3. 第 6 条 3×2 常驻格（位于切条右侧） ──
    let bar6_off = offsets.get_scaled(HudGroup::Bar6, s);
    let bar6_r = 29.0 * s;
    let bar6_step = 68.0 * s;
    let bar6_x0 = stick_center.x - stick_off.x + 252.0 * s + bar6_off.x;
    let bar6_y0 = screen_h - insets.bottom - 146.0 * s + bar6_off.y;

    // ── 4. 右下核心整合大圆 + 双层 12 格 + 3 颗卫星键 ──
    let combat_off = offsets.get_scaled(HudGroup::CombatCluster, s);
    let main_r = 64.0 * s;
    let main_center = Point::new(
        screen_w - insets.right - 166.0 * s + combat_off.x,
        screen_h - insets.bottom - 168.0 * s + combat_off.y,
    );

    // ── 5. 圆形 10 格宠物动作条 ──
    let pet_off = offsets.get_scaled(HudGroup::PetWheel, s);
    let pet_center = Point::new(
        bar6_x0 - bar6_off.x + bar6_step + pet_off.x,
        screen_h - insets.bottom - 368.0 * s + pet_off.y,
    );

    // ── 6. 方案 A 底中紧凑聊天区（夹在 3×2 与右下动作区之间，整体紧贴经验条上沿） ──
    let chat_off = offsets.get_scaled(HudGroup::ChatBar, s);
    let chat_w = (screen_w * 0.29).clamp(320.0 * s, 520.0 * s);
    let chat_h = if chat_expanded { 300.0 * s } else { 142.0 * s };
    let chat_left_default = (bar6_x0 - bar6_off.x + bar6_step * 2.0 + bar6_r + 24.0 * s)
        .min(screen_w * 0.42);
    // 紧贴底边经验条上沿（0px 缝隙）
    let chat_bottom = xp_bar_rect.y;
    let chat_rect = Rect::new(
        chat_left_default + chat_off.x,
        chat_bottom - chat_h + chat_off.y,
        chat_w,
        chat_h,
    );

    // ── 7. 小地图中心估算 + 右下角紧贴屏幕最右侧边缘竖排双小键（齿轮 Menu / 眼睛 HUD） ──
    let mini_off = offsets.get_scaled(HudGroup::MinimapCluster, s);
    let minimap_hit_radius = 74.0 * s;
    let minimap_hit_center = Point::new(
        screen_w - insets.right - 102.0 * s + mini_off.x,
        insets.top + 96.0 * s + mini_off.y,
    );
    let corner_r = 21.0 * s;
    // 紧贴右侧屏幕边缘（与右侧任务栏错开，绝不重合）
    let corner_x = (screen_w - corner_r - 6.0 * s + mini_off.x)
        .clamp(corner_r + 6.0, screen_w - corner_r - 4.0);
    let menu_center = Point::new(
        corner_x,
        (insets.top + 206.0 * s + mini_off.y).clamp(corner_r + 8.0, screen_h - corner_r * 3.5),
    );
    let eye_center = Point::new(corner_x, menu_center.y + 52.0 * s);

    if screen_w <= 1.0 || screen_h <= 1.0 || mode == HudMode::Glue {
        return HudLayout {
            scale: s,
            stick,
            chat_rect,
            xp_bar_rect,
            minimap_hit_center,
            minimap_hit_radius,
            buttons,
            edit_boxes,
        };
    }

    // ── 片头过场动画态：隐藏全部游戏 HUD，仅在右上角显示一颗 ESC 跳过按钮 ──
    if mode == HudMode::Cinematic {
        let esc_r = 28.0 * s;
        buttons.push(ButtonSpec {
            id: HudButtonId::CinematicEsc,
            center: Point::new(
                screen_w - insets.right - esc_r - 18.0 * s,
                insets.top + esc_r + 16.0 * s,
            ),
            radius: esc_r,
            tone: ButtonTone::Crimson,
        });
        return HudLayout {
            scale: s,
            stick,
            chat_rect,
            xp_bar_rect,
            minimap_hit_center,
            minimap_hit_radius,
            buttons,
            edit_boxes,
        };
    }

    // ── 隐藏 HUD 态：仅保留贴边斜线眼睛键一键恢复 ──
    if mode == HudMode::Minimized {
        buttons.push(ButtonSpec {
            id: HudButtonId::HudToggle,
            center: eye_center,
            radius: corner_r,
            tone: ButtonTone::Crimson,
        });
        return HudLayout {
            scale: s,
            stick,
            chat_rect,
            xp_bar_rect,
            minimap_hit_center,
            minimap_hit_radius,
            buttons,
            edit_boxes,
        };
    }

    // ── 正常游玩 / 圆形菜单 / 编辑 HUD 通用可见按钮 ──
    let is_edit = mode == HudMode::EditLayout;

    // 右上小地图右下角贴边竖排：上=小齿轮 Menu，下=简笔画眼睛 HUD
    buttons.push(ButtonSpec {
        id: HudButtonId::Menu,
        center: menu_center,
        radius: corner_r,
        tone: ButtonTone::Gold,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::HudToggle,
        center: eye_center,
        radius: corner_r,
        tone: ButtonTone::Slate,
    });

    // 摇杆右侧弧形 4 个按住切条按钮（2~5）
    let page_arc_r = stick_r + 68.0 * s;
    let page_btn_r = 26.0 * s;
    let page_angles_deg: [f32; 4] = [-50.0, -20.0, 10.0, 40.0];
    let page_ids = [
        HudButtonId::PageHold2,
        HudButtonId::PageHold3,
        HudButtonId::PageHold4,
        HudButtonId::PageHold5,
    ];
    for (&deg, id) in page_angles_deg.iter().zip(page_ids) {
        let rad = deg * PI / 180.0;
        buttons.push(ButtonSpec {
            id,
            center: Point::new(
                stick_center.x + page_arc_r * rad.cos(),
                stick_center.y + page_arc_r * rad.sin(),
            ),
            radius: page_btn_r,
            tone: ButtonTone::Gold,
        });
    }

    // 第 6 条拆出 6 格（3×2 常驻：槽 61..=66）
    for row in 0..2u8 {
        for col in 0..3u8 {
            let idx = row * 3 + col;
            buttons.push(ButtonSpec {
                id: HudButtonId::Bar6Slot(idx),
                center: Point::new(
                    bar6_x0 + f32::from(col) * bar6_step,
                    bar6_y0 + f32::from(row) * bar6_step,
                ),
                radius: bar6_r,
                tone: ButtonTone::Gold,
            });
        }
    }

    // 右下核心整合大圆 + 左下 TAB + 右上盟友 + 右下跳跃
    buttons.push(ButtonSpec {
        id: HudButtonId::ContextMain,
        center: main_center,
        radius: main_r,
        tone: ButtonTone::Gold,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::TargetEnemy,
        center: Point::new(main_center.x - 114.0 * s, main_center.y + 92.0 * s),
        radius: 30.0 * s,
        tone: ButtonTone::Crimson,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::TargetFriend,
        center: Point::new(main_center.x + 106.0 * s, main_center.y - 88.0 * s),
        radius: 28.0 * s,
        tone: ButtonTone::Emerald,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::Jump,
        center: Point::new(main_center.x + 104.0 * s, main_center.y + 90.0 * s),
        radius: 30.0 * s,
        tone: ButtonTone::Steel,
    });

    if in_vehicle {
        buttons.push(ButtonSpec {
            id: HudButtonId::VehicleExit,
            center: Point::new(main_center.x, main_center.y - 296.0 * s),
            radius: 32.0 * s,
            tone: ButtonTone::Crimson,
        });
    }

    // 双层同心弧 12 格动作条（仅在选中目标、光标抓起拖放物、或编辑 HUD 模式时显示）
    if has_target || cursor_carrying || is_edit {
        let inner_r = 142.0 * s;
        let inner_slot_r = 31.0 * s;
        let inner_angles: [f32; 4] = [192.0, 222.0, 252.0, 282.0];
        for (i, &deg) in inner_angles.iter().enumerate() {
            let rad = deg * PI / 180.0;
            buttons.push(ButtonSpec {
                id: HudButtonId::ActionArcSlot(i as u8),
                center: Point::new(
                    main_center.x + inner_r * rad.cos(),
                    main_center.y + inner_r * rad.sin(),
                ),
                radius: inner_slot_r,
                tone: ButtonTone::Gold,
            });
        }

        let outer_r = 228.0 * s;
        let outer_slot_r = 29.0 * s;
        let outer_angles: [f32; 8] = [166.0, 183.0, 200.0, 217.0, 234.0, 251.0, 268.0, 285.0];
        for (i, &deg) in outer_angles.iter().enumerate() {
            let rad = deg * PI / 180.0;
            buttons.push(ButtonSpec {
                id: HudButtonId::ActionArcSlot((i + 4) as u8),
                center: Point::new(
                    main_center.x + outer_r * rad.cos(),
                    main_center.y + outer_r * rad.sin(),
                ),
                radius: outer_slot_r,
                tone: ButtonTone::Gold,
            });
        }
    }

    // 圆形 10 格宠物动作条（有宠物或编辑模式时显示，100% 复刻参考截图几何）
    if has_pet || is_edit {
        buttons.push(ButtonSpec {
            id: HudButtonId::PetCenter,
            center: pet_center,
            radius: 36.0 * s,
            tone: ButtonTone::Steel,
        });
        // 外围 8 颗：对应 3.3.5a 宠物动作槽 3..=10（停留、4技能、主动/防御/被动）
        let pet_ring_r = 72.0 * s;
        let pet_outer_r = 21.0 * s;
        // 排布按参考图：停留(180°)、技能1(-90°)、技能2(-45°)、技能3(45°)、技能4(90°)、
        // 主动(135°)、防御(0°)、被动(-135°)
        let pet_outer_layout: [(u8, f32); 8] = [
            (2, 180.0),  // 槽3：停留
            (3, -90.0),  // 槽4：技能1
            (4, -45.0),  // 槽5：技能2
            (5, 45.0),   // 槽6：技能3
            (6, 90.0),   // 槽7：技能4
            (7, 135.0),  // 槽8：主动姿态
            (8, 0.0),    // 槽9：防御姿态
            (9, -135.0), // 槽10：被动姿态
        ];
        for (slot_idx, deg) in pet_outer_layout {
            let rad = deg * PI / 180.0;
            buttons.push(ButtonSpec {
                id: HudButtonId::PetSlot(slot_idx),
                center: Point::new(
                    pet_center.x + pet_ring_r * rad.cos(),
                    pet_center.y + pet_ring_r * rad.sin(),
                ),
                radius: pet_outer_r,
                tone: ButtonTone::Steel,
            });
        }
        // 中心下方紧贴 2 颗迷你键：槽 1 攻击（左下）+ 槽 2 跟随（右下）
        let pet_mini_r = 16.5 * s;
        buttons.push(ButtonSpec {
            id: HudButtonId::PetSlot(0),
            center: Point::new(pet_center.x - 18.0 * s, pet_center.y + 34.0 * s),
            radius: pet_mini_r,
            tone: ButtonTone::Crimson,
        });
        buttons.push(ButtonSpec {
            id: HudButtonId::PetSlot(1),
            center: Point::new(pet_center.x + 18.0 * s, pet_center.y + 34.0 * s),
            radius: pet_mini_r,
            tone: ButtonTone::Steel,
        });
    }

    // 底中聊天区右上角 3 颗操作按钮（展开/收起、打字气泡、无软键盘语音小喇叭）
    let chat_btn_r = 18.0 * s;
    let chat_btn_y = chat_rect.y + chat_btn_r + 6.0 * s;
    let voice_x = chat_rect.x + chat_rect.w - chat_btn_r - 8.0 * s;
    let type_x = voice_x - chat_btn_r * 2.0 - 8.0 * s;
    let expand_x = type_x - chat_btn_r * 2.0 - 8.0 * s;
    buttons.push(ButtonSpec {
        id: HudButtonId::ChatExpand,
        center: Point::new(expand_x, chat_btn_y),
        radius: chat_btn_r,
        tone: ButtonTone::Slate,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::ChatType,
        center: Point::new(type_x, chat_btn_y),
        radius: chat_btn_r,
        tone: ButtonTone::Gold,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::ChatVoice,
        center: Point::new(voice_x, chat_btn_y),
        radius: chat_btn_r,
        tone: ButtonTone::Emerald,
    });

    // 缩小版 10 项原版图标圆形菜单（居中弹出，轨道半径 142*s，紧凑不占地）
    if mode == HudMode::RadialOpen {
        let rc = Point::new(screen_w * 0.5, screen_h * 0.48);
        let ring_r = 142.0 * s;
        let item_r = 30.0 * s;
        let radial_items: [(HudButtonId, ButtonTone); 10] = [
            (HudButtonId::RadialChar, ButtonTone::Gold),
            (HudButtonId::RadialSpell, ButtonTone::Gold),
            (HudButtonId::RadialTalent, ButtonTone::Steel),
            (HudButtonId::RadialAchieve, ButtonTone::Gold),
            (HudButtonId::RadialQuest, ButtonTone::Gold),
            (HudButtonId::RadialAllBags, ButtonTone::Gold),
            (HudButtonId::RadialSocial, ButtonTone::Steel),
            (HudButtonId::RadialPvp, ButtonTone::Steel),
            (HudButtonId::RadialLfg, ButtonTone::Emerald),
            (HudButtonId::RadialEsc, ButtonTone::Crimson),
        ];
        buttons.push(ButtonSpec {
            id: HudButtonId::RadialClose,
            center: rc,
            radius: 32.0 * s,
            tone: ButtonTone::Slate,
        });
        for (idx, (id, tone)) in radial_items.into_iter().enumerate() {
            let deg = -90.0 + (idx as f32) * 36.0;
            let rad = deg * PI / 180.0;
            buttons.push(ButtonSpec {
                id,
                center: Point::new(rc.x + ring_r * rad.cos(), rc.y + ring_r * rad.sin()),
                radius: item_r,
                tone,
            });
        }
    }

    // 编辑 HUD 模式：顶部工具栏 3 键 + 全部 9 个模块拖动框
    if is_edit {
        let bar_y = insets.top + 38.0 * s;
        let cx = screen_w * 0.5;
        let tool_r = 26.0 * s;
        buttons.push(ButtonSpec {
            id: HudButtonId::EditSnapToggle,
            center: Point::new(cx - 110.0 * s, bar_y),
            radius: tool_r,
            tone: ButtonTone::Steel,
        });
        buttons.push(ButtonSpec {
            id: HudButtonId::EditReset,
            center: Point::new(cx, bar_y),
            radius: tool_r,
            tone: ButtonTone::Slate,
        });
        buttons.push(ButtonSpec {
            id: HudButtonId::EditLockSave,
            center: Point::new(cx + 110.0 * s, bar_y),
            radius: tool_r,
            tone: ButtonTone::Emerald,
        });

        let p_off = offsets.get_scaled(HudGroup::PlayerFrame, s);
        let t_off = offsets.get_scaled(HudGroup::TargetFrame, s);
        // 与 mobile_hud.rs 的 positionUnitFramesFromCache 使用同一套基准坐标，确保拖动框与真实头像精确对齐。
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::PlayerFrame,
            rect: Rect::new(
                14.0 * s + p_off.x,
                8.0 * s + p_off.y,
                232.0 * s,
                92.0 * s,
            ),
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::TargetFrame,
            rect: Rect::new(
                266.0 * s + t_off.x,
                8.0 * s + t_off.y,
                232.0 * s,
                92.0 * s,
            ),
        });
        // 右上大框架取「小地图圆面 + 右侧贴边齿轮与眼睛」三者的精确外接包围盒，彻底对齐不外溢。
        let mini_left = (minimap_hit_center.x - minimap_hit_radius - 16.0 * s)
            .min(menu_center.x - corner_r - 6.0 * s);
        let mini_top = (minimap_hit_center.y - minimap_hit_radius - 22.0 * s)
            .min(menu_center.y - corner_r - 6.0 * s);
        let mini_right = (minimap_hit_center.x + minimap_hit_radius + 16.0 * s)
            .max(menu_center.x + corner_r + 6.0 * s);
        let mini_bottom = (minimap_hit_center.y + minimap_hit_radius + 18.0 * s)
            .max(eye_center.y + corner_r + 8.0 * s);
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::MinimapCluster,
            rect: Rect::new(
                mini_left,
                mini_top,
                mini_right - mini_left,
                mini_bottom - mini_top,
            ),
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::Joystick,
            rect: Rect::new(
                stick_center.x - stick_r - 12.0 * s,
                stick_center.y - stick_r - 48.0 * s,
                stick_r * 2.0 + 108.0 * s,
                stick_r * 2.0 + 62.0 * s,
            ),
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::Bar6,
            rect: Rect::new(
                bar6_x0 - bar6_r - 10.0 * s,
                bar6_y0 - bar6_r - 10.0 * s,
                bar6_step * 2.0 + bar6_r * 2.0 + 20.0 * s,
                bar6_step + bar6_r * 2.0 + 20.0 * s,
            ),
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::PetWheel,
            rect: Rect::new(
                pet_center.x - 100.0 * s,
                pet_center.y - 100.0 * s,
                200.0 * s,
                200.0 * s,
            ),
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::ChatBar,
            rect: chat_rect,
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::CombatCluster,
            rect: Rect::new(
                main_center.x - 262.0 * s,
                main_center.y - 262.0 * s,
                404.0 * s,
                390.0 * s,
            ),
        });
        edit_boxes.push(EditBoxSpec {
            group: HudGroup::XpBar,
            rect: Rect::new(
                xp_bar_rect.x,
                xp_bar_rect.y - 10.0 * s,
                xp_bar_rect.w,
                xp_bar_rect.h + 20.0 * s,
            ),
        });
    }

    HudLayout {
        scale: s,
        stick,
        chat_rect,
        xp_bar_rect,
        minimap_hit_center,
        minimap_hit_radius,
        buttons,
        edit_boxes,
    }
}
