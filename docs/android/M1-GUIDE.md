# aNilla-WotLK — Android M1 构建与跨机开发指南

本工程基于 [Onixaz/benilla-wotlk](https://github.com/Onixaz/benilla-wotlk)（WoW 3.3.5a, Build 12340），并借鉴 [Martze96/iNilla](https://github.com/Martze96/iNilla) 的移动端解耦架构，将全部 Android 移植文件统一分类整理在本工作区内。

## 一、工程目录分类总览

| 目录 / 文件 | 分类 | 说明 |
| --- | --- | --- |
| `crates/anilla-android/` | Android 启动器 Crate | 导出 `#[bevy_main]` 与 `libanilla_android.so`（`cdylib`），负责沙盒路径初始化、`android-env.txt` 加载、移动端防 OOM 默认参数及生命周期日志 |
| `android/` | Android Gradle 壳子 | 基于 `GameActivity` 4.4.0（对齐 `android-activity 0.6.1`）+ AGP 8.7.3 + Gradle 8.9 + `compileSdk 35`，强制横屏沉浸式全屏、常亮、自动打包 `arm64-v8a` |
| `scripts/android/` | 构建脚本 | `build-apk.sh`（Linux / macOS / GitHub Actions）与 `build-apk.ps1`（Windows 高配机） |
| `.github/workflows/android-apk.yml` | 云端 CI 打包 | GitHub Actions 免费云端 Linux Runner 自动交叉编译并产出可安装 `.apk` |
| `docs/android/` | 移植文档 | `M1-GUIDE.md`（本文档）与 `ROADMAP.md`（M1~M4 演进蓝图） |

### 对上游 `benilla-wotlk` 文件的最小改动（Carries）

所有改动均严格使用条件编译隔离，不破坏桌面端（Windows / macOS / Linux）编译与测试：

1. `third_party/lua-src/src/lib.rs`：Android 目标改用 `LUA_USE_POSIX`（避免命中 `LUA_USE_LINUX` 拉入桌面 `readline`）。
2. `crates/benilla-app/Cargo.toml`：将 `arboard` 与 `mimalloc` 移入 `[target.'cfg(not(target_os = "android"))'.dependencies]`（Android 端使用系统 Bionic Scudo 分配器）。
3. `crates/benilla-app/src/textinput/clipboard.rs`：Android 下隔离 `arboard`，M1 阶段降级为空实现（M3 接入 JNI `ClipboardManager`）。
4. `crates/benilla-app/src/lib.rs`：Android 下禁用 `MiMalloc` 全局分配器，并将初始 `Window` 设为 `visible: true` + `BorderlessFullscreen`。
5. `crates/benilla-app/src/video.rs`：`apply_window_mode` 在 Android 下跳过桌面分辨率拟合与显示模式切换。
6. `crates/benilla-app/src/ui_script/server_alert.rs`：`open_in_browser` 在 Android 下不调用桌面 `xdg-open`。
7. `crates/benilla-formats/src/chain.rs`：Android 下遇到国服 3.3.5a 自带的 `alternate.MPQ` 时打印警告并跳过，避免拒载整个 MPQ 补丁链导致纯黑屏。

---

## 二、方式 A：低配电脑 + GitHub Actions 云端免费编译 APK（推荐）

如果你的本机内存 ≤ 8GB 或 C 盘空间紧张，**无需在本机安装 Rust / Android NDK / Gradle**：

1. 在 GitHub 上新建一个仓库（推荐 **Public 公开仓**，可无限免费使用 GitHub Actions Linux 构建时长）。
2. 将本文件夹 `d:\benilla-wotlk` 初始化为 Git 仓库并推送到你的 GitHub 仓库（如果换到装有 Git 的电脑，直接 `git init && git add . && git commit -m "init M1 android" && git push`；或用 GitHub Desktop 推送）。
3. 打开 GitHub 仓库页面 → **Actions** → 左侧选择 **Android APK (M1 arm64-v8a)** → 点击 **Run workflow**：
   - 首次验证建议先选 `mode = check`（快速验证 Rust 交叉编译是否全绿）；
   - 通过后再选 `mode = apk`、`lto = off`，约 15~25 分钟完成编译。
4. 构建完成后在页面底部 **Artifacts** 下载 `anilla-wotlk-m1-arm64-v8a` 压缩包，解压得到 `app-debug.apk`（内部 Rust `.so` 已按 `-O3` 编译，且自动签名可直接安装到手机）。

---

## 三、方式 B：在另一台高配电脑上无缝继续开发与本地编译

因为本仓库是标准的 Git + Cargo + Gradle 结构，换到高配电脑（建议 16GB+ RAM、50GB+ 可用空间）后：

1. 从你的 GitHub 仓库 `git clone` 到本地（或直接拷贝整个 `d:\benilla-wotlk` 文件夹）。
2. 安装工具链：
   - Rust：`rustup target add aarch64-linux-android`、`cargo install cargo-ndk`
   - Android SDK（Platform 35）+ NDK（r27 LTS）+ JDK 17 + Gradle 8.9+（或安装 Android Studio）
3. 一键本地构建：
   - **Windows PowerShell**：
     ```powershell
     .\scripts\android\build-apk.ps1 -CheckOnly   # 先快速检查编译
     .\scripts\android\build-apk.ps1              # 编译 .so 并输出 app-debug.apk
     ```
   - **Linux / macOS**：
     ```bash
     chmod +x scripts/android/build-apk.sh
     scripts/android/build-apk.sh
     ```
4. 也可以先运行 `build-apk.ps1 -SkipApk`，然后直接用 **Android Studio** 打开 `android/` 目录，接上 USB 数据线一键部署并查看 Logcat。

---

## 四、手机端安装与部署 3.3.5a 客户端数据

1. 将生成的 `app-debug.apk` 安装到 **arm64-v8a、Android 8.0+（建议 12GB RAM 以上）** 手机或平板。
2. **先打开一次 App 再退出**：首次启动会在手机外部存储自动创建目录与示例配置：
   - `/Android/data/com.anilla.wotlk/files/WoW/`
   - `/Android/data/com.anilla.wotlk/files/benilla-config/android-env.txt`
3. 通过 USB 连接电脑（或手机文件管理器），将你合法拥有的 **WoW 3.3.5a (Build 12340)** 客户端中的以下文件拷入手机：
   ```text
   /Android/data/com.anilla.wotlk/files/WoW/
     ├── Wow.exe                 (若目标 3.3.5a 服务器开启了 Warden 反作弊则必需)
     └── Data/
         ├── common.MPQ
         ├── common-2.MPQ
         ├── expansion.MPQ
         ├── lichking.MPQ
         ├── patch.MPQ
         ├── patch-2.MPQ
         ├── patch-3.MPQ
         └── zhCN/ (或 enUS/ 等任意语言目录)
             ├── locale-zhCN.MPQ
             ├── speech-zhCN.MPQ
             ├── expansion-locale-zhCN.MPQ
             ├── lichking-locale-zhCN.MPQ
             └── patch-zhCN*.MPQ
   ```
4. 国服 `zhCN` 客户端 `Data/` 目录通常自带 `alternate.MPQ`（和谐补丁包）：新版 APK 已自动跳过该文件；若使用旧版 APK 遇到黑屏，请临时将其重命名为 `alternate.MPQ.disabled`。
5. 编辑 `/Android/data/com.anilla.wotlk/files/benilla-config/android-env.txt`，填入你的 3.3.5a 服务器地址（例如 `WOW_HOST=192.168.1.100:3724`，也可配置自动登录账号密码与画质参数）。
6. **M1 阶段尚未集成触控 HUD**，请外接蓝牙/USB 键鼠操作登录与进世界验证；若发生闪退或渲染异常，可在电脑端运行：
   ```bash
   adb logcat -s RustStdoutStderr:I Bevy:D anilla-android:I AndroidRuntime:E
   ```
   收集完整日志以定位 M2 阶段的 Vulkan/音频/内存问题。
