//! 移动端触控 HUD 屏幕空间布局引擎（逻辑像素，左上角为原点，+Y 向下）。
//!
//! 严格对应 DRWOW 终稿与全模块可缩放编辑规格：
//! - 左下角常驻双层暗金摇杆（仅外环 1.15× 内接管），无固定奔跑键；上推 2 秒触发自动奔跑；
//! - 右下整合大圆绑定原生动作槽 67（支持拖入任意技能/宏/物品，空槽兜底回退默认普攻，靠近 NPC/拾取自动切交互）+
//!   左下 TAB / 右上盟友 / 右下跳跃；选中目标或抓起拖放物时弹出双层 12 格动作条；摇杆右侧弧形 2~5 按住切条；
//!   切条右侧 3×2 常驻第 6 条前 6 格（槽 61~66）；
//! - 独立「菜单/眼睛」模块贴屏幕右边缘，点击齿轮弹出缩小版 10 项原版图标圆形菜单；
//! - 底中紧凑聊天区（带展开/收起、打字气泡、无软键盘语音小喇叭）与圆形 10 格宠物动作条；
//! - ESC「编辑 HUD」全屏网格编辑：支持全部 16 个模块（含玩家/目标/队伍/团队/施法条/小地图/增益/减益/菜单眼睛/AOE 取消等）
//!   自由拖动、60%~160% 独立缩放、未出现 HUD 中文占位标注与持久化保存。

use std::f32::consts::PI;

use crate::bindings;

/// 右下整合大圆绑定的 WoW 原生 1-based 动作槽位（第 6 页第 7 格，空槽回退自动攻击）。
pub const CONTEXT_MAIN_ACTION_SLOT: u8 = 67;

/// 移动端轮询的 WoW 动作槽位总数（1..=60 为第 1~5 页，61..=66 为 3×2 常驻栏，67 为大圆专属槽）。
pub const MOBILE_ACTION_SLOT_COUNT: usize = 67;

/// 编辑 HUD 单个模块缩放倍率下限（60%）。
pub const MIN_HUD_SCALE: f32 = 0.60;

/// 编辑 HUD 单个模块缩放倍率上限（160%）。
pub const MAX_HUD_SCALE: f32 = 1.60;

/// 编辑 HUD 缩放按钮步进（5%）。
pub const HUD_SCALE_STEP: f32 = 0.05;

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

    pub fn area(self) -> f32 {
        self.w.max(0.0) * self.h.max(0.0)
    }
}

/// 安全区内边距（逻辑像素，避开边缘与底部手势条）。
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
    /// 打开手游大面板（背包/人物/商人/任务等）且未拖放物品时：自动隐藏战斗 HUD 防遮挡，仅保留右侧贴边菜单与眼睛键。
    PanelYield,
    /// 新建角色片头过场动画或全屏电影播放中：禁用常规 HUD，仅在右上角显示一颗 ESC 跳过键。
    Cinematic,
    /// ESC 菜单「编辑 HUD」触发的全屏网格自由拖动与缩放模式。
    EditLayout,
}

/// 可在「编辑 HUD」模式下独立拖动、调节大小并持久化保存的全部 16 个模块分组。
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
    SysButtons,
    PartyFrames,
    RaidFrames,
    CastBar,
    BuffFrame,
    DebuffFrame,
    AoeCancel,
}

impl HudGroup {
    pub const COUNT: usize = 16;

