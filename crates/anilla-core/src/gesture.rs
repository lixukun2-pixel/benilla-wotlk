//! 多指触控手势路由器（纯 Rust，零外部依赖）：
//! - 常驻左下角金色摇杆（仅外环 1.15× 内接管，外部透传原版 UI；上推 ±35° 且 ≥75% 满 2 秒锁自动奔跑）；
//! - 摇杆右侧弧形 2~5 按住切条（松手回第 1 条），支持多指协同施放；
//! - 选中目标或光标抓起物品时弹出双层 12 格动作条，支持一指直拖落槽、二段式点放、长按换位；
//! - 圆形 10 格宠物动作条（短按施放、长按切换自动施法）；
//! - 缩小版 10 项原版图标圆形菜单 + 贴边眼睛一键隐藏/恢复 HUD；
//! - 底中聊天区展开/收起、打字气泡、无软键盘小喇叭语音输入；
//! - ESC「编辑 HUD」全屏网格拖动编辑（含 9 个模块与玩家/目标/小地图框体）与锁定保存。

use std::collections::{HashMap, HashSet};

use crate::bindings;
use crate::layout::{
    self, ButtonSpec, HudButtonId, HudGroup, HudLayout, HudMode, HudOffsets, Point, SafeInsets,
};

const STICK_SLOP_PX: f32 = 10.0;
const POINTER_DRAG_SLOP_PX: f32 = 16.0;
/// 在原版 UI 面板（法术书、背包、角色面板等）上启动左键拖拽的灵敏阈值（原版 OnDragStart 为 4px）。
const UI_PANEL_DRAG_SLOP_PX: f32 = 6.0;
/// 可滚动列表/面板内启动单指滑屏滚动的纵向阈值。
const UI_SCROLL_SLOP_PX: f32 = 10.0;
/// 每滑动多少逻辑像素触发 1 次 `MouseWheel` 步进（兼顾丝滑跟手与 3.3.5a ScrollFrame 步长）。
const UI_SCROLL_STEP_PX: f32 = 22.0;
/// 松手触发惯性滚动的最低初速度（逻辑像素/秒）。
const UI_INERTIA_MIN_START_VEL: f32 = 140.0;
/// 惯性滚动停止速度阈值（逻辑像素/秒）。
const UI_INERTIA_STOP_VEL: f32 = 45.0;
const LONG_PRESS_SECS: f64 = 0.45;
/// 在可滚动网格（如 100 格大背包）中按住可拖拽物品格微停该时长即进入全方向左键抓取拖拽。
const UI_DRAG_HOLD_SECS: f64 = 0.30;
const AUTORUN_HOLD_SECS: f64 = 2.0;
const AUTORUN_MIN_RATIO: f32 = 0.75;
const AUTORUN_HALF_ANGLE_DEG: f32 = 35.0;
const PINCH_STEP_PX: f32 = 22.0;
const EDIT_GRID_STEP_BASE: f32 = 24.0;
/// 按住地面 AOE 技能槽滑动超过该阈值后立即切入 AOE 地面滑动瞄准态（与原地 0.45s 长按换位彻底分流）。
const AOE_DRAG_SLOP_PX: f32 = 12.0;
/// 移动端手指拖屏瞄准 AOE 时，将 3D 地形射线采样点相对指尖上移的 900p 基准像素，防止拇指遮挡圆心。
const AOE_FINGER_OFFSET_Y_BASE: f32 = 34.0;
/// 红色取消圆叉的宽容磁吸判定半径倍率。
const AOE_CANCEL_HIT_SCALE: f32 = 1.25;
/// 按住 AOE 槽滑出后若引擎持续这么久仍未进入 `SpellTargeting`（例如冷却/缺蓝被拒），自动退出瞄准虚化态。
const AOE_ARM_GRACE_SECS: f64 = 0.40;

/// 平台层送入的原始触控阶段。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TouchEventPhase {
    Started,
    Moved,
    Ended,
    Canceled,
}

/// 手势路由器发出的虚拟鼠标按键。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MouseBtn {
    Left,
    Right,
}

/// 客户端实时状态只读快照（每帧由 `benilla-app` 桥接填入）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ClientSnapshot {
    pub in_world: bool,
    pub loading: bool,
    pub typing: bool,
    pub over_ui: bool,
    pub autorun: bool,
    pub in_vehicle: bool,
    pub has_target: bool,
    pub cursor_carrying: bool,
    pub has_pet: bool,
    pub in_cinematic: bool,
    /// 当前是否打开了全屏/模态手游面板（背包/人物/商人/任务日志等），自动退让战斗 HUD。
    pub modal_panel_open: bool,
    /// 触摸起始点是否位于可接收滚轮滚动的 UI 区域（`ScrollFrame` / `OnMouseWheel`）。
    pub ui_scrollable: bool,
    /// 触摸起始点是否位于滑条、输入框或 3D 旋转模型上（必须直通左键拖动，禁止被滑屏劫持）。
    pub ui_direct_drag: bool,
    /// 触摸起始点是否位于注册了左键拖拽的 UI 控件上（如背包格子/装备槽/法术书技能格）。
    pub ui_draggable: bool,
    /// 当前引擎是否正处于 3.3.5a 地面位置指向性 AOE 瞄准模式（`SpellTargeting` 含 `Location`）。
    pub ground_targeting: bool,
    /// 当前 3D 地面 AOE 落点是否超出最大施法射程（用于红色警示）。
    pub ground_out_of_range: bool,
}

/// AOE 地面滑动瞄准期的 HUD 渲染视觉状态（驱动其他技能虚化、源技能金色高亮、取消红叉两态）。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct AoeAimVisual {
    /// 是否正处于 AOE 地面瞄准/聚焦态（为 true 时其余技能虚化至 ~25%、显示红色取消圆叉）。
    pub active: bool,
    /// 当前是否有手指正在屏幕拖动预览（区别于“短点等待落指”）。
    pub dragging: bool,
    /// 触发本次 AOE 瞄准的源按钮（保持 100% 亮显 + 金色脉冲光环 + 1.08× 放大）。
    pub source_button: Option<HudButtonId>,
    /// 手指当前是否悬停在红色取消圆叉的磁吸命中区内。
    pub hovering_cancel: bool,
    /// 当前 3D 地面落点是否超出最大施法射程。
    pub out_of_range: bool,
    /// 当前手指换算防遮挡偏移后的屏幕预览坐标。
    pub aim_pos: Option<Point>,
    /// 红色取消圆叉当前中心与半径（供 Lua 中文标签与高亮绘制定位）。
    pub cancel_center: Point,
    pub cancel_radius: f32,
}

/// 常驻左下角摇杆渲染视觉状态。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct StickVisual {
    pub visible: bool,
    pub dragging: bool,
    pub origin: Point,
    pub knob: Point,
    pub radius: f32,
    pub autorun_active: bool,
    pub autorun_charge: f32,
    pub autorun_armed: bool,
    pub autorun_badge_center: Point,
    pub autorun_badge_radius: f32,
}

