//! Android `GameActivity` entry point for `benilla-wotlk` (WoW 3.3.5a, build 12340).
//!
//! Responsibilities in M1–M3:
//! - Expose `#[bevy_main]` so `GameActivity` boots Bevy into `libanilla_android.so`.
//! - Resolve the writable external app directory (`/Android/data/<pkg>/files`) via
//!   `bevy::android::ANDROID_APP`, set `BENILLA_HOME` and `WOW_INSTALL`, and create the expected
//!   folders (`WoW/`, `benilla-config/`) on first launch.
//! - Write on-device diagnostics, GPU/BC/FPS/RSS telemetry, lifecycle transitions, and panic
//!   reports to `benilla-config/android-boot.log` so issues can be diagnosed without ADB.
//! - Load optional `benilla-config/android-env.txt` (`KEY=VALUE` lines, UTF-8 BOM safe).
//! - Provide M3 mobile controls: procedural 2D touch HUD (floating joystick, jump/interact/target/
//!   skills 1..4/auto-run/vehicle-exit/3.3.5a radial menu), multi-touch camera steering & pinch
//!   zoom, Android soft keyboard (IME) bridge, and 4-layer Bluetooth/USB gamepad support.

mod adpf;
mod gamepad;
mod hud;
mod hud_art;
mod ime;
mod telemetry;
mod touch;
mod voice;

use benilla_app::BuildId;
use bevy::prelude::*;

/// Android entry point invoked by `GameActivity` via `android-activity`.
///
/// On desktop targets this compiles cleanly as a regular library function so `cargo check` /
/// `cargo test --workspace` stays green everywhere.
#[bevy_main]
pub fn main() {
    #[cfg(target_os = "android")]
    prepare_android_environment();

    let exit = benilla_app::run_with(
        BuildId {
            version: env!("CARGO_PKG_VERSION"),
            describe: env!("BENILLA_GIT_DESCRIBE"),
            sha: env!("BENILLA_GIT_SHA"),
            short: env!("BENILLA_GIT_SHORT"),
            date: env!("BENILLA_GIT_DATE"),
            profile: env!("BENILLA_PROFILE"),
            project_dir: env!("BENILLA_PROJECT_DIR"),
            standalone: false,
            ..Default::default()
        },
        |app| {
            app.add_plugins((
                adpf::AdpfPlugin,
                telemetry::TelemetryPlugin,
                touch::TouchPlugin,
                hud::TouchHudPlugin,
                ime::ImePlugin,
                gamepad::GamepadBridgePlugin,
            ));
        },
    );

    append_boot_log(&format!("rust: benilla_app::run_with returned {exit:?}"));

    if !matches!(exit, benilla_app::AppExit::Success) {
        eprintln!("anilla-android: exited with {exit:?}");
    }
}

#[cfg(target_os = "android")]
static BOOT_LOG_PATH: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

pub(crate) fn append_boot_log(line: &str) {
    #[cfg(target_os = "android")]
    {
        use std::io::Write;
        let Some(path) = BOOT_LOG_PATH.get() else {
            return;
        };
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
        {
            let _ = writeln!(f, "{line}");
        }
    }
    #[cfg(not(target_os = "android"))]
    let _ = line;
}