    pub const ALL: [Self; Self::COUNT] = [
        Self::Joystick,
        Self::Bar6,
        Self::CombatCluster,
        Self::PetWheel,
        Self::ChatBar,
        Self::XpBar,
        Self::PlayerFrame,
        Self::TargetFrame,
        Self::MinimapCluster,
        Self::SysButtons,
        Self::PartyFrames,
        Self::RaidFrames,
        Self::CastBar,
        Self::BuffFrame,
        Self::DebuffFrame,
        Self::AoeCancel,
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
            Self::SysButtons => "sysbtn",
            Self::PartyFrames => "party",
            Self::RaidFrames => "raid",
            Self::CastBar => "castbar",
            Self::BuffFrame => "buffs",
            Self::DebuffFrame => "debuffs",
            Self::AoeCancel => "aoe_cancel",
        }
    }

    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Joystick => "摇杆与切条",
            Self::Bar6 => "快捷栏 3×2",
            Self::CombatCluster => "右侧动作区",
            Self::PetWheel => "宠物动作条",
            Self::ChatBar => "聊天区",
            Self::XpBar => "底边经验条",
            Self::PlayerFrame => "玩家框体",
            Self::TargetFrame => "目标框体",
            Self::MinimapCluster => "小地图",
            Self::SysButtons => "菜单与眼睛",
            Self::PartyFrames => "队伍框体",
            Self::RaidFrames => "团队框体",
            Self::CastBar => "施法条",
            Self::BuffFrame => "增益 Buff",
            Self::DebuffFrame => "减益 Debuff",
            Self::AoeCancel => "AOE 取消",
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
            Self::SysButtons => 9,
            Self::PartyFrames => 10,
            Self::RaidFrames => 11,
            Self::CastBar => 12,
            Self::BuffFrame => 13,
            Self::DebuffFrame => 14,
            Self::AoeCancel => 15,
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
            "sysbtn" => Some(Self::SysButtons),
            "party" => Some(Self::PartyFrames),
            "raid" => Some(Self::RaidFrames),
            "castbar" => Some(Self::CastBar),
            "buffs" => Some(Self::BuffFrame),
            "debuffs" => Some(Self::DebuffFrame),
            "aoe_cancel" => Some(Self::AoeCancel),
            _ => None,
        }
    }

    /// 是否需要把坐标与缩放同步给 Lua 原版 / DragonUI / 插件框体。
    pub const fn is_stock_frame(self) -> bool {
        matches!(
            self,
            Self::PlayerFrame
                | Self::TargetFrame
                | Self::MinimapCluster
                | Self::ChatBar
                | Self::PartyFrames
                | Self::RaidFrames
                | Self::CastBar
                | Self::BuffFrame
                | Self::DebuffFrame
        )
    }
}

/// 16 个 HUD 模块的用户自定义偏移（900p 基准逻辑像素）与独立缩放倍率（0.60~1.60）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct HudOffsets {
    pub deltas: [Point; HudGroup::COUNT],
    pub scales: [f32; HudGroup::COUNT],
}

impl Default for HudOffsets {
    fn default() -> Self {
        Self {
            deltas: [Point::ZERO; HudGroup::COUNT],
            scales: [1.0; HudGroup::COUNT],
        }
    }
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

    pub fn scale(&self, group: HudGroup) -> f32 {
        let s = self.scales[group.index()];
        if s.is_finite() {
            s.clamp(MIN_HUD_SCALE, MAX_HUD_SCALE)
        } else {
            1.0
        }
    }

    pub fn set_scale(&mut self, group: HudGroup, scale: f32) {
        if scale.is_finite() {
            self.scales[group.index()] = scale.clamp(MIN_HUD_SCALE, MAX_HUD_SCALE);
        }
    }

    pub fn step_scale(&mut self, group: HudGroup, delta: f32) -> f32 {
        let cur = self.scale(group);
        let next = ((cur + delta) / HUD_SCALE_STEP).round() * HUD_SCALE_STEP;
        let clamped = next.clamp(MIN_HUD_SCALE, MAX_HUD_SCALE);
        self.scales[group.index()] = clamped;
        clamped
    }

    pub fn reset_group(&mut self, group: HudGroup) {
        let i = group.index();
        self.deltas[i] = Point::ZERO;
        self.scales[i] = 1.0;
    }

    pub fn reset(&mut self) {
        self.deltas = [Point::ZERO; HudGroup::COUNT];
        self.scales = [1.0; HudGroup::COUNT];
    }