/// 手势路由器发往 Bevy / Android 桥接层的动作指令。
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
    /// 按下右下角智能整合大圆（由桥接层决定自动攻击、拾取掉落、齿轮或 NPC 交互）。
    TriggerContextMain,
    /// 使用指定 1-based 动作条槽位（1..=66）。
    UseActionSlot(u8),
    /// 将光标上的法术/坐骑/炉石/主动装备/宏放置到指定 1-based 动作条槽位（1..=66）。
    PlaceActionSlot(u8),
    /// 长按动作条槽位抓起以便换位或移出（1..=66）。
    PickupActionSlot(u8),
    /// 短按宠物动作条槽位（1..=10）。
    CastPetSlot(u8),
    /// 长按宠物技能切换自动施法（1..=10）。
    TogglePetAutocastSlot(u8),
    /// 点击宠物圆盘中心选中宠物。
    SelectPet,
    /// 点击底中聊天区展开箭头 `▲`，开关全新独立聊天面板 `AnillaChatFrame`。
    ToggleChatPanel,
    /// 点击底中聊天区打字气泡，聚焦聊天框（由系统自动调起软键盘）。
    FocusChatInput,
    /// 点击底中聊天区小喇叭，直接启动 Android 语音识别并自动发送（绝不弹软键盘）。
    StartVoiceInput,
    /// 片头过场动画右上角 ESC 跳过。
    SkipCinematic,
    /// 直接打开/切换圆形菜单 10 项原生系统面板（0..=9：角色/法术/天赋/成就/任务/全背包/社交/PvP/地下城/系统菜单）。
    OpenRadialPanel(u8),
    /// 同步原版框体位置与聊天区展开状态（PlayerFrame / TargetFrame / Minimap / ChatFrame1）。
    SyncStockFrames,
    /// 锁定并持久化保存用户自定义 HUD 布局。
    SaveHudLayout,
    /// AOE 滑动瞄准：更新 3D 地形预览屏幕坐标（已含防拇指遮挡上移偏移）。
    AoePreviewMove(Point),
    /// AOE 滑动瞄准：通知手指是否悬停在红色取消圆叉上（为 true 时立即隐藏 3D 地面法阵）。
    AoeCancelHover(bool),
    /// AOE 滑动松手：射程内按当前 3D 落点施放；超距弹出原版「超出范围」红字并退出瞄准。
    AoeCommit(Point),
    /// AOE 划入红叉松手或点击红叉取消：调用 3.3.5a `SpellStopTargeting` 静默取消。
    AoeCancel,
}

#[derive(Clone, Copy, Debug)]
struct ButtonFinger {
    id: HudButtonId,
    start_pos: Point,
    start_secs: f64,
    long_fired: bool,
    /// 记录按下时的真实 WoW 槽位（防止按住期间页码变化导致抬起错位）。
    action_slot: Option<u8>,
    /// 按下时该槽位是否为地面位置指向性 AOE 技能（支持按住滑出即刻拖瞄）。
    is_ground_aoe: bool,
}

#[derive(Clone, Copy, Debug)]
struct AoeAimFinger {
    finger_id: u64,
    source_button: Option<HudButtonId>,
    started_secs: f64,
    aim_pos: Point,
    hovering_cancel: bool,
}

#[derive(Clone, Copy, Debug)]
struct StickFinger {
    id: u64,
    current: Point,
    engaged: bool,
    up_hold_start: Option<f64>,
    autorun_charge: f32,
    autorun_armed: bool,
}

#[derive(Clone, Copy, Debug)]
struct PointerFinger {
    id: u64,
    start_pos: Point,
    last_pos: Point,
    start_secs: f64,
    last_move_secs: f64,
    dragging: bool,
    drag_button: MouseBtn,
    long_pressed: bool,
    scrollable: bool,
    direct_drag: bool,
    draggable: bool,
    scrolling: bool,
    scroll_accum: f32,
    scroll_vel_y: f32,
}

#[derive(Clone, Copy, Debug)]
enum EditDragKind {
    Move { start_offset: Point },
    Resize { start_scale: f32 },
}

#[derive(Clone, Copy, Debug)]
struct EditDrag {
    finger_id: u64,
    group: HudGroup,
    start_pos: Point,
    kind: EditDragKind,
}

/// 纯 Rust 多指触控路由器（支持摇杆 + 切条 + 技能 + 视角转向 + 拖放 + 网格编辑）。
pub struct TouchRouter {
    pub insets: SafeInsets,
    pub offsets: HudOffsets,
    pub edit_snap: bool,
    pub chat_expanded: bool,
    /// 右侧滑屏转视角水平灵敏度倍率（0.2~3.0，默认 1.0）。
    pub cam_sens_x: f32,
    /// 右侧滑屏转视角垂直灵敏度倍率（0.2~3.0，默认 1.0）。
    pub cam_sens_y: f32,
    /// 右侧滑屏转视角触发滑动距离阈值（像素，4~48，默认 16）。
    pub cam_slop_px: f32,
    /// 上下滑动转视角方向反转。
    pub cam_invert_y: bool,
    /// 各动作条槽位（1..=67，0-based 下标）是否绑定了地面位置指向性 AOE 技能。
    pub action_slot_aoe: [bool; 67],
    /// 各宠物动作条槽位（1..=10，0-based 下标）是否绑定了地面位置指向性 AOE 技能。
    pub pet_slot_aoe: [bool; 10],
    hud_minimized: bool,
    radial_open: bool,
    edit_mode: bool,
    button_fingers: HashMap<u64, ButtonFinger>,
    held_pages: Vec<(u64, u8)>,
    stick: Option<StickFinger>,
    stick_held: [bool; 4], // [Fwd, Back, StrafeLeft, StrafeRight]
    aoe_aim: Option<AoeAimFinger>,
    aoe_armed_source: Option<HudButtonId>,
    pointer_fingers: HashMap<u64, Point>,
    primary_pointer: Option<PointerFinger>,
    edit_drag: Option<EditDrag>,
    selected_edit_group: Option<HudGroup>,
    pinch_last_dist: Option<f32>,
    pinch_accum: f32,
    inertia_vel_y: f32,
    inertia_accum: f32,
    inertia_pos: Point,
    inertia_last_secs: f64,
    held_mouse: Option<MouseBtn>,
    last_screen: (f32, f32),
    last_in_world: bool,
    last_client: ClientSnapshot,
}

impl Default for TouchRouter {
    fn default() -> Self {
        Self {
            insets: SafeInsets::default(),
            offsets: HudOffsets::default(),
            edit_snap: true,
            chat_expanded: false,
            cam_sens_x: 1.0,
            cam_sens_y: 1.0,
            cam_slop_px: POINTER_DRAG_SLOP_PX,
            cam_invert_y: false,
            action_slot_aoe: [false; 67],
            pet_slot_aoe: [false; 10],
            hud_minimized: false,
            radial_open: false,
            edit_mode: false,
            button_fingers: HashMap::new(),
            held_pages: Vec::new(),
            stick: None,
            stick_held: [false; 4],
            aoe_aim: None,
            aoe_armed_source: None,
            pointer_fingers: HashMap::new(),
            primary_pointer: None,
            edit_drag: None,
            selected_edit_group: None,
            pinch_last_dist: None,
            pinch_accum: 0.0,
            inertia_vel_y: 0.0,
            inertia_accum: 0.0,
            inertia_pos: Point::ZERO,
            inertia_last_secs: 0.0,
            held_mouse: None,
            last_screen: (1600.0, 900.0),
            last_in_world: false,
            last_client: ClientSnapshot::default(),
        }
    }
}

impl TouchRouter {
    /// 当前解析出的 HUD 展示模式。
    pub fn hud_mode(&self, client: ClientSnapshot) -> HudMode {
        if client.in_cinematic && !client.loading {
            HudMode::Cinematic
        } else if !client.in_world || client.loading {
            HudMode::Glue
        } else if self.edit_mode {
            HudMode::EditLayout
        } else if self.hud_minimized {
            HudMode::Minimized
        } else if self.radial_open {
            HudMode::RadialOpen
        } else if client.modal_panel_open && !client.cursor_carrying {
            HudMode::PanelYield
        } else {
            HudMode::InWorld
        }
    }

    /// 是否处于隐藏 HUD 状态（供渲染层切换张开眼睛 / 斜线眼睛）。
    pub fn is_hud_hidden(&self) -> bool {
        self.hud_minimized
    }

    /// 是否处于「编辑 HUD」全屏网格模式。
    pub fn is_edit_mode(&self) -> bool {
        self.edit_mode
    }

    /// 当前正在拖动/缩放的编辑模块（供渲染层高亮显示）。
    pub fn editing_group(&self) -> Option<HudGroup> {
        self.edit_drag.map(|d| d.group)
    }

