<#
.SYNOPSIS
  在 Windows 高配开发机上本地编译 `libanilla_android.so` (arm64-v8a) 并打包调试版 APK。

.DESCRIPTION
  前置依赖：
  1. Rust (`rustup target add aarch64-linux-android`) 与 `cargo install cargo-ndk`
  2. Android SDK + NDK（通过 Android Studio 或 sdkmanager 安装，设置 ANDROID_HOME / ANDROID_NDK_HOME）
  3. JDK 17 与 Gradle 8.6+（或直接在 Android Studio 中打开 `android/` 目录构建）

.EXAMPLE
  .\scripts\android\build-apk.ps1
  .\scripts\android\build-apk.ps1 -CheckOnly
  .\scripts\android\build-apk.ps1 -Lto thin -SkipApk
#>
param(
    [ValidateSet("off", "thin")]
    [string]$Lto = "off",
    [int]$ApiLevel = 26,
    [switch]$CheckOnly,
    [switch]$SkipApk
)

$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
Set-Location $RootDir

# 1. 定位 Android NDK（优先 LTS ANDROID_NDK_ROOT）
$NdkDir = $env:ANDROID_NDK_ROOT
if (-not $NdkDir) { $NdkDir = $env:ANDROID_NDK_HOME }
if (-not $NdkDir -and $env:ANDROID_HOME) {
    $ndkParent = Join-Path $env:ANDROID_HOME "ndk"
    if (Test-Path $ndkParent) {
        $latest = Get-ChildItem $ndkParent -Directory | Sort-Object Name | Select-Object -Last 1
        if ($latest) { $NdkDir = $latest.FullName }
    }
}
if (-not $NdkDir -or -not (Test-Path $NdkDir)) {
    throw "未找到 Android NDK，请设置 `$env:ANDROID_NDK_HOME 或在 `$env:ANDROID_HOME\ndk\ 下安装 NDK。"
}
$env:ANDROID_NDK_HOME = $NdkDir
$env:ANDROID_NDK_ROOT = $NdkDir

if ($CheckOnly) {
    Write-Host "==> Running cargo ndk check (arm64-v8a, API $ApiLevel)..."
    cargo ndk --target arm64-v8a --platform $ApiLevel check --package anilla-android --no-default-features
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Write-Host "==> Check passed!"
    exit 0
}

# 2. 定位 libc++_shared.so
$LibCxx = Get-ChildItem -Path (Join-Path $NdkDir "toolchains\llvm\prebuilt") -Recurse -Filter "libc++_shared.so" -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match "aarch64-linux-android" } |
    Select-Object -First 1
if (-not $LibCxx) {
    throw "在 NDK 中未找到 aarch64-linux-android 的 libc++_shared.so：$NdkDir"
}

$JniDir = Join-Path $RootDir "android\app\src\main\jniLibs"
$AbiDir = Join-Path $JniDir "arm64-v8a"
New-Item -ItemType Directory -Force -Path $AbiDir | Out-Null

Write-Host "==> NDK:       $NdkDir"
Write-Host "==> API level: $ApiLevel"
Write-Host "==> LTO mode:  $Lto (profile: play)"
Write-Host "==> libc++:    $($LibCxx.FullName)"

# 3. 编译 Rust cdylib
$env:CARGO_PROFILE_PLAY_LTO = $Lto
cargo ndk --target arm64-v8a --platform $ApiLevel --output-dir $JniDir build --package anilla-android --no-default-features --profile play
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 4. 复制 libc++_shared.so
Copy-Item -Force $LibCxx.FullName (Join-Path $AbiDir "libc++_shared.so")
Get-ChildItem $AbiDir | Select-Object Name, @{N='SizeMB';E={[math]::Round($_.Length/1MB,2)}} | Format-Table -AutoSize

if ($SkipApk) {
    Write-Host "==> 已指定 -SkipApk，跳过 Gradle 打包。你现在可在 Android Studio 中打开 android/ 目录直接运行。"
    exit 0
}

# 5. 使用 Gradle 打包 APK
$GradleCmd = if (Test-Path (Join-Path $RootDir "android\gradlew.bat")) {
    Join-Path $RootDir "android\gradlew.bat"
} elseif (Get-Command gradle -ErrorAction SilentlyContinue) {
    "gradle"
} else {
    throw "未找到 gradle 命令或 android\gradlew.bat。请安装 Gradle 8.6+ 或用 Android Studio 打开 android\ 目录构建。"
}

& $GradleCmd -p (Join-Path $RootDir "android") assembleDebug
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$ApkPath = Join-Path $RootDir "android\app\build\outputs\apk\debug\app-debug.apk"
Write-Host "==> APK 构建成功：$ApkPath"
Get-Item $ApkPath | Select-Object FullName, @{N='SizeMB';E={[math]::Round($_.Length/1MB,2)}} | Format-List
