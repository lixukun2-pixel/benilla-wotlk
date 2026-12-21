//! 新版 2D 移动端触控 HUD 渲染层（独立 `Camera2d`，`order: 3`，`RenderLayers::from_layers(&[120])`）。
//!
//! - 所有按钮支持动态加载 3.3.5a 原版 MPQ BLP 图标并圆切镀魔兽暗金/亮蓝立体外框；
//! - 采用统一组件枚举 `HudElement` + 单一 `Query` 彻底杜绝 Bevy Query 借用冲突；
//! - 无任何可见元素时自动休眠叠加相机，零额外 GPU 开销。

use std::collections::{HashMap, HashSet};

use anilla_core::{
    ButtonSpec, ButtonTone, ClientSnapshot, HudButtonId, HudGroup, HudMode, Point, Rect,
    CONTEXT_MAIN_ACTION_SLOT,
};
use benilla_app::{
    register_mobile_hud_underlay, MobileClientState, MobileContextKind, MobileHudSnapshot,
    MobileHudUnderlay, MobileHudUnderlayQuad,
};
use benilla_assets::WorldAssets;
use bevy::camera::visibility::RenderLayers;
use bevy::camera::{CameraOutputMode, MsaaWriteback};
use bevy::prelude::*;
use bevy::render::render_resource::BlendState;
use bevy::render::view::Msaa;
use bevy::window::PrimaryWindow;

use crate::hud_art;
use crate::touch::{touch_enabled, TouchBridge};
use crate::voice;

const HUD_RENDER_LAYER: usize = 120;
const HUD_CAMERA_ORDER: isize = 3;
const CD_SWEEP_STEPS: usize = 32;

pub(crate) struct TouchHudPlugin;

impl Plugin for TouchHudPlugin {
    fn build(&self, app: &mut App) {
        if !touch_enabled() {
            return;
        }
        register_mobile_hud_underlay(app);
        app.init_resource::<HudArtBank>()
            .add_systems(Startup, spawn_hud)
            .add_systems(Update, sync_hud_visuals);
    }
}

#[derive(Component)]
struct HudOverlayCamera;

/// 全部 HUD 2D 精灵实体统一标记（单 Query 驱动，零互斥冲突）。
#[derive(Component, Clone, Copy, PartialEq, Eq, Debug)]
enum HudElement {
    ChatPanel,
    XpBarBg,
    XpBarFill,
    StickRing,
    StickKnob,
    StickTopAutoRun,
    StickTopChargeRing,
    StickCenterAutoRun,
    RadialBackdrop,
    EditGrid,
    EditBox(HudGroup),
    EditResizeHandle,
    Button(HudButtonId),
    /// 动作槽（含大圆槽 67）缺蓝/超距状态警示内光环。
    ActionStateRing(HudButtonId),
    /// 动作槽（含大圆槽 67）冷却顺时针扇形遮罩。
    ActionCdSweep(HudButtonId),
    /// 动作槽（含大圆槽 67）居中冷却倒计时粗体数字。
    ActionCdText(HudButtonId),
    /// AOE 滑动瞄准中当前激活源技能的外侧金色高亮光环。
    AoeSourceGlow,
}

/// 3.3.5a MPQ BLP 纹理圆切 UV 裁剪预设。
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
enum WowIconCrop {
    /// 标准 64×64 图标（法术/物品/背包/头盔，略去 6% 方边）。
    Full,
    /// 3.3.5a `32×64` `UI-MicroButton-*-Up.blp`（精确裁掉顶部留白与四周方形外框，仅留核心图案）。
    MicroButton,
    /// 3.3.5a `64×64` `UI-PVP-Horde/Alliance.blp`（徽章仅占左上角 ~58% 区域，居中放大填满圆框）。
    PvpEmblem,
    /// 3.3.5a `32×32` 暴雪交互光标/任务图标（在大圆内缩小至 58% 居中展示，清晰不模糊）。
    CursorSmall,
}

impl WowIconCrop {
    fn uv(self) -> (f32, f32, f32, f32) {
        match self {
            Self::Full => (0.06, 0.06, 0.94, 0.94),
            Self::MicroButton => (0.15, 0.42, 0.85, 0.90),
            Self::PvpEmblem => (0.01, 0.01, 0.58, 0.60),
            Self::CursorSmall => (0.0, 0.0, 1.0, 1.0),
        }
    }

    fn icon_scale(self) -> f32 {
        match self {
            Self::CursorSmall => 0.58,
            Self::Full | Self::MicroButton | Self::PvpEmblem => 1.0,
        }
    }
}

/// 静态程序化纹理库 + 动态 MPQ 原版 BLP 圆切图标缓存。
#[derive(Resource, Default)]
struct HudArtBank {
    white_px: Handle<Image>,
    chat_panel: Handle<Image>,
    xp_bar_bg: Handle<Image>,
    stick_ring: Handle<Image>,
    stick_knob: Handle<Image>,
    autorun_fallback: Handle<Image>,
    charge_ring: Handle<Image>,
    radial_backdrop: Handle<Image>,
    edit_grid: Handle<Image>,
    edit_box_idle: Handle<Image>,
    edit_box_active: Handle<Image>,
    edit_resize_handle: Handle<Image>,
    empty_slot: Handle<Image>,
    empty_slot_drop: Handle<Image>,
    gear_gold: Handle<Image>,
    eye_open: Handle<Image>,
    eye_slash: Handle<Image>,
    speaker_idle: Handle<Image>,
    speaker_live: Handle<Image>,
    chat_bubble: Handle<Image>,
    chevron_up: Handle<Image>,
    chevron_down: Handle<Image>,
    target_enemy: Handle<Image>,
    target_friend: Handle<Image>,
    jump_icon: Handle<Image>,
    ring_oor: Handle<Image>,
    ring_oom: Handle<Image>,
    aoe_cancel_idle: Handle<Image>,
    aoe_cancel_hover: Handle<Image>,
    aoe_source_glow: Handle<Image>,
    cd_sweeps: Vec<Handle<Image>>,
    cd_labels: HashMap<(String, bool), Handle<Image>>,
    static_buttons: HashMap<HudButtonId, Handle<Image>>,
    /// 缓存键：(归一化 BLP 路径, UV 裁剪模式, 边框色调, 激活蓝光) -> 圆切贴图句柄。
    wow_icons: HashMap<(String, WowIconCrop, ButtonTone, bool), Option<Handle<Image>>>,
}

impl HudArtBank {
    /// 懒生成并永久缓存动作条居中冷却倒计时数字贴图。
    fn resolve_cd_label(
        &mut self,
        label: &str,
        urgent: bool,
        images: &mut Assets<Image>,
    ) -> Handle<Image> {
        let key = (label.to_owned(), urgent);
        if let Some(h) = self.cd_labels.get(&key) {
            return h.clone();
        }
        let h = images.add(hud_art::make_cd_text_image(label, urgent));
        self.cd_labels.insert(key, h.clone());
        h
    }

