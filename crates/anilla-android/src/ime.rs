//! Android 原生软键盘（IME）桥接：仅由 WoW 原版 `EditBox` 焦点自动驱动（已移除悬浮 KB 按钮）。
//!
//! - 点击登录框、角色名框或底中聊天区打字气泡时，系统自动弹出软键盘；
//! - 点击底中聊天区小喇叭语音按钮时不会聚焦 `EditBox`，因此全程绝不弹出软键盘。

use std::sync::atomic::{AtomicBool, Ordering};

use benilla_app::{MobileClientState, MobileUiQueue};
use bevy::input::keyboard::{Key, KeyboardInput, NativeKeyCode};
use bevy::input::ButtonState;
use bevy::prelude::*;
use bevy::window::{AppLifecycle, Ime, PrimaryWindow};

static SOFT_ENTER_PENDING: AtomicBool = AtomicBool::new(false);
static SOFT_KB_HIDDEN_PENDING: AtomicBool = AtomicBool::new(false);

#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "system" fn Java_com_anilla_wotlk_MainActivity_nativeOnSoftEnter(
    _env: jni::JNIEnv,
    _class: jni::objects::JClass,
) {
    SOFT_ENTER_PENDING.store(true, Ordering::Release);
}

#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "system" fn Java_com_anilla_wotlk_MainActivity_nativeOnSoftKeyboardHidden(
    _env: jni::JNIEnv,
    _class: jni::objects::JClass,
) {
    SOFT_KB_HIDDEN_PENDING.store(true, Ordering::Release);
}

pub(crate) struct ImePlugin;

impl Plugin for ImePlugin {
    fn build(&self, app: &mut App) {
        app.init_resource::<SoftKeyboardController>().add_systems(
            PreUpdate,
            drive_soft_keyboard.before(bevy::input::InputSystems),
        );
    }
}

/// 仅响应原版 `EditBox` 焦点的软键盘控制器。
///
/// - `user_interacted` 确保刚打开游戏进入登录界面时，即便原版 XML 存在默认自动聚焦，
///   在玩家真正点击输入框前也绝不会自动弹出软键盘；
/// - `reshow_delay_frames` / `reshow_window_frames` 解决用户手动收起软键盘后，
///   WoW `EditBox` 仍维持焦点 (`typing == true`) 导致再次点击输入框呼不出键盘的 BUG。
#[derive(Resource, Default)]
pub(crate) struct SoftKeyboardController {
    visible: bool,
    user_interacted: bool,
    reshow_delay_frames: u8,
    reshow_window_frames: u8,
    /// 软键盘发送/回车延迟帧倒计时（让同帧/次帧来自 Android UI 线程的末词 `Ime::Commit` 先落入输入框）。
    pending_enter_frames: u8,
    #[cfg(target_os = "android")]
    last_text: String,
    #[cfg(target_os = "android")]
    saw_winit_ime: bool,
}

impl SoftKeyboardController {
    /// 玩家刚刚完成了一次可能聚焦输入框的点击（自由区点击或点击聊天打字气泡）。
    ///
    /// 延后 2 帧待 WoW 完成焦点切换判定，然后在接下来 6 帧内若仍处于 `typing == true`，
    /// 即使 `visible` 原本就是 `true` 也强制重新调用 `show_android_keyboard()`。
    pub(crate) fn schedule_reshow_after_click(&mut self) {
        self.user_interacted = true;
        self.reshow_delay_frames = 2;
        self.reshow_window_frames = 6;
    }
}

