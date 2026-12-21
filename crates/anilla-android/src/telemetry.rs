//! On-device M2 diagnostics written to `benilla-config/android-boot.log`:
//! - One-shot GPU adapter, Vulkan limits, native BC support, and primary window geometry.
//! - Real-time `AppLifecycle` transitions (background/foreground).
//! - Periodic (15 s) FPS, average frame time, and process `VmRSS` memory footprint.

use benilla_app::MobileHudSnapshot;
use bevy::prelude::*;
use bevy::render::renderer::{RenderAdapterInfo, RenderDevice};
use bevy::window::{AppLifecycle, PrimaryWindow};

const REPORT_INTERVAL_SECS: f64 = 15.0;
const PERF_OVERLAY_INTERVAL_SECS: f64 = 0.65;

pub(crate) struct TelemetryPlugin;

impl Plugin for TelemetryPlugin {
    fn build(&self, app: &mut App) {
        app.init_resource::<TelemetryState>().add_systems(
            Update,
            (
                log_gpu_once,
                log_lifecycle,
                log_periodic_health,
                update_perf_overlay,
            ),
        );
    }
}

#[derive(Resource)]
struct TelemetryState {
    logged_gpu: bool,
    lifecycle: &'static str,
    window_start_secs: f64,
    frames: u32,
    dt_sum_ms: f64,
    dt_max_ms: f64,
    // 顶栏实时性能监控滑窗（仅开关打开时刷新）
    perf_start_secs: f64,
    perf_frames: u32,
    perf_dt_sum_ms: f64,
    #[allow(dead_code)]
    last_proc_cpu_ticks: Option<u64>,
    #[allow(dead_code)]
    last_proc_cpu_secs: f64,
}

impl Default for TelemetryState {
    fn default() -> Self {
        Self {
            logged_gpu: false,
            lifecycle: "Running",
            window_start_secs: 0.0,
            frames: 0,
            dt_sum_ms: 0.0,
            dt_max_ms: 0.0,
            perf_start_secs: 0.0,
            perf_frames: 0,
            perf_dt_sum_ms: 0.0,
            last_proc_cpu_ticks: None,
            last_proc_cpu_secs: 0.0,
        }
    }
}

fn log_gpu_once(
    mut state: ResMut<TelemetryState>,
    adapter: Option<Res<RenderAdapterInfo>>,
    device: Option<Res<RenderDevice>>,
    windows: Query<&Window, With<PrimaryWindow>>,
) {
    if state.logged_gpu {
        return;
    }
    let Ok(win) = windows.single() else {
        return;
    };
    state.logged_gpu = true;

    let gpu_desc = match adapter.as_deref() {
        Some(info) => format!(
            "{} ({:?}, {:?}, driver={} {})",
            info.name, info.backend, info.device_type, info.driver, info.driver_info
        ),
        None => "unknown".to_owned(),
    };
    let limits_desc = match device.as_deref() {
        Some(dev) => {
            let l = dev.limits();
            format!(
                "max_tex2d={} max_sampled_tex={} max_storage_bufs={}",
                l.max_texture_dimension_2d,
                l.max_sampled_textures_per_shader_stage,
                l.max_storage_buffers_per_shader_stage
            )
        }
        None => "limits=unknown".to_owned(),
    };
    let line = format!(
        "rust: gpu=[{gpu_desc}] {limits_desc} bc_native={} base_mip={} window={}x{} scale={:.2}",
        benilla_assets::bc_supported(),
        benilla_assets::tex_filter().base_mip,
        win.resolution.physical_width(),
        win.resolution.physical_height(),
        win.resolution.scale_factor(),
    );
    info!("{line}");
    crate::append_boot_log(&line);
}

fn log_lifecycle(mut state: ResMut<TelemetryState>, mut events: MessageReader<AppLifecycle>) {
    for ev in events.read() {
        let label = match ev {
            AppLifecycle::Idle => "Idle",
            AppLifecycle::Running => "Running",
            AppLifecycle::WillSuspend => "WillSuspend",
            AppLifecycle::Suspended => "Suspended",
            AppLifecycle::WillResume => "WillResume",
        };
        state.lifecycle = label;
        let line = format!("rust: lifecycle -> {label} rss_mb={}", read_rss_mb());
        info!("{line}");
        crate::append_boot_log(&line);
    }
}