    /// 加载并缓存任意 3.3.5a MPQ BLP 图标为圆形古铜暗金/亮蓝圆章。
    fn resolve_wow_icon(
        &mut self,
        path: &str,
        crop: WowIconCrop,
        tone: ButtonTone,
        blue_active: bool,
        assets: Option<&mut WorldAssets>,
        images: &mut Assets<Image>,
    ) -> Option<Handle<Image>> {
        let key_path = path.trim().replace('/', "\\").to_ascii_lowercase();
        if key_path.is_empty() {
            return None;
        }
        let key = (key_path, crop, tone, blue_active);
        if let Some(cached) = self.wow_icons.get(&key) {
            return cached.clone();
        }
        let assets = assets?;
        let uv_crop = crop.uv();
        let icon_scale = crop.icon_scale();
        let handle = assets.decode_rgba(path).map(|(w, h, rgba)| {
            images.add(hud_art::compose_wow_icon_medallion(
                &rgba,
                w,
                h,
                uv_crop,
                icon_scale,
                tone,
                blue_active,
            ))
        });
        self.wow_icons.insert(key, handle.clone());
        handle
    }
}

fn spawn_hud(
    mut commands: Commands,
    mut images: ResMut<Assets<Image>>,
    mut bank: ResMut<HudArtBank>,
) {
    let layer = RenderLayers::from_layers(&[HUD_RENDER_LAYER]);

    commands.spawn((
        Name::new("anilla touch-HUD camera"),
        HudOverlayCamera,
        Camera2d,
        Msaa::Off,
        layer.clone(),
        Camera {
            order: HUD_CAMERA_ORDER,
            output_mode: CameraOutputMode::Write {
                blend_state: Some(BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                clear_color: ClearColorConfig::None,
            },
            clear_color: ClearColorConfig::Custom(Color::NONE),
            msaa_writeback: MsaaWriteback::Off,
            ..default()
        },
    ));

    // 生成并缓存全部基础与矢量纹理。
    bank.white_px = images.add(hud_art::make_white_pixel_image());
    bank.chat_panel = images.add(hud_art::make_chat_panel_image());
    bank.xp_bar_bg = images.add(hud_art::make_xp_bar_bg_image());
    bank.stick_ring = images.add(hud_art::make_stick_ring_image());
    bank.stick_knob = images.add(hud_art::make_stick_knob_image());
    bank.autorun_fallback = images.add(hud_art::make_autorun_wing_icon_image());
    bank.charge_ring = images.add(hud_art::make_charge_ring_image());
    bank.radial_backdrop = images.add(hud_art::make_radial_backdrop_image());
    bank.edit_grid = images.add(hud_art::make_edit_grid_image());
    bank.edit_box_idle = images.add(hud_art::make_edit_box_image(false));
    bank.edit_box_active = images.add(hud_art::make_edit_box_image(true));
    bank.edit_resize_handle = images.add(hud_art::make_resize_handle_image());
    bank.empty_slot = images.add(hud_art::make_empty_slot_image(false));
    bank.empty_slot_drop = images.add(hud_art::make_empty_slot_image(true));
    bank.gear_gold = images.add(hud_art::make_gear_icon_image(ButtonTone::Gold));
    bank.eye_open = images.add(hud_art::make_eye_icon_image(false));
    bank.eye_slash = images.add(hud_art::make_eye_icon_image(true));
    bank.speaker_idle = images.add(hud_art::make_speaker_icon_image(false));
    bank.speaker_live = images.add(hud_art::make_speaker_icon_image(true));
    bank.chat_bubble = images.add(hud_art::make_chat_bubble_icon_image());
    bank.chevron_up = images.add(hud_art::make_chevron_icon_image(false));
    bank.chevron_down = images.add(hud_art::make_chevron_icon_image(true));
    bank.target_enemy = images.add(hud_art::make_target_enemy_icon_image());
    bank.target_friend = images.add(hud_art::make_target_friend_icon_image());
    bank.jump_icon = images.add(hud_art::make_jump_icon_image());
    bank.ring_oor = images.add(hud_art::make_status_ring_image(1.0, 0.22, 0.20));
    bank.ring_oom = images.add(hud_art::make_status_ring_image(0.24, 0.56, 1.0));
    bank.aoe_cancel_idle = images.add(hud_art::make_aoe_cancel_image(false));
    bank.aoe_cancel_hover = images.add(hud_art::make_aoe_cancel_image(true));
    bank.aoe_source_glow = images.add(hud_art::make_aoe_source_glow_image());
    bank.cd_sweeps = (1..=CD_SWEEP_STEPS)
        .map(|s| images.add(hud_art::make_cd_sweep_image(s as u32, CD_SWEEP_STEPS as u32)))
        .collect();

    let static_specs: [(HudButtonId, &str, ButtonTone); 23] = [
        (HudButtonId::PageHold2, "2", ButtonTone::Gold),
        (HudButtonId::PageHold3, "3", ButtonTone::Gold),
        (HudButtonId::PageHold4, "4", ButtonTone::Gold),
        (HudButtonId::PageHold5, "5", ButtonTone::Gold),
        (HudButtonId::VehicleExit, "EXIT", ButtonTone::Crimson),
        (HudButtonId::RadialChar, "CHR", ButtonTone::Gold),
        (HudButtonId::RadialSpell, "SPL", ButtonTone::Gold),
        (HudButtonId::RadialTalent, "TAL", ButtonTone::Steel),
        (HudButtonId::RadialAchieve, "ACH", ButtonTone::Gold),
        (HudButtonId::RadialQuest, "QST", ButtonTone::Gold),
        (HudButtonId::RadialAllBags, "BAG", ButtonTone::Gold),
        (HudButtonId::RadialSocial, "SOC", ButtonTone::Steel),
        (HudButtonId::RadialPvp, "PVP", ButtonTone::Steel),
        (HudButtonId::RadialLfg, "LFG", ButtonTone::Emerald),
        (HudButtonId::RadialEsc, "ESC", ButtonTone::Crimson),
        (HudButtonId::RadialClose, "X", ButtonTone::Slate),
        (HudButtonId::EditSnapToggle, "GRID", ButtonTone::Steel),
        (HudButtonId::EditScaleDown, "-", ButtonTone::Gold),
        (HudButtonId::EditScaleUp, "+", ButtonTone::Gold),
        (HudButtonId::EditResetOne, "1X", ButtonTone::Slate),
        (HudButtonId::EditReset, "ALL", ButtonTone::Slate),
        (HudButtonId::EditLockSave, "LOCK", ButtonTone::Emerald),
        (HudButtonId::CinematicEsc, "ESC", ButtonTone::Crimson),
    ];
    for (id, lbl, tone) in static_specs {
        let h = images.add(hud_art::make_button_image(lbl, tone));
        bank.static_buttons.insert(id, h);
    }

    let mut spawn_el = |kind: HudElement, img: Handle<Image>, z: f32| {
        commands.spawn((
            kind,
            Sprite {
                image: img,
                custom_size: Some(Vec2::splat(64.0)),
                color: Color::WHITE,
                ..default()
            },
            Transform::from_xyz(0.0, 0.0, z),
            Visibility::Hidden,
            layer.clone(),
        ));
    };

    // 背景与辅助层。
    spawn_el(HudElement::ChatPanel, bank.chat_panel.clone(), 1.0);
    spawn_el(HudElement::XpBarBg, bank.xp_bar_bg.clone(), 2.0);
    spawn_el(HudElement::XpBarFill, bank.white_px.clone(), 2.5);
    spawn_el(HudElement::StickRing, bank.stick_ring.clone(), 5.0);
    spawn_el(HudElement::StickKnob, bank.stick_knob.clone(), 6.0);
    spawn_el(HudElement::StickTopChargeRing, bank.charge_ring.clone(), 6.8);
    spawn_el(HudElement::StickTopAutoRun, bank.autorun_fallback.clone(), 7.0);
    spawn_el(HudElement::StickCenterAutoRun, bank.autorun_fallback.clone(), 7.2);
    spawn_el(HudElement::RadialBackdrop, bank.radial_backdrop.clone(), 19.0);
    spawn_el(HudElement::EditGrid, bank.edit_grid.clone(), 28.0);
    for g in HudGroup::ALL {
        spawn_el(HudElement::EditBox(g), bank.edit_box_idle.clone(), 29.0);
    }
    spawn_el(
        HudElement::EditResizeHandle,
        bank.edit_resize_handle.clone(),
        33.0,
    );
    spawn_el(
        HudElement::AoeSourceGlow,
        bank.aoe_source_glow.clone(),
        12.0,
    );

    // 预生成全部 HUD 按钮实体。
    for id in HudButtonId::all() {
        let init_img = match id {
            HudButtonId::Menu => bank.gear_gold.clone(),
            HudButtonId::HudToggle => bank.eye_open.clone(),
            HudButtonId::TargetEnemy => bank.target_enemy.clone(),
            HudButtonId::TargetFriend => bank.target_friend.clone(),
            HudButtonId::Jump => bank.jump_icon.clone(),
            HudButtonId::ChatExpand => bank.chevron_up.clone(),
            HudButtonId::ChatType => bank.chat_bubble.clone(),
            HudButtonId::ChatVoice => bank.speaker_idle.clone(),
            HudButtonId::AoeCancel => bank.aoe_cancel_idle.clone(),
            _ => bank
                .static_buttons
                .get(&id)
                .cloned()
                .unwrap_or_else(|| bank.empty_slot.clone()),
        };
        let z = if id.is_edit_toolbar() {
            34.0
        } else if matches!(id, HudButtonId::AoeCancel) {
            24.0
        } else if id.is_radial() {
            21.0
        } else if matches!(id, HudButtonId::PetSlot(0 | 1)) {
            13.0
        } else if matches!(id, HudButtonId::ContextMain) {
            11.0
        } else {
            10.0
        };
        spawn_el(HudElement::Button(id), init_img, z);
        if matches!(
            id,
            HudButtonId::ActionArcSlot(_) | HudButtonId::Bar6Slot(_) | HudButtonId::ContextMain
        ) {
            let sweep0 = bank
                .cd_sweeps
                .last()
                .cloned()
                .unwrap_or_else(|| bank.white_px.clone());
            spawn_el(HudElement::ActionStateRing(id), bank.ring_oor.clone(), 10.2);
            spawn_el(HudElement::ActionCdSweep(id), sweep0, 10.35);
            spawn_el(HudElement::ActionCdText(id), bank.white_px.clone(), 10.6);
        }
    }
}

/// 格式化动作条冷却剩余秒数为简洁倒计时标签（`<3s` 一位小数、`<60s` 整秒、分、时）。
fn format_cd_label(rem_secs: f32) -> (String, bool) {
    if rem_secs < 3.0 {
        (format!("{:.1}", rem_secs.max(0.1)), true)
    } else if rem_secs < 60.0 {
        (format!("{}", rem_secs.ceil() as u32), false)
    } else if rem_secs < 3600.0 {
        (format!("{}M", (rem_secs / 60.0).ceil() as u32), false)
    } else {
        (format!("{}H", (rem_secs / 3600.0).ceil() as u32), false)
    }
}

/// 根据最近一次 Lua 轮询快照与经过的真实时间，推算该槽位当前平滑剩余冷却时间。
fn live_action_slot_cooldown(
    id: HudButtonId,
    active_page: u8,
    hs: Option<&MobileHudSnapshot>,
    elapsed_since_poll: f32,
) -> Option<(&benilla_app::MobileActionSlot, f32)> {
    let hs = hs?;
    // 大圆处于靠近 NPC / 拾取 / 齿轮情境交互态时，不显示绑定技能的冷却与缺蓝/超距状态。
    if matches!(id, HudButtonId::ContextMain) && hs.context_kind != MobileContextKind::Attack {
        return None;
    }
    let slot_1based = id.wow_action_slot(active_page)? as usize;
    let sd = hs.action_slots.get(slot_1based.checked_sub(1)?)?;
    sd.texture.as_ref()?;
    let rem = if sd.cd_duration > 0.05 && sd.cd_remaining > 0.0 {
        (sd.cd_remaining - elapsed_since_poll).max(0.0)
    } else {
        0.0
    };
    Some((sd, rem))
}

fn screen_to_cam2d(p: Point, win_w: f32, win_h: f32, z: f32) -> Vec3 {
    Vec3::new(p.x - win_w * 0.5, win_h * 0.5 - p.y, z)
}

fn rect_to_cam2d(r: Rect, win_w: f32, win_h: f32, z: f32) -> Vec3 {
    screen_to_cam2d(r.center(), win_w, win_h, z)
}

fn color_to_srgba(c: Color) -> [f32; 4] {
    let s = c.to_srgba();
    [
        s.red.clamp(0.0, 1.0),
        s.green.clamp(0.0, 1.0),
        s.blue.clamp(0.0, 1.0),
        s.alpha.clamp(0.0, 1.0),
    ]
}

fn push_underlay_rect(
    out: &mut Vec<MobileHudUnderlayQuad>,
    r: Rect,
    z_key: u64,
    texture: Handle<Image>,
    color: Color,
) {
    out.push(MobileHudUnderlayQuad {
        rect: bevy::math::Rect::new(r.x, r.y, r.x + r.w, r.y + r.h),
        z_key,
        texture,
        color: color_to_srgba(color),
    });
}

fn push_underlay_centered(
    out: &mut Vec<MobileHudUnderlayQuad>,
    center: Point,
    size: Vec2,
    z_key: u64,
    texture: Handle<Image>,
    color: Color,
) {
    let hw = size.x * 0.5;
    let hh = size.y * 0.5;
    out.push(MobileHudUnderlayQuad {
        rect: bevy::math::Rect::new(center.x - hw, center.y - hh, center.x + hw, center.y + hh),
        z_key,
        texture,
        color: color_to_srgba(color),
    });
}

fn is_top_overlay_button(id: HudButtonId) -> bool {
    id.is_radial()
        || id.is_edit_toolbar()
        || matches!(id, HudButtonId::CinematicEsc | HudButtonId::AoeCancel)
}

/// AOE 滑动瞄准期对非当前技能与常规按钮施加幽灵虚化暗淡（降亮度 + 25% 透明度）。
fn dim_for_aoe(c: Color) -> Color {
    let s = c.to_srgba();
    Color::srgba(s.red * 0.62, s.green * 0.62, s.blue * 0.66, s.alpha * 0.25)
}

#[inline]
fn set_vis(vis: &mut Visibility, want: Visibility) {
    if *vis != want {
        *vis = want;
    }
}

#[derive(Default)]
struct HudVisualCache {
    last_key: Option<HudVisualKey>,
    last_pressed: HashSet<HudButtonId>,
    scratch: Vec<MobileHudUnderlayQuad>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct HudVisualKey {
    win_w_bits: u32,
    win_h_bits: u32,
    assets_ready: bool,
    snap_bits: u16,
    mode: HudMode,
    active_page: u8,
    hud_hidden: bool,
    is_edit: bool,
    editing_group: Option<HudGroup>,
    selected_edit_group: Option<HudGroup>,
    chat_expanded: bool,
    edit_snap: bool,
    voice_live: bool,
    hud_revision: u64,
    stick_flags: u8,
    stick_ox: u32,
    stick_oy: u32,
    stick_kx: u32,
    stick_ky: u32,
    stick_charge_pct: u16,
    cd_tick: u32,
    aoe_active: bool,
    aoe_hover_cancel: bool,
    aoe_source: Option<HudButtonId>,
}

#[allow(clippy::too_many_arguments)]
fn sync_hud_visuals(
    bridge: Option<Res<TouchBridge>>,
    mobile: Option<Res<MobileClientState>>,
    hud_snap: Option<Res<MobileHudSnapshot>>,
    mut underlay: ResMut<MobileHudUnderlay>,
    mut assets: Option<ResMut<WorldAssets>>,
    mut images: ResMut<Assets<Image>>,
    mut bank: ResMut<HudArtBank>,
    windows: Query<&Window, With<PrimaryWindow>>,
    mut cam_q: Query<&mut Camera, With<HudOverlayCamera>>,
    mut elem_q: Query<(&HudElement, &mut Transform, &mut Sprite, &mut Visibility)>,
    mut cache: Local<HudVisualCache>,
) {
    let (Some(bridge), Ok(win)) = (bridge, windows.single()) else {
        if !underlay.0.is_empty() {
            underlay.0.clear();
        }
        cache.last_key = None;
        return;
    };
    let w = win.width();
    let h = win.height();
    if w <= 1.0 || h <= 1.0 {
        if !underlay.0.is_empty() {
            underlay.0.clear();
        }
        cache.last_key = None;
        return;
    }

    let m = mobile.as_deref().copied().unwrap_or_default();
    let hs = hud_snap.as_deref();
    let snap = ClientSnapshot {
        in_world: m.in_world,
        loading: m.loading,
        typing: m.typing,
        over_ui: m.over_ui,
        autorun: m.autorun,
        in_vehicle: m.in_vehicle,
        has_target: hs.is_some_and(|s| s.has_target),
        cursor_carrying: hs.is_some_and(|s| s.cursor_carrying),
        has_pet: hs.is_some_and(|s| s.has_pet),
        in_cinematic: m.in_cinematic,
        modal_panel_open: hs.is_some_and(|s| s.modal_panel_open),
        ui_scrollable: false,
        ui_direct_drag: false,
        ui_draggable: false,
        ground_targeting: hs.is_some_and(|s| s.ground_targeting_active),
        ground_out_of_range: hs.is_some_and(|s| s.ground_targeting_out_of_range),
    };

    let mode = bridge.router.hud_mode(snap);
    let pressed = bridge.router.pressed_buttons();
    let stick = bridge.router.stick_visual(w, h, snap);
    let aoe = bridge.router.aoe_aim_visual(w, h, snap);
    let active_page = bridge.router.active_bar_page();
    let hud_hidden = bridge.router.is_hud_hidden();
    let is_edit = bridge.router.is_edit_mode();
    let editing_group = bridge.router.editing_group();
    let selected_edit_group = bridge.router.selected_edit_group();
    let voice_live = voice::is_listening();
    let elapsed_since_poll = hs
        .and_then(|s| s.action_polled_at)
        .map_or(0.0, |t| t.elapsed().as_secs_f32())
        .clamp(0.0, 2.0);

    // 仅当可见动作条存在进行中的冷却动画时，才按 15Hz 步进刷新扇形转盘与倒计时文字。
    let has_active_cd = hs.is_some_and(|s| {
        s.action_slots
            .iter()
            .any(|slot| slot.cd_duration > 0.05 && slot.cd_remaining > 0.03)
    });
    let cd_tick = if has_active_cd {
        (elapsed_since_poll * 15.0) as u32
    } else {
        0
    };
    let snap_bits: u16 = u16::from(snap.in_world)
        | (u16::from(snap.loading) << 1)
        | (u16::from(snap.typing) << 2)
        | (u16::from(snap.over_ui) << 3)
        | (u16::from(snap.autorun) << 4)
        | (u16::from(snap.in_vehicle) << 5)
        | (u16::from(snap.has_target) << 6)
        | (u16::from(snap.cursor_carrying) << 7)
        | (u16::from(snap.has_pet) << 8)
        | (u16::from(snap.in_cinematic) << 9)
        | (u16::from(snap.modal_panel_open) << 10)
        | (u16::from(snap.ground_targeting) << 11)
        | (u16::from(snap.ground_out_of_range) << 12);
    let stick_flags = u8::from(stick.visible)
        | (u8::from(stick.dragging) << 1)
        | (u8::from(stick.autorun_active) << 2)
        | (u8::from(stick.autorun_armed) << 3);
    let key = HudVisualKey {
        win_w_bits: w.to_bits(),
        win_h_bits: h.to_bits(),
        assets_ready: assets.is_some(),
        snap_bits,
        mode,
        active_page,
        hud_hidden,
        is_edit,
        editing_group,
        selected_edit_group,
        chat_expanded: bridge.router.chat_expanded,
        edit_snap: bridge.router.edit_snap,
        voice_live,
        hud_revision: hs.map_or(0, |s| s.hud_revision),
        stick_flags,
        stick_ox: stick.origin.x.to_bits(),
        stick_oy: stick.origin.y.to_bits(),
        stick_kx: stick.knob.x.to_bits(),
        stick_ky: stick.knob.y.to_bits(),
        stick_charge_pct: (stick.autorun_charge.clamp(0.0, 1.0) * 100.0) as u16,
        cd_tick,
        aoe_active: aoe.active,
        aoe_hover_cancel: aoe.hovering_cancel,
        aoe_source: aoe.source_button,
    };

    // 状态指纹与按键集合均未变化且非编辑拖动时，跳过整轮 ~90 个 HUD 实体重算与排序（零分配、不触发 Bevy Changed）。
    let cache = &mut *cache;
    if !is_edit && cache.last_key == Some(key) && cache.last_pressed == pressed {
        return;
    }
    cache.last_key = Some(key);
    cache.last_pressed = pressed;
    let pressed = &cache.last_pressed;
    let scratch = &mut cache.scratch;

    let lay = bridge.router.compute_layout(w, h, snap);
    let show_world_chrome = matches!(
        mode,
        HudMode::InWorld | HudMode::RadialOpen | HudMode::EditLayout
    );
    scratch.clear();

    // 解析自动奔跑飞翼靴原版图标（一次解码后永久缓存）。
    let autorun_tex = bank
        .resolve_wow_icon(
            r"Interface\Icons\Ability_Rogue_Sprint",
            WowIconCrop::Full,
            ButtonTone::Gold,
            false,
            assets.as_deref_mut(),
            &mut images,
        )
        .unwrap_or_else(|| bank.autorun_fallback.clone());

    let mut any_visible = false;

    for (kind, mut tf, mut sprite, mut vis) in &mut elem_q {
        match *kind {
            // ── 常规触控 HUD：绘制在 `ScreenLayer::MobileHudBase`（所有 3.3.5a 原版窗口之下） ──
            HudElement::ChatPanel => {
                set_vis(&mut vis, Visibility::Hidden);
                if show_world_chrome {
                    let base = Color::srgba(
                        1.0,
                        1.0,
                        1.0,
                        if bridge.router.chat_expanded { 0.92 } else { 0.72 },
                    );
                    push_underlay_rect(
                        &mut *scratch,
                        lay.chat_rect,
                        100,
                        bank.chat_panel.clone(),
                        if aoe.active { dim_for_aoe(base) } else { base },
                    );
                }
            }
            HudElement::XpBarBg => {
                set_vis(&mut vis, Visibility::Hidden);
                if show_world_chrome {
                    push_underlay_rect(
                        &mut *scratch,
                        lay.xp_bar_rect,
                        200,
                        bank.xp_bar_bg.clone(),
                        if aoe.active { dim_for_aoe(Color::WHITE) } else { Color::WHITE },
                    );
                }
            }
            HudElement::XpBarFill => {
                set_vis(&mut vis, Visibility::Hidden);
                let ratio = hs.map_or(0.0, |s| s.xp_ratio).clamp(0.0, 1.0);
                let rested = hs.is_some_and(|s| s.xp_rested);
                if show_world_chrome && ratio > 0.002 {
                    let pad = (2.5 * lay.scale).max(2.0);
                    let fw = ((lay.xp_bar_rect.w - pad * 2.0) * ratio).max(2.0);
                    let fh = (lay.xp_bar_rect.h - pad * 2.0).max(2.0);
                    let fill_rect = Rect::new(
                        lay.xp_bar_rect.x + pad,
                        lay.xp_bar_rect.y + pad,
                        fw,
                        fh,
                    );
                    let color = if rested {
                        Color::srgba(0.24, 0.56, 0.96, 0.94)
                    } else {
                        Color::srgba(0.60, 0.24, 0.88, 0.94)
                    };
                    push_underlay_rect(
                        &mut *scratch,
                        fill_rect,
                        250,
                        bank.white_px.clone(),
                        if aoe.active { dim_for_aoe(color) } else { color },
                    );
                }
            }
            HudElement::StickRing => {
                set_vis(&mut vis, Visibility::Hidden);
                if stick.visible {
                    push_underlay_centered(
                        &mut *scratch,
                        stick.origin,
                        Vec2::splat(stick.radius * 2.0),
                        500,
                        bank.stick_ring.clone(),
                        Color::srgba(
                            1.0,
                            1.0,
                            1.0,
                            if stick.dragging || stick.autorun_active { 0.96 } else { 0.72 },
                        ),
                    );
                }
            }
            HudElement::StickKnob => {
                set_vis(&mut vis, Visibility::Hidden);
                if stick.visible && !stick.autorun_active {
                    push_underlay_centered(
                        &mut *scratch,
                        stick.knob,
                        Vec2::splat(stick.radius * 0.72),
                        600,
                        bank.stick_knob.clone(),
                        Color::srgba(1.0, 1.0, 1.0, if stick.dragging { 0.98 } else { 0.74 }),
                    );
                }
            }
            HudElement::StickTopChargeRing => {
                set_vis(&mut vis, Visibility::Hidden);
                if stick.visible && stick.dragging && stick.autorun_charge > 0.05 {
                    let scale = 1.0 + (1.0 - stick.autorun_charge) * 0.25;
                    push_underlay_centered(
                        &mut *scratch,
                        stick.autorun_badge_center,
                        Vec2::splat(stick.autorun_badge_radius * 2.32 * scale),
                        680,
                        bank.charge_ring.clone(),
                        Color::srgba(
                            1.0,
                            0.92,
                            0.45,
                            if stick.autorun_armed {
                                0.98
                            } else {
                                0.25 + 0.60 * stick.autorun_charge
                            },
                        ),
                    );
                }
            }
            HudElement::StickTopAutoRun => {
                set_vis(&mut vis, Visibility::Hidden);
                if stick.visible && stick.dragging && stick.autorun_charge > 0.08 {
                    let a = if stick.autorun_armed {
                        1.0
                    } else {
                        0.28 + 0.62 * stick.autorun_charge
                    };
                    push_underlay_centered(
                        &mut *scratch,
                        stick.autorun_badge_center,
                        Vec2::splat(stick.autorun_badge_radius * 2.0),
                        700,
                        autorun_tex.clone(),
                        Color::srgba(1.0, 1.0, 1.0, a),
                    );
                }
            }
            HudElement::StickCenterAutoRun => {
                set_vis(&mut vis, Visibility::Hidden);
                if stick.visible && stick.autorun_active {
                    push_underlay_centered(
                        &mut *scratch,
                        stick.origin,
                        Vec2::splat(stick.radius * 0.78),
                        720,
                        autorun_tex.clone(),
                        Color::srgba(1.0, 0.98, 0.92, 0.98),
                    );
                }
            }
            // ── 顶层临时覆层（圆形菜单 / 编辑 HUD 网格与蓝框 / 片头 ESC）：留在 order 3 相机之上 ──
            HudElement::RadialBackdrop => {
                if mode == HudMode::RadialOpen {
                    any_visible = true;
                    set_vis(&mut vis, Visibility::Visible);
                    let diam = 376.0 * lay.scale;
                    sprite.custom_size = Some(Vec2::splat(diam));
                    sprite.color = Color::WHITE;
                    tf.translation = screen_to_cam2d(Point::new(w * 0.5, h * 0.48), w, h, 19.0);
                } else {
                    set_vis(&mut vis, Visibility::Hidden);
                }
            }
            HudElement::EditGrid => {
                if is_edit {
                    any_visible = true;
                    set_vis(&mut vis, Visibility::Visible);
                    sprite.custom_size = Some(Vec2::new(w, h));
                    sprite.color = Color::WHITE;
                    tf.translation = Vec3::new(0.0, 0.0, 28.0);
                } else {
                    set_vis(&mut vis, Visibility::Hidden);
                }
            }
            HudElement::EditBox(group) => {
                if is_edit {
                    if let Some(eb) = lay.edit_boxes.iter().find(|eb| eb.group == group) {
                        let r = eb.rect;
                        any_visible = true;
                        set_vis(&mut vis, Visibility::Visible);
                        let active = selected_edit_group == Some(group);
                        sprite.image = if active {
                            bank.edit_box_active.clone()
                        } else {
                            bank.edit_box_idle.clone()
                        };
                        sprite.custom_size = Some(Vec2::new(r.w, r.h));
                        sprite.color = Color::WHITE;
                        tf.translation = rect_to_cam2d(r, w, h, if active { 30.0 } else { 29.0 });
                    } else {
                        set_vis(&mut vis, Visibility::Hidden);
                    }
                } else {
                    set_vis(&mut vis, Visibility::Hidden);
                }
            }
            HudElement::EditResizeHandle => {
                if is_edit {
                    if let Some(eb) = selected_edit_group
                        .and_then(|sel| lay.edit_boxes.iter().find(|eb| eb.group == sel))
                    {
                        any_visible = true;
                        set_vis(&mut vis, Visibility::Visible);
                        sprite.image = bank.edit_resize_handle.clone();
                        sprite.custom_size = Some(Vec2::splat(eb.resize_radius * 2.0));
                        sprite.color = Color::WHITE;
                        tf.translation = screen_to_cam2d(eb.resize_handle, w, h, 33.0);
                    } else {
                        set_vis(&mut vis, Visibility::Hidden);
                    }
                } else {
                    set_vis(&mut vis, Visibility::Hidden);
                }
            }
            HudElement::AoeSourceGlow => {
                set_vis(&mut vis, Visibility::Hidden);
                if aoe.active {
                    if let Some(src_id) = aoe.source_button {
                        if let Some(spec) = lay.buttons.iter().find(|b| b.id == src_id) {
                            push_underlay_centered(
                                &mut *scratch,
                                spec.center,
                                Vec2::splat(spec.radius * 2.42),
                                1240,
                                bank.aoe_source_glow.clone(),
                                Color::srgba(1.0, 0.94, 0.62, 0.96),
                            );
                        }
                    }
                }
            }
            HudElement::Button(id) => {
                let Some(spec) = lay.buttons.iter().find(|b| b.id == id) else {
                    set_vis(&mut vis, Visibility::Hidden);
                    continue;
                };

                if matches!(id, HudButtonId::AoeCancel) {
                    any_visible = true;
                    set_vis(&mut vis, Visibility::Visible);
                    let hovered = aoe.active && aoe.hovering_cancel;
                    let scale = if hovered { 1.22 } else { 1.0 };
                    sprite.image = if hovered {
                        bank.aoe_cancel_hover.clone()
                    } else {
                        bank.aoe_cancel_idle.clone()
                    };
                    sprite.color = if hovered {
                        Color::WHITE
                    } else if is_edit {
                        Color::srgba(1.0, 1.0, 1.0, 0.88)
                    } else {
                        Color::srgba(1.0, 1.0, 1.0, 0.96)
                    };
                    // 纹理本体红圈半径占画布 60/80，渲染边长按 2.55×radius 映射使红圈精准对齐触控半径且外发光完整展示。
                    sprite.custom_size = Some(Vec2::splat(spec.radius * 2.55 * scale));
                    tf.translation = screen_to_cam2d(spec.center, w, h, if is_edit { 31.0 } else { 24.0 });
                    continue;
                }

                let is_pressed = pressed.contains(&id);
                let is_aoe_source = aoe.active && aoe.source_button == Some(id);
                let (tex, mut tint) = resolve_button_visual(
                    id,
                    spec,
                    is_pressed,
                    active_page,
                    hud_hidden,
                    bridge.router.chat_expanded,
                    bridge.router.edit_snap,
                    mode,
                    voice_live,
                    elapsed_since_poll,
                    hs,
                    &mut bank,
                    assets.as_deref_mut(),
                    &mut images,
                );
                if aoe.active {
                    if is_aoe_source {
                        tint = Color::srgba(1.18, 1.12, 0.96, 1.0);
                    } else if !is_top_overlay_button(id) {
                        tint = dim_for_aoe(tint);
                    }
                }
                let scale = if is_aoe_source {
                    1.08
                } else if is_pressed {
                    0.90
                } else {
                    1.0
                };
                let btn_size = Vec2::splat(spec.radius * 2.0 * scale);

                if is_top_overlay_button(id) {
                    any_visible = true;
                    set_vis(&mut vis, Visibility::Visible);
                    sprite.image = tex;
                    sprite.color = tint;
                    sprite.custom_size = Some(btn_size);
                    let z = if id.is_edit_toolbar() { 34.0 } else { 21.0 };
                    tf.translation = screen_to_cam2d(spec.center, w, h, z);
                } else {
                    set_vis(&mut vis, Visibility::Hidden);
                    let z_key = if is_aoe_source {
                        1260
                    } else if matches!(id, HudButtonId::PetSlot(0 | 1)) {
                        1300
                    } else if matches!(id, HudButtonId::ContextMain) {
                        1100
                    } else {
                        1000
                    };
                    push_underlay_centered(&mut *scratch, spec.center, btn_size, z_key, tex, tint);
                }
            }
            HudElement::ActionStateRing(id) => {
                set_vis(&mut vis, Visibility::Hidden);
                let Some(spec) = lay.buttons.iter().find(|b| b.id == id) else {
                    continue;
                };
                let Some((sd, _)) =
                    live_action_slot_cooldown(id, active_page, hs, elapsed_since_poll)
                else {
                    continue;
                };
                if sd.out_of_range || sd.no_mana {
                    let img = if sd.out_of_range {
                        bank.ring_oor.clone()
                    } else {
                        bank.ring_oom.clone()
                    };
                    let is_aoe_source = aoe.active && aoe.source_button == Some(id);
                    let scale = if is_aoe_source {
                        1.08
                    } else if pressed.contains(&id) {
                        0.90
                    } else {
                        1.0
                    };
                    let z_key = if is_aoe_source {
                        1270
                    } else if matches!(id, HudButtonId::ContextMain) {
                        1120
                    } else {
                        1020
                    };
                    let col = if aoe.active && !is_aoe_source {
                        dim_for_aoe(Color::WHITE)
                    } else {
                        Color::WHITE
                    };
                    push_underlay_centered(
                        &mut *scratch,
                        spec.center,
                        Vec2::splat(spec.radius * 2.0 * scale),
                        z_key,
                        img,
                        col,
                    );
                }
            }
            HudElement::ActionCdSweep(id) => {
                set_vis(&mut vis, Visibility::Hidden);
                let Some(spec) = lay.buttons.iter().find(|b| b.id == id) else {
                    continue;
                };
                let Some((sd, live_rem)) =
                    live_action_slot_cooldown(id, active_page, hs, elapsed_since_poll)
                else {
                    continue;
                };
                if sd.cd_duration > 0.05 && live_rem > 0.03 && !bank.cd_sweeps.is_empty() {
                    let frac = (live_rem / sd.cd_duration).clamp(0.0, 1.0);
                    let idx = ((frac * (CD_SWEEP_STEPS as f32)).ceil() as usize)
                        .clamp(1, bank.cd_sweeps.len())
                        - 1;
                    let is_aoe_source = aoe.active && aoe.source_button == Some(id);
                    let scale = if is_aoe_source {
                        1.08
                    } else if pressed.contains(&id) {
                        0.90
                    } else {
                        1.0
                    };
                    let z_key = if is_aoe_source {
                        1275
                    } else if matches!(id, HudButtonId::ContextMain) {
                        1135
                    } else {
                        1035
                    };
                    let col = if aoe.active && !is_aoe_source {
                        dim_for_aoe(Color::WHITE)
                    } else {
                        Color::WHITE
                    };
                    push_underlay_centered(
                        &mut *scratch,
                        spec.center,
                        Vec2::splat(spec.radius * 2.0 * scale),
                        z_key,
                        bank.cd_sweeps[idx].clone(),
                        col,
                    );
                }
            }
            HudElement::ActionCdText(id) => {
                set_vis(&mut vis, Visibility::Hidden);
                let Some(spec) = lay.buttons.iter().find(|b| b.id == id) else {
                    continue;
                };
                let Some((sd, live_rem)) =
                    live_action_slot_cooldown(id, active_page, hs, elapsed_since_poll)
                else {
                    continue;
                };
                // 仅非公共冷却（时长 > 1.55s）显示居中倒计时数字；GCD 仅走扇形转盘不遮挡图标。
                if sd.cd_duration > 1.55 && live_rem > 0.05 {
                    let (label, urgent) = format_cd_label(live_rem);
                    let img = bank.resolve_cd_label(&label, urgent, &mut images);
                    let is_aoe_source = aoe.active && aoe.source_button == Some(id);
                    let scale = if is_aoe_source {
                        1.08
                    } else if pressed.contains(&id) {
                        0.90
                    } else {
                        1.0
                    };
                    let z_key = if is_aoe_source {
                        1280
                    } else if matches!(id, HudButtonId::ContextMain) {
                        1160
                    } else {
                        1060
                    };
                    let col = if aoe.active && !is_aoe_source {
                        dim_for_aoe(Color::WHITE)
                    } else {
                        Color::WHITE
                    };
                    push_underlay_centered(
                        &mut *scratch,
                        spec.center,
                        Vec2::splat(spec.radius * 1.62 * scale),
                        z_key,
                        img,
                        col,
                    );
                }
            }
        }
    }

    // 按 `(z_key, texture_id)` 稳定排序，使同层同纹理按钮（如多个空技能槽）在 `PlayerUiCamera` 中合批为单次 DrawCall。
    scratch.sort_by_key(|q| (q.z_key, q.texture.id()));
    if underlay.0 != *scratch {
        underlay.0.clear();
        underlay.0.extend_from_slice(scratch);
    }

    if let Ok(mut cam) = cam_q.single_mut() {
        if cam.is_active != any_visible {
            cam.is_active = any_visible;
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn resolve_button_visual(
    id: HudButtonId,
    spec: &ButtonSpec,
    is_pressed: bool,
    active_page: u8,
    hud_hidden: bool,
    chat_expanded: bool,
    edit_snap: bool,
    mode: HudMode,
    voice_live: bool,
    elapsed_since_poll: f32,
    hs: Option<&MobileHudSnapshot>,
    bank: &mut HudArtBank,
    mut assets: Option<&mut WorldAssets>,
    images: &mut Assets<Image>,
) -> (Handle<Image>, Color) {
    let mut tint = if is_pressed {
        Color::srgba(1.22, 1.22, 1.22, 1.0)
    } else {
        Color::srgba(1.0, 1.0, 1.0, 0.92)
    };

    match id {
        HudButtonId::Menu => {
            if mode == HudMode::RadialOpen {
                tint = Color::srgba(1.25, 1.15, 0.80, 1.0);
            }
            (bank.gear_gold.clone(), tint)
        }
        HudButtonId::HudToggle => {
            let tex = if hud_hidden {
                bank.eye_slash.clone()
            } else {
                bank.eye_open.clone()
            };
            (tex, tint)
        }
        HudButtonId::TargetEnemy => (bank.target_enemy.clone(), tint),
        HudButtonId::TargetFriend => (bank.target_friend.clone(), tint),
        HudButtonId::Jump => (bank.jump_icon.clone(), tint),
        HudButtonId::ChatExpand => {
            let tex = if chat_expanded {
                bank.chevron_down.clone()
            } else {
                bank.chevron_up.clone()
            };
            (tex, tint)
        }
        HudButtonId::ChatType => (bank.chat_bubble.clone(), tint),
        HudButtonId::ChatVoice => {
            let tex = if voice_live {
                tint = Color::srgba(1.25, 0.92, 0.92, 1.0);
                bank.speaker_live.clone()
            } else {
                bank.speaker_idle.clone()
            };
            (tex, tint)
        }
        HudButtonId::PageHold2
        | HudButtonId::PageHold3
        | HudButtonId::PageHold4
        | HudButtonId::PageHold5 => {
            let active = id.page_hold_target() == Some(active_page);
            if active {
                tint = Color::srgba(1.30, 1.12, 0.65, 1.0);
            }
            let tex = bank
                .static_buttons
                .get(&id)
                .cloned()
                .unwrap_or_else(|| bank.empty_slot.clone());
            (tex, tint)
        }
        HudButtonId::EditSnapToggle => {
            tint = if edit_snap {
                Color::srgba(0.78, 1.12, 1.30, 1.0)
            } else {
                Color::srgba(0.65, 0.65, 0.70, 0.82)
            };
            let tex = bank
                .static_buttons
                .get(&id)
                .cloned()
                .unwrap_or_else(|| bank.empty_slot.clone());
            (tex, tint)
        }
        HudButtonId::ContextMain => {
            let carrying = hs.is_some_and(|s| s.cursor_carrying);
            let kind = hs.map_or(MobileContextKind::Attack, |s| s.context_kind);
            // 常规/战斗态且专属槽位 67 已拖入自定义技能/物品/宏：复用动作条全套图标与战斗染色逻辑。
            if kind == MobileContextKind::Attack {
                let slot_idx = usize::from(CONTEXT_MAIN_ACTION_SLOT).saturating_sub(1);
                if let Some(sd) = hs.and_then(|s| s.action_slots.get(slot_idx)) {
                    if let Some(ref tex_path) = sd.texture {
                        let tex = bank
                            .resolve_wow_icon(
                                tex_path,
                                WowIconCrop::Full,
                                ButtonTone::Gold,
                                sd.active,
                                assets.as_deref_mut(),
                                images,
                            )
                            .unwrap_or_else(|| bank.gear_gold.clone());
                        let live_rem = if sd.cd_duration > 0.05 && sd.cd_remaining > 0.0 {
                            (sd.cd_remaining - elapsed_since_poll).max(0.0)
                        } else {
                            0.0
                        };
                        let long_cd = sd.cd_duration > 1.55 && live_rem > 0.05;
                        if carrying {
                            tint = Color::srgba(1.24, 1.15, 0.72, 1.0);
                        } else if sd.out_of_range {
                            tint = Color::srgba(1.0, 0.28, 0.26, 0.96);
                        } else if sd.no_mana {
                            tint = Color::srgba(0.30, 0.48, 1.0, 0.96);
                        } else if !sd.usable {
                            tint = Color::srgba(0.45, 0.48, 0.54, 0.88);
                        } else if long_cd || sd.on_cooldown {
                            tint = Color::srgba(0.76, 0.76, 0.82, 0.94);
                        }
                        return (tex, tint);
                    }
                }
            }
            let path = match kind {
                MobileContextKind::Attack => hs
                    .and_then(|s| s.auto_attack_icon.as_deref())
                    .unwrap_or(r"Interface\Icons\INV_Sword_04"),
                MobileContextKind::Loot => r"Interface\Icons\INV_Misc_Bag_08",
                MobileContextKind::Gear => r"Interface\Cursor\Interact",
                MobileContextKind::Repair => r"Interface\Cursor\RepairNPC",
                MobileContextKind::Buy => r"Interface\Cursor\Buy",
                MobileContextKind::Speak => r"Interface\Cursor\Speak",
                MobileContextKind::Quest => r"Interface\GossipFrame\AvailableQuestIcon",
                MobileContextKind::QuestTurnIn => r"Interface\GossipFrame\ActiveQuestIcon",
                MobileContextKind::Trainer => r"Interface\Cursor\Trainer",
                MobileContextKind::Taxi => r"Interface\Cursor\Taxi",
                MobileContextKind::Innkeeper => r"Interface\Cursor\Innkeeper",
                MobileContextKind::Mail => r"Interface\Cursor\Mail",
            };
            // 除自动攻击与拾取（64×64 高清图标）外，其余 32×32 暴雪光标交互图标缩小居中展示避免发糊。
            let crop = match kind {
                MobileContextKind::Attack | MobileContextKind::Loot => WowIconCrop::Full,
                _ => WowIconCrop::CursorSmall,
            };
            if carrying {
                tint = Color::srgba(1.24, 1.15, 0.72, 1.0);
            }
            let tex = bank
                .resolve_wow_icon(
                    path,
                    crop,
                    ButtonTone::Gold,
                    false,
                    assets.as_deref_mut(),
                    images,
                )
                .unwrap_or_else(|| bank.gear_gold.clone());
            (tex, tint)
        }
        HudButtonId::ActionArcSlot(_) | HudButtonId::Bar6Slot(_) => {
            let carrying = hs.is_some_and(|s| s.cursor_carrying);
            let slot_1based = id.wow_action_slot(active_page).unwrap_or(1) as usize;
            let slot_data = hs.and_then(|s| s.action_slots.get(slot_1based - 1));
            if let Some(sd) = slot_data {
                if let Some(ref tex_path) = sd.texture {
                    let tex = bank
                        .resolve_wow_icon(
                            tex_path,
                            WowIconCrop::Full,
                            ButtonTone::Gold,
                            sd.active,
                            assets.as_deref_mut(),
                            images,
                        )
                        .unwrap_or_else(|| bank.empty_slot.clone());
                    let live_rem = if sd.cd_duration > 0.05 && sd.cd_remaining > 0.0 {
                        (sd.cd_remaining - elapsed_since_poll).max(0.0)
                    } else {
                        0.0
                    };
                    let long_cd = sd.cd_duration > 1.55 && live_rem > 0.05;
                    if carrying {
                        tint = Color::srgba(1.22, 1.15, 0.72, 1.0);
                    } else if sd.out_of_range {
                        // 超出技能射程：醒目红色告警（优先于缺蓝提示）。
                        tint = Color::srgba(1.0, 0.28, 0.26, 0.96);
                    } else if sd.no_mana {
                        // 法力/能量/怒气不足：3.3.5a 原版经典魔力蓝染色。
                        tint = Color::srgba(0.30, 0.48, 1.0, 0.96);
                    } else if !sd.usable {
                        // 姿态/条件不满足不可用：灰暗压低。
                        tint = Color::srgba(0.45, 0.48, 0.54, 0.88);
                    } else if long_cd || sd.on_cooldown {
                        // 长冷却期略暗（具体进度由扇形黑影与居中倒计时数字呈现）。
                        tint = Color::srgba(0.76, 0.76, 0.82, 0.94);
                    }
                    return (tex, tint);
                }
            }
            let empty = if carrying {
                bank.empty_slot_drop.clone()
            } else {
                bank.empty_slot.clone()
            };
            (empty, Color::srgba(1.0, 1.0, 1.0, if carrying { 0.95 } else { 0.65 }))
        }
        HudButtonId::PetCenter => {
            let icon_path = hs
                .and_then(|s| s.pet_portrait_icon.as_deref())
                .unwrap_or(r"Interface\Icons\Ability_Hunter_BeastCall");
            let tex = bank
                .resolve_wow_icon(
                    icon_path,
                    WowIconCrop::Full,
                    ButtonTone::Gold,
                    false,
                    assets.as_deref_mut(),
                    images,
                )
                .unwrap_or_else(|| bank.empty_slot.clone());
            (tex, tint)
        }
        HudButtonId::PetSlot(idx) => {
            let ps = hs.and_then(|s| s.pet_slots.get(usize::from(idx)));
            if let Some(p) = ps {
                if let Some(ref tex_path) = p.texture {
                    let tone = if p.autocast_enabled {
                        ButtonTone::Gold
                    } else {
                        spec.tone
                    };
                    let tex = bank
                        .resolve_wow_icon(
                            tex_path,
                            WowIconCrop::Full,
                            tone,
                            p.active,
                            assets.as_deref_mut(),
                            images,
                        )
                        .unwrap_or_else(|| bank.empty_slot.clone());
                    if p.on_cooldown {
                        tint = Color::srgba(0.45, 0.45, 0.50, 0.88);
                    } else if !p.usable {
                        tint = Color::srgba(0.55, 0.58, 0.66, 0.85);
                    }
                    return (tex, tint);
                }
            }
            (bank.empty_slot.clone(), Color::srgba(1.0, 1.0, 1.0, 0.55))
        }
        // 缩小版 10 项原版图标圆形菜单（原版微型菜单去知识库 9 项 + 打开全部背包）。
        HudButtonId::RadialChar => {
            // UI-MicroButtonCharacter-Up 是空相框（原版运行时靠 2D 头像填充），改用经典头盔图标。
            let mut resolved = bank.resolve_wow_icon(
                r"Interface\Icons\INV_Helmet_03",
                WowIconCrop::Full,
                ButtonTone::Gold,
                false,
                assets.as_deref_mut(),
                images,
            );
            if resolved.is_none() {
                resolved = bank.resolve_wow_icon(
                    r"Interface\PaperDoll\UI-PaperDoll-Slot-Head",
                    WowIconCrop::Full,
                    ButtonTone::Gold,
                    false,
                    assets.as_deref_mut(),
                    images,
                );
            }
            let tex = resolved
                .or_else(|| bank.static_buttons.get(&id).cloned())
                .unwrap_or_else(|| bank.empty_slot.clone());
            (tex, tint)
        }
        HudButtonId::RadialSpell
        | HudButtonId::RadialTalent
        | HudButtonId::RadialAchieve
        | HudButtonId::RadialQuest
        | HudButtonId::RadialAllBags
        | HudButtonId::RadialSocial
        | HudButtonId::RadialPvp
        | HudButtonId::RadialLfg
        | HudButtonId::RadialEsc => {
            let horde = hs.is_some_and(|s| s.faction_horde);
            let (path, crop) = match id {
                HudButtonId::RadialSpell => {
                    (r"Interface\Buttons\UI-MicroButton-Spellbook-Up", WowIconCrop::MicroButton)
                }
                HudButtonId::RadialTalent => {
                    (r"Interface\Buttons\UI-MicroButton-Talents-Up", WowIconCrop::MicroButton)
                }
                HudButtonId::RadialAchieve => (
                    r"Interface\Buttons\UI-MicroButton-Achievement-Up",
                    WowIconCrop::MicroButton,
                ),
                HudButtonId::RadialQuest => {
                    (r"Interface\Buttons\UI-MicroButton-Quest-Up", WowIconCrop::MicroButton)
                }
                HudButtonId::RadialAllBags => {
                    (r"Interface\Buttons\Button-Backpack-Up", WowIconCrop::Full)
                }
                HudButtonId::RadialSocial => {
                    (r"Interface\Buttons\UI-MicroButton-Socials-Up", WowIconCrop::MicroButton)
                }
                HudButtonId::RadialPvp => {
                    if horde {
                        (r"Interface\TargetingFrame\UI-PVP-Horde", WowIconCrop::PvpEmblem)
                    } else {
                        (r"Interface\TargetingFrame\UI-PVP-Alliance", WowIconCrop::PvpEmblem)
                    }
                }
                HudButtonId::RadialLfg => {
                    (r"Interface\Buttons\UI-MicroButton-LFG-Up", WowIconCrop::MicroButton)
                }
                HudButtonId::RadialEsc => {
                    (r"Interface\Buttons\UI-MicroButton-MainMenu-Up", WowIconCrop::MicroButton)
                }
                _ => ("", WowIconCrop::Full),
            };
            let tex = bank
                .resolve_wow_icon(path, crop, ButtonTone::Gold, false, assets.as_deref_mut(), images)
                .or_else(|| bank.static_buttons.get(&id).cloned())
                .unwrap_or_else(|| bank.empty_slot.clone());
            (tex, tint)
        }
        _ => {
            let tex = bank
                .static_buttons
                .get(&id)
                .cloned()
                .unwrap_or_else(|| bank.empty_slot.clone());
            (tex, tint)
        }
    }
}
