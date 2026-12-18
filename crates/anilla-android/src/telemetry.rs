//! On-device M2 diagnostics written to `benilla-config/android-boot.log`:
//! - One-shot GPU adapter, Vulkan limits, native BC support, and primary window geometry.
//! - Real-time `AppLifecycle` transitions (background/foreground).
//! - Periodic (15 s) FPS, average frame time, and process `VmRSS` memory footprint.

use bevy::prelude::*;
use bevy::render::renderer::{RenderAdapterInfo, RenderDevice};
use bevy::window::{AppLifecycle, PrimaryWindow};

const REPORT_INTERVAL_SECS: f64 = 15.0;

pub(crate) struct TelemetryPlugin;

impl Plugin for TelemetryPlugin {
    fn build(&self, app: &mut App) {
        app.init_resource::<TelemetryState>()
            .add_systems(Update, (log_gpu_once, log_lifecycle, log_periodic_health));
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