fn drive_soft_keyboard(
    mut ctrl: ResMut<SoftKeyboardController>,
    mobile: Option<Res<MobileClientState>>,
    mut ui_queue: Option<ResMut<MobileUiQueue>>,
    mut ime_events: MessageReader<Ime>,
    mut lifecycle: MessageReader<AppLifecycle>,
    mut windows: Query<(Entity, &mut Window), With<PrimaryWindow>>,
    mut keys_out: MessageWriter<KeyboardInput>,
) {
    let Ok((window_entity, mut window)) = windows.single_mut() else {
        return;
    };

    for ev in lifecycle.read() {
        if matches!(ev, AppLifecycle::WillSuspend | AppLifecycle::Suspended) {
            ctrl.reshow_delay_frames = 0;
            ctrl.reshow_window_frames = 0;
            ctrl.pending_enter_frames = 0;
            SOFT_ENTER_PENDING.store(false, Ordering::Relaxed);
            SOFT_KB_HIDDEN_PENDING.store(false, Ordering::Relaxed);
            if ctrl.visible {
                ctrl.visible = false;
                window.ime_enabled = false;
                hide_android_keyboard();
            }
        }
    }

    let want_visible = mobile.is_some_and(|m| m.typing) && ctrl.user_interacted;
    let mut should_force_show = false;
    if ctrl.reshow_delay_frames > 0 {
        ctrl.reshow_delay_frames -= 1;
    } else if ctrl.reshow_window_frames > 0 {
        if want_visible {
            should_force_show = true;
            ctrl.reshow_window_frames = 0;
        } else {
            ctrl.reshow_window_frames -= 1;
        }
    }

    if want_visible != ctrl.visible || (want_visible && should_force_show) {
        ctrl.visible = want_visible;
        window.ime_enabled = want_visible;
        if want_visible {
            SOFT_KB_HIDDEN_PENDING.store(false, Ordering::Relaxed);
            #[cfg(target_os = "android")]
            {
                ctrl.last_text = current_android_ime_text().unwrap_or_default();
            }
            show_android_keyboard();
        } else {
            ctrl.pending_enter_frames = 0;
            SOFT_ENTER_PENDING.store(false, Ordering::Relaxed);
            SOFT_KB_HIDDEN_PENDING.store(false, Ordering::Relaxed);
            hide_android_keyboard();
        }
    }

    // 1. 先转发标准 Bevy `Ime::Commit` 事件，确保按「发送」前的最后一个词已进入输入框。
    let mut got_winit_commit = false;
    let mut emitted_enter = false;
    for ev in ime_events.read() {
        if let Ime::Commit { value, .. } = ev {
            if !value.is_empty() {
                got_winit_commit = true;
                if value.contains('\n') || value.contains('\r') {
                    emitted_enter = true;
                    ctrl.pending_enter_frames = 0;
                }
                emit_committed_text(window_entity, value, &mut keys_out);
            }
        }
    }

    // 2. Android `GameActivity` `TextInputState` 增量兜底（仅未收到 winit IME 时启用，避免每帧 JNI 开销）。
    #[cfg(target_os = "android")]
    {
        if got_winit_commit {
            ctrl.saw_winit_ime = true;
            if let Some(t) = current_android_ime_text() {
                ctrl.last_text = t;
            }
        } else if ctrl.visible && !ctrl.saw_winit_ime {
            if let Some(app) = bevy::android::ANDROID_APP.get() {
                let state = app.text_input_state();
                if state.compose_region.is_none() && state.text != ctrl.last_text {
                    let prev_chars: Vec<char> = ctrl.last_text.chars().collect();
                    let next_chars: Vec<char> = state.text.chars().collect();
                    let common = prev_chars
                        .iter()
                        .zip(next_chars.iter())
                        .take_while(|(a, b)| a == b)
                        .count();
                    let deletes = prev_chars.len().saturating_sub(common);
                    for _ in 0..deletes {
                        emit_special_key(
                            window_entity,
                            KeyCode::Backspace,
                            Key::Backspace,
                            &mut keys_out,
                        );
                    }
                    if common < next_chars.len() {
                        let added: String = next_chars[common..].iter().collect();
                        if added.contains('\n') || added.contains('\r') {
                            emitted_enter = true;
                            ctrl.pending_enter_frames = 0;
                        }
                        emit_committed_text(window_entity, &added, &mut keys_out);
                    }
                    ctrl.last_text = state.text;
                }
            }
        }
    }
    #[cfg(not(target_os = "android"))]
    let _ = got_winit_commit;

    // 3. 再消费 Android `onEditorAction` / `dispatchKeyEvent` 捕获的软键盘发送/回车键：
    //    延后 1 帧发射 KeyCode::Enter，保证同拍提交的中文/英文候选词先落入 EditBox，再发送消息。
    if SOFT_ENTER_PENDING.swap(false, Ordering::AcqRel) {
        SOFT_KB_HIDDEN_PENDING.store(false, Ordering::Relaxed);
        if ctrl.visible && !emitted_enter {
            ctrl.pending_enter_frames = 2;
        }
    }
    if ctrl.pending_enter_frames > 0 {
        ctrl.pending_enter_frames -= 1;
        if ctrl.pending_enter_frames == 0 && ctrl.visible {
            emit_special_key(window_entity, KeyCode::Enter, Key::Enter, &mut keys_out);
            emitted_enter = true;
            SOFT_KB_HIDDEN_PENDING.store(false, Ordering::Relaxed);
            #[cfg(target_os = "android")]
            {
                ctrl.last_text = current_android_ime_text().unwrap_or_default();
            }
        }
    }

    // 4. 用户主动点击软键盘收起键时（且当前没有待发回车），自动失焦并隐藏悬浮聊天输入条，避免残留。
    if ctrl.pending_enter_frames == 0
        && !emitted_enter
        && SOFT_KB_HIDDEN_PENDING.swap(false, Ordering::AcqRel)
        && ctrl.visible
    {
        if let Some(q) = ui_queue.as_deref_mut() {
            q.blur_chat_input();
        }
    }
}