fn log_periodic_health(mut state: ResMut<TelemetryState>, time: Res<Time<Real>>) {
    let now = time.elapsed_secs_f64();
    let dt_ms = f64::from(time.delta_secs()) * 1000.0;
    if state.frames == 0 && state.window_start_secs == 0.0 {
        state.window_start_secs = now;
    }
    state.frames += 1;
    state.dt_sum_ms += dt_ms;
    if dt_ms > state.dt_max_ms {
        state.dt_max_ms = dt_ms;
    }
    let elapsed = now - state.window_start_secs;
    if elapsed < REPORT_INTERVAL_SECS {
        return;
    }
    let fps = f64::from(state.frames) / elapsed.max(1e-6);
    let avg_ms = state.dt_sum_ms / f64::from(state.frames.max(1));
    let max_ms = state.dt_max_ms;
    let rss_mb = read_rss_mb();
    let line = format!(
        "rust: [+{:.0}s] fps={fps:.1} avg_ms={avg_ms:.1} max_ms={max_ms:.1} rss_mb={rss_mb} state={}",
        now, state.lifecycle
    );
    info!("{line}");
    crate::append_boot_log(&line);

    state.window_start_secs = now;
    state.frames = 0;
    state.dt_sum_ms = 0.0;
    state.dt_max_ms = 0.0;
}

/// 当 ESC 菜单中开启「性能监控」时，每 ~0.65 秒采集一次 FPS、功耗、温度、GPU/CPU 占用与内存并写入快照。
fn update_perf_overlay(
    mut state: ResMut<TelemetryState>,
    time: Res<Time<Real>>,
    hud_snap: Option<ResMut<MobileHudSnapshot>>,
) {
    let Some(mut snap) = hud_snap else {
        return;
    };
    if !snap.settings.perf_overlay {
        state.perf_frames = 0;
        state.perf_dt_sum_ms = 0.0;
        state.perf_start_secs = 0.0;
        return;
    }

    let now = time.elapsed_secs_f64();
    let dt_ms = f64::from(time.delta_secs()) * 1000.0;
    if state.perf_frames == 0 && state.perf_start_secs == 0.0 {
        state.perf_start_secs = now;
    }
    state.perf_frames += 1;
    state.perf_dt_sum_ms += dt_ms;

    let elapsed = now - state.perf_start_secs;
    if elapsed < PERF_OVERLAY_INTERVAL_SECS {
        return;
    }

    let fps = f64::from(state.perf_frames) / elapsed.max(1e-6);
    let avg_ms = state.perf_dt_sum_ms / f64::from(state.perf_frames.max(1));
    state.perf_start_secs = now;
    state.perf_frames = 0;
    state.perf_dt_sum_ms = 0.0;

    let mut tail_parts: Vec<String> = Vec::with_capacity(6);

    if let Some((power_mw, temp_x10, _level_pct)) = sample_android_power_stats() {
        if power_mw > 0 {
            tail_parts.push(format!("功耗 {:.1}W", (power_mw as f64) / 1000.0));
        }
        if temp_x10 > 0 {
            tail_parts.push(format!("{:.1}℃", (temp_x10 as f64) / 10.0));
        }
    }

    if let Some(gpu_pct) = read_gpu_busy_percent() {
        tail_parts.push(format!("GPU {gpu_pct}%"));
    } else {
        tail_parts.push(format!("帧耗 {avg_ms:.1}ms"));
    }

    if let Some(cpu_pct) = sample_proc_cpu_percent(&mut state, now) {
        tail_parts.push(format!("CPU {cpu_pct}%"));
    }

    let rss_mb = read_rss_mb();
    if rss_mb >= 1024 {
        tail_parts.push(format!("内存 {:.2}G", (rss_mb as f64) / 1024.0));
    } else if rss_mb > 0 {
        tail_parts.push(format!("内存 {rss_mb}M"));
    }

    snap.perf_head = format!("FPS {fps:.0}");
    snap.perf_tail = tail_parts.join(" | ");
    snap.perf_dirty = true;
}

/// 读取 Android / 高通 Adreno / Mali 公开 sysfs GPU 负载百分比（无法读取时返回 `None`）。
fn read_gpu_busy_percent() -> Option<u32> {
    #[cfg(any(target_os = "android", target_os = "linux"))]
    {
        // 1. 高通 Adreno `gpubusy`（格式："<busy> <total>"，Android 14 普通应用可直接读取）。
        if let Ok(text) = std::fs::read_to_string("/sys/class/kgsl/kgsl-3d0/gpubusy") {
            let mut it = text.split_whitespace();
            if let (Some(busy), Some(total)) = (
                it.next().and_then(|s| s.parse::<u64>().ok()),
                it.next().and_then(|s| s.parse::<u64>().ok()),
            ) {
                if total > 0 {
                    let pct = ((busy.saturating_mul(100)) / total).min(100) as u32;
                    return Some(pct);
                }
            }
        }
        // 2. 高通 / Mali / 联发科单数值 GPU 负载节点兜底。
        const SINGLE_VAL_PATHS: &[&str] = &[
            "/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage",
            "/sys/class/misc/mali0/device/utilisation",
            "/sys/devices/platform/mali/utilization",
            "/sys/module/ged/parameters/gpu_loading",
        ];
        for path in SINGLE_VAL_PATHS {
            if let Ok(text) = std::fs::read_to_string(path) {
                let digits: String = text
                    .trim()
                    .chars()
                    .take_while(|c| c.is_ascii_digit())
                    .collect();
                if let Ok(pct) = digits.parse::<u32>() {
                    return Some(pct.min(100));
                }
            }
        }
        None
    }
    #[cfg(not(any(target_os = "android", target_os = "linux")))]
    {
        None
    }
}

