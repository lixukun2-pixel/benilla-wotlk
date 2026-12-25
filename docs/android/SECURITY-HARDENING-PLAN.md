# DRWOW 安卓客户端防破解与加壳加密方案

> [!IMPORTANT]
> 本方案针对 **DRWOW（Rust `libanilla_android.so` + 极薄 Java `GameActivity` 壳 + 内嵌自研手游 Lua 脚本）** 的独特架构量身定制。核心目标是堵死“无良倒狗”的四大常见手法：**改名换图标重打包、二进制替换删掉作者声明、直接扒走自研手游 UI Lua 源码、逆向/Frida 注入破解**，同时确保 **零帧率损失** 且 **100% 兼容 Android 12–16（含小米 HyperOS）**。

---

## 一、现状体检：倒狗现在能怎么轻易改你的 APK？

基于对 [build.gradle](../../android/app/build.gradle)、[android-apk.yml](../../.github/workflows/android-apk.yml)、[mobile_ui/mod.rs](../../crates/benilla-app/src/mobile_ui/mod.rs) 和 [mobile_hud.rs](../../crates/benilla-app/src/mobile_hud.rs) 的实查，目前存在 **5 处高危裸露面**：

| 风险点 | 当前状态 | 倒狗破解难度 | 危害 |
| :--- | :--- | :--- | :--- |
| **1. 明文字符串与内嵌 Lua 裸奔** | 10 个手游 UI 脚本（`01_common.lua`~`10_auction_mail.lua`）、`mobile_hud.rs` 大段 Lua 与登录页反倒狗声明全以明文编入 `.rodata` | **极低（10 秒）** | MT 管理器打开 `libanilla_android.so` 直接搜索 UTF-8 替换你的署名，或一键复制整套手游 UI 脚本 |
| **2. 无签名/包名/名称自校验** | 运行时不校验证书指纹、`applicationId`、`app_name` | **极低（30 秒）** | `apktool` / MT 管理器改名换图标、重新签名即可包装成“收费版”售卖 |
| **3. 仍使用公开开发签名** | `android/debug-signing/debug-key.pk8` 存在仓库中，Release 未配 Secrets 时会回退到此签名 | **极低** | 公开私钥无法作为防重打包的信任根 |
| **4. 静态导出 JNI 符号** | `proguard-rules.pro` 保留全部 `MainActivity` 方法，SO 导出大量明文符号与路径 | **低（几分钟）** | IDA / Ghidra 打开 SO 一眼定位登录、HUD、设置入口函数 |
| **5. 无反调试 / 反 Frida / 加壳** | 无 `TracerPid` 与注入库检测，无 SO 加密混淆 | **中（十余分钟）** | 专业逆向者可用 Frida Hook Lua `loadbuffer` 直接从内存 dump 出全部明文脚本 |

---

## 二、总体纵深防御架构（4 层防护）

```mermaid
flowchart TD
    A["构建期（GitHub Actions + Cargo build.rs）"] --> B["第 1 层：编译期资产强加密 & 字符串隐匿"]
    B --> B1["10 个 mobile_ui/*.lua + mobile_hud Lua + 反倒狗声明<br/>build.rs 自动 ChaCha20/AES-GCM 加密 + Zstd 压缩"]
    B --> B2["独占 Release 私钥签名（GitHub Secrets）<br/>将官方证书 SHA-256 拆片混淆编入 Rust"]

    B --> C["第 2 层：Native 硬化 & 隐蔽多点反篡改（Rust 核心）"]
    C --> C1["Native 直读 /proc/self/maps -> base.apk<br/>绕过 Java PackageManager，抗 MT 一键去签"]
    C --> C2["验证 APK v2/v3 签名指纹 + 包名 + 应用名 + 反倒狗文案哈希"]
    C --> C3["分散暗桩 + 延迟柔性熔断（不给直白崩溃点）"]

    C --> D["第 3 层：运行期反动态分析 & 二进制隐身"]
    D --> D1["JNI 动态 RegisterNatives + R8 深度混淆 Java 壳"]
    D --> D2["Native 反调试（TracerPid）+ 反 Frida/LSPosed 内存特征扫描"]
    D --> D3["Lua 解密仅驻留瞬时栈缓冲 + zeroize 立即擦除明文"]

    D --> E["第 4 层：外层加壳 / 混淆（按需选配）"]
    E --> E1["路线 4A：OLLVM-Rust 定向混淆校验与解密模块（免费/零降帧）"]
    E --> E2["路线 4B：商业 Native SO 加固（如 Virbox Protector，最高强度）"]
```