    /// 编辑模式下当前选中的模块（用于显示右下角缩放手柄与顶部缩放控制条）。
    pub fn selected_edit_group(&self) -> Option<HudGroup> {
        if self.edit_mode {
            self.edit_drag
                .map(|d| d.group)
                .or(self.selected_edit_group)
        } else {
            None
        }
    }

    /// 进入「编辑 HUD」全屏网格模式（由 ESC 菜单的「编辑 HUD」按钮触发）。
    pub fn enter_edit_mode(&mut self, out: &mut Vec<TouchAction>) {
        self.release_stick(out);
        self.stick = None;
        if self.aoe_aim.take().is_some() || self.aoe_armed_source.take().is_some() {
            out.push(TouchAction::AoeCancelHover(false));
            out.push(TouchAction::AoeCancel);
        }
        self.held_pages.clear();
        self.radial_open = false;
        self.hud_minimized = false;
        self.edit_mode = true;
        self.edit_drag = None;
        if self.selected_edit_group.is_none() {
            self.selected_edit_group = Some(HudGroup::PlayerFrame);
        }
        out.push(TouchAction::SyncStockFrames);
    }

    /// 当前生效的动作条页码（默认 `1`，按住左侧 `2~5` 键期间临时变为对应页码）。
    pub fn active_bar_page(&self) -> u8 {
        self.held_pages.last().map_or(1, |&(_, p)| p)
    }

    /// 当前是否处于 AOE 地面滑动瞄准或等待落点聚焦态。
    pub fn is_aoe_aiming(&self, client: ClientSnapshot) -> bool {
        !self.edit_mode
            && self.hud_mode(client) == HudMode::InWorld
            && (self.aoe_aim.is_some() || client.ground_targeting)
    }

    /// 获取 AOE 地面滑动瞄准期的 HUD 渲染状态（技能虚化、源技能高亮、红叉取消两态）。
    pub fn aoe_aim_visual(
        &self,
        screen_w: f32,
        screen_h: f32,
        client: ClientSnapshot,
    ) -> AoeAimVisual {
        let lay = self.compute_layout(screen_w, screen_h, client);
        let active = self.is_aoe_aiming(client);
        AoeAimVisual {
            active,
            dragging: active && self.aoe_aim.is_some(),
            source_button: if active {
                self.aoe_aim
                    .and_then(|a| a.source_button)
                    .or(self.aoe_armed_source)
            } else {
                None
            },
            hovering_cancel: active && self.aoe_aim.is_some_and(|a| a.hovering_cancel),
            out_of_range: active && client.ground_out_of_range,
            aim_pos: if active {
                self.aoe_aim.map(|a| a.aim_pos)
            } else {
                None
            },
            cancel_center: lay.aoe_cancel_center,
            cancel_radius: lay.aoe_cancel_radius,
        }
    }

    /// 计算当前帧完整布局（摇杆、动作条、宠物条、聊天区、经验条、编辑框）。
    pub fn compute_layout(
        &self,
        screen_w: f32,
        screen_h: f32,
        client: ClientSnapshot,
    ) -> HudLayout {
        let mode = self.hud_mode(client);
        let aoe_aiming =
            mode == HudMode::InWorld && (self.aoe_aim.is_some() || client.ground_targeting);
        layout::compute_layout(
            screen_w,
            screen_h,
            self.insets,
            mode,
            &self.offsets,
            client.has_target,
            client.cursor_carrying,
            client.has_pet,
            client.in_vehicle,
            self.chat_expanded,
            aoe_aiming,
        )
    }

    /// 当前按下的 HUD 按钮集合（供高亮与按下缩放动画）。
    pub fn pressed_buttons(&self) -> HashSet<HudButtonId> {
        self.button_fingers.values().map(|bf| bf.id).collect()
    }

    /// 常驻左下角摇杆渲染视觉信息。
    pub fn stick_visual(
        &self,
        screen_w: f32,
        screen_h: f32,
        client: ClientSnapshot,
    ) -> StickVisual {
        let mode = self.hud_mode(client);
        let lay = self.compute_layout(screen_w, screen_h, client);
        let visible = matches!(
            mode,
            HudMode::InWorld | HudMode::RadialOpen | HudMode::EditLayout
        );
        let geom = lay.stick;
        let radius = geom.radius;
        match self.stick {
            Some(s) if visible => {
                let delta = s.current.sub(geom.center);
                let len = delta.length();
                let knob = if len > radius && len > 0.001 {
                    let k = radius / len;
                    Point::new(geom.center.x + delta.x * k, geom.center.y + delta.y * k)
                } else if s.engaged {
                    s.current
                } else {
                    geom.center
                };
                StickVisual {
                    visible,
                    dragging: true,
                    origin: geom.center,
                    knob,
                    radius,
                    autorun_active: false,
                    autorun_charge: s.autorun_charge,
                    autorun_armed: s.autorun_armed,
                    autorun_badge_center: geom.autorun_badge_center,
                    autorun_badge_radius: geom.autorun_badge_radius,
                }
            }
            _ => StickVisual {
                visible,
                dragging: false,
                origin: geom.center,
                knob: geom.center,
                radius,
                autorun_active: visible && client.autorun,
                autorun_charge: 0.0,
                autorun_armed: false,
                autorun_badge_center: geom.autorun_badge_center,
                autorun_badge_radius: geom.autorun_badge_radius,
            },
        }
    }

