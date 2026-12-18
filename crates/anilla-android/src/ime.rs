//! Android soft-keyboard (IME) bridge for WoW 3.3.5a `EditBox`es (login, chat, macros, search).
//!
//! - Auto-opens Android's native soft keyboard when a WoW `EditBox` gains keyboard focus
//!   (`MobileClientState::typing`), or manually via the `KB` touch HUD button.
//! - Forwards both `bevy::window::Ime::Commit` events (when emitted by `winit`) and `GameActivity`
//!   `TextInputState` diffs (when `winit` leaves text in `GameTextInput`), supporting Chinese IME
//!   composition, multi-character commits, Backspace, and Enter.

use benilla_app::MobileClientState;
use bevy::input::keyboard::{Key, KeyboardInput, NativeKeyCode};
use bevy::input::ButtonState;
use bevy::prelude::*;
use bevy::window::{AppLifecycle, Ime, PrimaryWindow};

pub(crate) struct ImePlugin;

impl Plugin for ImePlugin {
    fn build(&self, app: &mut App) {
        app.init_resource::<SoftKeyboardController>().add_systems(
            PreUpdate,
            drive_soft_keyboard.before(bevy::input::InputSystems),
        );
    }
}

/// Coordinates automatic (`EditBox` focus) and manual (`KB` HUD button) soft-keyboard visibility.
#[derive(Resource, Default)]
pub(crate) struct SoftKeyboardController {
    visible: bool,
    manual_override: Option<bool>,
    prev_typing: bool,
    pending_toggle: bool,
    #[cfg(target_os = "android")]
    last_text: String,
    #[cfg(target_os = "android")]
    saw_winit_ime: bool,
}

impl SoftKeyboardController {
    /// Request toggling the OS soft keyboard (invoked by the `KB` HUD button).
    pub(crate) fn request_toggle(&mut self) {
        self.pending_toggle = true;
    }
}

fn drive_soft_keyboard(
    mut ctrl: ResMut<SoftKeyboardController>,
    mobile: Option<Res<MobileClientState>>,
    mut ime_events: MessageReader<Ime>,
    mut lifecycle: MessageReader<AppLifecycle>,
    mut windows: Query<(Entity, &mut Window), With<PrimaryWindow>>,
    mut keys_out: MessageWriter<KeyboardInput>,
) {
    let Ok((window_entity, mut window)) = windows.single_mut() else {
        return;
    };

    // Hide soft keyboard cleanly on OS suspend.
    for ev in lifecycle.read() {
        if matches!(ev, AppLifecycle::WillSuspend | AppLifecycle::Suspended) {
            ctrl.manual_override = None;
            ctrl.pending_toggle = false;
            if ctrl.visible {
                ctrl.visible = false;
                window.ime_enabled = false;
                hide_android_keyboard();
            }
        }
    }

    let typing = mobile.is_some_and(|m| m.typing);
    if typing != ctrl.prev_typing {
        // An explicit focus change in WoW clears any stale manual override.
        ctrl.manual_override = None;
        ctrl.prev_typing = typing;
    }

    if ctrl.pending_toggle {
        ctrl.pending_toggle = false;
        let next = !ctrl.visible;
        ctrl.manual_override = Some(next);
    }

    let want_visible = ctrl.manual_override.unwrap_or(typing);
    if want_visible != ctrl.visible {
        ctrl.visible = want_visible;
        window.ime_enabled = want_visible;
        if want_visible {
            #[cfg(target_os = "android")]
            {
                ctrl.last_text = current_android_ime_text().unwrap_or_default();
            }
            show_android_keyboard();
        } else {
            hide_android_keyboard();
        }
    }

    // 1. Forward standard Bevy `Ime::Commit` events (if `winit` emits them).
    let mut got_winit_commit = false;
    for ev in ime_events.read() {
        if let Ime::Commit { value, .. } = ev {
            if !value.is_empty() {
                got_winit_commit = true;
                emit_committed_text(window_entity, value, &mut keys_out);
            }
        }
    }

    // 2. On Android `GameActivity`, also diff `AndroidApp::text_input_state()` whenever no
    //    pre-edit composition is active and `winit` did not already deliver `Ime::Commit`.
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
                        emit_special_key(window_entity, KeyCode::Backspace, Key::Backspace, &mut keys_out);
                    }
                    if common < next_chars.len() {
                        let added: String = next_chars[common..].iter().collect();
                        emit_committed_text(window_entity, &added, &mut keys_out);
                    }
                    ctrl.last_text = state.text;
                }
            }
        }
    }
    #[cfg(not(target_os = "android"))]
    let _ = got_winit_commit;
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
