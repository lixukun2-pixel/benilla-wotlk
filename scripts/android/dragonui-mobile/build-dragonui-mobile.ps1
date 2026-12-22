<#
.SYNOPSIS
  自动拉取并裁剪 NeticSoul/DragonUI，生成专供 DRWOW 安卓手机端运行的精简版插件包。

.DESCRIPTION
  裁剪策略（与 DRWOW 手游触控 HUD 零冲突）：
  - 彻底删除：动作条/经验条体系、微型菜单、聊天改造、ESC 菜单改造、桌面按键绑定与
    LibKeyBound、桌面布局编辑器与 PositionPresets、强制 UIScale、开机显存预热 texture_warmup、
    桌面镜头脚本、联网版本广播、个人资源条、近战挥砍条、插件管理器、旧背包换肤及非中文 7 国语言包。
  - 原样无损保留：巨龙时代头像/目标/焦点/小队/宠物/Boss 框体、现代姓名板、施法条、小地图、
    现代大地图（含任务侧栏/迷雾/地标/坐标/缩放）、任务追踪、Buff/Debuff、法术书/天赋/专业/
    收藏/邮箱/飞行/暗黑模式/装等对比等核心高颜值界面，以及跨模块共享贴图。
  - 自动注入 `DragonUI/core/mobile_shim.lua` 兼容垫片，并将 `DragonUI_Options` 窗口缩小至
    740x520 适配手机屏幕。

.EXAMPLE
  .\scripts\android\dragonui-mobile\build-dragonui-mobile.ps1
  .\scripts\android\dragonui-mobile\build-dragonui-mobile.ps1 -Update -PushAdb
#>
param(
    [switch]$Update,
    [switch]$PushAdb,
    [string]$AdbPath = "",
    [string]$DeviceSerial = ""
)

$ErrorActionPreference = "Stop"

$RootDir     = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
$UpstreamDir = Join-Path $RootDir "android\.cache\DragonUI-upstream"
$OutDir         = Join-Path $RootDir "android\.cache\DRWOW-AddOns"
$ShimSrc        = Join-Path $PSScriptRoot "mobile_shim.lua"
$SpellSecureSrc = Join-Path $PSScriptRoot "book_secure_mobile.lua"

function Resolve-Git {
    $cmd = Get-Command git -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $ghDesktop = Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA "GitHubDesktop") -Filter "git.exe" -Recurse -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($ghDesktop) { return $ghDesktop.FullName }
    throw "未找到 git.exe，请安装 Git 或 GitHub Desktop。"
}

function Resolve-Adb {
    param([string]$Hint)
    if ($Hint -and (Test-Path $Hint)) { return $Hint }
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = Join-Path $env:USERPROFILE "adb-tmp\platform-tools\adb.exe"
    if (Test-Path $fallback) { return $fallback }
    throw "未找到 adb.exe，请传入 -AdbPath 参数或将 platform-tools 加入 PATH。"
}

function Remove-IfExists {
    param([string]$Path)
    if (Test-Path $Path) {
        Remove-Item -Recurse -Force $Path
    }
}

