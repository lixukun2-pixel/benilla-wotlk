//! 多指触控桥接层：连接 Bevy `TouchInput`、`anilla_core::TouchRouter`、
//! `benilla_app::{SynthBindings, MobileHudSnapshot, MobileUiQueue}` 与 Android 语音输入。
//!
//! - 不干扰外接蓝牙/OTG 键鼠；未触碰时零输出。
//! - 可在 `benilla-config/android-env.txt` 中设置 `ANILLA_TOUCH=0` 关闭。

use std::collections::VecDeque;
use std::path::PathBuf;

use anilla_core::{
    ClientSnapshot, HudGroup, HudOffsets, MouseBtn, Point, SafeInsets, TouchAction,
    TouchEventPhase, TouchRouter,
};
use benilla_app::{
    MobileClientState, MobileContextKind, MobileHudSnapshot, MobileUiQueue, StockBoxInfo,
    StockFrameLayout, StockUiProbe, SynthBindings,
};
use bevy::input::mouse::{MouseButtonInput, MouseMotion, MouseScrollUnit, MouseWheel};
use bevy::input::touch::{TouchInput, TouchPhase};
use bevy::input::ButtonState;
use bevy::math::DVec2;
use bevy::prelude::*;
use bevy::window::{AppLifecycle, CursorMoved, PrimaryWindow};

use crate::ime::SoftKeyboardController;
use crate::voice;

/// 判断本次启动是否启用移动端触控 HUD。
pub(crate) fn touch_enabled() -> bool {
    if std::env::var("ANILLA_TOUCH").as_deref() == Ok("0") {
        return false;
    }
    if std::env::var("ANILLA_M2_TOUCH").as_deref() == Ok("0") {
        return false;
    }
    true
}

pub(crate) struct TouchPlugin;

impl Plugin for TouchPlugin {
    fn build(&self, app: &mut App) {
        if !touch_enabled() {
            info!("anilla-android: touch HUD & bridge disabled via ANILLA_TOUCH=0");
            return;
        }
        let mut bridge = TouchBridge::default();
        if let Some(inset_x) = std::env::var("ANILLA_TOUCH_INSET_X")
            .ok()
            .and_then(|v| v.parse::<f32>().ok())
            .filter(|v| v.is_finite() && *v >= 0.0 && *v <= 240.0)
        {
            bridge.router.insets = SafeInsets {
                left: inset_x,
                right: inset_x,
                ..bridge.router.insets
            };
        }
        bridge.router.offsets = load_saved_hud_offsets();
        app.init_resource::<MobileHudSnapshot>()
            .init_resource::<MobileUiQueue>()
            .insert_resource(bridge)
            .add_systems(
                PreUpdate,
                drive_touch_bridge.before(bevy::input::InputSystems),
            )
            .add_systems(Update, benilla_app::mobile_hud::drive_mobile_glue_system);
    }
}

#[derive(Clone, Copy, Debug)]
enum MouseOp {
    MoveTo(Vec2),
    Down(MouseButton),
    Up(MouseButton),
    /// 延后 1 帧释放鼠标按键（确保同帧 `PlaceAction` 先消费光标法术/物品，再松开左键）。
    DelayFrame,
    Motion(Vec2),
    Wheel(f32),
}

#[derive(Resource, Default)]
pub(crate) struct TouchBridge {
    pub(crate) router: TouchRouter,
    queue: VecDeque<MouseOp>,
    cursor_pos: Option<Vec2>,
    left_held: bool,
    right_held: bool,
    was_in_world: bool,
    last_win_size: (f32, f32),
    /// 延迟 1 帧再提交 AOE 落点，确保 `WorldPick` 与 `drive_targeting_cursor` 先按松手最终坐标完成一次精确地形射线与射程判定。
    pending_aoe_commit_frames: u8,
    /// AOE 高清中文提示胶囊差量指纹 `(mode, cx, cy, cr, hover)`，状态不变时零 Lua 推送。
    last_aoe_hint: (u8, i32, i32, i32, bool),
}

