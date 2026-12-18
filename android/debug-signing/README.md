# 共享开发调试签名（仅限 Debug 包）

本目录存放固定的开发测试签名材料（`debug-key.pk8` + `debug-cert.cer`，证书 SHA-256 指纹 `D2:81:A2:EC:27:68:E6:92:3B:83:7B:DF:88:E8:A8:0E:6E:81:0B:EC:E1:F2:67:18:90:B5:07:D2:96:B7:3E:C3`）。

- **用途**：`android/app/build.gradle` 在构建时通过 JDK 自动生成 `android/.gradle/anilla-debug.keystore` 并签名 `app-debug.apk`，确保每次 GitHub Actions 云编译与任意本地电脑编译出的 Debug APK 拥有完全一致的签名，手机端可直接**无损覆盖安装**，不再触发“签名冲突”或删除 `/Android/data/com.anilla.wotlk/files/`。
- **安全说明**：本密钥公开存储在仓库中，**严禁用于正式 Release 发布**；M4 阶段正式发布版将使用独立的私有 Release Keystore（通过 GitHub Secrets 注入）。