/// 基于 `/proc/self/stat` 计算本进程真实 CPU 占用率（Android 14 沙箱内 100% 可读）。
fn sample_proc_cpu_percent(state: &mut TelemetryState, now_secs: f64) -> Option<u32> {
    #[cfg(any(target_os = "android", target_os = "linux"))]
    {
        let text = std::fs::read_to_string("/proc/self/stat").ok()?;
        let rparen = text.rfind(')')?;
        let rest = text.get(rparen + 2..)?;
        let mut fields = rest.split_whitespace();
        // 字段索引（紧接 ')' 后从 state=0 开始）：utime=11, stime=12。
        let utime = fields.nth(11)?.parse::<u64>().ok()?;
        let stime = fields.next()?.parse::<u64>().ok()?;
        let total_ticks = utime.saturating_add(stime);

        let prev_ticks = state.last_proc_cpu_ticks.replace(total_ticks);
        let prev_secs = state.last_proc_cpu_secs;
        state.last_proc_cpu_secs = now_secs;

        let prev = prev_ticks?;
        let dt = now_secs - prev_secs;
        if dt <= 0.05 {
            return None;
        }
        let delta_ticks = total_ticks.saturating_sub(prev) as f64;
        // Android / Linux 标准 USER_HZ = 100 ticks/s；折算为整机 CPU 百分比。
        // 缓存核心数：每次调用 `available_parallelism()` 都会在 Android 14+ 上触发多次
        // `/sys/fs/cgroup` SELinux 审计拒绝日志，启动后测一次即可。
        static CORES: std::sync::OnceLock<f64> = std::sync::OnceLock::new();
        let cores = *CORES.get_or_init(|| {
            std::thread::available_parallelism()
                .map(|n| n.get() as f64)
                .unwrap_or(8.0)
                .max(1.0)
        });
        let pct = (delta_ticks / (dt * 100.0 * cores) * 100.0).clamp(0.0, 100.0);
        Some(pct.round() as u32)
    }
    #[cfg(not(any(target_os = "android", target_os = "linux")))]
    {
        let _ = (state, now_secs);
        None
    }
}

/// 通过 JNI 调用 `MainActivity.samplePowerStats()` 读取实时电池功耗 (mW)、温度 (0.1℃)、电量 (%)。
fn sample_android_power_stats() -> Option<(i64, i32, i32)> {
    #[cfg(target_os = "android")]
    {
        let app = bevy::android::ANDROID_APP.get()?;
        let vm_ptr = app.vm_as_ptr().cast::<jni::sys::JavaVM>();
        let act_ptr = app.activity_as_ptr() as jni::sys::jobject;
        if vm_ptr.is_null() || act_ptr.is_null() {
            return None;
        }
        // SAFETY: `vm_ptr` 与 `act_ptr` 在 `GameActivity` 生命周期内始终有效，使用 `ManuallyDrop` 避免误释放全局引用。
        unsafe {
            let vm = jni::JavaVM::from_raw(vm_ptr).ok()?;
            let mut env = vm.attach_current_thread().ok()?;
            let activity = std::mem::ManuallyDrop::new(jni::objects::JObject::from_raw(act_ptr));
            let val = match env.call_method(
                &*activity,
                "samplePowerStats",
                "()Ljava/lang/String;",
                &[],
            ) {
                Ok(v) => v,
                Err(_) => {
                    let _ = env.exception_clear();
                    return None;
                }
            };
            let obj = val.l().ok()?;
            if obj.is_null() {
                return None;
            }
            let jstr = jni::objects::JString::from(obj);
            let s: String = env.get_string(&jstr).ok()?.into();
            let mut parts = s.split('|');
            let power_mw = parts.next()?.parse::<i64>().ok()?;
            let temp_x10 = parts.next()?.parse::<i32>().ok()?;
            let level_pct = parts.next()?.parse::<i32>().ok()?;
            Some((power_mw, temp_x10, level_pct))
        }
    }
    #[cfg(not(target_os = "android"))]
    {
        None
    }
}

/// Read current process resident set size (MB) from Linux `/proc/self/status`.
fn read_rss_mb() -> u64 {
    #[cfg(any(target_os = "android", target_os = "linux"))]
    {
        let Ok(text) = std::fs::read_to_string("/proc/self/status") else {
            return 0;
        };
        for line in text.lines() {
            if let Some(rest) = line.strip_prefix("VmRSS:") {
                if let Some(kb) = rest
                    .split_whitespace()
                    .next()
                    .and_then(|n| n.parse::<u64>().ok())
                {
                    return kb / 1024;
                }
            }
        }
        0
    }
    #[cfg(not(any(target_os = "android", target_os = "linux")))]
    {
        0
    }
}