    /// 序列化为简洁易读的文本配置（存入 `benilla-config/hud-layout.txt`）。
    pub fn serialize(&self) -> String {
        let mut out = String::from("# DRWOW HUD layout offsets & scales (900p baseline)\n");
        for g in HudGroup::ALL {
            let p = self.get(g);
            let sc = self.scale(g);
            out.push_str(&format!("{}={:.1},{:.1},{:.2}\n", g.key(), p.x, p.y, sc));
        }
        out
    }

    /// 从文本配置反序列化，完全向后兼容旧版 `key=dx,dy` 格式，忽略损坏或未知行。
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
            let mut parts = v.split(',');
            let (Some(xs), Some(ys)) = (parts.next(), parts.next()) else {
                continue;
            };
            if let (Ok(x), Ok(y)) = (xs.trim().parse::<f32>(), ys.trim().parse::<f32>()) {
                if x.is_finite() && y.is_finite() {
                    out.set(
                        group,
                        Point::new(x.clamp(-1400.0, 1400.0), y.clamp(-850.0, 850.0)),
                    );
                }
            }
            if let Some(ss) = parts.next() {
                if let Ok(sc) = ss.trim().parse::<f32>() {
                    if sc.is_finite() {
                        out.set_scale(group, sc);
                    }
                }
            }
        }
        out
    }
}

/// 所有触控 HUD 按钮唯一标识。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum HudButtonId {
    // ── 独立「菜单与眼睛」竖排双小键 ──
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

    // ── 右下核心整合大圆（绑定槽 67 + 情境智能交互）+ 3 颗卫星键 + 载具退出 ──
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

    // ── 编辑 HUD 模式顶部工具条 6 键（吸附、缩小、放大、重置此项、重置全部、锁定保存） ──
    EditSnapToggle,
    EditScaleDown,
    EditScaleUp,
    EditResetOne,
    EditReset,
    EditLockSave,

    // ── 片头过场动画专用右上角 ESC 跳过键（仅片头动画内显示，进游戏后隐藏） ──
    CinematicEsc,

    // ── AOE 地面滑动瞄准专用红色取消圆叉（仅 AOE 瞄准态或编辑 HUD 预览时显示） ──
    AoeCancel,
}

impl HudButtonId {
    /// 按稳定绘制顺序枚举全部可能生成的 HUD 按钮实体。
    pub fn all() -> Vec<Self> {
        let mut v = Vec::with_capacity(64);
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
        v.push(Self::EditScaleDown);
        v.push(Self::EditScaleUp);
        v.push(Self::EditResetOne);
        v.push(Self::EditReset);
        v.push(Self::EditLockSave);
        v.push(Self::CinematicEsc);
        v.push(Self::AoeCancel);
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
            Self::EditSnapToggle
                | Self::EditScaleDown
                | Self::EditScaleUp
                | Self::EditResetOne
                | Self::EditReset
                | Self::EditLockSave
        )
    }

    /// 若为动作条槽位（含右下整合大圆专属槽 67），按当前激活页（`1..=5`）返回 1-based WoW 动作条槽号（`1..=67`）。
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
            Self::ContextMain => Some(CONTEXT_MAIN_ACTION_SLOT),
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

/// 编辑模式下各模块的可拖动/可缩放高亮包围盒。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EditBoxSpec {
    pub group: HudGroup,
    pub rect: Rect,
    /// 右下角缩放手柄中心（逻辑像素）。
    pub resize_handle: Point,
    /// 右下角缩放手柄基础视觉半径（逻辑像素）。
    pub resize_radius: f32,
}

impl EditBoxSpec {
    /// 宽容的右下角缩放手柄命中检测（便于单指斜拉缩放）。
    pub fn contains_resize_handle(self, p: Point) -> bool {
        self.resize_handle.distance(p) <= self.resize_radius * 1.65
    }
}

