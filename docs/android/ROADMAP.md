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

### M3：移植 `iNilla` 触控 HUD + 手柄支持（真·脱离键鼠可玩 — 已完成并真机验收通过）
- [x] 建立纯 Rust `crates/anilla-core`（多指手势路由、左悬浮摇杆、3.3.5a 绑定表、4 层手柄映射），对接 Bevy `TouchInput` 与 `Gamepad`
- [x] 在 `benilla-app/src/bindings.rs` 增加 `SynthBindings` + `Held::Synth` 接缝，在 `char_select` 暴露只读 `MobileClientState` 快照
- [x] 实现全套自定义手游触控 HUD（常驻摇杆 + 上推 2 秒自动奔跑、整合大圆情境交互、12 格弧形动作条 + 冷却转盘/倒计时/缺蓝/超距 + 3×2 坐骑条、宠物环、右上 10 项原版图标圆形菜单、窗口化 1.30x 叠加式大地图、底中聊天框 + 语音免键盘直发 + 古铜输入栏、登录界面服务器配置与声明、片头动画 ESC 跳过、编辑 HUD 网格拖动持久化、ESC 视角设置与顶部实时性能监控条）
- [x] 接入安卓原生软键盘 IME（`onEditorAction` 软键盘回车直发 + 收起自动失焦 + 禁用登录页自动弹出）
- [x] 接入切后台 `shortService` 前台保活服务（`KeepAliveService.java`）并消除 Android 端 `bevy_winit` 刷屏日志与 UI 重建掉帧
- [x] **M3 真机验收**：小米 14 全功能真机验收通过（含帧率回归修复、古铜聊天栏软键盘回车发送、编辑 HUD 拖动目标框体）

### M4：极致性能与傻瓜化分发
#### M4-A：极致瘦身、游戏内画质调节与自动化发版（已完成待真机验收）
- [x] NDK `llvm-strip --strip-unneeded` + `useLegacyPackaging` 压缩打包 + R8 JNI 保护，将 APK 体积从 ~307 MB 压缩至 ~30–45 MB
- [x] ESC 菜单新增「画质与性能」实时设置面板（省电流畅 / 均衡推荐 / 旗舰高清三档预设、渲染分辨率、视距、粒子密度、原生 `maxFPS` 帧率上限、地表植被、动态阴影、贴图采样/过滤、贴图上限重启生效）并持久化至 `mobile-settings.txt`
- [x] 双轨 Release 签名配置（日常构建默认沿用固定开发签名不丢 17 GB 数据，配置 GitHub Secrets 并打 `v*` Tag 时自动正式签名发布 GitHub Release + SHA-256）与动态版本号流水线
#### M4-B：傻瓜化数据同步与无 BC 机型 ASTC 缓存（待启动）
- [ ] 离线/后台异步将高频 BLP2 贴图转码缓存为手机原生硬件压缩格式 **ASTC 4x4 / 6x6**，根除无 BC 解压导致的 4~6 倍显存膨胀（小米 14 等原生 BC 机型继续零开销直通）
- [ ] HTTP 断点续传数据下载器支持 3.3.5a 两级目录（`Data/` + `Data/<locale>/` + `Wow.exe` + `Interface/AddOns/`）及电脑端零依赖局域网共享脚本