fn hud_layout_file() -> Option<PathBuf> {
    benilla_app::config_dir().map(|d| d.join("hud-layout.txt"))
}

fn load_saved_hud_offsets() -> HudOffsets {
    let Some(path) = hud_layout_file() else {
        return HudOffsets::default();
    };
    match std::fs::read_to_string(&path) {
        Ok(text) => HudOffsets::deserialize(&text),
        Err(_) => HudOffsets::default(),
    }
}

fn save_hud_offsets(offsets: &HudOffsets) {
    let Some(path) = hud_layout_file() else {
        return;
    };
    if let Err(err) = std::fs::write(&path, offsets.serialize()) {
        warn!("anilla-android: failed to save HUD layout {}: {err}", path.display());
    }
}

fn build_stock_frame_layout(
    router: &TouchRouter,
    win_w: f32,
    win_h: f32,
    snap: ClientSnapshot,
) -> StockFrameLayout {
    let lay = router.compute_layout(win_w, win_h, snap);
    let mut boxes = [StockBoxInfo::default(); HudGroup::COUNT];
    for g in HudGroup::ALL {
        let r = lay.group_rect(g);
        boxes[g.index()] = StockBoxInfo {
            x: r.x,
            y: r.y,
            w: r.w,
            h: r.h,
            scale: router.offsets.scale(g),
        };
    }
    StockFrameLayout {
        screen_w: win_w,
        screen_h: win_h,
        edit_mode: router.is_edit_mode(),
        selected_idx: router.selected_edit_group().map(|g| g.index() as u8),
        edit_snap: router.edit_snap,
        boxes,
    }
}

fn to_bevy_btn(btn: MouseBtn) -> MouseButton {
    match btn {
        MouseBtn::Left => MouseButton::Left,
        MouseBtn::Right => MouseButton::Right,
    }
}

fn to_core_phase(phase: TouchPhase) -> TouchEventPhase {
    match phase {
        TouchPhase::Started => TouchEventPhase::Started,
        TouchPhase::Moved => TouchEventPhase::Moved,
        TouchPhase::Ended => TouchEventPhase::Ended,
        TouchPhase::Canceled => TouchEventPhase::Canceled,
    }
}