    /// 每帧计时器推进：上推 2 秒自动奔跑蓄力、动作条/宠物槽长按检测、世界区域长按右键。
    pub fn tick(
        &mut self,
        now_secs: f64,
        screen_w: f32,
        screen_h: f32,
        client: ClientSnapshot,
        out: &mut Vec<TouchAction>,
    ) {
        self.last_screen = (screen_w, screen_h);
        self.last_client = client;

        if (self.last_in_world && (!client.in_world || client.loading)) || client.in_cinematic {
            self.radial_open = false;
            self.edit_mode = false;
            self.edit_drag = None;
            self.held_pages.clear();
            self.release_stick(out);
            self.stick = None;
            if self.aoe_aim.take().is_some() || self.aoe_armed_source.take().is_some() {
                out.push(TouchAction::AoeCancelHover(false));
                out.push(TouchAction::AoeCancel);
            }
        }
        self.last_in_world = client.in_world && !client.loading;

        // 0. AOE 瞄准状态守卫：若技能因冷却/缺蓝未进入 SpellTargeting，超时自动退出虚化避免卡死。
        if let Some(aoe) = self.aoe_aim {
            if !client.ground_targeting && (now_secs - aoe.started_secs) >= AOE_ARM_GRACE_SECS {
                self.aoe_aim = None;
                self.aoe_armed_source = None;
                out.push(TouchAction::AoeCancelHover(false));
            }
        } else if !client.ground_targeting {
            self.aoe_armed_source = None;
        }

        // 1. 摇杆正上方持续推满 2.0 秒触发自动奔跑就绪。
        if let Some(mut s) = self.stick {
            let lay = self.compute_layout(screen_w, screen_h, client);
            let delta = s.current.sub(lay.stick.center);
            if in_autorun_sector(delta, lay.stick.radius) {
                let start = *s.up_hold_start.get_or_insert(now_secs);
                let elapsed = (now_secs - start).max(0.0);
                s.autorun_charge = (elapsed / AUTORUN_HOLD_SECS).clamp(0.0, 1.0) as f32;
                s.autorun_armed = elapsed >= AUTORUN_HOLD_SECS;
            } else {
                s.up_hold_start = None;
                s.autorun_charge = 0.0;
                s.autorun_armed = false;
            }
            self.stick = Some(s);
        }

        // 2. 动作条槽位长按 → 抓起技能换位/移出；宠物槽位长按 → 切换自动施法。
        if !self.edit_mode {
            for bf in self.button_fingers.values_mut() {
                if bf.long_fired || (now_secs - bf.start_secs) < LONG_PRESS_SECS {
                    continue;
                }
                match bf.id {
                    HudButtonId::ActionArcSlot(_)
                    | HudButtonId::Bar6Slot(_)
                    | HudButtonId::ContextMain => {
                        if !client.cursor_carrying {
                            if let Some(slot) = bf.action_slot {
                                bf.long_fired = true;
                                out.push(TouchAction::PickupActionSlot(slot));
                            }
                        }
                    }
                    HudButtonId::PetSlot(idx) if idx < 10 => {
                        bf.long_fired = true;
                        out.push(TouchAction::TogglePetAutocastSlot(idx + 1));
                    }
                    _ => {}
                }
            }
        }

        // 3. 自由区域静止长按：
        //    - 可滚动区域内带拖拽能力的物品格（如大背包格子）微停 0.30s 自动进入左键抓取拖拽，绝不误触发右键使用；
        //    - 其余自由区域静止长按 0.45s → 模拟右键点击。
        if !self.edit_mode {
            if let Some(mut p) = self.primary_pointer {
                if !p.dragging && !p.scrolling && !p.long_pressed {
                    let held = now_secs - p.start_secs;
                    if p.draggable && p.scrollable && held >= UI_DRAG_HOLD_SECS {
                        p.dragging = true;
                        p.drag_button = MouseBtn::Left;
                        self.primary_pointer = Some(p);
                        self.held_mouse = Some(MouseBtn::Left);
                        out.push(TouchAction::MouseMove(p.start_pos));
                        out.push(TouchAction::MouseDown(MouseBtn::Left));
                        out.push(TouchAction::MouseMove(Point::new(
                            p.start_pos.x + 6.0,
                            p.start_pos.y,
                        )));
                    } else if held >= LONG_PRESS_SECS {
                        p.long_pressed = true;
                        self.primary_pointer = Some(p);
                        out.push(TouchAction::MouseMove(p.last_pos));
                        out.push(TouchAction::MouseDown(MouseBtn::Right));
                        out.push(TouchAction::MouseUp(MouseBtn::Right));
                    }
                }
            }
        }

        // 4. UI 列表单指滑屏抬手惯性减速滚轮推进。
        if self.inertia_vel_y.abs() >= UI_INERTIA_STOP_VEL {
            if self.primary_pointer.is_some() || !client.in_world || client.loading {
                self.inertia_vel_y = 0.0;
                self.inertia_accum = 0.0;
            } else {
                let dt = (now_secs - self.inertia_last_secs).clamp(0.0, 0.05) as f32;
                self.inertia_last_secs = now_secs;
                if dt > 0.0 {
                    self.inertia_accum += self.inertia_vel_y * dt;
                    let mut steps = 0i32;
                    while self.inertia_accum.abs() >= UI_SCROLL_STEP_PX && steps < 6 {
                        let s = self.inertia_accum.signum();
                        self.inertia_accum -= s * UI_SCROLL_STEP_PX;
                        out.push(TouchAction::MouseMove(self.inertia_pos));
                        out.push(TouchAction::MouseWheel(s));
                        steps += 1;
                    }
                    let decay = 0.90_f32.powf((dt / 0.016).clamp(0.0, 4.0));
                    self.inertia_vel_y *= decay;
                    if self.inertia_vel_y.abs() < UI_INERTIA_STOP_VEL {
                        self.inertia_vel_y = 0.0;
                        self.inertia_accum = 0.0;
                    }
                }
            }
        }
    }

    /// 处理单条原始触控事件。
    #[allow(clippy::too_many_arguments)]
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
        self.last_client = client;
        let lay = self.compute_layout(screen_w, screen_h, client);

        // ── 编辑 HUD 全屏网格模式独立接管全部触控 ──
        if self.edit_mode && client.in_world && !client.loading {
            self.on_touch_edit_mode(phase, id, pos, &lay, out);
            return;
        }