function Filter-ManifestLines {
    param(
        [string]$FilePath,
        [string[]]$DropRegexes
    )
    if (-not (Test-Path $FilePath)) { return }
    $lines = Get-Content -Path $FilePath -Encoding UTF8
    $kept = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        $drop = $false
        foreach ($rx in $DropRegexes) {
            if ($line -match $rx) {
                $drop = $true
                break
            }
        }
        if (-not $drop) { $kept.Add($line) }
    }
    [System.IO.File]::WriteAllText($FilePath, ($kept -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
}

# 1. 拉取或更新上游 NeticSoul/DragonUI
$gitExe = Resolve-Git
New-Item -ItemType Directory -Force -Path (Split-Path $UpstreamDir -Parent) | Out-Null
if (-not (Test-Path (Join-Path $UpstreamDir ".git"))) {
    Write-Host "==> Cloning NeticSoul/DragonUI (shallow)..."
    & $gitExe clone --depth 1 --single-branch https://github.com/NeticSoul/DragonUI.git $UpstreamDir
    if ($LASTEXITCODE -ne 0) { throw "git clone 失败" }
} elseif ($Update) {
    Write-Host "==> Updating NeticSoul/DragonUI..."
    & $gitExe -C $UpstreamDir pull --ff-only
    if ($LASTEXITCODE -ne 0) { throw "git pull 失败" }
} else {
    Write-Host "==> Using cached upstream: $UpstreamDir"
}

$upSizeMB = [math]::Round(((Get-ChildItem -Recurse -File (Join-Path $UpstreamDir "DragonUI"), (Join-Path $UpstreamDir "DragonUI_Options") | Measure-Object Length -Sum).Sum / 1MB), 2)
$upFiles  = (Get-ChildItem -Recurse -File (Join-Path $UpstreamDir "DragonUI"), (Join-Path $UpstreamDir "DragonUI_Options")).Count

# 2. 复制到干净输出目录
Write-Host "==> Staging clean copy into $OutDir ..."
Remove-IfExists $OutDir
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Copy-Item -Recurse -Force (Join-Path $UpstreamDir "DragonUI") (Join-Path $OutDir "DragonUI")
Copy-Item -Recurse -Force (Join-Path $UpstreamDir "DragonUI_Options") (Join-Path $OutDir "DragonUI_Options")

$duiRoot = Join-Path $OutDir "DragonUI"
$optRoot = Join-Path $OutDir "DragonUI_Options"

# 3. 裁剪不需要的模块、库、桌面编辑器、非中文语言包与无用贴图
Write-Host "==> Pruning desktop-only and HUD-conflicting modules..."
$removePaths = @(
    # 动作条与经验条体系
    "DragonUI\modules\noop.lua",
    "DragonUI\modules\buttons.lua",
    "DragonUI\modules\rage_indicator.lua",
    "DragonUI\modules\cooldowns.lua",
    "DragonUI\modules\mainbars.lua",
    "DragonUI\modules\gcd.lua",
    "DragonUI\modules\actionbars",
    # 微型菜单（保留 professions 与 collections 本体，只删挂在底部微菜单的按钮）
    "DragonUI\modules\micromenu.lua",
    "DragonUI\modules\professions\prof_microbutton.lua",
    "DragonUI\modules\collections\microbutton.lua",
    # 聊天 / ESC（保留大地图模块 worldmap，有巨龙 UI 时展示巨龙现代大地图）
    "DragonUI\modules\chatmods.lua",
    "DragonUI\modules\gamemenu.lua",
    "DragonUI\modules\gamemenu_dragons.lua",
    # 桌面按键绑定与编辑器
    "DragonUI\modules\keybinding.lua",
    "DragonUI\modules\keypress.lua",
    "DragonUI\modules\editor_mode.lua",
    "DragonUI\core\editor_panel.lua",
    "DragonUI\core\editor_settings.lua",
    "DragonUI\core\position_presets.lua",
    "DragonUI\libs\LibKeyBound-1.0",
    # 手机副作用与冗余小模块
    "DragonUI\core\uiscale.lua",
    "DragonUI\core\texture_warmup.lua",
    "DragonUI\modules\camera.lua",
    "DragonUI\modules\versioncheck.lua",
    "DragonUI\modules\versioncheck_signature.lua",
    "DragonUI\modules\personalresource.lua",
    "DragonUI\modules\swingtimer.lua",
    "DragonUI\libs\LibSwingTimer-1.0",
    "DragonUI\modules\addonmanager.lua",
    "DragonUI\modules\addonmanager_icons.lua",
    "DragonUI\modules\bags_skin.lua",
    # 已被 DRWOW 纯原生 P0 手游面板全面接管的冲突窗口模块（保留 characterpanel 供未改造的 mail/taxi 复用公共 chrome 辅助，仅在 mobile_shim 中禁启）
    "DragonUI\modules\bagster",
    "DragonUI\modules\bagsort.lua",
    "DragonUI\modules\bags_usability.lua",
    "DragonUI\modules\bags_newitems.lua",
    "DragonUI\modules\altmoney.lua",
    "DragonUI\modules\merchant",
    "DragonUI\modules\loot_skin.lua",
    "DragonUI\modules\lootroll.lua",
    "DragonUI\modules\questdialog.lua",
    "DragonUI\modules\inspectframe.lua",
    "DragonUI\modules\dressupframe.lua",
    # 整目录安全删除的无用贴图
    "DragonUI\Textures\Micromenu",
    "DragonUI\Textures\XP",
    "DragonUI\Textures\Editmode",
    "DragonUI\Textures\PersonalResource",
    "DragonUI\Textures\SwingTimer",
    # Options 无用页签
    "DragonUI_Options\panel\tab_actionbars.lua",
    "DragonUI_Options\panel\tab_additionalbars.lua",
    "DragonUI_Options\panel\tab_xprepbars.lua",
    "DragonUI_Options\panel\tab_micromenu.lua",
    "DragonUI_Options\panel\tab_bags.lua",
    "DragonUI_Options\panel\tab_chat.lua"
)
foreach ($rel in $removePaths) {
    Remove-IfExists (Join-Path $OutDir $rel)
}

# 删除非中文语言包（保留 enUS 兜底 + zhCN + zhTW）
foreach ($loc in @("esES", "esMX", "ptBR", "deDE", "frFR", "ruRU", "koKR")) {
    Remove-IfExists (Join-Path $duiRoot "Locales\$loc.lua")
    Remove-IfExists (Join-Path $optRoot "Locales\$loc.lua")
}

# 白名单清理 Textures/ActionBars（保留被 auraborders / characterpanel / collections / bagsort / levelupenhance / vehicleart 复用的 6 张图）
$keepActionBarTex = @(
    "uiactionbar2x_new.blp",
    "uiactionbariconframe.tga",
    "uiactionbariconframe_white.tga",
    "uiactionbariconframe2x_white.blp",
    "uiactionbariconframehighlight.tga",
    "mechanical2.blp"
)
Get-ChildItem -File (Join-Path $duiRoot "Textures\ActionBars") | Where-Object { $keepActionBarTex -notcontains $_.Name } | Remove-Item -Force

# 完整保留 Textures/WorldMap 全部贴图（供 DragonUI 现代大地图、任务侧栏、迷雾与图钉完整渲染）

# 4. 更新全部 .toc 与 .xml 清单，并注入 mobile_shim.lua
Write-Host "==> Updating TOC / XML manifests and injecting mobile_shim.lua..."
Copy-Item -Force $ShimSrc (Join-Path $duiRoot "core\mobile_shim.lua")

# DragonUI.toc
$tocPath = Join-Path $duiRoot "DragonUI.toc"
Filter-ManifestLines -FilePath $tocPath -DropRegexes @(
    'LibKeyBound-1\.0',
    'LibSwingTimer-1\.0'
)
$tocText = [System.IO.File]::ReadAllText($tocPath) -replace '## Title:.*', '## Title: |cff1784d1DragonUI|r |cff88ddff(DRWOW Mobile)|r'
[System.IO.File]::WriteAllText($tocPath, $tocText, (New-Object System.Text.UTF8Encoding($false)))

# DragonUI/core/core.xml：删掉已裁核心，紧跟 api.lua 注入 mobile_shim.lua
$coreXmlPath = Join-Path $duiRoot "core\core.xml"
Filter-ManifestLines -FilePath $coreXmlPath -DropRegexes @(
    'texture_warmup\.lua',
    'editor_settings\.lua',
    'editor_panel\.lua',
    'position_presets\.lua',
    'uiscale\.lua'
)
$coreXml = [System.IO.File]::ReadAllText($coreXmlPath)
$coreXml = $coreXml -replace '(<Script\s+file="api\.lua"\s*/>)', "`$1`n    <Script file=`"mobile_shim.lua`"/>"
[System.IO.File]::WriteAllText($coreXmlPath, $coreXml, (New-Object System.Text.UTF8Encoding($false)))

# DragonUI/modules/modules.xml
Filter-ManifestLines -FilePath (Join-Path $duiRoot "modules\modules.xml") -DropRegexes @(
    'file="noop\.lua"',
    'file="buttons\.lua"',
    'file="rage_indicator\.lua"',
    'file="cooldowns\.lua"',
    'file="mainbars\.lua"',
    'file="gcd\.lua"',
    'file="actionbars\\actionbars\.xml"',
    'file="professions\\prof_microbutton\.lua"',
    'file="micromenu\.lua"',
    'file="keybinding\.lua"',
    'file="keypress\.lua"',
    'file="gamemenu_dragons\.lua"',
    'file="gamemenu\.lua"',
    'file="editor_mode\.lua"',
    'file="chatmods\.lua"',
    'file="bags_skin\.lua"',
    'file="bags_usability\.lua"',
    'file="bags_newitems\.lua"',
    'file="bagster\\bagster\.xml"',
    'file="bagsort\.lua"',
    'file="altmoney\.lua"',
    'file="merchant\\merchant\.xml"',
    'file="loot_skin\.lua"',
    'file="lootroll\.lua"',
    'file="questdialog\.lua"',
    'file="inspectframe\.lua"',
    'file="dressupframe\.lua"',
    'file="versioncheck_signature\.lua"',
    'file="versioncheck\.lua"',
    'file="personalresource\.lua"',
    'file="swingtimer\.lua"',
    'file="camera\.lua"',
    'file="addonmanager_icons\.lua"',
    'file="addonmanager\.lua"'
)

# DragonUI/modules/collections/collections.xml
Filter-ManifestLines -FilePath (Join-Path $duiRoot "modules\collections\collections.xml") -DropRegexes @(
    'file="microbutton\.lua"'
)

# Locales/Load_Locales.xml（主插件 + 设置插件）
$dropLocRegexes = @("esES", "esMX", "ptBR", "deDE", "frFR", "ruRU", "koKR") | ForEach-Object { "file=`"$_\.lua`"" }
Filter-ManifestLines -FilePath (Join-Path $duiRoot "Locales\Load_Locales.xml") -DropRegexes $dropLocRegexes
Filter-ManifestLines -FilePath (Join-Path $optRoot "Locales\Load_Locales.xml") -DropRegexes $dropLocRegexes

# DragonUI_Options/DragonUI_Options.toc
Filter-ManifestLines -FilePath (Join-Path $optRoot "DragonUI_Options.toc") -DropRegexes @(
    'panel\\tab_actionbars\.lua',
    'panel\\tab_additionalbars\.lua',
    'panel\\tab_xprepbars\.lua',
    'panel\\tab_micromenu\.lua',
    'panel\\tab_bags\.lua',
    'panel\\tab_chat\.lua'
)

# 5. 移动端行为补丁：
# 5a. 调整 DragonUI_Options 面板默认尺寸适配手机横屏（740x520，防止超出 768 逻辑高）
$panelLuaPath = Join-Path $optRoot "panel\panel.lua"
if (Test-Path $panelLuaPath) {
    $panelText = [System.IO.File]::ReadAllText($panelLuaPath)
    $panelText = $panelText -replace 'local WINDOW_WIDTH\s*=\s*920', 'local WINDOW_WIDTH      = 740'
    $panelText = $panelText -replace 'local WINDOW_HEIGHT\s*=\s*700', 'local WINDOW_HEIGHT     = 520'
    $panelText = $panelText -replace 'local WINDOW_MIN_WIDTH\s*=\s*760', 'local WINDOW_MIN_WIDTH  = 640'
    $panelText = $panelText -replace 'local WINDOW_MIN_HEIGHT\s*=\s*520', 'local WINDOW_MIN_HEIGHT = 440'
    [System.IO.File]::WriteAllText($panelLuaPath, $panelText, (New-Object System.Text.UTF8Encoding($false)))
}

# 5b. 放行 DRWOW「编辑 HUD」拖动玩家框体（保留巨龙时代玩家头像皮肤，解除 player.lua 对 PlayerFrame:SetPoint 的左上角强锁）
$playerLuaPath = Join-Path $duiRoot "modules\unitframes\player.lua"
if (Test-Path $playerLuaPath) {
    $pTxt = [System.IO.File]::ReadAllText($playerLuaPath)
    $pTxt = $pTxt -replace 'local function SecureGuard_Install\(\)\r?\n', "local function SecureGuard_Install()`n    if addon.DRWOW_MOBILE then return end`n"
    $pTxt = $pTxt -replace 'local function ApplyWidgetPosition\(\)\r?\n', "local function ApplyWidgetPosition()`n    if addon.DRWOW_MOBILE then return end`n"
    $pTxt = $pTxt -replace 'hooksecurefunc\(PlayerFrame, "SetPoint", function\(self, point, relativeTo, relativePoint, x, y\)\r?\n', "hooksecurefunc(PlayerFrame, `"SetPoint`", function(self, point, relativeTo, relativePoint, x, y)`n    if addon.DRWOW_MOBILE then return end`n"
    [System.IO.File]::WriteAllText($playerLuaPath, $pTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5c. 替换法术书为手机直驱版（消除 RestrictedExecution / SecureHandler 报错，恢复双页技能、翻页、切标签、施法与拖拽）
Copy-Item -Force $SpellSecureSrc (Join-Path $duiRoot "modules\spellbook\book_secure.lua")

$bookFramePath = Join-Path $duiRoot "modules\spellbook\book_frame.lua"
if (Test-Path $bookFramePath) {
    $bfTxt = [System.IO.File]::ReadAllText($bookFramePath)
    $bfTxt = $bfTxt -replace 'local root = CreateFrame\("Frame", "DragonUI_SpellbookFrame", UIParent,\r?\n\s*"SecureHandlerShowHideTemplate,SecureHandlerMouseWheelTemplate"\)', "local root = CreateFrame(`"Frame`", `"DragonUI_SpellbookFrame`", UIParent)`n    tinsert(UISpecialFrames, `"DragonUI_SpellbookFrame`")"
    [System.IO.File]::WriteAllText($bookFramePath, $bfTxt, (New-Object System.Text.UTF8Encoding($false)))
}

$bookAccessPath = Join-Path $duiRoot "modules\spellbook\book_access.lua"
if (Test-Path $bookAccessPath) {
    $baTxt = [System.IO.File]::ReadAllText($bookAccessPath)
    $baTxt = $baTxt -replace 'local function buildMicroCatcher\(\)', "local function buildMicroCatcher()`n    if addon.DRWOW_MOBILE then return end"
    $baTxt = $baTxt -replace 'function Book\.ShowActionGrids\(\)', "function Book.ShowActionGrids()`n    if addon.DRWOW_MOBILE then return end"
    $baTxt = $baTxt -replace 'function Book\.HideActionGrids\(\)', "function Book.HideActionGrids()`n    if addon.DRWOW_MOBILE then return end"
    $baTxt = $baTxt -replace 'local keyButton = CreateFrame\("Button", "DragonUI_SpellbookToggle", UIParent, "SecureHandlerClickTemplate"\)\r?\n\s*keyButton:Hide\(\)\r?\n\s*keyButton:RegisterForClicks\("AnyUp"\)\r?\n\s*SecureHandlerSetFrameRef\(keyButton, "root", Book\.root\)\r?\n\s*keyButton:SetAttribute\("_onclick", Book\.SNIPPET\.keys\)\r?\n\s*keyButton\.SpellbookSync = Book\.SyncLoud', "local keyButton = CreateFrame(`"Button`", `"DragonUI_SpellbookToggle`", UIParent)`n    keyButton:Hide()`n    keyButton:RegisterForClicks(`"AnyUp`")`n    keyButton:SetScript(`"OnClick`", function(_, btn) Book.ToggleBook(btn == `"RightButton`") end)"
    $baTxt = $baTxt -replace 'function Book\.ReclaimBlizzardBook\(\)\r?\n\s*if not enabled\(\) or Book\.Locked\(\) or not SpellBookFrame:IsShown\(\) then return end\r?\n\s*local pet = SpellBookFrame\.bookType == BOOKTYPE_PET\r?\n\s*HideUIPanel\(SpellBookFrame\)\r?\n\s*Book\.OpenBook\(pet\)', "function Book.ReclaimBlizzardBook()`n    if not enabled() or Book.Locked() or not SpellBookFrame:IsShown() then return end`n    local pet = SpellBookFrame.bookType == BOOKTYPE_PET`n    HideUIPanel(SpellBookFrame)`n    if Book.IsOpen() and ((pet and Book.root:GetAttribute(`"cat`") == Book.PET) or (not pet and Book.root:GetAttribute(`"cat`") ~= Book.PET)) then`n        Book.CloseBook()`n    else`n        Book.OpenBook(pet)`n    end"
    [System.IO.File]::WriteAllText($bookAccessPath, $baTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5d. 清除残留的 SecureHandler* 模板调用（消除登录即报 SecureHandlers.lua:108 与战斗中 ShowUIPanel 触发的「插件导致界面行为失效」）
$bossLuaPath = Join-Path $duiRoot "modules\unitframes\boss.lua"
if (Test-Path $bossLuaPath) {
    $bossTxt = [System.IO.File]::ReadAllText($bossLuaPath)
    $bossTxt = $bossTxt -replace 'local function CreateSecureBossAnchor\(wrapper, bossFrame, bossIndex\)\r?\n', "local function CreateSecureBossAnchor(wrapper, bossFrame, bossIndex)`n    if addon.DRWOW_MOBILE then`n        local anchor = CreateFrame(`"Frame`", nil, wrapper)`n        anchor:SetAllPoints(wrapper)`n        BossModule.secureAnchors[bossIndex] = anchor`n        return anchor`n    end`n"
    [System.IO.File]::WriteAllText($bossLuaPath, $bossTxt, (New-Object System.Text.UTF8Encoding($false)))
}

$clickboxLuaPath = Join-Path $duiRoot "modules\nameplates\features\clickbox.lua"
if (Test-Path $clickboxLuaPath) {
    $cbTxt = [System.IO.File]::ReadAllText($clickboxLuaPath)
    $cbTxt = $cbTxt -replace 'local function EnsureSecureTrigger\(\)\r?\n', "local function EnsureSecureTrigger()`n    if addon.DRWOW_MOBILE then return nil end`n"
    $cbTxt = $cbTxt -replace 'local function FireSecureResize\(\)\r?\n', "local function FireSecureResize()`n    if addon.DRWOW_MOBILE then return false end`n"
    $cbTxt = $cbTxt -replace 'local function RequestSecureResize\(plateData\)\r?\n', "local function RequestSecureResize(plateData)`n    if addon.DRWOW_MOBILE then return end`n"
    $cbTxt = $cbTxt -replace 'local trigger = EnsureSecureTrigger\(\)\r?\n', "local trigger = EnsureSecureTrigger()`n    if not trigger then return false end`n"
    [System.IO.File]::WriteAllText($clickboxLuaPath, $cbTxt, (New-Object System.Text.UTF8Encoding($false)))
}

$talentEntryPath = Join-Path $duiRoot "modules\talents\entry_points.lua"
if (Test-Path $talentEntryPath) {
    $teTxt = [System.IO.File]::ReadAllText($talentEntryPath)
    $teTxt = $teTxt -replace 'if not frame or not frame:IsShown\(\) then return end', 'if not frame or not frame:IsShown() or InCombatLockdown() then return end'
    [System.IO.File]::WriteAllText($talentEntryPath, $teTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5e. 手机端小地图防裁切与编辑 HUD 联动：
#     - 停止与 DRWOW 的 MinimapCluster TOPRIGHT 锚点抢控制权，让「编辑 HUD」自由拖动小地图；
#     - 在 MinimapCluster 内部把顶部地名栏与圆形小地图整体向左下平移 (-26, -12)，配合 0.78 默认缩放，确保顶部地名栏、日历、时钟与金圈 100% 完整露在屏内且不压右侧齿轮键。
$minimapLuaPath = Join-Path $duiRoot "modules\minimap.lua"
if (Test-Path $minimapLuaPath) {
    $mmTxt = [System.IO.File]::ReadAllText($minimapLuaPath)
    $mmTxt = $mmTxt -replace '    MinimapCluster:ClearAllPoints\(\)\r?\n    MinimapCluster:SetPoint\("CENTER", mover, "CENTER", shiftX, clusterLift \+ shiftY\)\r?\n    -- Anchor offsets are read in the map''s own scaled units\.\r?\n    Minimap:ClearAllPoints\(\)\r?\n    Minimap:SetPoint\("CENTER", MinimapCluster, "CENTER", 0, mapOffsetY / blipScale\)', "    if not addon.DRWOW_MOBILE then`n        MinimapCluster:ClearAllPoints()`n        MinimapCluster:SetPoint(`"CENTER`", mover, `"CENTER`", shiftX, clusterLift + shiftY)`n    end`n    -- Anchor offsets are read in the map's own scaled units.`n    local mobShiftX = addon.DRWOW_MOBILE and -26 or 0`n    local mobShiftY = addon.DRWOW_MOBILE and -12 or 0`n    Minimap:ClearAllPoints()`n    Minimap:SetPoint(`"CENTER`", MinimapCluster, `"CENTER`", mobShiftX / blipScale, (mapOffsetY + mobShiftY) / blipScale)"
    $mmTxt = $mmTxt -replace '    local minimapCluster = MinimapCluster\r?\n    minimapCluster:ClearAllPoints\(\)\r?\n    minimapCluster:SetPoint\("CENTER", frame, "CENTER", 0, clusterLift\)', "    local minimapCluster = MinimapCluster`n    if not addon.DRWOW_MOBILE then`n        minimapCluster:ClearAllPoints()`n        minimapCluster:SetPoint(`"CENTER`", frame, `"CENTER`", 0, clusterLift)`n    end"
    $mmTxt = $mmTxt -replace 'minimapBorderTop:SetPoint\("TOP", 0, 5\)', 'minimapBorderTop:SetPoint("TOP", addon.DRWOW_MOBILE and -26 or 0, addon.DRWOW_MOBILE and -7 or 5)'
    $mmTxt = $mmTxt -replace 'minimapFrame:SetPoint\("CENTER", minimapCluster, "CENTER", 0, mapOffsetY\)', 'minimapFrame:SetPoint("CENTER", minimapCluster, "CENTER", addon.DRWOW_MOBILE and -26 or 0, mapOffsetY + (addon.DRWOW_MOBILE and -12 or 0))'
    $mmTxt = $mmTxt -replace 'if button == "LeftButton" then\r?\n\s*if WorldMapFrame:IsShown\(\) then', "if button == `"LeftButton`" and not InCombatLockdown() then`n                if WorldMapFrame:IsShown() then"
    [System.IO.File]::WriteAllText($minimapLuaPath, $mmTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5f. 手机端 DragonUI 高频 OnUpdate 降频（姓名板光环转圈 33Hz -> 10Hz，Debuff 轮询 0.15s -> 0.25s，省约 70% Lua 开销）
#     并禁止姓名板模块拉伸受保护的 WorldFrame（消除战斗中每 0.25s 刷屏 WorldFrame:ClearAllPoints/SetPoint/SetWidth/SetHeight 拦截）
$npAurasPath = Join-Path $duiRoot "modules\nameplates\features\auras.lua"
if (Test-Path $npAurasPath) {
    $npaTxt = [System.IO.File]::ReadAllText($npAurasPath)
    $npaTxt = $npaTxt -replace 'local DEBUFF_UPDATE_INTERVAL\s*=\s*0\.15', 'local DEBUFF_UPDATE_INTERVAL = addon.DRWOW_MOBILE and 0.25 or 0.15'
    $npaTxt = $npaTxt -replace 'local SWIPE_UPDATE_INTERVAL\s*=\s*0\.03', 'local SWIPE_UPDATE_INTERVAL = addon.DRWOW_MOBILE and 0.10 or 0.03'
    [System.IO.File]::WriteAllText($npAurasPath, $npaTxt, (New-Object System.Text.UTF8Encoding($false)))
}

$npLayoutPath = Join-Path $duiRoot "modules\nameplates\pipeline\layout.lua"
if (Test-Path $npLayoutPath) {
    $nplTxt = [System.IO.File]::ReadAllText($npLayoutPath)
    $nplTxt = $nplTxt -replace 'local function RestoreWorldFrameState\(\)\r?\n', "local function RestoreWorldFrameState()`n    if addon.DRWOW_MOBILE then return end`n"
    $nplTxt = $nplTxt -replace 'function NP\.layout\.UpdateWorldFrameHeight\(shouldExtend\)\r?\n', "function NP.layout.UpdateWorldFrameHeight(shouldExtend)`n    if addon.DRWOW_MOBILE then return end`n"
    [System.IO.File]::WriteAllText($npLayoutPath, $nplTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5g. 手机端姓名板主循环智能节流（EngineOnUpdate 60Hz -> 20Hz，原生字体/血条隐藏复核 60Hz -> 5Hz；
#     切目标、全量刷新队列非空或新姓名板出现时 0ms 瞬时旁路响应），消除每帧 2.5~8.5ms Lua 开销与 UI 增量缓存击穿
$npEnginePath = Join-Path $duiRoot "modules\nameplates\pipeline\engine.lua"
if (Test-Path $npEnginePath) {
    $npeTxt = [System.IO.File]::ReadAllText($npEnginePath)
    $npeTxt = $npeTxt -replace 'local function EngineOnUpdate\(_, elapsed\)\r?\n    if not NP\.config\.IsModuleEnabled\(\) or not NP\.module\.applied then return end\r?\n', "local function EngineOnUpdate(_, elapsed)`n    if not NP.config.IsModuleEnabled() or not NP.module.applied then return end`n    local mobUrgent = false`n    if addon.DRWOW_MOBILE then`n        local accum = (NP.module._mobEngineAccum or 0) + elapsed`n        mobUrgent = (NP.module._deferredTargetResolveFrames and NP.module._deferredTargetResolveFrames > 0)`n            or (next(E.massQueue) ~= nil)`n            or (next(E.pendingFullRefresh) ~= nil)`n            or (NP.WorldGetNumChildren and NP.WorldGetNumChildren(WorldFrame) ~= NP.module.lastChildCount)`n        if not mobUrgent and accum < 0.05 then`n            NP.module._mobEngineAccum = accum`n            return`n        end`n        NP.module._mobEngineAccum = 0`n        elapsed = accum`n    end`n"
    $npeTxt = $npeTxt -replace '    for _, pd in pairs\(NP\.module\.plates\) do\r?\n        local pl = pd\.plate\r?\n        if pl and pl\.IsShown and pl:IsShown\(\) then\r?\n            NP\.discovery\.ReassertNativeFontChrome\(pd\)\r?\n            -- Reassert native health-bar hide \(cheap SetAlpha or texture-only if bar-compat on\)\.\r?\n            NP\.native_style\.NeutralizeStatusBarVisual\(pd\.healthBar\)\r?\n        end\r?\n    end', "    local doChromeReassert = true`n    if addon.DRWOW_MOBILE then`n        local ca = (NP.module._mobChromeAccum or 0) + elapsed`n        if not mobUrgent and ca < 0.20 then`n            NP.module._mobChromeAccum = ca`n            doChromeReassert = false`n        else`n            NP.module._mobChromeAccum = 0`n        end`n    end`n    if doChromeReassert then`n        for _, pd in pairs(NP.module.plates) do`n            local pl = pd.plate`n            if pl and pl.IsShown and pl:IsShown() then`n                NP.discovery.ReassertNativeFontChrome(pd)`n                -- Reassert native health-bar hide (cheap SetAlpha or texture-only if bar-compat on).`n                NP.native_style.NeutralizeStatusBarVisual(pd.healthBar)`n            end`n        end`n    end"
    [System.IO.File]::WriteAllText($npEnginePath, $npeTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5h. 彻底消除切目标/取消目标时原生暴雪血条（队友蓝条/目标红条）闪现：
#     3.3.5a 中父帧 plate:SetAlpha(dim/1) 会强制递归覆写子帧 healthBar 的 alpha，单靠 bar:SetAlpha(0) 会被引擎重新刷亮；
#     在手机端直接隐藏原生 healthBar 的填充贴图（statusTex:Hide()），既免疫 SetAlpha 级联覆写与 lit 亮色重置，
#     又不破坏 healthBar:IsShown()/GetStatusBarColor()/GetValue()/OnValueChanged；关闭姓名板模块时对称 Show() 还原。
$npNativeStylePath = Join-Path $duiRoot "modules\nameplates\pipeline\native_style.lua"
if (Test-Path $npNativeStylePath) {
    $npnTxt = [System.IO.File]::ReadAllText($npNativeStylePath)
    $npnTxt = $npnTxt -replace 'function NP\.native_style\.NeutralizeStatusBarVisual\(bar\)\r?\n    if not bar then\r?\n        return\r?\n    end\r?\n', "function NP.native_style.NeutralizeStatusBarVisual(bar)`n    if not bar then`n        return`n    end`n    if addon.DRWOW_MOBILE and bar.GetStatusBarTexture then`n        local statusTex = bar:GetStatusBarTexture()`n        if statusTex and statusTex.Hide and (not statusTex.IsShown or statusTex:IsShown()) then`n            statusTex:Hide()`n        end`n    end`n"
    $npnTxt = $npnTxt -replace 'function NP\.native_style\.RestoreStatusBarVisual\(bar\)\r?\n    if not bar then\r?\n        return\r?\n    end\r?\n', "function NP.native_style.RestoreStatusBarVisual(bar)`n    if not bar then`n        return`n    end`n    if addon.DRWOW_MOBILE and bar.GetStatusBarTexture then`n        local statusTex = bar:GetStatusBarTexture()`n        if statusTex and statusTex.Show and (not statusTex.IsShown or not statusTex:IsShown()) then`n            statusTex:Show()`n        end`n    end`n"
    [System.IO.File]::WriteAllText($npNativeStylePath, $npnTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5i. 放行 DRWOW「编辑 HUD」对队伍框体、玩家施法条、增益 Buff、减益 Debuff 的位置移动与独立缩放：
#     仅当新客户端暴露 ANILLA_APPLY_STOCK_LAYOUT 时解除 DragonUI 桌面锚点强锁（完全兼容旧版 APK），
#     并将缩放倍率与全局 ANILLA_HUD_SCALES 实时联动，避免施法/获得 Buff 时重置回原位。
$partyLuaPath = Join-Path $duiRoot "modules\unitframes\party.lua"
if (Test-Path $partyLuaPath) {
    $ptTxt = [System.IO.File]::ReadAllText($partyLuaPath)
    $ptTxt = $ptTxt -replace 'local function ApplyWidgetPosition\(\)\r?\n    if not PartyFrames\.anchor then', "local function ApplyWidgetPosition()`n    if addon.DRWOW_MOBILE and ANILLA_APPLY_STOCK_LAYOUT then return end`n    if not PartyFrames.anchor then"
    [System.IO.File]::WriteAllText($partyLuaPath, $ptTxt, (New-Object System.Text.UTF8Encoding($false)))
}

$castbarLuaPath = Join-Path $duiRoot "modules\castbar.lua"
if (Test-Path $castbarLuaPath) {
    $cbTxt = [System.IO.File]::ReadAllText($castbarLuaPath)
    $cbTxt = $cbTxt -replace 'local function ApplyWidgetPosition\(\)\r?\n    if not CastbarModule\.anchor then', "local function ApplyWidgetPosition()`n    if addon.DRWOW_MOBILE and ANILLA_APPLY_STOCK_LAYOUT then return end`n    if not CastbarModule.anchor then"
    $cbTxt = $cbTxt -replace 'frames\.container:SetScale\(cfg\.scale or 1\)', 'local mobCastScale = (addon.DRWOW_MOBILE and unitType == "player" and ANILLA_HUD_SCALES and ANILLA_HUD_SCALES.castbar) or 1; frames.container:SetScale((cfg.scale or 1) * mobCastScale)'
    [System.IO.File]::WriteAllText($castbarLuaPath, $cbTxt, (New-Object System.Text.UTF8Encoding($false)))
}

$buffLuaPath = Join-Path $duiRoot "modules\buff_frame.lua"
if (Test-Path $buffLuaPath) {
    $bfTxt = [System.IO.File]::ReadAllText($buffLuaPath)
    $bfTxt = $bfTxt -replace 'function BuffFrameModule:UpdatePosition\(\)\r?\n    if not dragonUIBuffFrame then return end', "function BuffFrameModule:UpdatePosition()`n    if addon.DRWOW_MOBILE and ANILLA_APPLY_STOCK_LAYOUT then return end`n    if not dragonUIBuffFrame then return end"
    $bfTxt = $bfTxt -replace 'local function GetBuffScale\(\)\r?\n    local cfg = GetBuffsConfig\(\)\r?\n    local scale = cfg and tonumber\(cfg\.buff_scale\)\r?\n    if not scale or scale <= 0 then\r?\n        return 1\r?\n    end\r?\n    return scale\r?\nend', "local function GetBuffScale()`n    local cfg = GetBuffsConfig()`n    local scale = cfg and tonumber(cfg.buff_scale)`n    if not scale or scale <= 0 then`n        scale = 1`n    end`n    local mob = (addon.DRWOW_MOBILE and ANILLA_HUD_SCALES and ANILLA_HUD_SCALES.buffs) or 1`n    return scale * mob`nend"
    $bfTxt = $bfTxt -replace 'local function GetDebuffScale\(\)\r?\n    local cfg = GetBuffsConfig\(\)\r?\n    local scale = cfg and tonumber\(cfg\.debuff_scale\)\r?\n    if not scale or scale <= 0 then\r?\n        return 1\r?\n    end\r?\n    return scale\r?\nend', "local function GetDebuffScale()`n    local cfg = GetBuffsConfig()`n    local scale = cfg and tonumber(cfg.debuff_scale)`n    if not scale or scale <= 0 then`n        scale = 1`n    end`n    local mob = (addon.DRWOW_MOBILE and ANILLA_HUD_SCALES and ANILLA_HUD_SCALES.debuffs) or 1`n    return scale * mob`nend"
    $bfTxt = $bfTxt -replace 'local function ApplyAuraScales\(\)\r?\n', "local function ApplyAuraScales()`n"
    $bfTxt = $bfTxt -replace 'BuffFrameModule\._FixDebuffPositions = FixDebuffPositions', "BuffFrameModule._FixDebuffPositions = FixDebuffPositions`n    _G.DragonUI_OnMobileBuffLayout = ApplyAuraScales`n    _G.DragonUI_OnMobileDebuffLayout = function() ApplyAuraScales(); if FixDebuffPositions then FixDebuffPositions() end end"
    $bfTxt = $bfTxt -replace '        if IsDebuffFrameDetached\(\) then\r?\n            local w = addon\.db\.profile\.widgets\.debuffs\r?\n            dragonUIDebuffFrame:ClearAllPoints\(\)\r?\n            dragonUIDebuffFrame:SetPoint\(w\.anchor or "TOPRIGHT", UIParent, w\.anchor or "TOPRIGHT",\r?\n                w\.posX or -270, w\.posY or -75\)\r?\n        else', "        if addon.DRWOW_MOBILE and ANILLA_APPLY_STOCK_LAYOUT then`n            -- 手机端由 DRWOW 编辑 HUD 独立定位 DragonUI_Debuffs，保留锚点不复位`n        elseif IsDebuffFrameDetached() then`n            local w = addon.db.profile.widgets.debuffs`n            dragonUIDebuffFrame:ClearAllPoints()`n            dragonUIDebuffFrame:SetPoint(w.anchor or `"TOPRIGHT`", UIParent, w.anchor or `"TOPRIGHT`",`n                w.posX or -270, w.posY or -75)`n        else"
    [System.IO.File]::WriteAllText($buffLuaPath, $bfTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 5j. 手机端巨龙大地图居中与屏幕防裁切适配（未手动拖动过位置时默认居中显示，防止贴左上角歪斜或被拖出屏外）
$wmCorePath = Join-Path $duiRoot "modules\worldmap\core.lua"
if (Test-Path $wmCorePath) {
    $wmTxt = [System.IO.File]::ReadAllText($wmCorePath)
    $wmTxt = $wmTxt -replace '    local f = WorldMapFrame\r?\n    f:SetMovable\(true\)\r?\n    if not WORLDMAP_SETTINGS\.advanced then return end\r?\n    local position = WM:Config\(\)\.position\r?\n    f:ClearAllPoints\(\)\r?\n    if position then\r?\n        f:SetPoint\("TOPLEFT", UIParent, "TOPLEFT", position\.x, position\.y\)\r?\n    else\r?\n        f:SetPoint\("TOPLEFT", UIParent, "TOPLEFT", 0, UIParent:GetAttribute\("TOP_OFFSET"\) or -104\)\r?\n    end', "    local f = WorldMapFrame`n    f:SetMovable(true)`n    if addon.DRWOW_MOBILE and f.SetClampedToScreen then f:SetClampedToScreen(true) end`n    if not WORLDMAP_SETTINGS.advanced then return end`n    local position = WM:Config().position`n    f:ClearAllPoints()`n    if position then`n        f:SetPoint(`"TOPLEFT`", UIParent, `"TOPLEFT`", position.x, position.y)`n    elseif addon.DRWOW_MOBILE then`n        f:SetPoint(`"CENTER`", UIParent, `"CENTER`", 0, 8)`n    else`n        f:SetPoint(`"TOPLEFT`", UIParent, `"TOPLEFT`", 0, UIParent:GetAttribute(`"TOP_OFFSET`") or -104)`n    end"
    [System.IO.File]::WriteAllText($wmCorePath, $wmTxt, (New-Object System.Text.UTF8Encoding($false)))
}

# 6. 静态完整性校验：验证全部 .toc 与 .xml 引用的每一个文件都真实存在
Write-Host "==> Verifying manifest integrity (zero missing .lua / .xml references)..."
$missing = New-Object System.Collections.Generic.List[string]

function Verify-XmlTree {
    param([string]$XmlPath, [System.Collections.Generic.HashSet[string]]$Visited)
    $full = (Resolve-Path $XmlPath).Path
    if (-not $Visited.Add($full)) { return }
    $dir = Split-Path $full -Parent
    $doc = [xml](Get-Content -Raw -Encoding UTF8 $full)
    foreach ($node in $doc.SelectNodes("//*[local-name()='Script' or local-name()='Include']")) {
        $f = $node.GetAttribute("file")
        if ([string]::IsNullOrWhiteSpace($f)) { continue }
        $rel = $f -replace '/', '\'
        $target = Join-Path $dir $rel
        if (-not (Test-Path $target)) {
            $missing.Add("$full -> $f")
        } elseif ($target.ToLower().EndsWith(".xml")) {
            Verify-XmlTree -XmlPath $target -Visited $Visited
        }
    }
}

$visitedXml = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($addonName in @("DragonUI", "DragonUI_Options")) {
    $addonDir = Join-Path $OutDir $addonName
    $tocFile = Join-Path $addonDir "$addonName.toc"
    foreach ($raw in (Get-Content -Path $tocFile -Encoding UTF8)) {
        $line = $raw.Trim()
        if ($line -eq "" -or $line.StartsWith("#")) { continue }
        $target = Join-Path $addonDir ($line -replace '/', '\')
        if (-not (Test-Path $target)) {
            $missing.Add("$tocFile -> $line")
        } elseif ($target.ToLower().EndsWith(".xml")) {
            Verify-XmlTree -XmlPath $target -Visited $visitedXml
        }
    }
}

if ($missing.Count -gt 0) {
    $missing | ForEach-Object { Write-Host "MISSING: $_" -ForegroundColor Red }
    throw "发现 $($missing.Count) 个悬空清单引用，构建中止！"
}

$outSizeMB = [math]::Round(((Get-ChildItem -Recurse -File $OutDir | Measure-Object Length -Sum).Sum / 1MB), 2)
$outFiles  = (Get-ChildItem -Recurse -File $OutDir).Count
Write-Host ("==> Build OK! Upstream: {0} files ({1} MB)  -->  DRWOW Mobile: {2} files ({3} MB, saved {4:N2} MB)" -f $upFiles, $upSizeMB, $outFiles, $outSizeMB, ($upSizeMB - $outSizeMB))
Write-Host "==> Output folder: $OutDir"

# 7. 可选：直接通过 ADB 推送到手机 WoW/Interface/AddOns/
if ($PushAdb) {
    $adb = Resolve-Adb -Hint $AdbPath
    $adbArgs = @()
    if ($DeviceSerial) { $adbArgs += @("-s", $DeviceSerial) }
    $remoteBase = "/sdcard/Android/data/com.anilla.wotlk/files/WoW/Interface/AddOns"
    Write-Host "==> Pushing DragonUI & DragonUI_Options to device: $remoteBase ..."
    & $adb @adbArgs shell "mkdir -p '$remoteBase' && rm -rf '$remoteBase/DragonUI' '$remoteBase/DragonUI_Options'"
    if ($LASTEXITCODE -ne 0) { throw "adb mkdir/clean 失败" }
    & $adb @adbArgs push (Join-Path $OutDir "DragonUI") "$remoteBase/"
    if ($LASTEXITCODE -ne 0) { throw "adb push DragonUI 失败" }
    & $adb @adbArgs push (Join-Path $OutDir "DragonUI_Options") "$remoteBase/"
    if ($LASTEXITCODE -ne 0) { throw "adb push DragonUI_Options 失败" }
    Write-Host "==> Push complete! Remote contents:"
    & $adb @adbArgs shell "ls -la '$remoteBase'"
}
