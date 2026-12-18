# aNilla-WotLK — Android M2 验收与调优指南

M2 聚焦**真机进世界稳定性、前后台音频生命周期、显存防 OOM 保护与可观测性**，同时提供了一套极简触控过渡桥接，方便在没有蓝牙键鼠时直接用手指完成登录、选角、进世界与镜头验证。

## 一、M2 新增能力

1. **前后台音频自动挂起与恢复**
   - `crates/benilla-app/src/sound/output/mod.rs` / `mixer.rs` / `mod.rs` 接入 Bevy `AppLifecycle`。
   - 切后台、锁屏、接电话（`WillSuspend` / `Suspended`）时立即关闭 Oboe/AAudio 硬件流、释放音频焦点并静音；切回前台（`Running`）时自动无缝重开。
2. **显存与贴图保护**
   - 新增 `WOW_BASE_MIP=0|1`（由 `cvars` 接管会话覆盖，不被 `Config.wtf` 冲掉）与 `WOW_TEX_MAX_DIM=<px>`（如 `256` / `512`，在上传与解码前直接裁剪高分辨率 mip）。
   - 对于不支持原生 BC 硬件压缩的安卓 GPU（如部分 Mali/中端机型），自动在软件解码 `Rgba8Unorm` 前丢弃 `>=256px` 贴图的 mip 0，减少 ~75% 贴图内存与 CPU 解码耗时；小米 14（Adreno 750）等支持原生 BC 的设备保持原版高清压缩直传。
3. **手机端免 ADB 性能与状态遥测**
   - `crates/anilla-android/src/telemetry.rs` 在首帧将 GPU 型号、Vulkan 驱动、关键 limits、`bc_native` 与窗口分辨率写入 `benilla-config/android-boot.log`。
   - 每 15 秒追加一行运行快照：`fps`、`avg_ms`、`max_ms`、进程物理内存 `rss_mb`（来自 `/proc/self/status` `VmRSS`）以及前后台生命周期状态。
4. **M2 极简触控桥接（无需等待 M3 即可手指点进世界）**
   - `crates/anilla-android/src/touch.rs`（默认开启，可在 `android-env.txt` 设 `ANILLA_M2_TOUCH=0` 关闭）：
     - **单指轻点**：左键点击（跨 3 帧 `MoveTo → Down → Up`，准确触发 FrameXML 按钮与目标选择）
     - **单指原地长按（≥ 0.45 秒）**：右键点击（与 NPC 对话、拾取、交互）
     - **单指滑动**：按住左键拖拽（选角界面旋转角色、UI 拖动滑块、世界内环视镜头）
     - **双指捏合**：滚轮缩放镜头距离
   - 与外接蓝牙/OTG 键鼠完全共存，无触控时不产生任何干扰。

## 二、真机 M2 验收清单

1. 下载并安装 GitHub Actions 产出的 **`anilla-wotlk-m2-arm64-v8a`** (`app-debug.apk`)。
   - **首次切到固定调试签名时**（若旧版是早期随机签名装的）：请先将 `/Android/data/com.anilla.wotlk/files/` 下的 `WoW` 与 `benilla-config` 剪切移出到 `/Download/anilla-backup/`，卸载旧版、装新版打开一次再移回即可，避免卸载清空客户端数据。自此版本起 `android/debug-signing/` 已固定调试签名，**之后每次更新均可直接覆盖安装**。
2. 编辑 `/Android/data/com.anilla.wotlk/files/benilla-config/android-env.txt`，填好 `WOW_HOST`、`WOW_USER`、`WOW_PASS`、`WOW_CHAR`（或只填 `WOW_HOST` 后用手指/蓝牙键盘输入登录）。
3. 依次验证以下 5 项并将 `benilla-config/android-boot.log` 反馈回来：
   - **触控选角进世界**：单指点击“进入世界”、长按 NPC 对话、滑动转镜头、双指缩放。
   - **前后台切换**：按 Home 切去微信/桌面 10 秒再切回，确认音乐立即停止且切回后无卡顿自动恢复、画面不黑屏。（提示：小米 HyperOS / Android 15+ 默认会在后台 5 秒通过 `SOCK_DESTROY` 断开普通应用 TCP 连接，请先在「应用信息 → 省电策略」中设为 **无限制**。）
   - **主城稳定性**：传送至达拉然或暴风城/奥格瑞玛，走动观察 5~15 分钟，记录 `android-boot.log` 中的 `fps` 与 `rss_mb` 峰值。
   - **画质实验（可选）**：小米 14 原生支持 BC，若帧率充裕可在 `android-env.txt` 尝试把 `WOW_RENDER_SCALE` 提到 `1.0`、`WOW_FARCLIP` 提到 `500`；若中端机内存紧张，可设 `WOW_BASE_MIP=1` 或 `WOW_TEX_MAX_DIM=256`。

## 三、M2 实机验收记录（2026-12-19，已通过）

- **设备**：小米 14（`Xiaomi 23127PN0CC`，骁龙 8 Gen 3 / Adreno 750 / Android SDK 37）
- **服务端**：局域网 AzerothCore 3.3.5a（`192.168.1.25:3724 / 8085`）
- **实测数据**：
  - GPU：`Adreno (TM) 750 (Vulkan)`，`bc_native=true`（原生硬件 BC 直传），零着色器报错与零 Panic
  - 帧率：进世界稳态 **42 ~ 53 FPS**（平均帧耗时 18.9 ~ 23.9 ms），登录界面 **60 FPS**
  - 内存：`VmRSS` 平稳收敛在 **2.15 ~ 2.29 GB**，无泄漏无 OOM
  - 音频：Oboe/AAudio 44.1 kHz 立体声，渲染负载 9%~19%，ring ≥ 75 ms，**0 underrun**；切后台自动释放硬件流、切回无缝恢复
  - 后台保活：开启系统「省电策略 → 无限制」后，切后台 10 秒再切回保持在线不掉线、不黑屏