#[cfg(target_os = "android")]
fn prepare_android_environment() {
    use std::fs;
    use std::path::{Path, PathBuf};

    // Disable ANSI color codes so Android logcat output stays readable.
    set_env_default("NO_COLOR", "1");

    let non_empty = |p: Option<PathBuf>| p.filter(|d| !d.as_os_str().is_empty());
    let root = bevy::android::ANDROID_APP.get().and_then(|app| {
        non_empty(app.external_data_path()).or_else(|| non_empty(app.internal_data_path()))
    });

    let Some(root) = root else {
        eprintln!("anilla-android: AndroidApp returned no data path");
        apply_mobile_defaults();
        return;
    };

    let config_dir = root.join("benilla-config");
    let wow_dir = root.join("WoW");
    let _ = fs::create_dir_all(&config_dir);
    let _ = fs::create_dir_all(&wow_dir);
    let _ = fs::create_dir_all(wow_dir.join("Interface").join("AddOns"));

    let _ = BOOT_LOG_PATH.set(config_dir.join("android-boot.log"));
    append_boot_log(&format!(
        "rust: entered android_main; root={} config={} wow={}",
        root.display(),
        config_dir.display(),
        wow_dir.display()
    ));

    // Mirror Rust panics into android-boot.log so crashes are visible without ADB.
    let prev_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        append_boot_log(&format!("RUST PANIC: {info}"));
        prev_hook(info);
    }));

    std::env::set_var("BENILLA_HOME", &config_dir);

    // Load user overrides from `<files>/benilla-config/android-env.txt` before applying defaults.
    let env_file = config_dir.join("android-env.txt");
    ensure_sample_env_file(&env_file);
    load_env_file(&env_file);

    // 若玩家已在游戏内「ESC -> 画质与性能」面板保存过设置，以次优先级注入启动环境变量
    // （`android-env.txt` 中手动取消注释的行仍拥有最高覆盖优先级）。
    apply_saved_mobile_graphics(&config_dir.join("mobile-settings.txt"));

    // 若用户已在登录界面「服务器设置」弹窗保存过服务器地址，优先读取持久化配置。
    let server_host_file = config_dir.join("server-host.txt");
    if let Ok(saved) = fs::read_to_string(&server_host_file) {
        let host = saved.trim().trim_start_matches('\u{feff}').trim();
        if !host.is_empty() {
            std::env::set_var("WOW_HOST", host);
        }
    }

    // Resolve the 3.3.5a client install folder unless `android-env.txt` already set one.
    if std::env::var_os("WOW_INSTALL").is_none() && std::env::var_os("WOW_DATA").is_none() {
        if let Some(install_root) = detect_install_root(&root, &wow_dir) {
            append_boot_log(&format!(
                "rust: detected WoW install at {}",
                install_root.display()
            ));
            std::env::set_var("WOW_INSTALL", &install_root);
        } else {
            append_boot_log(&format!(
                "rust: no Data/ found under {} — waiting for user files",
                wow_dir.display()
            ));
            write_setup_hint(&root, &wow_dir);
            // Explicitly signal no install so `benilla-formats` does not probe read-only APK paths.
            std::env::set_var("WOW_INSTALL", "");
        }
    }

    apply_mobile_defaults();
    append_boot_log(&format!(
        "rust: launching benilla_app (WOW_INSTALL={:?} WOW_HOST={:?} WOW_MSAA={:?} WOW_FARCLIP={:?} WOW_RENDER_SCALE={:?} WOW_BASE_MIP={:?} WOW_TEX_MAX_DIM={:?} ANILLA_TOUCH={:?} ANILLA_GAMEPAD={:?})",
        std::env::var_os("WOW_INSTALL"),
        std::env::var_os("WOW_HOST"),
        std::env::var_os("WOW_MSAA"),
        std::env::var_os("WOW_FARCLIP"),
        std::env::var_os("WOW_RENDER_SCALE"),
        std::env::var_os("WOW_BASE_MIP"),
        std::env::var_os("WOW_TEX_MAX_DIM"),
        std::env::var_os("ANILLA_TOUCH"),
        std::env::var_os("ANILLA_GAMEPAD"),
    ));

    fn detect_install_root(root: &Path, wow_dir: &Path) -> Option<PathBuf> {
        if wow_dir.join("Data").is_dir() {
            return Some(wow_dir.to_path_buf());
        }
        if root.join("Data").is_dir() {
            return Some(root.to_path_buf());
        }
        None
    }
}

