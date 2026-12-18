# aNilla-WotLK — Android 3.3.5a 移植演进路线图（M1 ~ M4）

本路线图结合了 **Onixaz/benilla-wotlk（3.3.5a 引擎）** 与 **Martze96/iNilla（1.12.1 移动端交互架构）** 的核心经验，目标是打造不重写暴雪原生 FrameXML/Lua 界面的完整安卓手游版 3.3.5a 客户端。

## 架构设计原则（借鉴 iNilla）

1. **三层解耦**：
   - `anilla-core`（纯 Rust，零 Bevy）：触控手势状态机、HUD 布局编辑器模型、手柄 4 层 32 键映射、服务器配置/账号、HTTP 断点续传 + SHA-256 数据同步、Wi-Fi 远程调试控制台。
   - `anilla-platform`（纯 Rust OS 抽象）：将 Android JNI/NDK（软键盘 IME、挖孔安全区 Insets、剪切板、震动、常亮、KeyStore）封装在薄层内，桌面端为空实现，从而支持在 PC 上用 `$ANILLA_TOUCH=1` 排练全套触控 HUD。
   - `benilla-app/src/anilla/`（Bevy 插件）：仅通过 **两条极窄接缝** 与游戏通信——`synth.rs`（按 `Bindings.xml` 命令名驱动 `BindingsState` / `UiScript::execute_binding`）与 `mouse.rs`（跨 3 帧 `move → press → release` 虚拟鼠标事件注入 `PreUpdate`）。
2. **持续上游同步**：尽量减少对原仓核心文件的侵入（Carries），保持与 `Onixaz/benilla-wotlk` 主仓可 `git merge` 同步。

---

## 阶段里程碑

### M1：交叉编译出壳子与最小 APK（已完成并真机验证通过）
- [x] 隔离 `arboard`、`mimalloc`、`lua-src` (`LUA_USE_POSIX`)、桌面 `video`/`server_alert` 路径
- [x] 创建 `crates/anilla-android`（`cdylib` + `#[bevy_main]` + 沙盒路径、`android-boot.log` 与 `android-env.txt`）
- [x] 创建 `android/`（`GameActivity` 4.4.0 对齐 `android-activity 0.6.1` + Gradle 8.9 + AGP 8.7.3 + `compileSdk 35` + 横屏全屏 + `libc++_shared.so` 打包）
- [x] 配置 `.github/workflows/android-apk.yml` 与 `scripts/android/build-apk.{sh,ps1}`
- [x] **真机验收**：GitHub Actions 产出 APK，小米 14（SM8650 / Adreno 750 / Vulkan + 原生 BC 贴图 / Oboe 音频）安装并点亮 3.3.5a 简体中文登录界面；Android 端兼容跳过国服 `alternate.MPQ` 防止黑屏

### M2：真机 Vulkan 渲染、音频与防 OOM 达标（已完成并真机验收通过）
- [x] 接入 `AppLifecycle::Suspended / Running` 在切后台时彻底关闭 Oboe/cpal 硬件流释放音频焦点、回前台自动重开
- [x] 在 `benilla-assets` 中增加 `$WOW_BASE_MIP`、`$WOW_TEX_MAX_DIM` 会话参数及 Android 无 BC 机型自动丢弃 mip 0（压降 75% 软件解码显存与 CPU）
- [x] 在 `anilla-android` 中新增真机运行遥测（GPU/Vulkan 限制/BC 状态 + 每 15 秒 FPS、帧耗时与 `VmRSS` 写入 `android-boot.log`）
- [x] 新增 M2 极简触控桥接（单指轻点左键、长按右键、滑动左键拖拽/转视角、双指捏合滚轮缩放，与蓝牙键鼠共存）
- [x] 固定开发调试签名（`android/debug-signing/`）实现无缝覆盖安装，并兼容跳过 `android-env.txt` 的 UTF-8 BOM 头
- [x] **真机验收**：小米 14（Adreno 750 / Vulkan + 原生 BC 直传）连接本地 AzerothCore 3.3.5a 进世界稳态 42~53 FPS、VmRSS 收敛 ~2.29 GB、Oboe 0 underrun、切后台音频暂停与回前台不黑屏/保活均验收通过

### M3：移植 `iNilla` 触控 HUD + 手柄支持（真·脱离键鼠可玩 — M3a 核心已完成待真机验收）
- [x] 建立纯 Rust `crates/anilla-core`（多指手势路由、左悬浮摇杆、3.3.5a 绑定表、4 层手柄映射），对接 Bevy `TouchInput` 与 `Gamepad`
- [x] 在 `benilla-app/src/bindings.rs` 增加 `SynthBindings` + `Held::Synth` 接缝，在 `char_select` 暴露只读 `MobileClientState` 快照
- [x] 实现程序化 2D 触控 HUD 叠加层（悬浮摇杆、跳跃/交互/切目标/自动奔跑/技能 1~4、动态载具下车 `VEHICLEEXIT`、3.3.5a 8 键径向菜单含 LFG/天赋/法术书/任务/地图/背包/角色/ESC、一键折叠与登录自动隐藏）
- [x] 接入安卓原生软键盘 IME（焦点自动弹出 + `KB` 手动开关 + `Ime::Commit`/`GameTextInput` 前缀 diff 支持中文提交与退格/回车）与挖孔屏左右安全边距可配项
- [x] 接入切后台 `shortService` 前台保活服务（`KeepAliveService.java`）并消除 Android 端 `bevy_winit` 光标/抓取刷屏日志与音频周期抖动误报
- [ ] **M3a 真机验收**：小米 14 覆盖安装 `anilla-wotlk-m3a-arm64-v8a`，验证多指摇杆+转视角+技能、径向菜单、中文软键盘聊天与后台保活
- [ ] **M3b 进阶增强**：HUD 拖拽布局编辑器与配置持久化、JNI 实时读取系统挖孔 `DisplayCutout` 像素、顶部悬浮聊天预览条、Wi-Fi 浏览器远程控制台（电脑看日志/跑 Lua/抓图）

### M4：极致性能与傻瓜化分发
- [ ] 离线/后台异步将高频 BLP2 贴图转码缓存为手机原生硬件压缩格式 **ASTC 4x4 / 6x6**，彻底根除无 BC 解压导致的 4~6 倍显存膨胀
- [ ] 升级 HTTP 断点续传数据下载器支持 3.3.5a 两级目录（`Data/` + `Data/<locale>/` + `Wow.exe`）与多语言/插件同步
- [ ] 补充 Release 签名配置与自动化版本号发布流水线