        match phase {
            TouchEventPhase::Started => {
                // 新触摸按下立即中止正在滑行的列表惯性滚动。
                self.inertia_vel_y = 0.0;
                self.inertia_accum = 0.0;

                let mode = self.hud_mode(client);
                // 若当前触摸点落在打开的 3.3.5a 原版 UI 面板（如角色/法术书/背包/大地图/ESC）上：
                // 视觉上原版面板盖在常规 HUD 之上，触控也应由原版面板优先接管（仅当光标正抓着技能/物品
                // 准备放到动作条槽位，或右上齿轮/眼睛、或圆形菜单/编辑模式处于顶层时例外）。
                let blocked_by_stock_ui = client.over_ui
                    && matches!(
                        mode,
                        HudMode::InWorld | HudMode::Minimized | HudMode::PanelYield
                    );

                // 0. AOE 地面瞄准激活态（按住直滑中或短点等待落指）：
                //    - 左手仍可自由操作左下摇杆边走位边落法阵；
                //    - 点中红色取消圆叉立即静默取消；
                //    - 其余屏幕任意落点（含虚化动作条上空）直接驱动 3D 地面法阵滑动预览，彻底免疫右键误取消与误触其他技能！
                if mode == HudMode::InWorld && (self.aoe_aim.is_some() || client.ground_targeting) {
                    // 优先允许左下摇杆并发走位（多指独立通道）。
                    if !blocked_by_stock_ui
                        && self.stick.is_none()
                        && lay.stick.contains_hit(pos)
                    {
                        let canceled_autorun = client.autorun;
                        if canceled_autorun {
                            out.push(TouchAction::SynthTap(bindings::TOGGLE_AUTORUN));
                        }
                        let dist = pos.distance(lay.stick.center);
                        let engaged = !canceled_autorun && dist >= STICK_SLOP_PX;
                        let sf = StickFinger {
                            id,
                            current: pos,
                            engaged,
                            up_hold_start: None,
                            autorun_charge: 0.0,
                            autorun_armed: false,
                        };
                        self.stick = Some(sf);
                        if engaged {
                            self.update_stick_bindings(sf, lay.stick, out);
                        }
                        return;
                    }
                    // 若已有手指正在拖瞄 AOE，忽略非摇杆的额外误触手指。
                    if self.aoe_aim.is_some() {
                        return;
                    }
                    // 短点 AOE 技能后（ground_targeting == true，尚未落指滑动）：
                    // a) 直接点击红色取消圆叉 → 立即取消。
                    if in_aoe_cancel_zone(pos, &lay) {
                        self.aoe_armed_source = None;
                        out.push(TouchAction::AoeCancelHover(false));
                        out.push(TouchAction::AoeCancel);
                        return;
                    }
                    // b) 允许点击右上菜单/眼睛或再次点击当前高亮 AOE 源技能以取消。
                    if let Some(spec) = lay.buttons.iter().rev().find(|b| b.contains(pos)) {
                        if matches!(spec.id, HudButtonId::Menu | HudButtonId::HudToggle) {
                            self.aoe_armed_source = None;
                            out.push(TouchAction::AoeCancel);
                            self.start_button(id, *spec, pos, now_secs, client, out);
                            return;
                        }
                        if Some(spec.id) == self.aoe_armed_source {
                            self.aoe_armed_source = None;
                            out.push(TouchAction::AoeCancelHover(false));
                            out.push(TouchAction::AoeCancel);
                            return;
                        }
                    }
                    // c) 屏幕任意位置按下：直接进入滑屏预览态，滑动微调落点、划入红叉取消、松手释放！
                    let aim = aoe_aim_point(pos, lay.scale);
                    self.aoe_aim = Some(AoeAimFinger {
                        finger_id: id,
                        source_button: self.aoe_armed_source,
                        started_secs: now_secs,
                        aim_pos: aim,
                        hovering_cancel: false,
                    });
                    out.push(TouchAction::AoeCancelHover(false));
                    out.push(TouchAction::AoePreviewMove(aim));
                    return;
                }

                // 1. HUD 按钮按逆序优先命中（确保圆形菜单最顶层优先）。
                if let Some(spec) = lay.buttons.iter().rev().find(|b| {
                    if !b.contains(pos) {
                        return false;
                    }
                    if !blocked_by_stock_ui {
                        return true;
                    }
                    // 原版面板覆盖在常规 HUD 上时，仅允许放槽（抓起物品时，含大圆）或右上齿轮/眼睛。
                    matches!(b.id, HudButtonId::Menu | HudButtonId::HudToggle)
                        || (client.cursor_carrying
                            && matches!(
                                b.id,
                                HudButtonId::ActionArcSlot(_)
                                    | HudButtonId::Bar6Slot(_)
                                    | HudButtonId::ContextMain
                            ))
                }) {
                    self.start_button(id, *spec, pos, now_secs, client, out);
                    return;
                }

                // 点击圆形菜单外部空白自动收起菜单。
                if self.radial_open {
                    self.radial_open = false;
                }

                // 2. 常驻左下摇杆：仅当未被原版面板盖住、且落点在外环 1.15× 范围内才接管！
                if !blocked_by_stock_ui
                    && matches!(mode, HudMode::InWorld | HudMode::RadialOpen)
                    && self.stick.is_none()
                    && lay.stick.contains_hit(pos)
                {
                    let canceled_autorun = client.autorun;
                    if canceled_autorun {
                        // 自动奔跑态下：点击中心或按下摇杆立即取消自动奔跑！
                        out.push(TouchAction::SynthTap(bindings::TOGGLE_AUTORUN));
                    }
                    let dist = pos.distance(lay.stick.center);
                    let engaged = !canceled_autorun && dist >= STICK_SLOP_PX;
                    let sf = StickFinger {
                        id,
                        current: pos,
                        engaged,
                        up_hold_start: None,
                        autorun_charge: 0.0,
                        autorun_armed: false,
                    };
                    self.stick = Some(sf);
                    if engaged {
                        self.update_stick_bindings(sf, lay.stick, out);
                    }
                    return;
                }

                // 3. 其余自由区域（点击原版 UI、右键滑屏转视角、双指捏合缩放）。
                self.pointer_fingers.insert(id, pos);
                if self.pointer_fingers.len() == 1 {
                    let drag_button = if client.in_world
                        && !client.loading
                        && !client.over_ui
                        && !client.cursor_carrying
                    {
                        MouseBtn::Right
                    } else {
                        MouseBtn::Left
                    };
                    let scrollable = client.over_ui
                        && client.ui_scrollable
                        && !client.ui_direct_drag
                        && !client.cursor_carrying;
                    self.primary_pointer = Some(PointerFinger {
                        id,
                        start_pos: pos,
                        last_pos: pos,
                        start_secs: now_secs,
                        last_move_secs: now_secs,
                        dragging: false,
                        drag_button,
                        long_pressed: false,
                        scrollable,
                        direct_drag: client.ui_direct_drag,
                        draggable: client.ui_draggable,
                        scrolling: false,
                        scroll_accum: 0.0,
                        scroll_vel_y: 0.0,
                    });
                    self.pinch_last_dist = None;
                    self.pinch_accum = 0.0;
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
                // 0. 正在拖动瞄准 AOE 的手指：实时更新 3D 地面落点与红叉取消磁吸态。
                if let Some(mut aoe) = self.aoe_aim {
                    if aoe.finger_id == id {
                        let hover = in_aoe_cancel_zone(pos, &lay);
                        if hover != aoe.hovering_cancel {
                            aoe.hovering_cancel = hover;
                            out.push(TouchAction::AoeCancelHover(hover));
                        }
                        let aim = aoe_aim_point(pos, lay.scale);
                        aoe.aim_pos = aim;
                        if !hover {
                            out.push(TouchAction::AoePreviewMove(aim));
                        }
                        self.aoe_aim = Some(aoe);
                        return;
                    }
                }
                if let Some(&bf) = self.button_fingers.get(&id) {
                    // 按住地面 AOE 技能槽并滑出 12px：立刻打断长按换位，无缝切入 AOE 全屏滑动瞄准态！
                    if bf.is_ground_aoe
                        && !bf.long_fired
                        && !client.cursor_carrying
                        && self.aoe_aim.is_none()
                        && pos.distance(bf.start_pos) >= AOE_DRAG_SLOP_PX
                    {
                        self.button_fingers.remove(&id);
                        match bf.id {
                            HudButtonId::ActionArcSlot(_)
                            | HudButtonId::Bar6Slot(_)
                            | HudButtonId::ContextMain => {
                                if let Some(slot) = bf.action_slot {
                                    out.push(TouchAction::UseActionSlot(slot));
                                }
                            }
                            HudButtonId::PetSlot(idx) if idx < 10 => {
                                out.push(TouchAction::CastPetSlot(idx + 1));
                            }
                            _ => {}
                        }
                        let hover = in_aoe_cancel_zone(pos, &lay);
                        let aim = aoe_aim_point(pos, lay.scale);
                        self.aoe_armed_source = Some(bf.id);
                        self.aoe_aim = Some(AoeAimFinger {
                            finger_id: id,
                            source_button: Some(bf.id),
                            started_secs: now_secs,
                            aim_pos: aim,
                            hovering_cancel: hover,
                        });
                        out.push(TouchAction::AoeCancelHover(hover));
                        if !hover {
                            out.push(TouchAction::AoePreviewMove(aim));
                        }
                    }
                    return;
                }
                if let Some(mut s) = self.stick {
                    if s.id == id {
                        s.current = pos;
                        if !s.engaged && pos.distance(lay.stick.center) >= STICK_SLOP_PX {
                            s.engaged = true;
                        }
                        if s.engaged {
                            let delta = s.current.sub(lay.stick.center);
                            if !in_autorun_sector(delta, lay.stick.radius) {
                                s.up_hold_start = None;
                                s.autorun_charge = 0.0;
                                s.autorun_armed = false;
                            }
                            self.update_stick_bindings(s, lay.stick, out);
                        }
                        self.stick = Some(s);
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
                            let dt = (now_secs - p.last_move_secs).max(0.004) as f32;
                            p.last_pos = pos;
                            p.last_move_secs = now_secs;

                            // 优先判定可滚动 UI 的单指纵向滑屏滚动（不发送 MouseDown(Left)，彻底杜绝误点误抓）。
                            if !p.dragging && !p.scrolling && !p.long_pressed && p.scrollable {
                                let total = pos.sub(p.start_pos);
                                if total.length() >= UI_SCROLL_SLOP_PX
                                    && total.y.abs() >= total.x.abs() * 0.75
                                {
                                    p.scrolling = true;
                                    p.scroll_accum = total.y;
                                    p.scroll_vel_y = delta.y / dt;
                                    out.push(TouchAction::MouseMove(p.start_pos));
                                }
                            }

                            if p.scrolling {
                                if delta.y != 0.0 {
                                    p.scroll_accum += delta.y;
                                    let inst_v = (delta.y / dt).clamp(-3200.0, 3200.0);
                                    p.scroll_vel_y = p.scroll_vel_y * 0.55 + inst_v * 0.45;
                                }
                                let mut emitted = 0i32;
                                while p.scroll_accum.abs() >= UI_SCROLL_STEP_PX && emitted < 8 {
                                    let step = p.scroll_accum.signum();
                                    p.scroll_accum -= step * UI_SCROLL_STEP_PX;
                                    out.push(TouchAction::MouseWheel(step));
                                    emitted += 1;
                                }
                            } else {
                                let drag_slop = if p.drag_button == MouseBtn::Right {
                                    self.cam_slop_px.clamp(4.0, 48.0)
                                } else if p.direct_drag {
                                    UI_PANEL_DRAG_SLOP_PX
                                } else if p.scrollable {
                                    UI_SCROLL_SLOP_PX
                                } else {
                                    UI_PANEL_DRAG_SLOP_PX
                                };
                                if !p.dragging
                                    && !p.long_pressed
                                    && pos.distance(p.start_pos) >= drag_slop
                                {
                                    p.dragging = true;
                                    out.push(TouchAction::MouseMove(p.start_pos));
                                    out.push(TouchAction::MouseDown(p.drag_button));
                                    self.held_mouse = Some(p.drag_button);
                                }
                                if p.dragging {
                                    if p.drag_button == MouseBtn::Left {
                                        out.push(TouchAction::MouseMove(pos));
                                    } else if delta.x != 0.0 || delta.y != 0.0 {
                                        let sx = self.cam_sens_x.clamp(0.2, 3.0);
                                        let sy = self.cam_sens_y.clamp(0.2, 3.0)
                                            * if self.cam_invert_y { -1.0 } else { 1.0 };
                                        out.push(TouchAction::MouseMotion(Point::new(
                                            delta.x * sx,
                                            delta.y * sy,
                                        )));
                                    }
                                }
                            }
                            self.primary_pointer = Some(p);
                        }
                    }
                }
            }
            TouchEventPhase::Ended => {
                if let Some(aoe) = self.aoe_aim {
                    if aoe.finger_id == id {
                        self.aoe_aim = None;
                        self.aoe_armed_source = None;
                        out.push(TouchAction::AoeCancelHover(false));
                        if aoe.hovering_cancel {
                            out.push(TouchAction::AoeCancel);
                        } else {
                            out.push(TouchAction::AoeCommit(aoe.aim_pos));
                        }
                        return;
                    }
                }
                if let Some(bf) = self.button_fingers.remove(&id) {
                    self.finish_button(id, bf, false, client, out);
                    return;
                }
                if let Some(s) = self.stick {
                    if s.id == id {
                        self.stick = None;
                        self.release_stick(out);
                        // 先释放 MOVEFORWARD 再触发 TOGGLEAUTORUN，防止被 MoveForwardStop 抵消！
                        if s.autorun_armed && !client.autorun {
                            out.push(TouchAction::SynthTap(bindings::TOGGLE_AUTORUN));
                        }
                        return;
                    }
                }
                if self.pointer_fingers.remove(&id).is_some() {
                    if let Some(p) = self.primary_pointer {
                        if p.id == id {
                            if p.scrolling {
                                // 单指滑屏抬手：绝不发左键点击；若末速度足够则衔接平滑惯性滚动。
                                if p.scroll_vel_y.abs() >= UI_INERTIA_MIN_START_VEL
                                    && (now_secs - p.last_move_secs) <= 0.12
                                {
                                    self.inertia_vel_y = p.scroll_vel_y.clamp(-2400.0, 2400.0);
                                    self.inertia_accum = 0.0;
                                    self.inertia_pos = p.start_pos;
                                    self.inertia_last_secs = now_secs;
                                }
                            } else if p.dragging {
                                // 一指直拖落槽：从法术书/坐骑/背包/装备拖到任意动作条槽位松手 → 先放槽再延后释放左键，
                                // 避免 `MouseUp(Left)` 先落到 3D 地形导致原版 UI 清空光标！
                                let placed_slot = if client.cursor_carrying {
                                    self.hit_action_slot(pos, &lay)
                                } else {
                                    None
                                };
                                if let Some(slot) = placed_slot {
                                    out.push(TouchAction::PlaceActionSlot(slot));
                                    if let Some(btn) = self.held_mouse.take() {
                                        out.push(TouchAction::MouseUp(btn));
                                    }
                                } else {
                                    if p.drag_button == MouseBtn::Left {
                                        out.push(TouchAction::MouseMove(pos));
                                    }
                                    if let Some(btn) = self.held_mouse.take() {
                                        out.push(TouchAction::MouseUp(btn));
                                    }
                                }
                            } else if !p.long_pressed {
                                // 如果光标已携带物体且轻点落点在动作条槽位上，同样直接放置。
                                if client.cursor_carrying {
                                    if let Some(slot) = self.hit_action_slot(pos, &lay) {
                                        out.push(TouchAction::PlaceActionSlot(slot));
                                        self.primary_pointer = None;
                                        return;
                                    }
                                }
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
                if let Some(aoe) = self.aoe_aim {
                    if aoe.finger_id == id {
                        self.aoe_aim = None;
                        self.aoe_armed_source = None;
                        out.push(TouchAction::AoeCancelHover(false));
                        out.push(TouchAction::AoeCancel);
                        return;
                    }
                }
                if let Some(bf) = self.button_fingers.remove(&id) {
                    self.finish_button(id, bf, true, client, out);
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

    /// 释放全部按住的手势与合成绑定（例如 Android 退到后台挂起时）。
    pub fn reset_all(&mut self, out: &mut Vec<TouchAction>) {
        let held: Vec<(u64, ButtonFinger)> = self.button_fingers.drain().collect();
        for (fid, bf) in held {
            self.finish_button(fid, bf, true, self.last_client, out);
        }
        self.held_pages.clear();
        self.stick = None;
        self.release_stick(out);
        if self.aoe_aim.take().is_some() || self.aoe_armed_source.take().is_some() {
            out.push(TouchAction::AoeCancelHover(false));
            out.push(TouchAction::AoeCancel);
        }
        self.pointer_fingers.clear();
        self.primary_pointer = None;
        self.edit_drag = None;
        self.pinch_last_dist = None;
        self.pinch_accum = 0.0;
        self.inertia_vel_y = 0.0;
        self.inertia_accum = 0.0;
        if let Some(btn) = self.held_mouse.take() {
            out.push(TouchAction::MouseUp(btn));
        }
    }

    fn hit_action_slot(&self, pos: Point, lay: &HudLayout) -> Option<u8> {
        let page = self.active_bar_page();
        lay.buttons
            .iter()
            .rev()
            .find(|b| b.contains(pos))
            .and_then(|b| b.id.wow_action_slot(page))
    }

    fn start_button(
        &mut self,
        finger_id: u64,
        spec: ButtonSpec,
        pos: Point,
        now_secs: f64,
        client: ClientSnapshot,
        out: &mut Vec<TouchAction>,
    ) {
        let page = self.active_bar_page();
        let action_slot = spec.id.wow_action_slot(page);
        let is_ground_aoe = if client.cursor_carrying {
            false
        } else {
            match spec.id {
                HudButtonId::ActionArcSlot(_)
                | HudButtonId::Bar6Slot(_)
                | HudButtonId::ContextMain => action_slot
                    .and_then(|s| self.action_slot_aoe.get(usize::from(s).saturating_sub(1)))
                    .copied()
                    .unwrap_or(false),
                HudButtonId::PetSlot(idx) => self
                    .pet_slot_aoe
                    .get(usize::from(idx))
                    .copied()
                    .unwrap_or(false),
                _ => false,
            }
        };
        self.button_fingers.insert(
            finger_id,
            ButtonFinger {
                id: spec.id,
                start_pos: pos,
                start_secs: now_secs,
                long_fired: false,
                action_slot,
                is_ground_aoe,
            },
        );
        if let Some(target_page) = spec.id.page_hold_target() {
            self.held_pages.retain(|&(f, _)| f != finger_id);
            self.held_pages.push((finger_id, target_page));
            return;
        }
        if spec.id.is_hold_binding() {
            if let Some(cmd) = spec.id.command() {
                out.push(TouchAction::SynthPress(cmd));
            }
        }
    }

    fn finish_button(
        &mut self,
        finger_id: u64,
        bf: ButtonFinger,
        canceled: bool,
        client: ClientSnapshot,
        out: &mut Vec<TouchAction>,
    ) {
        if bf.id.page_hold_target().is_some() {
            self.held_pages.retain(|&(f, _)| f != finger_id);
            return;
        }
        if bf.id.is_hold_binding() {
            if let Some(cmd) = bf.id.command() {
                out.push(TouchAction::SynthRelease(cmd));
            }
            return;
        }
        if canceled || bf.long_fired {
            return;
        }
        match bf.id {
            HudButtonId::Menu => {
                self.radial_open = !self.radial_open;
            }
            HudButtonId::RadialClose => {
                self.radial_open = false;
            }
            HudButtonId::HudToggle => {
                self.hud_minimized = !self.hud_minimized;
                if self.hud_minimized {
                    self.radial_open = false;
                    self.held_pages.clear();
                    self.stick = None;
                    self.release_stick(out);
                }
            }
            HudButtonId::ContextMain => {
                if client.cursor_carrying {
                    out.push(TouchAction::PlaceActionSlot(layout::CONTEXT_MAIN_ACTION_SLOT));
                } else {
                    self.aoe_armed_source = Some(bf.id);
                    out.push(TouchAction::TriggerContextMain);
                }
            }
            HudButtonId::ActionArcSlot(_) | HudButtonId::Bar6Slot(_) => {
                if let Some(slot) = bf.action_slot {
                    if client.cursor_carrying {
                        out.push(TouchAction::PlaceActionSlot(slot));
                    } else {
                        self.aoe_armed_source = Some(bf.id);
                        out.push(TouchAction::UseActionSlot(slot));
                    }
                }
            }
            HudButtonId::PetCenter => {
                out.push(TouchAction::SelectPet);
            }
            HudButtonId::PetSlot(idx) if idx < 10 => {
                self.aoe_armed_source = Some(bf.id);
                out.push(TouchAction::CastPetSlot(idx + 1));
            }
            HudButtonId::ChatExpand => {
                out.push(TouchAction::ToggleChatPanel);
            }
            HudButtonId::ChatType => {
                out.push(TouchAction::FocusChatInput);
            }
            HudButtonId::ChatVoice => {
                out.push(TouchAction::StartVoiceInput);
            }
            HudButtonId::CinematicEsc => {
                out.push(TouchAction::SkipCinematic);
            }
            HudButtonId::RadialChar => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(0));
            }
            HudButtonId::RadialSpell => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(1));
            }
            HudButtonId::RadialTalent => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(2));
            }
            HudButtonId::RadialAchieve => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(3));
            }
            HudButtonId::RadialQuest => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(4));
            }
            HudButtonId::RadialAllBags => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(5));
            }
            HudButtonId::RadialSocial => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(6));
            }
            HudButtonId::RadialPvp => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(7));
            }
            HudButtonId::RadialLfg => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(8));
            }
            HudButtonId::RadialEsc => {
                self.radial_open = false;
                out.push(TouchAction::OpenRadialPanel(9));
            }
            other => {
                if other.is_radial() {
                    self.radial_open = false;
                }
                if let Some(cmd) = other.command() {
                    out.push(TouchAction::SynthTap(cmd));
                }
            }
        }
    }

    fn on_touch_edit_mode(
        &mut self,
        phase: TouchEventPhase,
        id: u64,
        pos: Point,
        lay: &HudLayout,
        out: &mut Vec<TouchAction>,
    ) {
        match phase {
            TouchEventPhase::Started => {
                // 1. 优先命中顶部工具栏 6 键（吸附 / 缩小 / 放大 / 重置此项 / 全部重置 / 锁定保存）。
                if let Some(spec) = lay
                    .buttons
                    .iter()
                    .rev()
                    .find(|b| b.id.is_edit_toolbar() && b.contains(pos))
                {
                    match spec.id {
                        HudButtonId::EditSnapToggle => {
                            self.edit_snap = !self.edit_snap;
                            out.push(TouchAction::SyncStockFrames);
                        }
                        HudButtonId::EditScaleDown => {
                            if let Some(g) = self.selected_edit_group {
                                self.offsets.step_scale(g, -layout::HUD_SCALE_STEP);
                                out.push(TouchAction::SyncStockFrames);
                            }
                        }
                        HudButtonId::EditScaleUp => {
                            if let Some(g) = self.selected_edit_group {
                                self.offsets.step_scale(g, layout::HUD_SCALE_STEP);
                                out.push(TouchAction::SyncStockFrames);
                            }
                        }
                        HudButtonId::EditResetOne => {
                            if let Some(g) = self.selected_edit_group {
                                self.offsets.reset_group(g);
                                out.push(TouchAction::SyncStockFrames);
                            }
                        }
                        HudButtonId::EditReset => {
                            self.offsets.reset();
                            out.push(TouchAction::SyncStockFrames);
                        }
                        HudButtonId::EditLockSave => {
                            self.edit_mode = false;
                            self.edit_drag = None;
                            out.push(TouchAction::SyncStockFrames);
                            out.push(TouchAction::SaveHudLayout);
                        }
                        _ => {}
                    }
                    return;
                }
                if self.edit_drag.is_none() {
                    // 2. 优先命中当前选中模块的右下角斜拉缩放手柄。
                    if let Some(sel) = self.selected_edit_group {
                        if let Some(eb) = lay
                            .edit_boxes
                            .iter()
                            .find(|b| b.group == sel && b.contains_resize_handle(pos))
                        {
                            self.edit_drag = Some(EditDrag {
                                finger_id: id,
                                group: eb.group,
                                start_pos: pos,
                                kind: EditDragKind::Resize {
                                    start_scale: self.offsets.scale(eb.group),
                                },
                            });
                            out.push(TouchAction::SyncStockFrames);
                            return;
                        }
                    }
                    // 3. 命中任意模块包围盒（重叠时优先选面积更小的模块，防止大框吞掉小框）。
                    if let Some(eb) = lay
                        .edit_boxes
                        .iter()
                        .filter(|b| b.rect.contains(pos))
                        .min_by(|a, b| a.rect.area().total_cmp(&b.rect.area()))
                    {
                        self.selected_edit_group = Some(eb.group);
                        self.edit_drag = Some(EditDrag {
                            finger_id: id,
                            group: eb.group,
                            start_pos: pos,
                            kind: EditDragKind::Move {
                                start_offset: self.offsets.get(eb.group),
                            },
                        });
                        out.push(TouchAction::SyncStockFrames);
                    }
                }
            }
            TouchEventPhase::Moved => {
                if let Some(drag) = self.edit_drag {
                    if drag.finger_id == id {
                        let inv = 1.0 / lay.scale.max(0.25);
                        match drag.kind {
                            EditDragKind::Move { start_offset } => {
                                let mut nx = start_offset.x + (pos.x - drag.start_pos.x) * inv;
                                let mut ny = start_offset.y + (pos.y - drag.start_pos.y) * inv;
                                if self.edit_snap {
                                    nx = (nx / EDIT_GRID_STEP_BASE).round() * EDIT_GRID_STEP_BASE;
                                    ny = (ny / EDIT_GRID_STEP_BASE).round() * EDIT_GRID_STEP_BASE;
                                }
                                nx = nx.clamp(-1400.0, 1400.0);
                                ny = ny.clamp(-850.0, 850.0);
                                self.offsets.set(drag.group, Point::new(nx, ny));
                            }
                            EditDragKind::Resize { start_scale } => {
                                let delta_diag =
                                    ((pos.x - drag.start_pos.x) + (pos.y - drag.start_pos.y))
                                        * inv
                                        / 260.0;
                                let mut next = start_scale + delta_diag;
                                if self.edit_snap {
                                    next = (next / layout::HUD_SCALE_STEP).round()
                                        * layout::HUD_SCALE_STEP;
                                }
                                self.offsets.set_scale(drag.group, next);
                            }
                        }
                        out.push(TouchAction::SyncStockFrames);
                    }
                }
            }
            TouchEventPhase::Ended | TouchEventPhase::Canceled => {
                if self.edit_drag.is_some_and(|d| d.finger_id == id) {
                    self.edit_drag = None;
                    out.push(TouchAction::SyncStockFrames);
                }
            }
        }
    }

    fn update_stick_bindings(
        &mut self,
        s: StickFinger,
        geom: layout::StickGeometry,
        out: &mut Vec<TouchAction>,
    ) {
        let delta = s.current.sub(geom.center);
        let nx = (delta.x / geom.radius).clamp(-1.0, 1.0);
        let ny = (delta.y / geom.radius).clamp(-1.0, 1.0);
        const DEADZONE: f32 = 0.24;
        let desired = [
            ny < -DEADZONE,
            ny > DEADZONE,
            nx < -DEADZONE,
            nx > DEADZONE,
        ];
        const CMDS: [&str; 4] = [
            bindings::MOVE_FORWARD,
            bindings::MOVE_BACKWARD,
            bindings::STRAFE_LEFT,
            bindings::STRAFE_RIGHT,
        ];
        for i in 0..4 {
            if desired[i] != self.stick_held[i] {
                self.stick_held[i] = desired[i];
                if desired[i] {
                    out.push(TouchAction::SynthPress(CMDS[i]));
                } else {
                    out.push(TouchAction::SynthRelease(CMDS[i]));
                }
            }
        }
    }

    fn release_stick(&mut self, out: &mut Vec<TouchAction>) {
        const CMDS: [&str; 4] = [
            bindings::MOVE_FORWARD,
            bindings::MOVE_BACKWARD,
            bindings::STRAFE_LEFT,
            bindings::STRAFE_RIGHT,
        ];
        for i in 0..4 {
            if self.stick_held[i] {
                self.stick_held[i] = false;
                out.push(TouchAction::SynthRelease(CMDS[i]));
            }
        }
    }
}