#[cfg(target_os = "android")]
fn apply_mobile_defaults() {
    // Silence noisy Android `bevy_winit` unsupported desktop cursor-position logs by default
    // while still honoring user-provided `RUST_LOG` in `android-env.txt`.
    set_env_default("RUST_LOG", "info,wgpu=error,naga=warn,bevy_winit=off");
    // Conservative mobile defaults to prevent Adreno/Mali GPU panics (MSAA / shadow maps),
    // avoid 30 Hz FIFO double-buffer drops (triple buffering), skip redundant mobile Z-fill twins,
    // and reduce RAM/cache pressure on busy cities like Dalaran.
    set_env_default("WOW_MSAA", "1");
    set_env_default("WOW_EXT_SHADOW", "0");
    set_env_default("WOW_CLUTTER_DENSITY", "0");
    set_env_default("WOW_FARCLIP", "350");
    set_env_default("WOW_RENDER_SCALE", "0.75");
    set_env_default("WOW_TEXTURE_FILTERING", "0");
    set_env_default("WOW_TRIPLE_BUFFER", "1");
    set_env_default("WOW_NO_ZFILL", "1");
    set_env_default("WOW_DISTANT_RIG_LOD", "1");
    set_env_default("WOW_TEX_MAX_DIM", "512");
    // On Android mobile SoCs, dispatching hundreds of tiny Bevy ECS systems across worker threads
    // wastes ~13–15% of `android_main` and ~11–19% of `Compute Task Pool` CPU in futex wakeups.
    // Defaulting `PostUpdate`, `IdleWork(Movement)`, and `Render` to single-threaded with a
    // 1-thread compute pool measured 82 -> 113–121 FPS, -86% Compute Task Pool CPU, -41% kernel
    // sys time, and -1.1–1.4 W power draw on Xiaomi 14 (Vulkan), while still allowing overrides
    // via `android-env.txt` (e.g. `WOW_ST_RENDER=0`).
    set_env_default("WOW_COMPUTE_THREADS", "1");
    set_env_default("WOW_ST_POSTUPDATE", "1");
    set_env_default("WOW_ST_MOVEMENT", "1");
    set_env_default("WOW_ST_RENDER", "1");
}

#[cfg(target_os = "android")]
fn set_env_default(key: &str, value: &str) {
    if std::env::var_os(key).is_none() {
        std::env::set_var(key, value);
    }
}

#[cfg(target_os = "android")]
fn apply_saved_mobile_graphics(path: &std::path::Path) {
    let Ok(text) = std::fs::read_to_string(path) else {
        return;
    };
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    for raw_line in text.lines() {
        let Some((k, v)) = raw_line.split_once('=') else {
            continue;
        };
        let key = k.trim();
        let val = v.trim();
        match key {
            "gfx_render_scale" => {
                if let Ok(f) = val.parse::<f32>() {
                    if f.is_finite() {
                        set_env_default("WOW_RENDER_SCALE", &format!("{:.2}", f.clamp(0.50, 1.00)));
                    }
                }
            }
            "gfx_farclip" => {
                if let Ok(f) = val.parse::<f32>() {
                    if f.is_finite() {
                        set_env_default("WOW_FARCLIP", &format!("{:.0}", f.clamp(200.0, 800.0)));
                    }
                }
            }
            "gfx_clutter" => {
                if let Ok(n) = val.parse::<u8>() {
                    match n {
                        0 => set_env_default("WOW_CLUTTER_DENSITY", "0"),
                        1 => {
                            set_env_default("WOW_CLUTTER_DENSITY", "1.5");
                            set_env_default("WOW_CLUTTER_FADE", "60");
                        }
                        _ => {
                            set_env_default("WOW_CLUTTER_DENSITY", "4.0");
                            set_env_default("WOW_CLUTTER_FADE", "95");
                        }
                    }
                }
            }
            "gfx_shadow" => {
                if let Ok(n) = val.parse::<u8>() {
                    set_env_default("WOW_EXT_SHADOW", &n.min(2).to_string());
                }
            }
            "gfx_base_mip" => {
                if let Ok(n) = val.parse::<u8>() {
                    set_env_default("WOW_BASE_MIP", &n.min(1).to_string());
                }
            }
            "gfx_tex_filter" => {
                if let Ok(n) = val.parse::<u8>() {
                    set_env_default("WOW_TEXTURE_FILTERING", &n.min(3).to_string());
                }
            }
            "gfx_tex_max_dim" => {
                if let Ok(d) = val.parse::<u32>() {
                    if d == 0 || d >= 64 {
                        set_env_default("WOW_TEX_MAX_DIM", &d.to_string());
                    }
                }
            }
            "gfx_vsync_mode" => {
                if let Ok(m) = val.parse::<u8>() {
                    match m {
                        1 => {
                            set_env_default("WOW_NOVSYNC", "1");
                            set_env_default("WOW_TRIPLE_BUFFER", "0");
                        }
                        2 => {
                            set_env_default("WOW_TRIPLE_BUFFER", "0");
                        }
                        _ => {
                            set_env_default("WOW_TRIPLE_BUFFER", "1");
                        }
                    }
                }
            }
            _ => {}
        }
    }
}