fn emit_committed_text(
    window: Entity,
    text: &str,
    keys_out: &mut MessageWriter<KeyboardInput>,
) {
    let mut buf = String::new();
    for ch in text.chars() {
        if ch == '\n' || ch == '\r' {
            if !buf.is_empty() {
                emit_text_chunk(window, &buf, keys_out);
                buf.clear();
            }
            emit_special_key(window, KeyCode::Enter, Key::Enter, keys_out);
        } else {
            buf.push(ch);
        }
    }
    if !buf.is_empty() {
        emit_text_chunk(window, &buf, keys_out);
    }
}

fn emit_text_chunk(window: Entity, chunk: &str, keys_out: &mut MessageWriter<KeyboardInput>) {
    keys_out.write(KeyboardInput {
        key_code: KeyCode::Unidentified(NativeKeyCode::Unidentified),
        logical_key: Key::Character(chunk.into()),
        state: ButtonState::Pressed,
        text: Some(chunk.into()),
        repeat: false,
        window,
    });
    keys_out.write(KeyboardInput {
        key_code: KeyCode::Unidentified(NativeKeyCode::Unidentified),
        logical_key: Key::Character(chunk.into()),
        state: ButtonState::Released,
        text: None,
        repeat: false,
        window,
    });
}

fn emit_special_key(
    window: Entity,
    key_code: KeyCode,
    logical_key: Key,
    keys_out: &mut MessageWriter<KeyboardInput>,
) {
    keys_out.write(KeyboardInput {
        key_code,
        logical_key: logical_key.clone(),
        state: ButtonState::Pressed,
        text: None,
        repeat: false,
        window,
    });
    keys_out.write(KeyboardInput {
        key_code,
        logical_key,
        state: ButtonState::Released,
        text: None,
        repeat: false,
        window,
    });
}

#[cfg(target_os = "android")]
fn current_android_ime_text() -> Option<String> {
    let app = bevy::android::ANDROID_APP.get()?;
    Some(app.text_input_state().text)
}

fn show_android_keyboard() {
    #[cfg(target_os = "android")]
    if let Some(app) = bevy::android::ANDROID_APP.get() {
        app.show_soft_input(false);
    }
}

fn hide_android_keyboard() {
    #[cfg(target_os = "android")]
    if let Some(app) = bevy::android::ANDROID_APP.get() {
        app.hide_soft_input(false);
    }
}