/// 单帧完整 HUD 几何快照（供手势路由、渲染层及 Lua 原版/DragonUI 框体同步共用）。
#[derive(Clone, Debug)]
pub struct HudLayout {
    pub scale: f32,
    pub stick: StickGeometry,
    pub chat_rect: Rect,
    pub xp_bar_rect: Rect,
    pub minimap_hit_center: Point,
    pub minimap_hit_radius: f32,
    /// AOE 滑动瞄准红色取消圆叉当前中心与半径（受「编辑 HUD」自定义拖放与缩放控制）。
    pub aoe_cancel_center: Point,
    pub aoe_cancel_radius: f32,
    /// 全部 16 个模块的当前逻辑像素包围盒（单一事实来源，编辑态与正常游玩态完全一致）。
    pub group_rects: [Rect; HudGroup::COUNT],
    pub buttons: Vec<ButtonSpec>,
    pub edit_boxes: Vec<EditBoxSpec>,
}

impl HudLayout {
    pub fn group_rect(&self, group: HudGroup) -> Rect {
        self.group_rects[group.index()]
    }
}

/// 按 900p 基准计算等比缩放因子。
pub fn hud_scale(screen_h: f32) -> f32 {
    (screen_h / 900.0).clamp(0.55, 1.65)
}

/// 默认常驻摇杆外环半径。
pub fn stick_radius(screen_h: f32) -> f32 {
    102.0 * hud_scale(screen_h)
}