fn in_autorun_sector(delta: Point, radius: f32) -> bool {
    let dist = delta.length();
    if dist < radius * AUTORUN_MIN_RATIO || delta.y >= 0.0 {
        return false;
    }
    let angle_deg = delta.x.atan2(-delta.y).abs().to_degrees();
    angle_deg <= AUTORUN_HALF_ANGLE_DEG
}

fn aoe_aim_point(finger: Point, scale: f32) -> Point {
    Point::new(
        finger.x,
        (finger.y - AOE_FINGER_OFFSET_Y_BASE * scale).max(4.0),
    )
}

fn in_aoe_cancel_zone(pos: Point, lay: &HudLayout) -> bool {
    pos.distance(lay.aoe_cancel_center) <= lay.aoe_cancel_radius * AOE_CANCEL_HIT_SCALE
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

    fn world_snap() -> ClientSnapshot {
        ClientSnapshot {
            in_world: true,
            ..Default::default()
        }
    }

    #[test]
    fn touch_scroll_vertical_emits_wheel_and_inertia_without_click() {
        let mut r = TouchRouter::default();
        let mut out = Vec::new();
        let mut snap = world_snap();
        snap.over_ui = true;
        snap.ui_scrollable = true;

        r.on_touch(TouchEventPhase::Started, 1, Point::new(800.0, 500.0), 1.00, 1600.0, 900.0, snap, &mut out);
        r.on_touch(TouchEventPhase::Moved, 1, Point::new(800.0, 440.0), 1.05, 1600.0, 900.0, snap, &mut out);
        r.on_touch(TouchEventPhase::Ended, 1, Point::new(800.0, 440.0), 1.06, 1600.0, 900.0, snap, &mut out);

        assert!(out.iter().any(|a| matches!(a, TouchAction::MouseWheel(d) if *d < 0.0)));
        assert!(!out.iter().any(|a| matches!(a, TouchAction::MouseDown(_) | TouchAction::MouseUp(_))));

        out.clear();
        r.tick(1.09, 1600.0, 900.0, snap, &mut out);
        assert!(out.iter().any(|a| matches!(a, TouchAction::MouseWheel(d) if *d < 0.0)));
    }

    #[test]
    fn direct_drag_slider_is_not_hijacked_by_scroll() {
        let mut r = TouchRouter::default();
        let mut out = Vec::new();
        let mut snap = world_snap();
        snap.over_ui = true;
        snap.ui_scrollable = true;
        snap.ui_direct_drag = true;

        r.on_touch(TouchEventPhase::Started, 2, Point::new(800.0, 500.0), 2.00, 1600.0, 900.0, snap, &mut out);
        r.on_touch(TouchEventPhase::Moved, 2, Point::new(800.0, 440.0), 2.05, 1600.0, 900.0, snap, &mut out);

        assert!(out.iter().any(|a| matches!(a, TouchAction::MouseDown(MouseBtn::Left))));
        assert!(!out.iter().any(|a| matches!(a, TouchAction::MouseWheel(_))));
    }

    #[test]
    fn modal_panel_yields_hud_until_cursor_carries_item() {
        let r = TouchRouter::default();
        let mut snap = world_snap();
        snap.modal_panel_open = true;
        assert_eq!(r.hud_mode(snap), HudMode::PanelYield);
        let lay = r.compute_layout(1600.0, 900.0, snap);
        assert_eq!(lay.buttons.len(), 2);
        assert!(lay.buttons.iter().all(|b| matches!(b.id, HudButtonId::Menu | HudButtonId::HudToggle)));

        snap.cursor_carrying = true;
        assert_eq!(r.hud_mode(snap), HudMode::InWorld);
        let lay_drag = r.compute_layout(1600.0, 900.0, snap);
        assert!(lay_drag.buttons.iter().any(|b| matches!(b.id, HudButtonId::ActionArcSlot(_))));
    }

    #[test]
    fn aoe_drag_from_slot_previews_and_cancels_in_red_zone() {
        let mut r = TouchRouter::default();
        r.action_slot_aoe[0] = true;
        let mut out = Vec::new();
        let mut snap = world_snap();
        snap.has_target = true;
        let lay = r.compute_layout(1600.0, 900.0, snap);
        let slot0 = lay
            .buttons
            .iter()
            .find(|b| b.id == HudButtonId::ActionArcSlot(0))
            .expect("arc slot 0")
            .center;

        r.on_touch(TouchEventPhase::Started, 7, slot0, 1.00, 1600.0, 900.0, snap, &mut out);
        assert!(out.is_empty());

        // 滑出超过 12px → 激活技能并开始预览
        let aim = Point::new(820.0, 480.0);
        r.on_touch(TouchEventPhase::Moved, 7, aim, 1.04, 1600.0, 900.0, snap, &mut out);
        assert!(out.iter().any(|a| matches!(a, TouchAction::UseActionSlot(1))));
        assert!(out.iter().any(|a| matches!(a, TouchAction::AoePreviewMove(_))));
        assert!(r.aoe_aim_visual(1600.0, 900.0, snap).active);

        // 划入右上红色取消圆叉并松手 → 取消释放而非提交
        out.clear();
        snap.ground_targeting = true;
        r.on_touch(TouchEventPhase::Moved, 7, lay.aoe_cancel_center, 1.08, 1600.0, 900.0, snap, &mut out);
        assert!(out.iter().any(|a| matches!(a, TouchAction::AoeCancelHover(true))));
        assert!(r.aoe_aim_visual(1600.0, 900.0, snap).hovering_cancel);

        out.clear();
        r.on_touch(TouchEventPhase::Ended, 7, lay.aoe_cancel_center, 1.10, 1600.0, 900.0, snap, &mut out);
        assert!(out.iter().any(|a| matches!(a, TouchAction::AoeCancel)));
        assert!(!out.iter().any(|a| matches!(a, TouchAction::AoeCommit(_))));
    }

    #[test]
    fn aoe_armed_free_drag_commits_without_right_click() {
        let mut r = TouchRouter::default();
        let mut out = Vec::new();
        let mut snap = world_snap();
        snap.ground_targeting = true;

        r.on_touch(TouchEventPhase::Started, 9, Point::new(760.0, 520.0), 2.00, 1600.0, 900.0, snap, &mut out);
        r.on_touch(TouchEventPhase::Moved, 9, Point::new(820.0, 460.0), 2.04, 1600.0, 900.0, snap, &mut out);
        r.on_touch(TouchEventPhase::Ended, 9, Point::new(820.0, 460.0), 2.08, 1600.0, 900.0, snap, &mut out);

        assert!(out.iter().any(|a| matches!(a, TouchAction::AoeCommit(_))));
        assert!(!out.iter().any(|a| matches!(a, TouchAction::MouseDown(MouseBtn::Right))));
    }
}
