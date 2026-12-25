-- DRWOW Android Mobile Compatibility Shim for DragonUI
-- Loaded right after core/api.lua inside DragonUI/core/core.xml.
-- Keeps all retained DragonUI modules error-free after stripping desktop-only
-- action bars, micro menu, chat, ESC menu, keybinds, editor, and warmup.

local addon = select(2, ...)
if not addon then return end

local function noop() end

-- Modules deliberately removed in the DRWOW mobile build (handled by DRWOW's native touch HUD).
local STRIPPED_MODULES = {
    noop = true,
    buttons = true,
    rage_indicator = true,
    cooldowns = true,
    mainbars = true,
    actionbars = true,
    vehicle = true,
    stance = true,
    petbar = true,
    multicast = true,
    extrabar1 = true,
    gcd = true,
    micromenu = true,
    chatmods = true,
    gamemenu = true,
    keybinding = true,
    keypress = true,
    editor_mode = true,
    camera = true,
    versioncheck = true,
    personalresource = true,
    swingtimer = true,
    addonmanager = true,
    bags_skin = true,
    -- DRWOW P0 纯原生手游面板接管模块（与原生 02~06 零双窗冲突）
    bagster = true,
    bagsort = true,
    bags_usability = true,
    bags_newitems = true,
    altmoney = true,
    characterpanel = true,
    inspectframe = true,
    dressupframe = true,
    merchant = true,
    loot_skin = true,
    lootroll = true,
    questdialog = true,
}

addon.DRWOW_MOBILE = true
addon.DRWOW_STRIPPED_MODULES = STRIPPED_MODULES

-- Disable startup texture pre-warming to protect mobile GPU VRAM / RSS from OOM spikes.
function addon:RegisterTextureWarmup() end
addon.RunTextureWarmup = noop

-- Wrap IsModuleEnabled so any stripped module cleanly reports disabled everywhere (including Options).
if type(addon.IsModuleEnabled) == "function" then
    local origIsModuleEnabled = addon.IsModuleEnabled
    function addon:IsModuleEnabled(moduleName)
        if moduleName and STRIPPED_MODULES[moduleName] then
            return false
        end
        return origIsModuleEnabled(self, moduleName)
    end
end

if type(addon.SetModuleEnabled) == "function" then
    local origSetModuleEnabled = addon.SetModuleEnabled
    function addon:SetModuleEnabled(moduleName, enable)
        if moduleName and STRIPPED_MODULES[moduleName] then
            return false
        end
        return origSetModuleEnabled(self, moduleName, enable)
    end
end

-- Enforce stripped module defaults and hand unitframe/minimap positioning back to DRWOW Edit HUD.
local function applyMobileDefaults(profile)
    if type(profile) ~= "table" then return end
    if type(profile.modules) == "table" then
        for modName in pairs(STRIPPED_MODULES) do
            if type(profile.modules[modName]) == "table" then
                profile.modules[modName].enabled = false
            end
        end
        -- 一次性迁移：历史手机版曾将 worldmap 写入 SavedVariables 为 enabled=false，
        -- 恢复大地图模块后首次加载自动重新开启一次（之后用户在 /dui 手动关闭将被永久尊重）。
        if type(profile.modules.worldmap) == "table" and not profile._drwowWorldMapRestored then
            profile._drwowWorldMapRestored = true
            profile.modules.worldmap.enabled = true
        end
        -- 移动端禁用 O(N^2) 每帧姓名板推挤堆叠，改由 Rust 原生 vplates 60fps 平滑投影排布，消除副本掉帧
        if type(profile.modules.nameplates) == "table" then
            profile.modules.nameplates.retailStackingEnabled = false
        end
    end
    if type(profile.castbar) == "table" and type(profile.castbar.gcd) == "table" then
        profile.castbar.gcd.enabled = false
    end
    if type(profile.unitframe) == "table" then
        if type(profile.unitframe.player) == "table" then
            profile.unitframe.player.override = false
        end
        if type(profile.unitframe.target) == "table" then
            profile.unitframe.target.override = false
        end
    end
    if type(profile.map) == "table" then
        profile.map.override = false
    end
    -- 统一由 DRWOW 移动端唯一龙头插件抽屉接管小地图按钮，关闭 DragonUI 自带收集器防重复龙头与后台轮询
    if type(profile.minimap) == "table" then
        profile.minimap.collector_enabled = false
    end
end

if addon.defaults and addon.defaults.profile then
    applyMobileDefaults(addon.defaults.profile)
    -- 手机横屏小地图默认缩放到 0.78，确保完整显示顶部地名栏、日历、时钟与圆形金框且不压右侧齿轮键
    if type(addon.defaults.profile.minimap) == "table" then
        addon.defaults.profile.minimap.scale = 0.78
    end
    -- 手机端默认关闭小地图持续边框粒子/旋转动画，减少每帧 2D 重绘开销（仍可在 /dui 手动开启）
    if type(addon.defaults.profile.modules) == "table"
        and type(addon.defaults.profile.modules.MinimapDecorations) == "table" then
        addon.defaults.profile.modules.MinimapDecorations.enabled = false
    end
end

-- Safe stubs for stripped desktop subsystems (EditorMode / PositionPresets / UIScale / Refresh*).
addon.EditorMode = addon.EditorMode or {
    IsActive = function() return false end,
    Toggle = function()
        if addon.Print then
            addon:Print("DRWOW 手机版请使用「ESC -> 编辑 HUD」拖动框体位置。")
        end
    end,
    Enable = noop,
    Disable = noop,
    ShowGrid = noop,
    HideGrid = noop,
    ResetAllPositions = noop,
}

addon.PositionPresets = addon.PositionPresets or {
    Refresh = noop,
    IsAvailable = function() return false end,
    Export = function() return nil end,
    Import = function() return false end,
}

addon.UIScale = addon.UIScale or {
    Apply = noop,
    Sync = noop,
    GetScale = function()
        return (UIParent and UIParent.GetScale and UIParent:GetScale()) or 1.0
    end,
}

local STUB_REFRESH_FNS = {
    "RefreshMicromenu",
    "RefreshMicromenuButtons",
    "RefreshProfessionsMicroButton",
    "RefreshCollectionsMicroButton",
    "RefreshMainbars",
    "RefreshButtons",
    "RefreshActionBars",
    "RefreshChat",
    "RefreshGCD",
    "RefreshKeybinding",
    "RefreshKeyBinding",
    "RefreshPersonalResource",
    "RefreshSwingTimer",
    "RefreshBagsSkin",
    "RefreshBagster",
    "RefreshBagsSort",
    "RefreshCharacterPanel",
    "RefreshInspectFrame",
    "RefreshDressUpFrame",
    "RefreshMerchant",
    "RefreshLootSkin",
    "RefreshLootRoll",
    "RefreshQuestDialog",
    "RefreshAddonManager",
}
for _, fnName in ipairs(STUB_REFRESH_FNS) do
    if addon[fnName] == nil then
        addon[fnName] = noop
    end
end

-- Hook RefreshConfig once core.lua has finished loading (ADDON_LOADED), and re-enforce mobile
-- invariants after AceDB loads SavedVariables (PLAYER_LOGIN).
local refreshWrapped = false
local function ensureRefreshWrapped()
    if refreshWrapped then return end
    if type(addon.RefreshConfig) == "function" then
        refreshWrapped = true
        local origRefreshConfig = addon.RefreshConfig
        function addon:RefreshConfig(...)
            if self.db and self.db.profile then
                applyMobileDefaults(self.db.profile)
            end
            return origRefreshConfig(self, ...)
        end
    end
end

local function throttleLibTalentQuery()
    if not LibStub then return end
    local ltq = LibStub("LibTalentQuery-1.0", true)
    if type(ltq) ~= "table" or ltq._drwowThrottled then return end
    ltq._drwowThrottled = true
    local origCheck = ltq.CheckInspectQueue
    if type(origCheck) == "function" then
        local lastRun = 0
        function ltq:CheckInspectQueue(...)
            -- 战斗中暂停后台天赋观察队列，脱战间隔 >= 2.5s，消除副本组队连环观察导致的 1.3s 冻结
            if InCombatLockdown and InCombatLockdown() then
                return
            end
            local now = GetTime and GetTime() or 0
            if (now - lastRun) < 2.5 then
                return
            end
            lastRun = now
            return origCheck(self, ...)
        end
    end
end

local mobileInitFrame = CreateFrame("Frame")
mobileInitFrame:RegisterEvent("ADDON_LOADED")
mobileInitFrame:RegisterEvent("PLAYER_LOGIN")
mobileInitFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == "DragonUI" then
        ensureRefreshWrapped()
        if addon.db and addon.db.profile then
            applyMobileDefaults(addon.db.profile)
        end
    elseif event == "PLAYER_LOGIN" then
        ensureRefreshWrapped()
        if addon.db and addon.db.profile then
            applyMobileDefaults(addon.db.profile)
        end
        throttleLibTalentQuery()
        -- 关闭调试阶段开启的 taintLog，避免战斗中反复写磁盘
        if SetCVar then
            pcall(SetCVar, "taintLog", "0")
        end
    end
end)
