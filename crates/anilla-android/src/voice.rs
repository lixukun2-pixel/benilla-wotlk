//! Android 原生语音转文字桥接（`SpeechRecognizer` JNI 通道，绝不弹出软键盘）。
//!
//! 点击底中聊天区小喇叭按钮后，通过 JNI 调用 `MainActivity.startVoiceInput()`；
//! 识别完成后由 Java 侧回调 `nativeOnVoiceResult`，在下一帧直接自动发送到当前聊天频道。

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

static VOICE_LISTENING: AtomicBool = AtomicBool::new(false);
static VOICE_QUEUE: OnceLock<Mutex<VecDeque<String>>> = OnceLock::new();

fn queue() -> &'static Mutex<VecDeque<String>> {
    VOICE_QUEUE.get_or_init(|| Mutex::new(VecDeque::new()))
}

/// 当前 Android 语音识别是否正在聆听（供小喇叭图标脉冲高亮）。
pub(crate) fn is_listening() -> bool {
    VOICE_LISTENING.load(Ordering::Relaxed)
}

/// 取出全部已识别待自动发送的语音聊天文本。
pub(crate) fn drain_results() -> Vec<String> {
    let mut guard = queue().lock().unwrap_or_else(|e| e.into_inner());
    guard.drain(..).collect()
}

/// 触发 Android 原生无软键盘语音识别（桌面端为安全空操作）。
pub(crate) fn trigger_voice_input() {
    #[cfg(target_os = "android")]
    {
        let Some(app) = bevy::android::ANDROID_APP.get() else {
            return;
        };
        let vm_ptr = app.vm_as_ptr().cast::<jni::sys::JavaVM>();
        let act_ptr = app.activity_as_ptr() as jni::sys::jobject;
        if vm_ptr.is_null() || act_ptr.is_null() {
            return;
        }
        // SAFETY: `vm_ptr` and `act_ptr` are valid for the lifetime of `GameActivity`.
        // We wrap `act_ptr` with `ManuallyDrop` so jni-rs never calls `DeleteLocalRef` on it.
        unsafe {
            let Ok(vm) = jni::JavaVM::from_raw(vm_ptr) else {
                return;
            };
            let Ok(mut env) = vm.attach_current_thread() else {
                return;
            };
            let activity = std::mem::ManuallyDrop::new(jni::objects::JObject::from_raw(act_ptr));
            let res = env.call_method(&*activity, "startVoiceInput", "()V", &[]);
            if let Err(err) = res {
                crate::append_boot_log(&format!("voice: JNI startVoiceInput failed: {err}"));
                let _ = env.exception_clear();
            }
        }
    }
}

#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "system" fn Java_com_anilla_wotlk_MainActivity_nativeOnVoiceState(
    _env: jni::JNIEnv,
    _class: jni::objects::JClass,
    listening: jni::sys::jboolean,
) {
    VOICE_LISTENING.store(listening != 0, Ordering::Relaxed);
}

#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "system" fn Java_com_anilla_wotlk_MainActivity_nativeOnVoiceResult(
    mut env: jni::JNIEnv,
    _class: jni::objects::JClass,
    text: jni::objects::JString,
) {
    if text.is_null() {
        return;
    }
    if let Ok(java_str) = env.get_string(&text) {
        let s: String = java_str.into();
        let trimmed = s.trim();
        if !trimmed.is_empty() {
            let mut guard = queue().lock().unwrap_or_else(|e| e.into_inner());
            guard.push_back(trimmed.to_string());
        }
    }
}