---

## 三、分模块详细技术设计

### 第 1 层：编译期加密 & 独占签名信任根（防改字、防扒源码）

1. **独立专属 Release 签名证书（信任根基石）**
   - 用 `keytool` 在个人电脑本地生成一把 **永不提交到 Git** 的 RSA-4096 / ECDSA 正式签名密钥库（`drwow-release.jks`），导出 Base64 填入 GitHub 仓库的 4 个 Secrets（[android-apk.yml](../../.github/workflows/android-apk.yml#L205-L208) 已预留 `ANILLA_RELEASE_KEYSTORE_*`）。
   - 同时计算该证书的 **SHA-256 指纹**，通过 `build.rs` 异或拆分为多段混淆常量嵌入 Rust 二进制。
   - **注意**：首次从公开开发签名切换为独占 Release 签名安装时，安卓要求先卸载旧包；提醒老用户先将 `/Android/data/com.anilla.wotlk/files/WoW` 临时重命名为 `WoW_bak` 再卸载重装，17 GB 数据秒恢复不丢失。

2. **编译期加密全部自研 Lua 脚本与关键敏感文案（`build.rs` 自动化）**
   - 不改动任何 `.lua` 源码开发体验（平时照常写明文 Lua、Git diff 照常清晰可读）。
   - 编译时 `crates/benilla-app/build.rs` 自动读取：
     - `mobile_ui/01_common.lua` ~ `10_auction_mail.lua`
     - `mobile_hud.rs` 内嵌的移动端 HUD / 登录页反倒狗 Lua 脚本
     - 作者声明与校验关键字符串（如 `本客户端由DuRuo Li制作...`、`com.anilla.wotlk`、`DRWOW`）
   - 使用 **构建期随机 256-bit 密钥 + 独立 Nonce + ChaCha20（或 AES-256-GCM）+ 压缩** 生成密文字节数组写入 `OUT_DIR/encrypted_assets.rs`；密钥本身做分段拆解与运行时数学还原（白盒思想，二进制里找不到连续密钥）。
   - 运行时按需在内存中逐模块解密送入 Lua VM，**加载完毕立刻 `zeroize` 覆写清零明文内存**；同时用宏混淆登录页反倒狗声明与关键常量，彻底杜绝十六进制编辑器搜字改字。

---

### 第 2 层：Native 级防重打包与多点暗桩校验（专治 MT 管理器 / 改名倒卖）

> [!WARNING]
> **为什么不能只写 Java 签名校验？**
> 倒狗最常用的工具（MT 管理器“去除签名校验”、NP 管理器）会直接 Hook `PackageManager.getPackageInfo()` 伪造原始签名，或者直接把 `MainActivity` 里的 `if (!checkSig()) finish();` 删掉。只在 Java 层校验，**10 秒就被破**。

我们的 **Rust Native 反重打包机制**：
1. **绕过 Java `PackageManager`，直读物理 APK 文件**：
   - Rust 直接解析 `/proc/self/maps` 找到当前进程真正映射的 `base.apk` 绝对路径（防止被外部替身 APK 欺骗）。
   - 用纯 Rust 直接读取 `base.apk` 的 ZIP 中央目录与 **APK Signature Scheme v2/v3 Signing Block**（兼容 v1 `META-INF/*.RSA`），提取真实签名证书并计算 SHA-256，与拆片还原的官方指纹比对。
   - 同步核对 `base.apk` 的：
     - 运行进程真实包名（读 `/proc/self/cmdline` 必须为 `com.anilla.wotlk`）；
     - 资源中的显示应用名（或校验 `AndroidManifest.xml` 原始哈希片段），防止倒狗把 `DRWOW` 改成自己的付费品牌名；
     - 运行时对登录页反倒狗声明 `CUSTOM_NOTICE` 在内存中做动态 CRC/SHA 复核（并支持在聊天/登录页隐蔽展示不可删水印）。
2. **分散暗桩 + 延迟柔性惩罚（大幅拉高逆向成本）**：
   - 不在 `android_main` 第一行就“直接 `exit(0)`”（那种单一跳转点在 IDA 里 2 分钟就会被 `NOP` 掉）。
   - 改为把校验结果拆解并耦合进 **3~4 个独立时机**（如：解密手游 Lua 密钥的派生因子、登录鉴权发包前、进世界后 45 秒周期巡检）：
     - 如果 APK 签名被篡改，**密钥派生因子直接变化 -> 解密出来的手游 UI Lua 校验失败拒绝加载**（强制连带失效，单独 NOP 某个 `if` 依然解不开密文！）；
     - 同时弹出明确中文提示告知玩家「检测到非官方修改版客户端，请警惕无良倒狗，前往官方渠道免费获取正版」，并拒绝继续进入世界。

---

### 第 3 层：运行时反逆向 & 二进制隐身（抗 IDA / Frida 内存抓取）

1. **Rust 编译硬化配置（零性能损耗，甚至减包体）**
   - 在 Release 构建中启用：
     - `strip = "symbols"` + `debug = false` + `panic = "abort"`
     - 链接器符号隐藏脚本（`-Wl,--version-script`），**只导出 `ANativeActivity_onCreate` / `JNI_OnLoad`**，其余几万个内部符号全部隐藏；
     - `RUSTFLAGS="--remap-path-prefix=/home/runner=... --remap-path-prefix=/github/workspace=..."` 擦除源码绝对路径。
2. **动态 `JNI_OnLoad` + `RegisterNatives` 隐藏 JNI 桥接**
   - 将 `MainActivity` 与 Rust 之间的静态 `Java_com_anilla_wotlk_MainActivity_*` 命名导出，改为在 `JNI_OnLoad` 中动态注册；配合 R8 全力混淆 Java 方法名与类名，IDA 导出表里再也看不到中文注释、业务函数名和 JNI 入口名。
3. **轻量 Native 反调试 & 反 Frida / 注入检测（低频后台检查，0 帧率影响）**
   - 每 10 秒低频检测一次（绝不每帧跑）：
     - 读 `/proc/self/status` 检查 `TracerPid != 0`（拦 `gdb` / `lldb` / `ida android_server` 附加调试）；
     - 扫描 `/proc/self/maps` 检查是否存在 `frida`、`gadget`、`gum-js-loop`、`xposed`、`lsposed`、`substrate` 等注入模块；
     - 检测到调试器/Frida 时自动擦除内存中的解密缓冲并中止敏感模块运行。

---

### 第 4 层：关于“真加壳（SO 加壳 / APK 加壳）”的客观选型与避坑

> [!CAUTION]
> **必须提前避开的 Android 14 / 15 / 16（小米 HyperOS）加壳大坑：**
> 1. **不要直接用低端/免费在线 DEX 加固工具（如部分免费版 360/乐固）**：它们主要给 Java `classes.dex` 加壳，对 DRWOW 98% 代码都在 Rust `libanilla_android.so` 里的架构几乎无效，而且极易在小米 HyperOS / Android 15-16 上与 `GameActivity` / Vulkan 驱动冲突导致**启动黑屏闪退**或手机管家误报木马。
> 2. **不要手写 `memfd_create` + `dlopen` 内存加载 SO 壳**：Android 10+ 的 SELinux 策略与 Android 14+ 的只读可写校验禁止对匿名内存或可写目录直接 `dlopen` 执行代码，强行写会在新系统上直接被内核杀掉！

真正适合 DRWOW 的两种合规高强度外层加固方案：

| 加固方案 | 原理与防护强度 | 兼容性（Android 12–16 / HyperOS） | 帧率影响 | 成本与 CI 集成 |
| :--- | :--- | :--- | :--- | :--- |
| **路线 4A：OLLVM-Rust 定向混淆（推荐开源进阶）** | GitHub Actions 使用带 OLLVM Pass 的编译器，**仅对加密/校验/反调试小 crate** 开启控制流平坦化 + 虚假分支 + 字符串加密 | **100% 原生 ELF，零闪退、零报毒** | **0%**（只混淆校验 crate，绝不碰 Bevy 渲染热路径） | **完全免费**，全自动融入 GitHub Actions |
| **路线 4B：专业商业 Native SO 加壳（如 Virbox Protector / 网易易盾企业版）** | 对 `libanilla_android.so` 实施 ELF 节区压缩加密 + 函数代码虚拟化（VMP）+ 反调试保护，IDA 几乎无法静态反编译 | 商业级持续跟进 Android 15/16，稳定性高（需真机实测 Vulkan） | 仅保护非热路径函数时 **< 1%** | 需商业授权（有命令行 CLI 可接入 CI 或发版前本地一键加壳） |

---

## 四、抗 AI 辅助逆向专项加固设计

现代逆向者常借助 **AI + IDA Pro / Ghidra / Frida** 快速读懂清晰伪 C 代码并自动生成 Patch 脚本。针对 AI 逆向的真实能力边界与弱点，本方案补充以下 **4 项专项对抗策略**：

1. **定向控制流平坦化 / VMP 虚拟化（击穿 AI 上下文分析）**
   - AI 极擅长阅读结构清晰的伪 C 代码，但最怕 **超长支离破碎的状态机（OLLVM 控制流平坦化 + 虚假分支）** 与 **自定义字节码虚拟机（Virbox VMP）**——单函数反编译后动辄数千行垃圾状态分支，会直接撑爆 AI 上下文并诱发严重逻辑幻觉。
   - **关键设计**：将所有签名验证、密钥派生、资产解密、反调试与反倒狗校验全部抽离到独立小 crate `crates/anilla-guard`（仅数百行代码），**仅对 `anilla-guard` 开启定向 OLLVM / VMP 保护**，绝不触碰 Bevy 3D 渲染与游戏逻辑热路径，实现 **0 帧率损失** 与 **最高抗 AI 逆向强度**。
2. **构建期动态多态（每版随机轮换密钥、盐值与混淆种子）**
   - `build.rs` 在每次 Release 构建时随机生成全新的 256-bit 加密密钥、独立 Nonce、分段拆解掩码与 OLLVM 随机种子。
   - 即使某版本被专业逆向者耗费数天手动还原出一次性补丁，**下一次发版后旧补丁立即全部失效**，从经济学上彻底打穿倒狗的投入产出比。
3. **多点独立加密的防倒狗纠缠印记（断绝倒狗销路）**
   - 不将免费声明与作者署名集中在单一明文变量，而是拆分为 **3~4 处独立加密、各自校验** 的展示与校验点（登录页反倒狗声明、进游戏首行聊天免费提示、设置/版本面板角标等），并与核心手游 UI 解密逻辑交织。
   - 即使倒狗费力清除其中一处，其余位置仍会暴露“免费开源客户端、警惕无良倒狗”字样或导致 UI 密文校验失败，让盗版包无法对买家交差。
4. **分对手实战抗破解能力评估**

| 对手类型 | 未加固现状 | 落地 P0 + P1 | 落地 P0 + P1 + P2（定向 OLLVM / VMP） |
| :--- | :--- | :--- | :--- |
| **普通倒狗 + MT 管理器 / 普通 AI** | 1 分钟秒破 | **直接防死（劝退 95%+）** | **彻底无解** |
| **懂逆向 + AI（IDA + Frida）** | 5 分钟改完 | 拖延至数小时～1 天，每次更新重破 | **破解成本拉升至数天～数周，极难自动化** |

---

## 五、推荐分阶段落地路线

建议按 **“先自研硬核闭环，再按需叠加外层壳”** 推进：

| 阶段 | 落地内容 | 可直接挡住的破解者 | 预计改动范围 |
| :--- | :--- | :--- | :--- |
| **P0（立即可做 · 核心必选）** | 1. 生成个人独占 Release 签名 + GitHub Secrets 接入指南<br>2. `build.rs` 每次编译随机密钥 ChaCha20 加密全部自研 Lua 脚本与多点防倒狗印记 + 内存 `zeroize`<br>3. Rust Native 直读 `base.apk` 校验 APK v2/v3 签名指纹 & 包名，并将指纹绑定到 Lua 解密密钥派生<br>4. 分散暗桩 + 盗版提示熔断（方案 A） | **挡住 95%+ 的倒狗、MT 管理器改名去签、十六进制改字与直接扒 Lua 源码** | 新增独立 `crates/anilla-guard` + `benilla-app/build.rs` + `anilla-android` 接入 |
| **P1（强烈推荐 · 深度加固）** | 1. Release 链接器符号隐藏脚本 + 路径擦除<br>2. JNI 改为 `JNI_OnLoad` 动态注册 + R8 深度混淆<br>3. Native 反调试（`TracerPid`）+ 反 Frida / LSPosed 内存检测 | **挡住懂 IDA Pro / Frida 动态 Hook 的进阶逆向者** | `crates/anilla-android` + `MainActivity.java` + `proguard-rules.pro` + `build-apk.sh` |
| **P2（抗 AI 逆向顶配 · 定向壳）** | 仅针对 `crates/anilla-guard` 启用 **路线 4A（OLLVM-Rust 定向控制流平坦化 + 虚假分支 + 字符串加密）** 或 **路线 4B（Virbox Protector 关键函数虚拟化 VMP）** | **对抗专业安全逆向 + AI 辅助静态分析（0 帧率损失）** | `.github/workflows/android-apk.yml` 或发版工具链 |

---

## 六、已敲定决策与双机开发兼容性结论

### 1. 已锁定方案参数
- **防护范围**：以 **P0 + P1** 为核心落地方案（含每版构建随机密钥轮换与多点独立加密防倒狗印记），并预留独立 `crates/anilla-guard` 边界以便随时无缝叠加 **P2（定向 OLLVM / VMP 抗 AI 逆向）**。
- **构建分离**：
  - `debug` 构建：关闭强制签名熔断与反调试，沿用共享开发签名，保障日常开发秒装不丢数据。
  - `release` 构建：全开加密、签名绑定校验、符号剥离、动态 JNI 与反调试/反 Frida，使用 GitHub Secrets 独占私钥签名。
- **盗版篡改处置（方案 A）**：检测到非官方重打包/篡改后，界面弹出醒目中文提示「检测到非官方修改版客户端，请警惕无良倒狗，前往官方渠道免费获取正版」并阻断进入游戏；同时因官方签名指纹参与密钥派生，手游 UI 密文自动失效无法解密。

### 2. 两台电脑协作（一台 USB 调试 + 一台无线调试）影响评估
- **对 USB / 无线 ADB 调试：零影响**
  - 反调试（`TracerPid`）仅拦截 `gdb` / `lldb` / `ida android_server` 等进程附加调试器，以及 `Frida` / `LSPosed` 注入模块。
  - 无论是 USB 还是无线 ADB，日常 `adb install`、`adb push` 推插件、`adb logcat` 看日志、`adb screencap` 截屏均 **100% 正常工作，绝不会误触发**（即使在 `release` 包上也是如此）。
- **对双机改代码与 GitHub 云编译：零影响**
  - 所有源码在 Git 中保持明文开发，独占签名私钥仅存放在 GitHub Secrets（绝不入库）。两台电脑只需正常 `git pull` / `git push`，云端编译出的 `release` 包签名永远唯一且一致。
- **唯一注意事项（签名的覆盖安装规则）**：
  - 开发自测期两台电脑统一使用 `debug` 包可无缝覆盖安装；正式发版/验收使用 `release` 独占签名包。
  - 同一部手机首次从 `debug` 签名切换为独占 `release` 签名时，因签名不同需先将 `/Android/data/com.anilla.wotlk/files/WoW` 临时改名备份再卸载重装，之后所有 `release` 新版即可永久无缝覆盖升级。

> [!NOTE]
> 本文档为设计定稿，动工顺序推荐：**P0（`crates/anilla-guard` + 独占签名 + 编译期 Lua/印记加密 + APK v2/v3 Native 指纹校验与密钥绑定 + 方案 A 盗版弹窗） → P1（符号隐藏 + 动态 JNI + R8 + 反调试/反 Frida） → P2（按需叠加定向 OLLVM / VMP）**。
