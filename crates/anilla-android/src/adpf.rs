//! Android 12+ ADPF（`PerformanceHintManager`）帧时长性能提示插件。
//!
//! 实机采样发现：小米 HyperOS 等移动端调度器在应用未登记 ADPF 会话时，即便单帧已超 20–40ms，
//! 仍可能将骁龙大核/超大核长期停留在 ~900 MHz（整机功耗仅 1.2–1.8W）。
//! 本模块在启动 30 帧（主线程、渲染线程及 Bevy Compute Task Pool 全部就绪）后，通过 JNI
//! 向 `MainActivity.startAdpfSession()` 注册关键游戏线程，并在每帧 `First -> PostUpdate`
//! 结束时（不含 `Last` 中 `fps_limit` 的主动睡眠）上报纯 CPU 工作时长，由系统按需提频稳帧。

use benilla_app::MobileHudSnapshot;
use bevy::prelude::*;
use bevy::window::AppLifecycle;

/// 启动后等待的帧数，确保 Bevy 渲染线程与 Compute Task Pool 已完全派生。
#[cfg(target_os = "android")]
const SESSION_INIT_DELAY_FRAMES: u32 = 30;

/// 预留给 Vulkan 提交与合成的缓冲余量（0.5ms），避免临界帧刚好错过 VSync。
#[cfg(target_os = "android")]
const TARGET_HEADROOM_NS: i64 = 500_000;

/// 稳态下（帧耗时远低于目标预算）合并上报的帧数窗口，减少 120 FPS 下高频 JNI + Binder IPC 开销；
/// 一旦出现接近或超过预算的慢帧则立刻上报，确保提频响应零延迟。
#[cfg(target_os = "android")]
const STEADY_REPORT_STRIDE: u8 = 4;

pub(crate) struct AdpfPlugin;

impl Plugin for AdpfPlugin {
    fn build(&self, app: &mut App) {
        app.init_resource::<AdpfState>()
            .add_systems(First, mark_frame_start)
            .add_systems(PostUpdate, report_frame_work);
    }
}

#[derive(Resource)]
struct AdpfState {
    #[cfg(target_os = "android")]
    frames_seen: u32,
    #[cfg(target_os = "android")]
    session_attempted: bool,
    #[cfg(target_os = "android")]
    session_active: bool,
    #[cfg(target_os = "android")]
    suspended: bool,
    #[cfg(target_os = "android")]
    frame_start: Option<std::time::Instant>,
    #[cfg(target_os = "android")]
    last_target_ns: i64,
    #[cfg(target_os = "android")]
    steady_accum_frames: u8,
    #[cfg(target_os = "android")]
    steady_peak_ns: i64,
}

impl Default for AdpfState {
    fn default() -> Self {
        Self {
            #[cfg(target_os = "android")]
            frames_seen: 0,
            #[cfg(target_os = "android")]
            session_attempted: false,
            #[cfg(target_os = "android")]
            session_active: false,
            #[cfg(target_os = "android")]
            suspended: false,
            #[cfg(target_os = "android")]
            frame_start: None,
            #[cfg(target_os = "android")]
            last_target_ns: 16_166_666,
            #[cfg(target_os = "android")]
            steady_accum_frames: 0,
            #[cfg(target_os = "android")]
            steady_peak_ns: 0,
        }
    }
}

fn mark_frame_start(
    _pin: bevy::ecs::system::NonSendMarker,
    mut state: ResMut<AdpfState>,
    mut lifecycle: MessageReader<AppLifecycle>,
) {
    #[cfg(target_os = "android")]
    {
        for ev in lifecycle.read() {
            match ev {
                AppLifecycle::WillSuspend | AppLifecycle::Suspended => {
                    state.suspended = true;
                    state.frame_start = None;
                    state.steady_accum_frames = 0;
                    state.steady_peak_ns = 0;
                }
                AppLifecycle::Running | AppLifecycle::WillResume => {
                    state.suspended = false;
                }
                AppLifecycle::Idle => {}
            }
        }
        if !state.suspended {
            state.frame_start = Some(std::time::Instant::now());
        }
    }
    #[cfg(not(target_os = "android"))]
    {
        let _ = (&mut state, &mut lifecycle);
    }
}

