# aNilla-WotLK M4 指南：画质性能、APK 瘦身与双轨发版

本指南对应 **M4-A（已完成）** 与 **M4-B（规划中）**，面向玩家日常调优与开发者正式对外发版。

---

## 一、游戏内「画质与性能」设置面板（ESC 菜单）

进入世界后打开 `ESC` 主菜单，点击 **「画质与性能」** 即可免改文件直接调节并自动保存到 `benilla-config/mobile-settings.txt`：

### 1. 三档一键预设
| 预设 | 适用机型 / 场景 | 渲染缩放 | 视距 | 帧率上限 | 地表植被 | 贴图采样 | 贴图过滤 | 贴图上限* |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **省电流畅** | 续航优先 / 中低端手机 / 主城团本 | 60% | 250 码 | 30 FPS | 关 | 省显存 (Mip1) | 双线性 | 512px |
| **均衡推荐（默认）** | 通用默认，兼顾帧率与清晰度 | 75% | 350 码 | 60 FPS | 关 | 高清 (Mip0) | 双线性 | 原画 |
| **旗舰高清** | 骁龙 8 Gen 3 等旗舰机（如小米 14） | 90% | 550 码 | 60 FPS | 中 | 高清 (Mip0) | 2x 各向异性 | 原画 |

### 2. 单项实时热生效参数
- **3D 渲染分辨率（50% ~ 100%）**：仅缩放 3D 世界，原生 UI 与字体始终保持高清。
- **视野距离（200 ~ 800 码）**：实时调节 `farclip` 裁剪墙与视距。
- **粒子特效密度（20% ~ 100%）**：实时调节法术、火焰与烟雾粒子数量。
- **帧率上限（30 / 45 / 60 FPS / 不限）**：直连 3.3.5a 原生 `maxFPS` 睡眠限帧器，显著降低发热与耗电。
- **地表植被（关 / 中 / 高）**：实时重散或热卸载地形草丛。
- **动态阴影（关 / 低 / 中）**：`关(省电)` 为脚底圆影；`低 / 中` 启用实时级联阴影。
- **贴图采样（高清 / 省显存）**与 **贴图过滤（双线性 / 三线性 / 2x / 4x）**：实时重建已加载贴图采样器。
- **贴图上限\*（原画 / 1024px / 512px / 256px）**：写入启动参数 `WOW_TEX_MAX_DIM`，**下次重启客户端生效**。

> 优先级说明：`benilla-config/android-env.txt` 中**取消注释**的行仍保持最高覆盖优先级；其余未硬覆盖的项在启动时自动读取 `mobile-settings.txt` 中的已保存画质。

---

## 二、APK 极致瘦身（~307 MB → ~30–45 MB）

1. **NDK `llvm-strip --strip-unneeded`**：`scripts/android/build-apk.{sh,ps1}` 在 `cargo ndk build` 完成后自动剥离 `libanilla_android.so` 中非动态导出的调试符号（保留全部 `GameActivity` 与 JNI 入口）。如需 `ndk-stack` 还原崩溃栈，可传 `ANILLA_STRIP=0`（PowerShell 传 `-NoStrip`）。
2. **APK 压缩打包**：`android/app/build.gradle` 开启 `packaging.jniLibs.useLegacyPackaging = true`，将已 strip 的 `arm64-v8a` 动态库压缩入包，下载体积减少约 65%。
3. **R8 代码与资源裁剪（Release）**：`release` 变体开启 `minifyEnabled true` 与 `shrinkResources true`，并通过 `android/app/proguard-rules.pro` 完整保护 `GameActivity`、`MainActivity`、`KeepAliveService` 及全部 `native` JNI 入口。

---

## 三、双轨签名与 17 GB 数据保护说明

Android 要求覆盖安装 APK 时签名证书必须与已安装版本一致；**若签名变化，系统会要求先卸载旧包，而卸载会清空 `/Android/data/com.anilla.wotlk/files/` 下的 17 GB 游戏数据**！

为此本工程采用 **双轨签名策略**：

1. **日常测试轨（默认）**：
   - `push` 到 `main`、或手动 `workflow_dispatch` 选择 `build_type=debug` 时，始终使用 `android/debug-signing/` 共享固定开发签名；
   - 可在已装机上**直接覆盖升级，17 GB 数据与配置丝毫不丢**。
2. **正式对外发版轨（Release Keystore）**：
   - 仅当构建 `release` 变体（或推送 `v*` Tag）**且**仓库已配置以下 4 个 GitHub Secrets 时，才启用正式生产私钥签名；若尚未配置 Secrets，流水线会自动安全回退到共享开发签名并打印提示：
     - `ANILLA_RELEASE_KEYSTORE_BASE64`：`.jks` / `.keystore` 文件的 Base64 编码
     - `ANILLA_RELEASE_KEYSTORE_PASSWORD`：Keystore 密码
     - `ANILLA_RELEASE_KEY_ALIAS`：密钥别名
     - `ANILLA_RELEASE_KEY_PASSWORD`：密钥密码
   - **重要提示**：如果你从「开发测试包」首次切换安装「正式 Release 签名包」，请先用文件管理器或 ADB 把 `/Android/data/com.anilla.wotlk/files/WoW` 临时剪切/重命名到外部目录（如 `/sdcard/Download/WoW`），卸载旧包并装好正式包后再移回即可，避免重拷 17 GB 数据。

### 如何触发自动发版（GitHub Release）
```bash
git tag v0.5.0
git push origin v0.5.0
```
推送 `v*` Tag 后，GitHub Actions 会自动：
1. 以 `release` 变体 + `thin` LTO + `llvm-strip` 编译瘦身 APK；
2. 生成递增 `versionCode` 与规范命名 `anilla-wotlk-v0.5.0-arm64-v8a.apk` 及 `.sha256` 校验文件；
3. 自动创建 GitHub Release 并上传 APK 与 SHA-256 附件。

---

## 四、后续 M4-B 规划
- **局域网 / HTTP 断点续传数据与插件同步器**：手机端原生向导支持 `Range` 断点续传 + SHA-256 校验，配套电脑端零依赖共享脚本 `scripts/android/serve-wow-data.py`。
- **无 BC 机型（天玑/Mali）纯 Rust ASTC 4×4 / 6×6 异步转码缓存**：自动检测 `!bc_supported() && astc_supported()` 启用，小米 14 等原生 BC 机型继续保持零开销直通。
