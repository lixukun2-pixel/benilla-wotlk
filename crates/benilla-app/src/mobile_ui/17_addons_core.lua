-- DRWOW Android 第三方插件纯手游化适配底座 · 17 核心底座、语义翻译、情境气泡与单指布局编辑
-- 原则：纯 Android 手机横屏端、全程零 Shift/Ctrl/Alt 虚拟按键、暴雪 3.3.5a 原版石铁暗红风格。

if ANILLA_ADDONS_CORE_BOOTED then return end
ANILLA_ADDONS_CORE_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local Core = {}
_G.AnillaAddons = Core

-- 内部静默修饰位（仅在 Rust AnillaWithModifiers 原子调用期间瞬时生效并立即清零，玩家全程不可见）
Core.MOD_NONE = 0
Core.MOD_SHIFT = 1
Core.MOD_CTRL = 4
Core.MOD_ALT = 16

--------------------------------------------------------------------------------
-- 1. 持久化偏好（benilla-config/mobile-addons.txt，零污染玩家 WTF/）
--------------------------------------------------------------------------------
Core.Prefs = {
  drawerView = "grid", -- "grid" | "list"
  drawerAngle = 205, -- 龙头收纳钮吸附在小地图边框上的角度（0..360，205° 位于 8 点钟左下圆环）
  autoCloseDrawer = true,
  combatExitLayout = true,
  longPressBubble = true,
  layoutSnap = true,
  -- CleanBot 专精手游指挥条偏好（默认值按用户定案：聊天框右上 / 常驻5核含召唤 / 单人半透明状态球）
  cbEnabled = true,
  cbUseMobile = true,
  cbDock = "chat", -- "chat" | "right" | "left" | "top" | "custom"
  cbScale = 1.0,
  cbCollapsed = false,
  cbCustomX = 0,
  cbCustomY = 0,
  cbSlots = "attack,pull,summon,movement,passive",
  placement = {}, -- [key] = "drawer" | "minimap" | "hidden"
  frames = {}, -- [frameName] = { x = number, y = number, scale = number }
}

function Core.MarkPrefsDirty()
  ANILLA_ADDON_PREFS_DIRTY = true
end

local function trimStr(s)
  if type(s) ~= "string" then return "" end
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