fn report_frame_work(
    _pin: bevy::ecs::system::NonSendMarker,
    mut state: ResMut<AdpfState>,
    hud_snap: Option<Res<MobileHudSnapshot>>,
) {
    #[cfg(target_os = "android")]
    {
        if state.suspended {
            return;
        }
        let target_ns = compute_target_duration_ns(hud_snap.as_deref());

        if !state.session_attempted {
            state.frames_seen = state.frames_seen.saturating_add(1);
            if state.frames_seen >= SESSION_INIT_DELAY_FRAMES {
                state.session_attempted = true;
                state.last_target_ns = target_ns;
                let count = jni_start_adpf_session(target_ns);
                state.session_active = count > 0;
                crate::append_boot_log(&format!(
                    "rust: adpf session active={} tids={} target_ms={:.2}",
                    state.session_active,
                    count,
                    (target_ns as f64) / 1_000_000.0
                ));
            }
            return;
        }

        if !state.session_active {
            return;
        }

        if target_ns != state.last_target_ns {
            state.last_target_ns = target_ns;
            jni_update_adpf_target(target_ns);
        }

        if let Some(start) = state.frame_start.take() {
            // 仅上报有效工作时长（钳位至 [0.5ms, 250ms]，过滤切后台/加载屏异常尖峰）。
            let raw_ns = start.elapsed().as_nanos().min(250_000_000) as i64;
            if raw_ns >= 500_000 {
                let near_budget = raw_ns >= (target_ns * 85) / 100;
                state.steady_peak_ns = state.steady_peak_ns.max(raw_ns);
                state.steady_accum_frames = state.steady_accum_frames.saturating_add(1);
                if near_budget || state.steady_accum_frames >= STEADY_REPORT_STRIDE {
                    let report_ns = state.steady_peak_ns;
                    state.steady_accum_frames = 0;
                    state.steady_peak_ns = 0;
                    jni_report_adpf_work(report_ns);
                }
            }
        }
    }
    #[cfg(not(target_os = "android"))]
    {
        let _ = (&mut state, hud_snap);
    }
}

#[cfg(target_os = "android")]
fn compute_target_duration_ns(snap: Option<&MobileHudSnapshot>) -> i64 {
    let cap = snap.map_or(60, |s| s.settings.gfx_fps_cap);
    let target_fps = if cap == 0 { 60 } else { cap.clamp(24, 120) };
    (1_000_000_000i64 / i64::from(target_fps))
        .saturating_sub(TARGET_HEADROOM_NS)
        .max(8_000_000)
}

#[cfg(target_os = "android")]
fn jni_start_adpf_session(target_ns: i64) -> i32 {
    let Some(app) = bevy::android::ANDROID_APP.get() else {
        return 0;
    };
    let vm_ptr = app.vm_as_ptr().cast::<jni::sys::JavaVM>();
    let act_ptr = app.activity_as_ptr() as jni::sys::jobject;
    if vm_ptr.is_null() || act_ptr.is_null() {
        return 0;
    }
    // SAFETY: `vm_ptr` 与 `act_ptr` 在 `GameActivity` 生命周期内持续有效，`ManuallyDrop` 防止释放全局引用。
    unsafe {
        let Ok(vm) = jni::JavaVM::from_raw(vm_ptr) else {
            return 0;
        };
        let Ok(mut env) = vm.attach_current_thread() else {
            return 0;
        };
        let activity = std::mem::ManuallyDrop::new(jni::objects::JObject::from_raw(act_ptr));
        match env.call_method(
            &*activity,
            "startAdpfSession",
            "(J)I",
            &[jni::objects::JValue::Long(target_ns)],
        ) {
            Ok(v) => v.i().unwrap_or(0),
            Err(_) => {
                let _ = env.exception_clear();
                0
            }
        }
    }
}

#[cfg(target_os = "android")]
fn jni_report_adpf_work(work_ns: i64) {
    let Some(app) = bevy::android::ANDROID_APP.get() else {
        return;
    };
    let vm_ptr = app.vm_as_ptr().cast::<jni::sys::JavaVM>();
    let act_ptr = app.activity_as_ptr() as jni::sys::jobject;
    if vm_ptr.is_null() || act_ptr.is_null() {
        return;
    }
    unsafe {
        let Ok(vm) = jni::JavaVM::from_raw(vm_ptr) else {
            return;
        };
        let Ok(mut env) = vm.attach_current_thread() else {
            return;
        };
        let activity = std::mem::ManuallyDrop::new(jni::objects::JObject::from_raw(act_ptr));
        if env
            .call_method(
                &*activity,
                "reportAdpfWorkDuration",
                "(J)V",
                &[jni::objects::JValue::Long(work_ns)],
            )
            .is_err()
        {
            let _ = env.exception_clear();
        }
    }
}

#[cfg(target_os = "android")]
fn jni_update_adpf_target(target_ns: i64) {
    let Some(app) = bevy::android::ANDROID_APP.get() else {
        return;
    };
    let vm_ptr = app.vm_as_ptr().cast::<jni::sys::JavaVM>();
    let act_ptr = app.activity_as_ptr() as jni::sys::jobject;
    if vm_ptr.is_null() || act_ptr.is_null() {
        return;
    }
    unsafe {
        let Ok(vm) = jni::JavaVM::from_raw(vm_ptr) else {
            return;
        };
        let Ok(mut env) = vm.attach_current_thread() else {
            return;
        };
        let activity = std::mem::ManuallyDrop::new(jni::objects::JObject::from_raw(act_ptr));
        if env
            .call_method(
                &*activity,
                "updateAdpfTargetDuration",
                "(J)V",
                &[jni::objects::JValue::Long(target_ns)],
            )
            .is_err()
        {
            let _ = env.exception_clear();
        }
    }
}