/// 计算当前帧全部 16 个 HUD 模块的几何、按钮、摇杆、聊天区、经验条及编辑框。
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
    aoe_aiming: bool,
) -> HudLayout {
    let s = hud_scale(screen_h);
    let mut buttons = Vec::with_capacity(64);
    let mut edit_boxes = Vec::with_capacity(HudGroup::COUNT);
    let mut group_rects = [Rect::default(); HudGroup::COUNT];

    // ── 1. 底边纤细经验进度条 ──
    let xp_off = offsets.get_scaled(HudGroup::XpBar, s);
    let xp_user_s = offsets.scale(HudGroup::XpBar);
    let xp_h = 14.0 * s * xp_user_s;
    let base_xp_w = (screen_w - insets.left - insets.right).max(200.0 * s);
    let xp_w = (base_xp_w * xp_user_s).clamp(180.0 * s, (screen_w - 8.0).max(180.0 * s));
    let xp_bar_rect = Rect::new(
        (screen_w - xp_w) * 0.5 + xp_off.x,
        screen_h - xp_h - 4.0 * s + xp_off.y,
        xp_w,
        xp_h,
    );
    group_rects[HudGroup::XpBar.index()] = Rect::new(
        xp_bar_rect.x,
        xp_bar_rect.y - 10.0 * s,
        xp_bar_rect.w,
        xp_bar_rect.h + 20.0 * s,
    );

    // ── 2. 左下常驻摇杆 + 右侧弧形 2~5 切条 ──
    let stick_off = offsets.get_scaled(HudGroup::Joystick, s);
    let js = s * offsets.scale(HudGroup::Joystick);
    let stick_r = 102.0 * js;
    let stick_base_x = insets.left + 128.0 * s;
    let stick_base_y = screen_h - insets.bottom - 134.0 * s;
    let stick_center = Point::new(stick_base_x + stick_off.x, stick_base_y + stick_off.y);
    let stick = StickGeometry {
        center: stick_center,
        radius: stick_r,
        autorun_badge_center: Point::new(stick_center.x, stick_center.y - stick_r - 58.0 * js),
        autorun_badge_radius: 30.0 * js,
    };
    group_rects[HudGroup::Joystick.index()] = Rect::new(
        stick_center.x - stick_r - 12.0 * js,
        stick_center.y - stick_r - 44.0 * js,
        stick_r * 2.0 + 108.0 * js,
        stick_r * 2.0 + 58.0 * js,
    );

    // ── 3. 第 6 条 3×2 常驻格（围绕自身中心缩放） ──
    let bar6_off = offsets.get_scaled(HudGroup::Bar6, s);
    let b6s = s * offsets.scale(HudGroup::Bar6);
    let bar6_r = 29.0 * b6s;
    let bar6_step = 68.0 * b6s;
    let bar6_cx = stick_base_x + 252.0 * s + 68.0 * s + bar6_off.x;
    let bar6_cy = screen_h - insets.bottom - 146.0 * s + 34.0 * s + bar6_off.y;
    let bar6_x0 = bar6_cx - bar6_step;
    let bar6_y0 = bar6_cy - bar6_step * 0.5;
    group_rects[HudGroup::Bar6.index()] = Rect::new(
        bar6_x0 - bar6_r - 10.0 * b6s,
        bar6_y0 - bar6_r - 10.0 * b6s,
        bar6_step * 2.0 + bar6_r * 2.0 + 20.0 * b6s,
        bar6_step + bar6_r * 2.0 + 20.0 * b6s,
    );

    // ── 4. 右下核心整合大圆 + 双层 12 格 + 3 颗卫星键 ──
    let combat_off = offsets.get_scaled(HudGroup::CombatCluster, s);
    let cbs = s * offsets.scale(HudGroup::CombatCluster);
    let main_r = 64.0 * cbs;
    let main_center = Point::new(
        screen_w - insets.right - 166.0 * s + combat_off.x,
        screen_h - insets.bottom - 168.0 * s + combat_off.y,
    );
    group_rects[HudGroup::CombatCluster.index()] = Rect::new(
        main_center.x - 262.0 * cbs,
        main_center.y - 262.0 * cbs,
        404.0 * cbs,
        390.0 * cbs,
    );

    // ── 5. 圆形 10 格宠物动作条 ──
    let pet_off = offsets.get_scaled(HudGroup::PetWheel, s);
    let ps = s * offsets.scale(HudGroup::PetWheel);
    let pet_center = Point::new(
        stick_base_x + 320.0 * s + pet_off.x,
        screen_h - insets.bottom - 368.0 * s + pet_off.y,
    );
    group_rects[HudGroup::PetWheel.index()] = Rect::new(
        pet_center.x - 100.0 * ps,
        pet_center.y - 100.0 * ps,
        200.0 * ps,
        200.0 * ps,
    );

    // ── 6. 方案 A 底中紧凑聊天区（缩放同步给原生 ChatFrame1） ──
    let chat_off = offsets.get_scaled(HudGroup::ChatBar, s);
    let chat_user_s = offsets.scale(HudGroup::ChatBar);
    let chs = s * chat_user_s;
    let base_chat_w = (screen_w * 0.29).clamp(320.0 * s, 520.0 * s);
    let chat_w = (base_chat_w * chat_user_s).clamp(200.0 * s, (screen_w * 0.65).max(200.0 * s));
    let chat_h = (if chat_expanded { 300.0 } else { 142.0 }) * chs;
    let chat_left_default =
        (stick_base_x + 252.0 * s + 68.0 * s * 2.0 + 29.0 * s + 24.0 * s).min(screen_w * 0.42);
    let chat_bottom_default = screen_h - 14.0 * s - 4.0 * s;
    let chat_rect = Rect::new(
        chat_left_default + chat_off.x,
        chat_bottom_default - chat_h + chat_off.y,
        chat_w,
        chat_h,
    );
    group_rects[HudGroup::ChatBar.index()] = chat_rect;

    // ── 7. 独立「小地图」模块（已拆离齿轮与眼睛） ──
    let mini_off = offsets.get_scaled(HudGroup::MinimapCluster, s);
    let mms = s * offsets.scale(HudGroup::MinimapCluster);
    let mini_w = 178.0 * mms;
    let mini_h = 178.0 * mms;
    let mini_rect = Rect::new(
        screen_w - insets.right - 12.0 * s - mini_w + mini_off.x,
        insets.top + 8.0 * s + mini_off.y,
        mini_w,
        mini_h,
    );
    let minimap_hit_radius = 74.0 * mms;
    let minimap_hit_center = mini_rect.center();
    group_rects[HudGroup::MinimapCluster.index()] = mini_rect;

    // ── 8. 独立「菜单与眼睛」模块（齿轮 Menu + 眼睛 HUD 显隐） ──
    let sys_off = offsets.get_scaled(HudGroup::SysButtons, s);
    let syss = s * offsets.scale(HudGroup::SysButtons);
    let corner_r = 21.0 * syss;
    let corner_x = (screen_w - corner_r - 6.0 * s + sys_off.x)
        .clamp(corner_r + 4.0, (screen_w - corner_r - 4.0).max(corner_r + 4.0));
    let menu_y = (insets.top + 206.0 * s + sys_off.y)
        .clamp(corner_r + 6.0, (screen_h - corner_r * 3.5).max(corner_r + 6.0));
    let menu_center = Point::new(corner_x, menu_y);
    let eye_center = Point::new(corner_x, menu_y + 52.0 * syss);
    group_rects[HudGroup::SysButtons.index()] = Rect::new(
        corner_x - corner_r - 8.0 * syss,
        menu_y - corner_r - 8.0 * syss,
        corner_r * 2.0 + 16.0 * syss,
        (eye_center.y - menu_center.y) + corner_r * 2.0 + 16.0 * syss,
    );

    // ── 9. 原版 / DragonUI / 插件框体（7 个：玩家/目标/队伍/团队/施法条/增益/减益） ──
    let p_off = offsets.get_scaled(HudGroup::PlayerFrame, s);
    let p_s = s * offsets.scale(HudGroup::PlayerFrame);
    group_rects[HudGroup::PlayerFrame.index()] =
        Rect::new(14.0 * s + p_off.x, 8.0 * s + p_off.y, 232.0 * p_s, 92.0 * p_s);

    let t_off = offsets.get_scaled(HudGroup::TargetFrame, s);
    let t_s = s * offsets.scale(HudGroup::TargetFrame);
    group_rects[HudGroup::TargetFrame.index()] = Rect::new(
        266.0 * s + t_off.x,
        8.0 * s + t_off.y,
        232.0 * t_s,
        92.0 * t_s,
    );

    let party_off = offsets.get_scaled(HudGroup::PartyFrames, s);
    let party_s = s * offsets.scale(HudGroup::PartyFrames);
    group_rects[HudGroup::PartyFrames.index()] = Rect::new(
        14.0 * s + party_off.x,
        128.0 * s + party_off.y,
        172.0 * party_s,
        276.0 * party_s,
    );

    let raid_off = offsets.get_scaled(HudGroup::RaidFrames, s);
    let raid_s = s * offsets.scale(HudGroup::RaidFrames);
    group_rects[HudGroup::RaidFrames.index()] = Rect::new(
        202.0 * s + raid_off.x,
        128.0 * s + raid_off.y,
        224.0 * raid_s,
        178.0 * raid_s,
    );

    let cast_off = offsets.get_scaled(HudGroup::CastBar, s);
    let cast_s = s * offsets.scale(HudGroup::CastBar);
    let cast_w = 256.0 * cast_s;
    let cast_h = 38.0 * cast_s;
    group_rects[HudGroup::CastBar.index()] = Rect::new(
        screen_w * 0.5 - cast_w * 0.5 + cast_off.x,
        screen_h - insets.bottom - 246.0 * s - cast_h * 0.5 + cast_off.y,
        cast_w,
        cast_h,
    );

    let buff_off = offsets.get_scaled(HudGroup::BuffFrame, s);
    let buff_s = s * offsets.scale(HudGroup::BuffFrame);
    let buff_w = 276.0 * buff_s;
    let buff_h = 54.0 * buff_s;
    group_rects[HudGroup::BuffFrame.index()] = Rect::new(
        screen_w - insets.right - 208.0 * s - buff_w + buff_off.x,
        insets.top + 10.0 * s + buff_off.y,
        buff_w,
        buff_h,
    );

    let debuff_off = offsets.get_scaled(HudGroup::DebuffFrame, s);
    let debuff_s = s * offsets.scale(HudGroup::DebuffFrame);
    let debuff_w = 276.0 * debuff_s;
    let debuff_h = 54.0 * debuff_s;
    group_rects[HudGroup::DebuffFrame.index()] = Rect::new(
        screen_w - insets.right - 208.0 * s - debuff_w + debuff_off.x,
        insets.top + 74.0 * s + debuff_off.y,
        debuff_w,
        debuff_h,
    );

    // ── 16. AOE 滑动瞄准红色取消圆叉（默认位于右上偏中：小地图左下方、动作条弧线上方，支持编辑 HUD 移位与缩放） ──
    let aoe_off = offsets.get_scaled(HudGroup::AoeCancel, s);
    let aoe_s = s * offsets.scale(HudGroup::AoeCancel);
    let aoe_cancel_radius = 35.0 * aoe_s;
    let aoe_cancel_center = Point::new(
        (screen_w - insets.right - 258.0 * s + aoe_off.x)
            .clamp(aoe_cancel_radius + 10.0, (screen_w - aoe_cancel_radius - 10.0).max(aoe_cancel_radius + 10.0)),
        (insets.top + 228.0 * s + aoe_off.y)
            .clamp(aoe_cancel_radius + 10.0, (screen_h - aoe_cancel_radius - 10.0).max(aoe_cancel_radius + 10.0)),
    );
    let aoe_box_half = aoe_cancel_radius * 1.32;
    group_rects[HudGroup::AoeCancel.index()] = Rect::new(
        aoe_cancel_center.x - aoe_box_half,
        aoe_cancel_center.y - aoe_box_half,
        aoe_box_half * 2.0,
        aoe_box_half * 2.0,
    );

    if screen_w <= 1.0 || screen_h <= 1.0 || mode == HudMode::Glue {
        return HudLayout {
            scale: s,
            stick,
            chat_rect,
            xp_bar_rect,
            minimap_hit_center,
            minimap_hit_radius,
            aoe_cancel_center,
            aoe_cancel_radius,
            group_rects,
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
            aoe_cancel_center,
            aoe_cancel_radius,
            group_rects,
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
            aoe_cancel_center,
            aoe_cancel_radius,
            group_rects,
            buttons,
            edit_boxes,
        };
    }

    // ── 大面板退让态：自动隐藏摇杆/动作条/宠物环/底中聊天框，仅留贴边菜单与眼睛 ──
    if mode == HudMode::PanelYield {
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
        return HudLayout {
            scale: s,
            stick,
            chat_rect,
            xp_bar_rect,
            minimap_hit_center,
            minimap_hit_radius,
            aoe_cancel_center,
            aoe_cancel_radius,
            group_rects,
            buttons,
            edit_boxes,
        };
    }

    // ── 正常游玩 / 圆形菜单 / 编辑 HUD 通用可见按钮 ──
    let is_edit = mode == HudMode::EditLayout;

    // 独立「菜单与眼睛」竖排双小键：上=小齿轮 Menu，下=简笔画眼睛 HUD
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
    let page_arc_r = stick_r + 68.0 * js;
    let page_btn_r = 26.0 * js;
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
        center: Point::new(main_center.x - 114.0 * cbs, main_center.y + 92.0 * cbs),
        radius: 30.0 * cbs,
        tone: ButtonTone::Crimson,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::TargetFriend,
        center: Point::new(main_center.x + 106.0 * cbs, main_center.y - 88.0 * cbs),
        radius: 28.0 * cbs,
        tone: ButtonTone::Emerald,
    });
    buttons.push(ButtonSpec {
        id: HudButtonId::Jump,
        center: Point::new(main_center.x + 104.0 * cbs, main_center.y + 90.0 * cbs),
        radius: 30.0 * cbs,
        tone: ButtonTone::Steel,
    });

    if in_vehicle {
        buttons.push(ButtonSpec {
            id: HudButtonId::VehicleExit,
            center: Point::new(main_center.x, main_center.y - 296.0 * cbs),
            radius: 32.0 * cbs,
            tone: ButtonTone::Crimson,
        });
    }

    // 双层同心弧 12 格动作条（在选中目标、光标抓起拖放物、AOE 瞄准中或编辑 HUD 模式时显示）
    if has_target || cursor_carrying || is_edit || aoe_aiming {
        let inner_r = 142.0 * cbs;
        let inner_slot_r = 31.0 * cbs;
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

        let outer_r = 228.0 * cbs;
        let outer_slot_r = 29.0 * cbs;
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

    // 圆形 10 格宠物动作条（有宠物或编辑模式时显示）
    if has_pet || is_edit {
        buttons.push(ButtonSpec {
            id: HudButtonId::PetCenter,
            center: pet_center,
            radius: 36.0 * ps,
            tone: ButtonTone::Steel,
        });
        let pet_ring_r = 72.0 * ps;
        let pet_outer_r = 21.0 * ps;
        let pet_outer_layout: [(u8, f32); 8] = [
            (2, 180.0),
            (3, -90.0),
            (4, -45.0),
            (5, 45.0),
            (6, 90.0),
            (7, 135.0),
            (8, 0.0),
            (9, -135.0),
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
        let pet_mini_r = 16.5 * ps;
        buttons.push(ButtonSpec {
            id: HudButtonId::PetSlot(0),
            center: Point::new(pet_center.x - 18.0 * ps, pet_center.y + 34.0 * ps),
            radius: pet_mini_r,
            tone: ButtonTone::Crimson,
        });
        buttons.push(ButtonSpec {
            id: HudButtonId::PetSlot(1),
            center: Point::new(pet_center.x + 18.0 * ps, pet_center.y + 34.0 * ps),
            radius: pet_mini_r,
            tone: ButtonTone::Steel,
        });
    }

    // 底中聊天区右上角 3 颗操作按钮（展开/收起、打字气泡、无软键盘语音小喇叭）
    let chat_btn_r = 18.0 * chs;
    let chat_btn_y = chat_rect.y + chat_btn_r + 6.0 * chs;
    let voice_x = chat_rect.x + chat_rect.w - chat_btn_r - 8.0 * chs;
    let type_x = voice_x - chat_btn_r * 2.0 - 8.0 * chs;
    let expand_x = type_x - chat_btn_r * 2.0 - 8.0 * chs;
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

    // 缩小版 10 项原版图标圆形菜单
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

    // AOE 滑动瞄准专用红色取消圆叉（仅 AOE 瞄准态或编辑 HUD 预览时显示）
    if aoe_aiming || is_edit {
        buttons.push(ButtonSpec {
            id: HudButtonId::AoeCancel,
            center: aoe_cancel_center,
            radius: aoe_cancel_radius,
            tone: ButtonTone::Crimson,
        });
    }

    // 编辑 HUD 模式：顶部工具栏 6 键 + 全部 16 个模块拖动与缩放包围盒
    if is_edit {
        let bar_y = insets.top + 38.0 * s;
        let cx = screen_w * 0.5;
        let tool_r = 25.0 * s;
        let toolbar: [(HudButtonId, f32, ButtonTone); 6] = [
            (HudButtonId::EditSnapToggle, -195.0, ButtonTone::Steel),
            (HudButtonId::EditScaleDown, -120.0, ButtonTone::Gold),
            (HudButtonId::EditScaleUp, -50.0, ButtonTone::Gold),
            (HudButtonId::EditResetOne, 25.0, ButtonTone::Slate),
            (HudButtonId::EditReset, 105.0, ButtonTone::Slate),
            (HudButtonId::EditLockSave, 185.0, ButtonTone::Emerald),
        ];
        for (id, dx, tone) in toolbar {
            buttons.push(ButtonSpec {
                id,
                center: Point::new(cx + dx * s, bar_y),
                radius: tool_r,
                tone,
            });
        }

        let handle_r = 16.0 * s;
        for g in HudGroup::ALL {
            let rect = group_rects[g.index()];
            edit_boxes.push(EditBoxSpec {
                group: g,
                rect,
                resize_handle: Point::new(rect.x + rect.w, rect.y + rect.h),
                resize_radius: handle_r,
            });
        }
    }

    HudLayout {
        scale: s,
        stick,
        chat_rect,
        xp_bar_rect,
        minimap_hit_center,
        minimap_hit_radius,
        aoe_cancel_center,
        aoe_cancel_radius,
        group_rects,
        buttons,
        edit_boxes,
    }
}