#[allow(clippy::too_many_arguments)]
fn drive_touch_bridge(
    mut bridge: ResMut<TouchBridge>,
    time: Res<Time<Real>>,
    mobile: Option<Res<MobileClientState>>,
    mut hud_snap: Option<ResMut<MobileHudSnapshot>>,
    mut ui_queue: Option<ResMut<MobileUiQueue>>,
    mut synth: Option<ResMut<SynthBindings>>,
    mut ime: Option<ResMut<SoftKeyboardController>>,
    ui_probe: StockUiProbe,
    mut touches: MessageReader<TouchInput>,
    mut lifecycle: MessageReader<AppLifecycle>,
    mut windows: Query<(Entity, &mut Window), With<PrimaryWindow>>,
    mut moved: MessageWriter<CursorMoved>,
    mut buttons: MessageWriter<MouseButtonInput>,
    mut motion: MessageWriter<MouseMotion>,
    mut wheel: MessageWriter<MouseWheel>,
) {
    let Ok((window_entity, mut window)) = windows.single_mut() else {
        return;
    };
    let win_w = window.width();
    let win_h = window.height();

    let m = mobile.as_deref().copied().unwrap_or_default();
    let (
        has_target,
        cursor_carrying,
        has_pet,
        modal_panel_open,
        ground_targeting,
        ground_out_of_range,
    ) = hud_snap
        .as_deref()
        .map(|s| {
            (
                s.has_target,
                s.cursor_carrying,
                s.has_pet,
                s.modal_panel_open,
                s.ground_targeting_active,
                s.ground_targeting_out_of_range,
            )
        })
        .unwrap_or((false, false, false, false, false, false));

    let snap = ClientSnapshot {
        in_world: m.in_world,
        loading: m.loading,
        typing: m.typing,
        over_ui: m.over_ui,
        autorun: m.autorun,
        in_vehicle: m.in_vehicle,
        has_target,
        cursor_carrying,
        has_pet,
        in_cinematic: m.in_cinematic,
        modal_panel_open,
        ui_scrollable: false,
        ui_direct_drag: false,
        ui_draggable: false,
        ground_targeting,
        ground_out_of_range,
    };

    let mut actions = Vec::new();

    // 1. 消费 ESC 菜单「编辑 HUD」触发请求，并同步镜头设置与动作条/宠物槽地面 AOE 标志。
    if let Some(hs) = hud_snap.as_deref_mut() {
        bridge.router.cam_sens_x = hs.settings.cam_sens_x;
        bridge.router.cam_sens_y = hs.settings.cam_sens_y;
        bridge.router.cam_slop_px = hs.settings.cam_slop_px;
        bridge.router.cam_invert_y = hs.settings.cam_invert_y;
        for (i, dst) in bridge.router.action_slot_aoe.iter_mut().enumerate() {
            let mut is_aoe = hs.action_slots.get(i).is_some_and(|s| s.is_ground_aoe);
            // 大圆专属槽 67 仅在普通战斗/攻击态下支持直接按住滑 AOE（交互 NPC/拾取时保持情境交互）。
            if i == 66 && hs.context_kind != MobileContextKind::Attack {
                is_aoe = false;
            }
            *dst = is_aoe;
        }
        for (i, dst) in bridge.router.pet_slot_aoe.iter_mut().enumerate() {
            *dst = hs.pet_slots.get(i).is_some_and(|s| s.is_ground_aoe);
        }
        if hs.edit_hud_requested {
            hs.edit_hud_requested = false;
            bridge.router.enter_edit_mode(&mut actions);
            if let Some(q) = ui_queue.as_deref_mut() {
                q.set_edit_mode_visual(true);
            }
        }
        if hs.voice_input_requested {
            hs.voice_input_requested = false;
            voice::trigger_voice_input();
        }
    }

    // 1b. 若上一帧松手请求了 AOE 落点提交，本帧 `WorldPick` 已按最新最终坐标完成地形射线与射程判定，立即提交！
    if bridge.pending_aoe_commit_frames > 0 {
        bridge.pending_aoe_commit_frames -= 1;
        if bridge.pending_aoe_commit_frames == 0 {
            if let Some(q) = ui_queue.as_deref_mut() {
                q.commit_ground_aoe();
            }
        }
    }

    // 2. 消费 Android 语音识别回调文本与状态提示（直接自动发送到当前聊天频道；无语音服务时友好回退）。
    let voice_lines = voice::drain_results();
    if !voice_lines.is_empty() {
        if let Some(q) = ui_queue.as_deref_mut() {
            for line in voice_lines {
                q.send_voice_chat(line);
            }
        }
    }
    let voice_statuses = voice::drain_statuses();
    if !voice_statuses.is_empty() {
        for ev in voice_statuses {
            if let Some(q) = ui_queue.as_deref_mut() {
                q.notify_voice_status(ev.kind, ev.message);
            }
            if ev.kind == 2 {
                if let Some(ime_ctrl) = ime.as_deref_mut() {
                    ime_ctrl.schedule_reshow_after_click();
                }
            }
        }
    }

    // 3. 首次进入世界或窗口分辨率变化时自动对齐原版框体（玩家/目标/小地图/底中聊天区）。
    let live_world = snap.in_world && !snap.loading;
    let size_changed = (bridge.last_win_size.0 - win_w).abs() > 1.0
        || (bridge.last_win_size.1 - win_h).abs() > 1.0;
    if live_world && (!bridge.was_in_world || size_changed) {
        let stock = build_stock_frame_layout(&bridge.router, win_w, win_h, snap);
        if let Some(q) = ui_queue.as_deref_mut() {
            q.sync_stock_frames(stock);
        }
    }
    bridge.was_in_world = live_world;
    bridge.last_win_size = (win_w, win_h);

    for ev in lifecycle.read() {
        if matches!(ev, AppLifecycle::WillSuspend | AppLifecycle::Suspended) {
            bridge.router.reset_all(&mut actions);
            if let Some(s) = synth.as_deref_mut() {
                s.release_all();
            }
        }
    }

    let now = time.elapsed_secs_f64();

    // 4. 喂入原始多点触控事件（TouchPhase::Started 实时零延迟检测落点是否命中原版打开面板/滚轮区/滑条）。
    for ev in touches.read() {
        let mut ev_snap = snap;
        if ev.phase == TouchPhase::Started {
            let (over_ui, scrollable, direct_drag, draggable) =
                ui_probe.probe_touch(ev.position.x, ev.position.y, win_h);
            ev_snap.over_ui = over_ui;
            ev_snap.ui_scrollable = scrollable;
            ev_snap.ui_direct_drag = direct_drag;
            ev_snap.ui_draggable = draggable;
        }
        bridge.router.on_touch(
            to_core_phase(ev.phase),
            ev.id,
            Point::new(ev.position.x, ev.position.y),
            now,
            win_w,
            win_h,
            ev_snap,
            &mut actions,
        );
    }

    // 5. 推进路由器计时器（上推 2 秒自动奔跑、动作条/宠物槽长按、自由区长按右键）。
    bridge.router.tick(now, win_w, win_h, snap, &mut actions);

    // 6. 派发动作指令到 SynthBindings / MobileUiQueue / Android 语音 / 虚拟鼠标队列。
    let mut need_sync_stock = false;
    for act in actions {
        match act {
            TouchAction::SynthPress(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.press(cmd);
                }
            }
            TouchAction::SynthRelease(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.release(cmd);
                }
            }
            TouchAction::SynthTap(cmd) => {
                if let Some(s) = synth.as_deref_mut() {
                    s.tap(cmd);
                }
            }
            TouchAction::TriggerContextMain => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.trigger_context_main();
                }
            }
            TouchAction::UseActionSlot(slot) => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.use_action_slot(slot);
                }
            }
            TouchAction::PlaceActionSlot(slot) => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.place_action_slot(slot);
                }
                // 插 1 帧空档，确保同帧 `bindings` 先把光标技能放入动作条，再释放左键。
                bridge.queue.push_back(MouseOp::DelayFrame);
            }
            TouchAction::PickupActionSlot(slot) => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.pickup_action_slot(slot);
                }
            }
            TouchAction::CastPetSlot(slot) => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.cast_pet_slot(slot);
                }
            }
            TouchAction::TogglePetAutocastSlot(slot) => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.toggle_pet_autocast(slot);
                }
            }
            TouchAction::SelectPet => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.select_pet();
                }
            }
            TouchAction::ToggleChatPanel => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.toggle_chat_panel();
                }
            }
            TouchAction::FocusChatInput => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.focus_chat_input();
                }
                if let Some(ime_ctrl) = ime.as_deref_mut() {
                    ime_ctrl.schedule_reshow_after_click();
                }
            }
            TouchAction::StartVoiceInput => {
                voice::trigger_voice_input();
            }
            TouchAction::SkipCinematic => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.skip_cinematic();
                }
            }
            TouchAction::OpenRadialPanel(idx) => {
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.open_radial_panel(idx);
                }
            }
            TouchAction::SyncStockFrames => {
                need_sync_stock = true;
            }
            TouchAction::SaveHudLayout => {
                save_hud_offsets(&bridge.router.offsets);
                need_sync_stock = true;
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.set_edit_mode_visual(false);
                }
            }
            TouchAction::MouseMove(p) => {
                bridge.queue.push_back(MouseOp::MoveTo(Vec2::new(p.x, p.y)));
            }
            TouchAction::MouseDown(btn) => {
                bridge.queue.push_back(MouseOp::Down(to_bevy_btn(btn)));
            }
            TouchAction::MouseUp(btn) => {
                bridge.queue.push_back(MouseOp::Up(to_bevy_btn(btn)));
            }
            TouchAction::MouseMotion(d) => {
                bridge.queue.push_back(MouseOp::Motion(Vec2::new(d.x, d.y)));
            }
            TouchAction::MouseWheel(y) => {
                bridge.queue.push_back(MouseOp::Wheel(y));
            }
            TouchAction::AoePreviewMove(p) => {
                if let Some(hs) = hud_snap.as_deref_mut() {
                    hs.aoe_aim_dragging = true;
                    hs.aoe_aim_screen_pos = Some(Vec2::new(p.x, p.y));
                }
            }
            TouchAction::AoeCancelHover(hover) => {
                if let Some(hs) = hud_snap.as_deref_mut() {
                    if hs.aoe_aim_cancel_hover != hover {
                        hs.aoe_aim_cancel_hover = hover;
                        hs.hud_revision = hs.hud_revision.wrapping_add(1);
                    }
                }
            }
            TouchAction::AoeCommit(p) => {
                if let Some(hs) = hud_snap.as_deref_mut() {
                    hs.aoe_aim_dragging = true;
                    hs.aoe_aim_cancel_hover = false;
                    hs.aoe_aim_screen_pos = Some(Vec2::new(p.x, p.y));
                }
                // 延迟 1 帧提交：确保本帧 `WorldPick` 先用松手最终坐标完成地形射线与射程判定，零错位。
                bridge.pending_aoe_commit_frames = 1;
            }
            TouchAction::AoeCancel => {
                bridge.pending_aoe_commit_frames = 0;
                if let Some(hs) = hud_snap.as_deref_mut() {
                    hs.aoe_aim_dragging = false;
                    hs.aoe_aim_cancel_hover = false;
                    hs.aoe_aim_screen_pos = None;
                }
                if let Some(q) = ui_queue.as_deref_mut() {
                    q.cancel_spell_targeting();
                }
            }
        }
    }

    // 6b. 差量同步 AOE 高清中文提示胶囊（顶部「滑动瞄准落点 · 松手释放 / 超出施法范围」+ 红叉下方「划入取消 / 松手取消」）。
    if live_world {
        let aoe_vis = bridge.router.aoe_aim_visual(win_w, win_h, snap);
        let hint_mode = if !aoe_vis.active {
            0u8
        } else if aoe_vis.out_of_range {
            2u8
        } else {
            1u8
        };
        let key = (
            hint_mode,
            aoe_vis.cancel_center.x.round() as i32,
            aoe_vis.cancel_center.y.round() as i32,
            aoe_vis.cancel_radius.round() as i32,
            aoe_vis.hovering_cancel,
        );
        if key != bridge.last_aoe_hint {
            bridge.last_aoe_hint = key;
            if let Some(q) = ui_queue.as_deref_mut() {
                q.update_aoe_hint(
                    hint_mode,
                    aoe_vis.cancel_center.x,
                    aoe_vis.cancel_center.y,
                    aoe_vis.cancel_radius,
                    aoe_vis.hovering_cancel,
                    win_w,
                    win_h,
                );
            }
        }
    } else if bridge.last_aoe_hint.0 != 0 {
        bridge.last_aoe_hint = (0, 0, 0, 0, false);
    }

    if need_sync_stock && live_world {
        let stock = build_stock_frame_layout(&bridge.router, win_w, win_h, snap);
        if let Some(q) = ui_queue.as_deref_mut() {
            q.sync_stock_frames(stock);
        }
    }

    // 7. 排空虚拟鼠标操作队列（每帧至多一次移动或一次按键沿，确保 hover / just_pressed 准确）。
    if bridge.queue.is_empty() {
        return;
    }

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
                    if !down && btn == MouseButton::Left {
                        if let Some(ime_ctrl) = ime.as_deref_mut() {
                            ime_ctrl.schedule_reshow_after_click();
                        }
                    }
                    clicked_this_frame = true;
                }
            }
            MouseOp::DelayFrame => {
                bridge.queue.pop_front();
                break;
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