function _G.ANILLA_EXPORT_ADDON_PREFS()
  local p = Core.Prefs
  local lines = {
    "drawer_view=" .. (p.drawerView == "list" and "list" or "grid"),
    string.format("drawer_angle=%.1f", tonumber(p.drawerAngle) or 205),
    "auto_close_drawer=" .. (p.autoCloseDrawer and "1" or "0"),
    "combat_exit_layout=" .. (p.combatExitLayout and "1" or "0"),
    "long_press_bubble=" .. (p.longPressBubble and "1" or "0"),
    "layout_snap=" .. (p.layoutSnap and "1" or "0"),
    "cb_enabled=" .. (p.cbEnabled ~= false and "1" or "0"),
    "cb_use_mobile=" .. (p.cbUseMobile ~= false and "1" or "0"),
    "cb_dock=" .. tostring(p.cbDock or "chat"),
    string.format("cb_scale=%.2f", tonumber(p.cbScale) or 1.0),
    "cb_collapsed=" .. (p.cbCollapsed and "1" or "0"),
    string.format("cb_custom=%.1f,%.1f", tonumber(p.cbCustomX) or 0, tonumber(p.cbCustomY) or 0),
    "cb_slots=" .. tostring(p.cbSlots or "attack,pull,summon,movement,passive"),
  }
  local pkeys = {}
  for k in pairs(p.placement) do pkeys[#pkeys + 1] = k end
  table.sort(pkeys)
  for _, k in ipairs(pkeys) do
    local v = p.placement[k]
    if v == "drawer" or v == "minimap" or v == "hidden" then
      local safeK = string.gsub(tostring(k), "[\r\n=|]", "_")
      lines[#lines + 1] = "btn:" .. safeK .. "=" .. v
    end
  end
  local fkeys = {}
  for k in pairs(p.frames) do fkeys[#fkeys + 1] = k end
  table.sort(fkeys)
  for _, k in ipairs(fkeys) do
    local info = p.frames[k]
    if type(info) == "table" and info.x and info.y then
      local safeK = string.gsub(tostring(k), "[\r\n=|]", "_")
      local sc = tonumber(info.scale) or 1.0
      lines[#lines + 1] = string.format("frm:%s=%.1f,%.1f,%.2f", safeK, info.x, info.y, sc)
    end
  end
  return table.concat(lines, "\n") .. "\n"
end

function _G.ANILLA_SYNC_ADDON_PREFS(raw)
  if type(raw) ~= "string" or raw == "" then return end
  local p = Core.Prefs
  for line in string.gmatch(raw, "[^\r\n]+") do
    local k, v = string.match(line, "^([^=]+)=(.*)$")
    if k and v then
      k = trimStr(k)
      v = trimStr(v)
      if k == "drawer_view" then
        p.drawerView = (v == "list") and "list" or "grid"
      elseif k == "drawer_angle" then
        local ang = tonumber(v)
        if ang then
          ang = ang % 360
          if ang < 0 then ang = ang + 360 end
          p.drawerAngle = ang
        end
      elseif k == "auto_close_drawer" then
        p.autoCloseDrawer = (v ~= "0")
      elseif k == "combat_exit_layout" then
        p.combatExitLayout = (v ~= "0")
      elseif k == "long_press_bubble" then
        p.longPressBubble = (v ~= "0")
      elseif k == "layout_snap" then
        p.layoutSnap = (v ~= "0")
      elseif k == "cb_enabled" then
        p.cbEnabled = (v ~= "0")
      elseif k == "cb_use_mobile" then
        p.cbUseMobile = (v ~= "0")
      elseif k == "cb_dock" then
        if v == "chat" or v == "right" or v == "left" or v == "top" or v == "custom" then
          p.cbDock = v
        end
      elseif k == "cb_scale" then
        local sc = tonumber(v)
        if sc then
          if sc < 0.80 then sc = 0.80 elseif sc > 1.30 then sc = 1.30 end
          p.cbScale = sc
        end
      elseif k == "cb_collapsed" then
        p.cbCollapsed = (v == "1")
      elseif k == "cb_custom" then
        local xs, ys = string.match(v, "^([%-%.%d]+),([%-%.%d]+)$")
        local x, y = tonumber(xs), tonumber(ys)
        if x and y then p.cbCustomX, p.cbCustomY = x, y end
      elseif k == "cb_slots" then
        if v ~= "" then p.cbSlots = v end
      elseif string.sub(k, 1, 4) == "btn:" then
        local bkey = string.sub(k, 5)
        if bkey ~= "" and (v == "drawer" or v == "minimap" or v == "hidden") then
          p.placement[bkey] = v
        end
      elseif string.sub(k, 1, 4) == "frm:" then
        local fkey = string.sub(k, 5)
        local xs, ys, ss = string.match(v, "^([%-%.%d]+),([%-%.%d]+),([%-%.%d]+)$")
        local x, y, sc = tonumber(xs), tonumber(ys), tonumber(ss)
        if fkey ~= "" and x and y and sc then
          if sc < 0.60 then sc = 0.60 elseif sc > 1.60 then sc = 1.60 end
          p.frames[fkey] = { x = x, y = y, scale = sc }
        end
      end
    end
  end
  Core.ApplySavedFrameLayouts()
  if Core.RefreshDrawer then pcall(Core.RefreshDrawer) end
  if Core.RefreshHubPrefs then pcall(Core.RefreshHubPrefs) end
  if _G.AnillaCleanBot and _G.AnillaCleanBot.SyncFromPrefs then
    pcall(_G.AnillaCleanBot.SyncFromPrefs)
  end
end

--------------------------------------------------------------------------------
-- 2. 底层静默原子修饰键代发（玩家全程无感知，永不卡键）
--------------------------------------------------------------------------------
function Core.RunWithModifiers(mask, fn, ...)
  if type(fn) ~= "function" then return false end
  mask = tonumber(mask) or 0
  if mask ~= 0 and type(_G.AnillaWithModifiers) == "function" then
    return pcall(_G.AnillaWithModifiers, mask, fn, ...)
  end
  return pcall(fn, ...)
end

function Core.AtomicClick(target, button, modMask)
  if not target then return false end
  button = button or "LeftButton"
  modMask = tonumber(modMask) or 0
  return Core.RunWithModifiers(modMask, function()
    if type(target.Click) == "function" then
      target:Click(button)
      return
    end
    if type(target.GetScript) == "function" then
      local onClick = target:GetScript("OnClick")
      if type(onClick) == "function" then
        onClick(target, button, false)
        return
      end
      local onDown = target:GetScript("OnMouseDown")
      local onUp = target:GetScript("OnMouseUp")
      if type(onDown) == "function" then onDown(target, button) end
      if type(onUp) == "function" then onUp(target, button) end
    end
  end)
end

-- 安全执行聊天斜杠命令（供打开非标插件设置或触发测试条）
function Core.RunSlashCommand(cmd)
  if type(cmd) ~= "string" or cmd == "" then return false end
  local first, rest = string.match(cmd, "^(/%S+)%s*(.*)$")
  if not first then return false end
  local low = string.lower(first)
  if SlashCmdList then
    for key, handler in pairs(SlashCmdList) do
      if type(handler) == "function" then
        local idx = 1
        while true do
          local alias = _G["SLASH_" .. key .. idx]
          if not alias then break end
          if string.lower(alias) == low then
            pcall(handler, rest or "")
            return true
          end
          idx = idx + 1
        end
      end
    end
  end
  return false
end

--------------------------------------------------------------------------------
-- 3. 热门插件语义映射表 + 原生 Tooltip 中英文自动语义翻译器（零桌面术语）
--------------------------------------------------------------------------------
Core.Profiles = {}

function Core.RegisterProfile(key, profile)
  if type(key) ~= "string" or type(profile) ~= "table" then return end
  Core.Profiles[string.lower(key)] = profile
end

-- 常见 3.3.5a 主流插件语义定义（可在后续专项适配中覆盖扩充）
local BUILTIN_PROFILES = {
  grid2 = {
    displayName = "Grid2",
    subtitle = "团队治疗框体",
    frames = { "Grid2LayoutFrame" },
    openSettings = function()
      if _G.Grid2 and type(_G.Grid2.OnChatCommand) == "function" then
        pcall(_G.Grid2.OnChatCommand, _G.Grid2, "")
        return true
      end
      return Core.RunSlashCommand("/grid2")
    end,
    actions = {
      { label = "显示 / 隐藏团队框体", primary = true, button = "LeftButton", mod = 0 },
      { label = "打开 Grid2 设置", button = "RightButton", mod = 0 },
      { label = "切换团队布局", button = "LeftButton", mod = 1 },
      { label = "调整团队框体位置", layoutFrame = "Grid2LayoutFrame" },
    },
  },
  grid = {
    displayName = "Grid",
    subtitle = "团队框体",
    frames = { "GridLayoutFrame" },
    openSettings = function() return Core.RunSlashCommand("/grid") end,
    actions = {
      { label = "打开 Grid 设置", primary = true, button = "LeftButton", mod = 0 },
      { label = "快捷选项菜单", button = "RightButton", mod = 0 },
      { label = "调整团队框体位置", layoutFrame = "GridLayoutFrame" },
    },
  },
  dbm = {
    displayName = "DBM",
    subtitle = "首领技能警报",
    frames = { "DBT_Bar_Frame", "DBMMinimapButton" },
    openSettings = function()
      if _G.DBM and type(_G.DBM.LoadGUI) == "function" then
        pcall(_G.DBM.LoadGUI, _G.DBM)
        return true
      end
      return Core.RunSlashCommand("/dbm")
    end,
    showTest = function()
      if _G.DBM and type(_G.DBM.DemoMode) == "function" then
        pcall(_G.DBM.DemoMode, _G.DBM)
      else
        Core.RunSlashCommand("/dbm test")
      end
    end,
    actions = {
      { label = "打开首领模块设置", primary = true, button = "LeftButton", mod = 0 },
      { label = "测试首领计时条", custom = function()
        if _G.DBM and type(_G.DBM.DemoMode) == "function" then
          pcall(_G.DBM.DemoMode, _G.DBM)
        else
          Core.RunSlashCommand("/dbm test")
        end
      end },
      { label = "发起 5 秒开怪倒数", custom = function()
        if not Core.RunSlashCommand("/dbm pull 5") then
          UI.Toast("未检测到 DBM 倒数命令", 0.95, 0.78, 0.35)
        end
      end },
      { label = "调整计时条位置", layoutFrame = "DBT_Bar_Frame" },
    },
  },
  recount = {
    displayName = "Recount",
    subtitle = "战斗伤害统计",
    frames = { "Recount_MainWindow" },
    openSettings = function()
      if _G.Recount and type(_G.Recount.ShowConfig) == "function" then
        pcall(_G.Recount.ShowConfig, _G.Recount)
        return true
      end
      return Core.RunSlashCommand("/recount config")
    end,
    actions = {
      { label = "显示 / 隐藏统计窗", primary = true, button = "LeftButton", mod = 0 },
      { label = "切换统计模式", button = "RightButton", mod = 0 },
      { label = "重置本次战斗统计", custom = function()
        if _G.Recount and type(_G.Recount.ResetData) == "function" then
          pcall(_G.Recount.ResetData, _G.Recount)
          UI.Toast("Recount：已重置本次战斗统计", 1.0, 0.85, 0.2)
        else
          Core.RunSlashCommand("/recount reset")
        end
      end },
      { label = "调整统计窗位置", layoutFrame = "Recount_MainWindow" },
    },
  },
  skada = {
    displayName = "Skada",
    subtitle = "轻量战斗统计",
    frames = { "SkadaBarWindowSkada" },
    openSettings = function() return Core.RunSlashCommand("/skada config") end,
    actions = {
      { label = "显示 / 隐藏统计窗", primary = true, button = "LeftButton", mod = 0 },
      { label = "切换统计视图", button = "RightButton", mod = 0 },
      { label = "重置统计数据", custom = function()
        if _G.Skada and type(_G.Skada.Reset) == "function" then
          pcall(_G.Skada.Reset, _G.Skada)
          UI.Toast("Skada：已重置战斗数据", 1.0, 0.85, 0.2)
        else
          Core.RunSlashCommand("/skada reset")
        end
      end },
      { label = "调整统计窗位置", layoutFrame = "SkadaBarWindowSkada" },
    },
  },
  weakauras = {
    displayName = "WeakAuras",
    subtitle = "光环技能监控",
    frames = {},
    openSettings = function() return Core.RunSlashCommand("/wa") end,
    actions = {
      { label = "打开光环配置", primary = true, button = "LeftButton", mod = 0 },
      { label = "锁定 / 解锁预览", button = "RightButton", mod = 0 },
      { label = "暂停光环加载", button = "LeftButton", mod = 1 },
    },
  },
  atlasloot = {
    displayName = "AtlasLoot",
    subtitle = "副本掉落查询",
    frames = { "AtlasLootDefaultFrame" },
    openSettings = function() return Core.RunSlashCommand("/atlasloot options") end,
    actions = {
      { label = "打开副本掉落表", primary = true, button = "LeftButton", mod = 0 },
      { label = "打开掉落插件设置", button = "RightButton", mod = 0 },
      { label = "打开我的愿望单", button = "LeftButton", mod = 1 },
    },
  },
  atlas = {
    displayName = "Atlas",
    subtitle = "副本地图浏览",
    frames = { "AtlasFrame" },
    openSettings = function() return Core.RunSlashCommand("/atlas options") end,
    actions = {
      { label = "打开副本地图", primary = true, button = "LeftButton", mod = 0 },
      { label = "打开地图设置", button = "RightButton", mod = 0 },
    },
  },
  questie = {
    displayName = "Questie",
    subtitle = "任务点位指引",
    frames = {},
    openSettings = function() return Core.RunSlashCommand("/questie") end,
    actions = {
      { label = "打开任务指引设置", primary = true, button = "LeftButton", mod = 0 },
      { label = "开关地图任务标记", button = "RightButton", mod = 0 },
      { label = "显示 / 隐藏任务追踪", button = "LeftButton", mod = 1 },
    },
  },
  cleanbot = {
    displayName = "CleanBot",
    subtitle = "机器人指挥助手",
    frames = { "CleanBotFrame" },
    openSettings = function()
      if _G.CleanBotNS and type(_G.CleanBotNS.CleanBot_Toggle) == "function" then
        pcall(_G.CleanBotNS.CleanBot_Toggle)
        return true
      end
      return Core.RunSlashCommand("/cleanbot")
    end,
    actions = {
      { label = "打开 CleanBot 主面板", primary = true, custom = function()
        if _G.CleanBotNS and type(_G.CleanBotNS.CleanBot_Toggle) == "function" then
          pcall(_G.CleanBotNS.CleanBot_Toggle)
        else
          Core.RunSlashCommand("/cleanbot")
        end
      end },
      { label = "打开战备与一键成团", custom = function()
        if _G.AnillaCleanBot and _G.AnillaCleanBot.OpenReadiness then
          _G.AnillaCleanBot.OpenReadiness()
        end
      end },
      { label = "展开 / 折叠手游指挥条", custom = function()
        if _G.AnillaCleanBot and _G.AnillaCleanBot.ToggleCollapsed then
          _G.AnillaCleanBot.ToggleCollapsed()
        end
      end },
      { label = "切换指挥条停靠位置", custom = function()
        if _G.AnillaCleanBot and _G.AnillaCleanBot.CycleDock then
          _G.AnillaCleanBot.CycleDock()
        end
      end },
      { label = "显示 / 隐藏手游指挥条", custom = function()
        if _G.AnillaCleanBot and _G.AnillaCleanBot.ToggleEnabled then
          _G.AnillaCleanBot.ToggleEnabled()
        end
      end },
    },
  },
  omen = {
    displayName = "Omen",
    subtitle = "仇恨实时监视",
    frames = { "OmenAnchor" },
    openSettings = function() return Core.RunSlashCommand("/omen config") end,
    showTest = function() Core.RunSlashCommand("/omen test") end,
    actions = {
      { label = "显示 / 隐藏仇恨窗", primary = true, button = "LeftButton", mod = 0 },
      { label = "打开仇恨设置", button = "RightButton", mod = 0 },
      { label = "调整仇恨窗位置", layoutFrame = "OmenAnchor" },
    },
  },
  quartz = {
    displayName = "Quartz",
    subtitle = "模块化施法条",
    frames = { "Quartz3CastBarPlayer", "Quartz3CastBarTarget" },
    openSettings = function() return Core.RunSlashCommand("/quartz") end,
    actions = {
      { label = "打开施法条设置", primary = true, button = "LeftButton", mod = 0 },
      { label = "调整施法条位置", layoutFrame = "Quartz3CastBarPlayer" },
    },
  },
  dragonui = {
    displayName = "DragonUI",
    subtitle = "界面美化设置",
    frames = {},
    openSettings = function()
      if _G.DragonUI and type(_G.DragonUI.ToggleOptionsUI) == "function" then
        pcall(_G.DragonUI.ToggleOptionsUI, _G.DragonUI)
        return true
      end
      return Core.RunSlashCommand("/dui")
    end,
    actions = {
      { label = "打开 DragonUI 设置", primary = true, custom = function()
        if _G.DragonUI and type(_G.DragonUI.ToggleOptionsUI) == "function" then
          pcall(_G.DragonUI.ToggleOptionsUI, _G.DragonUI)
        else
          Core.RunSlashCommand("/dui")
        end
      end },
    },
  },
}

for k, prof in pairs(BUILTIN_PROFILES) do
  Core.Profiles[k] = prof
end

function Core.FindProfile(nameOrKey)
  if type(nameOrKey) ~= "string" or nameOrKey == "" then return nil end
  local low = string.lower(nameOrKey)
  low = string.gsub(low, "^libdbicon10_", "")
  low = string.gsub(low, "minimapbutton$", "")
  low = string.gsub(low, "minimapicon$", "")
  low = string.gsub(low, "minimap$", "")
  if Core.Profiles[low] then return Core.Profiles[low] end
  for k, prof in pairs(Core.Profiles) do
    if string.find(low, k, 1, true) then
      return prof
    end
  end
  return nil
end

-- 静默抓取原按钮 Tooltip 文本，只做后台解析，前端绝不直接显示 Shift/Ctrl/Alt
local function scrapeButtonTooltipLines(btn)
  local lines = {}
  if not btn then return lines end
  local gt = _G.GameTooltip
  if not gt then return lines end
  local prevAlpha = gt.GetAlpha and gt:GetAlpha() or 1
  local wasShown = gt.IsShown and gt:IsShown() or false
  if gt.SetAlpha then gt:SetAlpha(0) end
  pcall(function()
    if btn.GetScript then
      local onEnter = btn:GetScript("OnEnter")
      if type(onEnter) == "function" then
        onEnter(btn)
      end
    end
    local n = gt.NumLines and gt:NumLines() or 0
    for i = 1, math.min(n, 14) do
      local lf = _G["GameTooltipTextLeft" .. i]
      local rf = _G["GameTooltipTextRight" .. i]
      local lt = lf and lf:GetText() or nil
      local rt = rf and rf:GetText() or nil
      if lt and lt ~= "" then
        if rt and rt ~= "" then
          lines[#lines + 1] = lt .. "：" .. rt
        else
          lines[#lines + 1] = lt
        end
      end
    end
    if btn.GetScript then
      local onLeave = btn:GetScript("OnLeave")
      if type(onLeave) == "function" then
        onLeave(btn)
      end
    end
  end)
  if not wasShown and gt.Hide then gt:Hide() end
  if gt.SetAlpha then gt:SetAlpha(prevAlpha) end
  return lines
end

-- 清洗色码与键鼠词，提取干净可读的功能短语
local function stripColorCodes(s)
  if type(s) ~= "string" then return "" end
  s = string.gsub(s, "|c%x%x%x%x%x%x%x%x", "")
  s = string.gsub(s, "|r", "")
  s = string.gsub(s, "|T.-|t", "")
  return trimStr(s)
end

local function parseTooltipAction(rawLine)
  local line = stripColorCodes(rawLine)
  if line == "" then return nil end
  local low = string.lower(line)

  local mod = 0
  if string.find(low, "shift", 1, true) then mod = mod + Core.MOD_SHIFT end
  if string.find(low, "ctrl", 1, true) or string.find(low, "control", 1, true) then mod = mod + Core.MOD_CTRL end
  if string.find(low, "alt", 1, true) then mod = mod + Core.MOD_ALT end

  local isRight = string.find(low, "right", 1, true) or string.find(line, "右键", 1, true) or string.find(line, "右鍵", 1, true)
  local isLeft = string.find(low, "left", 1, true) or string.find(line, "左键", 1, true) or string.find(line, "左鍵", 1, true)
  local isDrag = string.find(low, "drag", 1, true) or string.find(line, "拖动", 1, true) or string.find(line, "拖曳", 1, true)
  if not isRight and not isLeft and mod == 0 then return nil end
  if isDrag and not isLeft and not isRight then return nil end

  -- 提取冒号/破折号/“to”后的真实语义描述
  local desc = string.match(line, "[：:]%s*(.+)$")
    or string.match(line, "%s+[%-–—]%s+(.+)$")
    or string.match(line, "%sto%s+(.+)$")
  if not desc then return nil end
  desc = trimStr(desc)
  -- 过滤残留键鼠词，保证按钮标签纯净
  desc = string.gsub(desc, "[Ss][Hh][Ii][Ff][Tt]%s*%+?%s*", "")
  desc = string.gsub(desc, "[Cc][Tt][Rr][Ll]%s*%+?%s*", "")
  desc = string.gsub(desc, "[Aa][Ll][Tt]%s*%+?%s*", "")
  desc = trimStr(desc)
  if desc == "" or #desc > 48 then return nil end

  return {
    label = desc,
    button = isRight and "RightButton" or "LeftButton",
    mod = mod,
    primary = (not isRight and mod == 0),
  }
end

-- 为任意小地图按钮构建纯中文语义功能列表（完全隐藏 Shift/Ctrl/Alt）
function Core.BuildButtonActions(entry)
  local prof = Core.FindProfile(entry.key or entry.name)
  if prof and prof.actions then
    local res = {}
    for _, a in ipairs(prof.actions) do
      res[#res + 1] = {
        label = a.label,
        primary = a.primary,
        run = function()
          if a.custom then
            pcall(a.custom, entry)
          elseif a.layoutFrame then
            Core.EnterLayoutMode(a.layoutFrame)
          else
            Core.AtomicClick(entry.button, a.button or "LeftButton", a.mod or 0)
          end
        end,
      }
    end
    return res, prof.subtitle or "快捷功能"
  end

  -- 动态解析原生 Tooltip 生成纯语义功能按钮
  local parsed = {}
  local seen = {}
  local lines = scrapeButtonTooltipLines(entry.button)
  for _, line in ipairs(lines) do
    local act = parseTooltipAction(line)
    if act then
      local sig = (act.button or "") .. ":" .. tostring(act.mod or 0)
      if not seen[sig] then
        seen[sig] = true
        parsed[#parsed + 1] = {
          label = act.label,
          primary = act.primary,
          run = function()
            Core.AtomicClick(entry.button, act.button, act.mod)
          end,
        }
      end
    end
  end

  if #parsed > 0 then
    return parsed, "快捷功能"
  end

  -- 通用兜底：语义友好、绝不暴露桌面修饰键术语
  return {
    {
      label = "打开主界面",
      primary = true,
      run = function() Core.AtomicClick(entry.button, "LeftButton", 0) end,
    },
    {
      label = "打开设置 / 菜单",
      run = function() Core.AtomicClick(entry.button, "RightButton", 0) end,
    },
    {
      label = "快捷功能 A",
      run = function() Core.AtomicClick(entry.button, "LeftButton", Core.MOD_SHIFT) end,
    },
    {
      label = "快捷功能 B",
      run = function() Core.AtomicClick(entry.button, "LeftButton", Core.MOD_ALT) end,
    },
  }, "快捷功能"
end

--------------------------------------------------------------------------------
-- 4. 原地情境操作气泡（AnillaAddonContextBubble，40px 大按钮，零全屏黑遮罩）
--------------------------------------------------------------------------------
local bubbleCatcher = nil
local bubbleFrame = nil

function Core.HideContextBubble()
  if bubbleFrame then bubbleFrame:Hide() end
  if bubbleCatcher then bubbleCatcher:Hide() end
end

local function ensureContextBubble()
  if bubbleFrame then return bubbleFrame end
  local catcher = CreateFrame("Button", "AnillaAddonBubbleCatcher", UIParent)
  catcher:SetAllPoints(UIParent)
  catcher:SetFrameStrata("FULLSCREEN_DIALOG")
  catcher:SetFrameLevel(50)
  catcher:EnableMouse(true)
  catcher:SetScript("OnClick", function() Core.HideContextBubble() end)
  catcher:Hide()
  bubbleCatcher = catcher

  local f = CreateFrame("Frame", "AnillaAddonContextBubble", UIParent)
  f:SetFrameStrata("FULLSCREEN_DIALOG")
  f:SetFrameLevel(60)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:SetBackdrop(UI.BACKDROP_WINDOW)
  f:SetBackdropColor(0.08, 0.072, 0.065, 0.97)
  f:SetBackdropBorderColor(0.78, 0.72, 0.62, 1)

  local title = f:CreateFontString(nil, "OVERLAY")
  UI.SetFont(title, 16, "")
  if title.SetShadowOffset then title:SetShadowOffset(1, -1) end
  if title.SetShadowColor then title:SetShadowColor(0, 0, 0, 0.95) end
  title:SetTextColor(1.0, 0.84, 0.0)
  title:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -12)
  title:SetPoint("TOPRIGHT", f, "TOPRIGHT", -42, -12)
  title:SetJustifyH("LEFT")
  f.title = title

  local close = CreateFrame("Button", nil, f)
  close:SetSize(30, 30)
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -8)
  close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
  close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
  close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
  close:SetScript("OnClick", function() Core.HideContextBubble() end)

  local div = f:CreateTexture(nil, "ARTWORK")
  div:SetHeight(1)
  div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -38)
  div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -38)
  div:SetTexture("Interface\\Buttons\\WHITE8X8")
  div:SetVertexColor(0.45, 0.40, 0.34, 0.9)

  f.buttons = {}
  f:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, "AnillaAddonContextBubble") end
  bubbleFrame = f
  return f
end

function Core.ShowContextBubble(title, anchor, items)
  if type(items) ~= "table" or #items == 0 then return end
  local f = ensureContextBubble()
  f.title:SetText(title or "快捷操作")
  local bw = 236
  local btnH = 40
  local gap = 6
  local y = -46

  for i, item in ipairs(items) do
    local b = f.buttons[i]
    if not b then
      b = UI.CreateButton(f, "", bw, btnH, nil, { fontSize = 14 })
      f.buttons[i] = b
    end
    b:SetSize(bw, btnH)
    b:ClearAllPoints()
    b:SetPoint("TOP", f, "TOP", 0, y)
    b:SetText(item.label or "")
    local ntex = b:GetNormalTexture()
    if ntex and ntex.SetVertexColor then
      if item.danger then
        ntex:SetVertexColor(0.85, 0.25, 0.25)
      elseif item.primary then
        ntex:SetVertexColor(1.0, 1.0, 1.0)
      else
        ntex:SetVertexColor(0.68, 0.65, 0.62)
      end
    end
    b:SetScript("OnClick", function()
      Core.HideContextBubble()
      if type(item.run) == "function" then
        pcall(item.run)
      end
    end)
    b:Show()
    y = y - (btnH + gap)
  end
  for i = #items + 1, #f.buttons do
    f.buttons[i]:Hide()
  end

  local totalH = 46 + #items * (btnH + gap) + 8
  f:SetSize(bw + 24, totalH)
  f:ClearAllPoints()

  local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
  local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
  local cx, cy = uiW * 0.5, uiH * 0.5
  if anchor and type(anchor.GetCenter) == "function" then
    local ax, ay = anchor:GetCenter()
    if ax and ay then cx, cy = ax, ay end
  elseif type(GetCursorPosition) == "function" then
    local px, py = GetCursorPosition()
    local sc = (UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
    if px and py and sc > 0 then cx, cy = px / sc, py / sc end
  end

  local placeLeft = (cx > uiW * 0.55)
  local x = placeLeft and (cx - (bw + 24) - 18) or (cx + 18)
  local topY = cy + totalH * 0.45
  if x < 44 then x = 44 end
  if x + bw + 24 > uiW - 44 then x = uiW - 44 - (bw + 24) end
  if topY > uiH - 32 then topY = uiH - 32 end
  if topY - totalH < 32 then topY = 32 + totalH end

  f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, topY)
  bubbleCatcher:Show()
  f:Show()
end

--------------------------------------------------------------------------------
-- 5. 全屏单指「调整插件位置」布局编辑模式（AnillaAddonLayoutMode，零组合键）
--------------------------------------------------------------------------------
local layoutOverlay = nil
local layoutActive = false
local layoutHandles = {}
local layoutTargets = {} -- { name, label, frame, origX, origY, origScale }
local layoutSelectedIdx = 1
local layoutToolbar = nil

-- 严禁被第三方插件布局扫描误抓的暴雪原生 / DRWOW 核心顶层框体前缀
local STOCK_FRAME_PREFIXES = {
  "Anilla", "UIParent", "WorldFrame", "Minimap", "PlayerFrame", "TargetFrame",
  "PartyMemberFrame", "BuffFrame", "TempEnchant", "DebuffButton", "CastingBarFrame",
  "ChatFrame", "GeneralDockManager", "MainMenuBar", "MultiBar", "ShapeshiftBar",
  "PetActionBar", "BonusActionBar", "VehicleMenuBar", "GameTooltip", "ShoppingTooltip",
  "ItemRefTooltip", "DropDownList", "StaticPopup", "GameMenuFrame", "OptionsFrame",
  "InterfaceOptionsFrame", "VideoOptionsFrame", "AudioOptionsFrame", "WorldMapFrame",
  "CharacterFrame", "SpellBookFrame", "PlayerTalentFrame", "QuestLogFrame",
  "MerchantFrame", "BankFrame", "GuildBankFrame", "AuctionFrame", "MailFrame",
  "FriendsFrame", "LFDParentFrame", "PVPParentFrame", "WatchFrame", "ContainerFrame",
  "LootFrame", "GroupLootFrame", "GossipFrame", "QuestFrame", "InspectFrame",
  "DressUpFrame", "TradeSkillFrame", "ClassTrainerFrame", "MacroFrame", "ColorPickerFrame",
  "StackSplitFrame", "UIErrorsFrame", "ZoneTextFrame", "SubZoneTextFrame", "MirrorTimer",
  "DurabilityFrame", "QuestTimerFrame", "TicketStatusFrame", "BattlefieldMinimap",
  "DragonUI_PartyFrames", "DragonUI_PlayerCastbar", "DragonUI_Buff", "DragonUI_Debuffs",
  "DragonUIObjectiveTracker", "DragonUIWorldMapBorder",
}

local KNOWN_ADDON_FRAMES = {
  { name = "Grid2LayoutFrame", label = "Grid2 团队框体" },
  { name = "GridLayoutFrame", label = "Grid 团队框体" },
  { name = "Recount_MainWindow", label = "Recount 伤害统计" },
  { name = "SkadaBarWindowSkada", label = "Skada 战斗统计" },
  { name = "OmenAnchor", label = "Omen 仇恨监视" },
  { name = "DBT_Bar_Frame", label = "DBM 首领计时条" },
  { name = "Quartz3CastBarPlayer", label = "Quartz 玩家施法条" },
  { name = "Quartz3CastBarTarget", label = "Quartz 目标施法条" },
  { name = "DetailsBaseFrame1", label = "Details 伤害统计" },
  { name = "TellMeWhen_Group1", label = "TellMeWhen 监控组" },
}

local function isStockOrInternalName(name)
  if type(name) ~= "string" or name == "" then return true end
  for _, pre in ipairs(STOCK_FRAME_PREFIXES) do
    if string.sub(name, 1, #pre) == pre then
      return true
    end
  end
  return false
end

local function clampFrameTopLeft(f, left, topFromTop)
  local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
  local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
  local sc = (f.GetScale and f:GetScale()) or 1.0
  if sc < 0.1 then sc = 1.0 end
  local fw = ((f.GetWidth and f:GetWidth()) or 120) * sc
  local fh = ((f.GetHeight and f:GetHeight()) or 60) * sc
  local maxX = math.max(44, uiW - 44 - math.min(fw, uiW * 0.5))
  local maxY = math.max(40, uiH - 32 - math.min(fh, uiH * 0.5))
  left = math.max(36, math.min(maxX, left))
  topFromTop = math.max(30, math.min(maxY, topFromTop))
  return left, topFromTop
end

function Core.ApplyFrameGeometry(frame, x, y, scale)
  if not frame then return end
  pcall(function()
    local sc = tonumber(scale) or 1.0
    if sc < 0.60 then sc = 0.60 elseif sc > 1.60 then sc = 1.60 end
    if frame.SetMovable then frame:SetMovable(true) end
    if frame.SetUserPlaced then frame:SetUserPlaced(true) end
    if frame.SetScale then frame:SetScale(sc) end
    local cx, cy = clampFrameTopLeft(frame, x, y)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", cx / sc, -cy / sc)
  end)
end

function Core.ApplySavedFrameLayouts()
  if InCombatLockdown and InCombatLockdown() then return end
  for fname, info in pairs(Core.Prefs.frames) do
    local f = _G[fname]
    if f and type(info) == "table" and info.x and info.y then
      Core.ApplyFrameGeometry(f, info.x, info.y, info.scale or 1.0)
    end
  end
end

local function discoverAddonLayoutTargets()
  local found = {}
  local seen = {}
  local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
  local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768

  local function tryAdd(frame, label)
    if not frame or seen[frame] then return end
    if not frame.IsShown or not frame:IsShown() then return end
    local name = frame.GetName and frame:GetName() or nil
    if not name or name == "" then return end
    local w = frame.GetWidth and frame:GetWidth() or 0
    local h = frame.GetHeight and frame:GetHeight() or 0
    if w < 24 or h < 16 or w > uiW * 0.85 or h > uiH * 0.85 then return end
    seen[frame] = true
    local sc = (frame.GetScale and frame:GetScale()) or 1.0
    if sc < 0.1 then sc = 1.0 end
    local left = frame.GetLeft and frame:GetLeft()
    local top = frame.GetTop and frame:GetTop()
    local xUi = left and (left * sc) or (uiW * 0.35)
    local yUi = top and (uiH - top * sc) or (uiH * 0.25)
    found[#found + 1] = {
      name = name,
      label = label or name,
      frame = frame,
      x = xUi,
      y = yUi,
      scale = sc,
      origX = xUi,
      origY = yUi,
      origScale = sc,
    }
  end

  -- 1. 优先收录已知主流插件框体
  for _, known in ipairs(KNOWN_ADDON_FRAMES) do
    local f = _G[known.name]
    if f then tryAdd(f, known.label) end
  end

  -- 2. 自动发现 UIParent 下其他可见、可移动的第三方插件顶层框体
  if UIParent and UIParent.GetChildren then
    local children = { UIParent:GetChildren() }
    for _, child in ipairs(children) do
      if child and not seen[child] and child.GetName then
        local cname = child:GetName()
        if cname and not isStockOrInternalName(cname) then
          local movable = child.IsMovable and child:IsMovable()
          if movable then
            tryAdd(child, cname)
          end
        end
      end
    end
  end

  return found
end

local function refreshLayoutToolbarAndHandles()
  if not layoutOverlay or not layoutActive then return end
  local cur = layoutTargets[layoutSelectedIdx]
  if layoutToolbar then
    if cur then
      local pct = math.floor((cur.scale or 1.0) * 100 + 0.5)
      layoutToolbar.selText:SetText(string.format("%s (%d%%)", cur.label, pct))
    else
      layoutToolbar.selText:SetText("当前无可见插件框体（可点「显示测试条」）")
    end
    layoutToolbar.snapBtn:SetText(Core.Prefs.layoutSnap and "吸附：开" or "吸附：关")
  end

  for idx, target in ipairs(layoutTargets) do
    local h = layoutHandles[idx]
    if h then
      local f = target.frame
      local sc = target.scale or 1.0
      local fw = math.max(96, ((f.GetWidth and f:GetWidth()) or 140) * sc)
      local fh = math.max(44, ((f.GetHeight and f:GetHeight()) or 56) * sc)
      h:SetSize(fw, fh)
      if not h._dragging then
        h:ClearAllPoints()
        h:SetPoint("TOPLEFT", UIParent, "TOPLEFT", target.x, -target.y)
      end
      local isSel = (idx == layoutSelectedIdx)
      if isSel then
        h:SetBackdropColor(0.32, 0.22, 0.05, 0.52)
        h:SetBackdropBorderColor(1.0, 0.85, 0.15, 1.0)
      else
        h:SetBackdropColor(0.10, 0.10, 0.14, 0.42)
        h:SetBackdropBorderColor(0.76, 0.68, 0.48, 0.92)
      end
      h.label:SetText(string.format("%s (%d%%)", target.label, math.floor(sc * 100 + 0.5)))
      h:Show()
    end
  end
  for i = #layoutTargets + 1, #layoutHandles do
    layoutHandles[i]:Hide()
  end
end

local function ensureLayoutOverlay()
  if layoutOverlay then return layoutOverlay end
  local ov = CreateFrame("Frame", "AnillaAddonLayoutOverlay", UIParent)
  ov:SetAllPoints(UIParent)
  ov:SetFrameStrata("FULLSCREEN_DIALOG")
  ov:SetFrameLevel(30)
  ov:EnableMouse(true)

  local bg = ov:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(ov)
  bg:SetTexture("Interface\\Buttons\\WHITE8X8")
  bg:SetVertexColor(0.03, 0.05, 0.09, 0.36)

  -- 顶部手游编辑工具条（避开顶部性能条）
  local bar = CreateFrame("Frame", "AnillaAddonLayoutToolbar", ov)
  bar:SetSize(780, 50)
  bar:SetPoint("TOP", ov, "TOP", 0, -34)
  bar:SetFrameLevel(ov:GetFrameLevel() + 25)
  bar:SetBackdrop(UI.BACKDROP_WINDOW)
  bar:SetBackdropColor(0.09, 0.08, 0.075, 0.97)
  bar:SetBackdropBorderColor(0.84, 0.75, 0.54, 1)

  local selText = bar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(selText, 15, "")
  if selText.SetShadowOffset then selText:SetShadowOffset(1, -1) end
  if selText.SetShadowColor then selText:SetShadowColor(0, 0, 0, 0.95) end
  selText:SetTextColor(1.0, 0.85, 0.15)
  selText:SetPoint("LEFT", bar, "LEFT", 14, 0)
  selText:SetWidth(220)
  selText:SetJustifyH("LEFT")
  bar.selText = selText

  local snapBtn = UI.CreateButton(bar, "吸附：开", 94, 34, function()
    Core.Prefs.layoutSnap = not Core.Prefs.layoutSnap
    Core.MarkPrefsDirty()
    refreshLayoutToolbarAndHandles()
  end, { fontSize = 13 })
  snapBtn:SetPoint("LEFT", selText, "RIGHT", 8, 0)
  bar.snapBtn = snapBtn

  local minusBtn = UI.CreateButton(bar, "-", 40, 34, function()
    local cur = layoutTargets[layoutSelectedIdx]
    if not cur then return end
    cur.scale = math.max(0.60, math.floor((cur.scale - 0.05) * 20 + 0.5) / 20)
    Core.ApplyFrameGeometry(cur.frame, cur.x, cur.y, cur.scale)
    refreshLayoutToolbarAndHandles()
  end, { fontSize = 16 })
  minusBtn:SetPoint("LEFT", snapBtn, "RIGHT", 6, 0)

  local plusBtn = UI.CreateButton(bar, "+", 40, 34, function()
    local cur = layoutTargets[layoutSelectedIdx]
    if not cur then return end
    cur.scale = math.min(1.60, math.floor((cur.scale + 0.05) * 20 + 0.5) / 20)
    Core.ApplyFrameGeometry(cur.frame, cur.x, cur.y, cur.scale)
    refreshLayoutToolbarAndHandles()
  end, { fontSize = 16 })
  plusBtn:SetPoint("LEFT", minusBtn, "RIGHT", 4, 0)

  local testBtn = UI.CreateButton(bar, "显示测试条", 104, 34, function()
    for _, prof in pairs(Core.Profiles) do
      if type(prof.showTest) == "function" then
        pcall(prof.showTest)
      end
    end
    layoutTargets = discoverAddonLayoutTargets()
    if layoutSelectedIdx > #layoutTargets then layoutSelectedIdx = 1 end
    refreshLayoutToolbarAndHandles()
    UI.Toast("已触发插件测试预览并重新扫描框体", 1.0, 0.85, 0.2)
  end, { fontSize = 13 })
  testBtn:SetPoint("LEFT", plusBtn, "RIGHT", 8, 0)

  local resetBtn = UI.CreateButton(bar, "重置此项", 88, 34, function()
    local cur = layoutTargets[layoutSelectedIdx]
    if not cur then return end
    cur.x = cur.origX
    cur.y = cur.origY
    cur.scale = cur.origScale
    Core.Prefs.frames[cur.name] = nil
    Core.MarkPrefsDirty()
    Core.ApplyFrameGeometry(cur.frame, cur.x, cur.y, cur.scale)
    refreshLayoutToolbarAndHandles()
    UI.Toast("已重置 " .. cur.label .. " 位置", 0.95, 0.86, 0.55)
  end, { fontSize = 13 })
  resetBtn:SetPoint("LEFT", testBtn, "RIGHT", 6, 0)

  local saveBtn = UI.CreateButton(bar, "保存锁定", 100, 34, function()
    Core.ExitLayoutMode(true)
  end, { fontSize = 14 })
  saveBtn:SetPoint("RIGHT", bar, "RIGHT", -12, 0)

  local hint = ov:CreateFontString(nil, "OVERLAY")
  UI.SetFont(hint, 14, "")
  if hint.SetShadowOffset then hint:SetShadowOffset(1, -1) end
  if hint.SetShadowColor then hint:SetShadowColor(0, 0, 0, 0.95) end
  hint:SetPoint("TOP", bar, "BOTTOM", 0, -6)
  hint:SetTextColor(0.92, 0.88, 0.78)
  hint:SetText("单指直接拖动金色框体即可移动插件位置 · 点选后可用 - / + 调节大小")

  layoutToolbar = bar
  ov:Hide()

  -- 纳入全局大面板互斥与战斗 HUD 自动退让（关闭全屏暗遮罩点击关闭，由保存按钮显式退出）
  UI.RegisterModal(ov, {
    exclusive = true,
    combatClose = false,
    useBackdrop = false,
    closeOnBackdrop = false,
    onClose = function() Core.ExitLayoutMode(true) end,
  })

  layoutOverlay = ov
  return ov
end

local function ensureLayoutHandle(idx)
  if layoutHandles[idx] then return layoutHandles[idx] end
  -- 命名以 AnillaAddonDrag 开头：触发引擎 pointer.rs 的 direct_drag=true，60fps 单指零延迟跟手拖放！
  local h = CreateFrame("Button", "AnillaAddonDrag" .. idx, layoutOverlay)
  h:SetFrameStrata("FULLSCREEN_DIALOG")
  h:SetFrameLevel(layoutOverlay:GetFrameLevel() + 10)
  h:SetMovable(true)
  h:SetClampedToScreen(true)
  h:EnableMouse(true)
  h:RegisterForDrag("LeftButton")
  h:SetBackdrop(UI.BACKDROP_INSET)

  local lbl = h:CreateFontString(nil, "OVERLAY")
  UI.SetFont(lbl, 15, "")
  if lbl.SetShadowOffset then lbl:SetShadowOffset(1, -1) end
  if lbl.SetShadowColor then lbl:SetShadowColor(0, 0, 0, 0.95) end
  lbl:SetPoint("CENTER", h, "CENTER", 0, 0)
  lbl:SetTextColor(1.0, 0.94, 0.75)
  h.label = lbl

  h:SetScript("OnMouseDown", function()
    layoutSelectedIdx = idx
    refreshLayoutToolbarAndHandles()
  end)
  h:SetScript("OnDragStart", function(self)
    layoutSelectedIdx = idx
    self._dragging = true
    pcall(self.StartMoving, self)
    refreshLayoutToolbarAndHandles()
  end)
  local function finishDrag(self)
    if not self._dragging then return end
    self._dragging = false
    pcall(self.StopMovingOrSizing, self)
    local target = layoutTargets[idx]
    if not target then return end
    local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
    local left = self.GetLeft and self:GetLeft()
    local top = self.GetTop and self:GetTop()
    if left and top then
      local nx = left
      local ny = uiH - top
      if Core.Prefs.layoutSnap then
        nx = math.floor(nx / 16 + 0.5) * 16
        ny = math.floor(ny / 16 + 0.5) * 16
      end
      nx, ny = clampFrameTopLeft(target.frame, nx, ny)
      target.x = nx
      target.y = ny
      Core.ApplyFrameGeometry(target.frame, nx, ny, target.scale)
    end
    refreshLayoutToolbarAndHandles()
  end
  h:SetScript("OnDragStop", finishDrag)
  h:HookScript("OnMouseUp", finishDrag)

  layoutHandles[idx] = h
  return h
end

function Core.IsLayoutMode()
  return layoutActive
end

function Core.EnterLayoutMode(focusFrameName)
  if InCombatLockdown and InCombatLockdown() then
    UI.Toast("战斗中无法调整插件位置，请脱战后操作", 1.0, 0.35, 0.25)
    return
  end
  Core.HideContextBubble()
  if Core.CloseDrawer then pcall(Core.CloseDrawer) end

  local ov = ensureLayoutOverlay()
  layoutTargets = discoverAddonLayoutTargets()
  layoutSelectedIdx = 1
  if focusFrameName and focusFrameName ~= "" then
    for i, t in ipairs(layoutTargets) do
      if t.name == focusFrameName then
        layoutSelectedIdx = i
        break
      end
    end
  end
  for i = 1, #layoutTargets do
    ensureLayoutHandle(i)
  end

  layoutActive = true
  ov:Show()
  refreshLayoutToolbarAndHandles()
  if #layoutTargets == 0 then
    UI.Toast("当前屏幕暂无可见插件框体，可点顶部「显示测试条」预览", 1.0, 0.85, 0.25)
  else
    UI.Toast("单指直接拖动金色框体调整位置，完成后点「保存锁定」", 1.0, 0.85, 0.2)
  end
end

function Core.ExitLayoutMode(save)
  if not layoutActive then return end
  layoutActive = false
  if save then
    for _, t in ipairs(layoutTargets) do
      Core.Prefs.frames[t.name] = {
        x = math.floor(t.x + 0.5),
        y = math.floor(t.y + 0.5),
        scale = math.floor((t.scale or 1.0) * 100 + 0.5) / 100,
      }
    end
    Core.MarkPrefsDirty()
    UI.Toast("插件位置与缩放已保存并锁定", 0.35, 0.95, 0.45)
  end
  for _, h in ipairs(layoutHandles) do
    h:Hide()
  end
  if layoutOverlay then layoutOverlay:Hide() end
end

-- 进战自动保存退出布局编辑 + 登录延迟重放用户已保存的插件坐标
local coreEvents = CreateFrame("Frame")
coreEvents:RegisterEvent("PLAYER_REGEN_DISABLED")
coreEvents:RegisterEvent("PLAYER_ENTERING_WORLD")
local replayElapsed = 0
local replayStage = 0

coreEvents:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_REGEN_DISABLED" then
    Core.HideContextBubble()
    if layoutActive and Core.Prefs.combatExitLayout then
      Core.ExitLayoutMode(true)
    end
  elseif event == "PLAYER_ENTERING_WORLD" then
    replayElapsed = 0
    replayStage = 0
    coreEvents:SetScript("OnUpdate", function(self, dt)
      replayElapsed = replayElapsed + (dt or 0)
      if replayStage == 0 and replayElapsed >= 1.2 then
        replayStage = 1
        Core.ApplySavedFrameLayouts()
      elseif replayStage == 1 and replayElapsed >= 3.8 then
        replayStage = 2
        Core.ApplySavedFrameLayouts()
        self:SetScript("OnUpdate", nil)
      end
    end)
  end
end)