#[cfg(target_os = "android")]
fn ensure_sample_env_file(path: &std::path::Path) {
    if path.exists() {
        return;
    }
    let sample = "\
# aNilla-wotlk (Android M4) 启动参数配置
# 提示：服务器地址可在登录界面「服务器设置」修改；画质、视距、帧率上限可在游戏内「ESC -> 画质与性能」实时调节。
# 仅在需要强制硬覆盖启动参数时，取消对应行首的 # 并重新打开 App：
#
# WOW_HOST=192.168.1.100:3724
# WOW_USER=your_account
# WOW_PASS=your_password
# WOW_CHAR=YourCharacter
#
# 画质与显存保护（可选硬覆盖）：
# WOW_MSAA=1
# WOW_EXT_SHADOW=0
# WOW_CLUTTER_DENSITY=0
# WOW_FARCLIP=350
# WOW_RENDER_SCALE=0.75
# WOW_TEXTURE_FILTERING=0
# WOW_BASE_MIP=0
# WOW_TEX_MAX_DIM=512
#
# 画质增强预设（默认原版复古 0；eco=省电氛围，1=均衡电影，2=极致大片，亦可在 ESC 画质菜单实时切换）：
# WOW_GFX_ENHANCE=0
# 单独微调（可选）：WOW_ENH_SKY / WOW_ENH_CLOUDS / WOW_ENH_STORM / WOW_ENH_FOLIAGE / WOW_ENH_WINDOW / WOW_ENH_SHARPEN / WOW_ENH_MOTES / WOW_ENH_GODRAYS / WOW_ENH_WATER / WOW_ENH_WATER_REFL
#
# 触控 HUD 与蓝牙手柄开关（1=开启，0=关闭）：
# ANILLA_TOUCH=1
# ANILLA_GAMEPAD=1
";
    let _ = std::fs::write(path, sample);
}

#[cfg(target_os = "android")]
fn write_setup_hint(root: &std::path::Path, wow_dir: &std::path::Path) {
    let hint = format!(
        "请将正版 WoW 3.3.5a (build 12340) 客户端的 Data 文件夹（以及可选的 Wow.exe）拷贝到以下目录：\n\
         {}\n\n\
         拷贝完成后目录结构应为：\n\
         {}/Data/common.MPQ\n\
         {}/Data/<语言目录>/locale-<语言>.MPQ\n\
         {}/Wow.exe  (仅当目标服务器开启 Warden 时需要)\n\n\
         服务器地址和画质参数可在 benilla-config/android-env.txt 中配置。\n",
        wow_dir.display(),
        wow_dir.display(),
        wow_dir.display(),
        wow_dir.display(),
    );
    let _ = std::fs::write(root.join("README_PUT_WOW_HERE.txt"), hint);
}

#[cfg(target_os = "android")]
fn load_env_file(path: &std::path::Path) {
    let Ok(text) = std::fs::read_to_string(path) else {
        return;
    };
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    for raw_line in text.lines() {
        let line = raw_line.trim().trim_start_matches('\u{feff}');
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let key = k.trim();
        let val = v.trim().trim_matches('"').trim();
        // 跳过空值（例如 `WOW_USER=`、`WOW_PASS=`、`WOW_HOST=`），避免触发空凭据自动登录导致立刻断开。
        if !key.is_empty() && !val.is_empty() {
            std::env::set_var(key, val);
        }
    }
}
