//! Android 原生语音转文字桥接（`SpeechRecognizer` + 系统 `RECOGNIZE_SPEECH` 双重回退 JNI 通道）。
//!
//! 点击底中聊天区或聊天面板内小喇叭按钮后，通过 JNI 调用 `MainActivity.startVoiceInput()`；
//! 识别完成后由 Java 侧回调 `nativeOnVoiceResult`，在下一帧直接自动发送到当前聊天频道；
//! 状态提示与不可用兜底（例如无系统语音服务时自动弹起输入法以便点键盘麦克风）通过 `nativeOnVoiceStatus` 回传。

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

/// 状态事件类型：0 = 普通提示（如开始聆听），1 = 错误提示，2 = 语音服务不可用（回退弹起输入框供输入法语音输入）。
#[derive(Clone, Debug)]
pub(crate) struct VoiceStatusEvent {
    pub(crate) kind: u8,
    pub(crate) message: String,
}

static VOICE_LISTENING: AtomicBool = AtomicBool::new(false);
static VOICE_QUEUE: OnceLock<Mutex<VecDeque<String>>> = OnceLock::new();
static VOICE_STATUS_QUEUE: OnceLock<Mutex<VecDeque<VoiceStatusEvent>>> = OnceLock::new();

fn queue() -> &'static Mutex<VecDeque<String>> {
    VOICE_QUEUE.get_or_init(|| Mutex::new(VecDeque::new()))
}

fn status_queue() -> &'static Mutex<VecDeque<VoiceStatusEvent>> {
    VOICE_STATUS_QUEUE.get_or_init(|| Mutex::new(VecDeque::new()))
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

/// 取出全部语音识别状态/错误提示事件。
pub(crate) fn drain_statuses() -> Vec<VoiceStatusEvent> {
    let mut guard = status_queue().lock().unwrap_or_else(|e| e.into_inner());
    guard.drain(..).collect()
}

/// 触发 Android 原生语音识别（桌面端为安全空操作）。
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

#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "system" fn Java_com_anilla_wotlk_MainActivity_nativeOnVoiceStatus(
    mut env: jni::JNIEnv,
    _class: jni::objects::JClass,
    kind: jni::sys::jint,
    msg: jni::objects::JString,
) {
    if msg.is_null() {
        return;
    }
    if let Ok(java_str) = env.get_string(&msg) {
        let s: String = java_str.into();
        let trimmed = s.trim();
        if !trimmed.is_empty() {
            let mut guard = status_queue().lock().unwrap_or_else(|e| e.into_inner());
            guard.push_back(VoiceStatusEvent {
                kind: kind.clamp(0, 255) as u8,
                message: trimmed.to_string(),
            });
        }
    }
}
