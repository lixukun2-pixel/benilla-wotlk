-- DRWOW Android 第三方插件纯手游化适配底座 · 18 小地图插件按钮收纳抽屉与纯中文语义功能卡
-- 规则：双通道自动收集（LibDBIcon-1.0 + Minimap 独立圆钮）、白名单保护暴雪与 DragonUI 原生件、
--       轻浮层无全屏暗遮罩、全程零 Shift/Ctrl/Alt 文案。

if ANILLA_ADDONS_DRAWER_BOOTED then return end
ANILLA_ADDONS_DRAWER_BOOTED = true

local UI = _G.AnillaUI
local Core = _G.AnillaAddons
if not UI or not Core then return end

--------------------------------------------------------------------------------
-- 1. 暴雪原生与 DragonUI 核心小地图组件白名单（严禁误收）
--------------------------------------------------------------------------------
local IGNORE_EXACT = {
  Minimap = true,
  MinimapBackdrop = true,
  MinimapBorder = true,
  MinimapBorderTop = true,
  MinimapCompassTexture = true,
  MinimapNorthTag = true,
  MinimapZoneTextButton = true,
  MinimapToggleButton = true,
  MinimapZoomIn = true,
  MinimapZoomOut = true,
  MiniMapWorldMapButton = true,
  MiniMapTracking = true,
  MiniMapTrackingButton = true,
  MiniMapMailFrame = true,
  MiniMapBattlefieldFrame = true,
  MiniMapLFGFrame = true,
  MiniMapVoiceChatFrame = true,
  MiniMapRecordingButton = true,
  MiniMapInstanceDifficulty = true,
  GuildInstanceDifficulty = true,
  GameTimeFrame = true,
  TimeManagerClockButton = true,
  FeedbackUIButton = true,
  HelpOpenTicketButton = true,
  MiniMapPing = true,
  MinimapCluster = true,
}

local IGNORE_PREFIXES = {
  "Anilla",
  "DragonUI",
  "Minimap",
  "MiniMap",
  "TimeManager",
  "GameTime",
}

local function shouldIgnoreMinimapChild(frame)
  if not frame then return true end
  if not frame.IsObjectType or not frame:IsObjectType("Button") then
    return true
  end
  local name = frame.GetName and frame:GetName() or nil
  if not name or name == "" then return true end
  if IGNORE_EXACT[name] then return true end
  -- LibDBIcon10_* 始终属于第三方插件圆钮（含 LibDBIcon10_DragonUI 若用户手动启用），放行收录
  if string.sub(name, 1, 12) == "LibDBIcon10_" then
    return false
  end
  for _, pre in ipairs(IGNORE_PREFIXES) do
    if string.sub(name, 1, #pre) == pre then
      return true
    end
  end
  local w = frame.GetWidth and frame:GetWidth() or 0
  local h = frame.GetHeight and frame:GetHeight() or 0
  if w > 64 or h > 64 or (w > 0 and w < 12) or (h > 0 and h < 12) then
    return true
  end
  return false
end

local function cleanDisplayName(rawKey)
  local s = tostring(rawKey or "插件")
  s = string.gsub(s, "^LibDBIcon10_", "")
  s = string.gsub(s, "MinimapButton$", "")
  s = string.gsub(s, "MinimapIcon$", "")
  s = string.gsub(s, "_Minimap$", "")
  s = string.gsub(s, "Minimap$", "")
  if s == "" then s = tostring(rawKey or "插件") end
  return s
end

local function isBorderOrMaskTexture(tex)
  if type(tex) ~= "string" or tex == "" then return true end
  local low = string.lower(tex)
  if string.find(low, "trackingborder", 1, true)
    or string.find(low, "minimap%-background", 1)
    or string.find(low, "highlight", 1, true)
    or string.find(low, "hilight", 1, true)
    or string.find(low, "ui%-minimap%-zoom", 1)
  then
    return true
  end
  return false
end

local function resolveButtonIcon(btn, ldbData)
  if type(ldbData) == "table" and type(ldbData.icon) == "string" and ldbData.icon ~= "" then
    return ldbData.icon
  end
  if not btn then return "Interface\\Icons\\INV_Misc_Gear_01" end
  if btn.icon and btn.icon.GetTexture then
    local t = btn.icon:GetTexture()
    if t and not isBorderOrMaskTexture(t) then return t end
  end
  local name = btn.GetName and btn:GetName() or nil
  if name then
    for _, suf in ipairs({ "Icon", "Texture", "_Icon" }) do
      local reg = _G[name .. suf]
      if reg and reg.GetTexture then
        local t = reg:GetTexture()
        if t and not isBorderOrMaskTexture(t) then return t end
      end
    end
  end
  if btn.GetNormalTexture then
    local nt = btn:GetNormalTexture()
    if nt and nt.GetTexture then
      local t = nt:GetTexture()
      if t and not isBorderOrMaskTexture(t) then return t end
    end
  end
  if btn.GetRegions then
    local regs = { btn:GetRegions() }
    for _, r in ipairs(regs) do
      if r and r.GetObjectType and r:GetObjectType() == "Texture" and r.GetTexture then
        local t = r:GetTexture()
        if t and not isBorderOrMaskTexture(t) then return t end
      end
    end
  end
  return "Interface\\Icons\\INV_Misc_Gear_01"
end

--------------------------------------------------------------------------------
-- 2. 已收集按钮登记表与收纳/移出状态同步
--------------------------------------------------------------------------------
local collected = {} -- list of { key, name, button, ldbData }
local collectedByKey = {}
local collectedByBtn = {}
local ldbHooked = false

local function getPlacement(key)
  local p = Core.Prefs.placement[key]
  if p == "minimap" or p == "hidden" or p == "drawer" then
    return p
  end
  return "drawer"
end

local function applyButtonPlacement(entry)
  local btn = entry.button
  if not btn then return end
  local place = getPlacement(entry.key)
  if place == "drawer" or place == "hidden" then
    entry._suppressed = true
    pcall(function()
      if btn.SetAlpha then btn:SetAlpha(0) end
      if btn.EnableMouse then btn:EnableMouse(false) end
      if btn.Hide then btn:Hide() end
    end)
  else
    entry._suppressed = false
    pcall(function()
      if btn.SetAlpha then btn:SetAlpha(1) end
      if btn.EnableMouse then btn:EnableMouse(true) end
      if btn.Show then btn:Show() end
    end)
  end
end

local function registerMinimapButton(key, btn, ldbData)
  if not btn or collectedByBtn[btn] then return false end
  key = tostring(key or (btn.GetName and btn:GetName()) or "")
  if key == "" then return false end
  if collectedByKey[key] then return false end

  local entry = {
    key = key,
    name = cleanDisplayName(key),
    button = btn,
    ldbData = ldbData,
    _suppressed = false,
  }
  collectedByBtn[btn] = entry
  collectedByKey[key] = entry
  collected[#collected + 1] = entry
  table.sort(collected, function(a, b)
    return string.lower(a.name) < string.lower(b.name)
  end)

  -- 若插件自身尝试重新 Show 已收纳/隐藏的圆钮，立即压回，杜绝小地图反弹重叠
  if btn.HookScript and not btn.__anillaDrawerHook then
    btn.__anillaDrawerHook = true
    btn:HookScript("OnShow", function(self)
      local e = collectedByBtn[self]
      if e and e._suppressed then
        pcall(self.Hide, self)
      end
    end)
  end

  applyButtonPlacement(entry)
  return true
end

function Core.GetCollectedButtons()
  return collected
end

function Core.GetButtonPlacement(key)
  return getPlacement(key)
end

function Core.SetButtonPlacement(key, place)
  if not key or (place ~= "drawer" and place ~= "minimap" and place ~= "hidden") then return end
  Core.Prefs.placement[key] = place
  Core.MarkPrefsDirty()
  local entry = collectedByKey[key]
  if entry then
    applyButtonPlacement(entry)
  end
  if Core.RefreshDrawer then Core.RefreshDrawer() end
  if Core.RefreshHubPrefs then Core.RefreshHubPrefs() end
end

local function scanMinimapButtons()
  local added = false

  -- 通道 1：LibDBIcon-1.0（覆盖 Grid2、WeakAuras、Recount、Skada、Quartz、Postal 等绝大多数 Ace3 插件）
  if _G.LibStub then
    local ok, ldbIcon = pcall(_G.LibStub, "LibDBIcon-1.0", true)
    if ok and type(ldbIcon) == "table" then
      if type(ldbIcon.objects) == "table" then
        for name, btn in pairs(ldbIcon.objects) do
          local dataObj = btn and btn.dataObject or nil
          if registerMinimapButton(name, btn, dataObj) then
            added = true
          end
        end
      end
      if not ldbHooked and type(ldbIcon.Register) == "function" and _G.hooksecurefunc then
        ldbHooked = true
        pcall(_G.hooksecurefunc, ldbIcon, "Register", function(self, name, obj)
          local btn = self and self.objects and self.objects[name]
          if btn and registerMinimapButton(name, btn, obj) then
            if Core.RefreshDrawer then Core.RefreshDrawer() end
          end
        end)
      end
    end
  end

  -- 通道 2：Minimap / MinimapBackdrop / MinimapCluster 下独立第三方圆钮
  local parents = { _G.Minimap, _G.MinimapBackdrop, _G.MinimapCluster }
  for _, parent in ipairs(parents) do
    if parent and parent.GetChildren then
      local children = { parent:GetChildren() }
      for _, child in ipairs(children) do
        if child and not collectedByBtn[child] and not shouldIgnoreMinimapChild(child) then
          local cname = child:GetName()
          if registerMinimapButton(cname, child, child.dataObject) then
            added = true
          end
        end
      end
    end
  end

  if added or Core._drawerNeedsRefresh then
    Core._drawerNeedsRefresh = false
    if Core.RefreshDrawer then Core.RefreshDrawer() end
    if Core.RefreshHubPrefs then Core.RefreshHubPrefs() end
  end
end

--------------------------------------------------------------------------------
-- 3. 小地图左下缘收纳徽章钮 + 轻浮层收纳抽屉 + 纯中文语义操作卡
--------------------------------------------------------------------------------
local badgeBtn = nil
local drawerCatcher = nil
local drawerFrame = nil
local sheetFrame = nil
local drawerCells = {}
local sheetButtons = {}
local activeSheetEntry = nil
local lpFrame = CreateFrame("Frame")
lpFrame:Hide()
local lpTarget = nil
local lpElapsed = 0

local function stopLongPress()
  lpTarget = nil
  lpElapsed = 0
  lpFrame:Hide()
end

function Core.CloseActionSheet()
  activeSheetEntry = nil
  if sheetFrame then sheetFrame:Hide() end
end

function Core.CloseDrawer()
  stopLongPress()
  Core.CloseActionSheet()
  if drawerFrame then drawerFrame:Hide() end
  if drawerCatcher then drawerCatcher:Hide() end
end

local function ensureActionSheet()
  if sheetFrame then return sheetFrame end
  local f = CreateFrame("Frame", "AnillaAddonActionSheet", UIParent)
  f:SetSize(292, 260)
  f:SetFrameStrata("FULLSCREEN_DIALOG")
  f:SetFrameLevel(48)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:SetBackdrop(UI.BACKDROP_WINDOW)
  f:SetBackdropColor(0.08, 0.072, 0.065, 0.97)
  f:SetBackdropBorderColor(0.80, 0.73, 0.62, 1)

  local iconBox = CreateFrame("Frame", nil, f)
  iconBox:SetSize(38, 38)
  iconBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -12)
  iconBox:SetBackdrop(UI.BACKDROP_INSET)
  iconBox:SetBackdropColor(0.06, 0.055, 0.05, 0.95)
  iconBox:SetBackdropBorderColor(0.58, 0.52, 0.43, 1)
  local itex = iconBox:CreateTexture(nil, "ARTWORK")
  itex:SetPoint("TOPLEFT", iconBox, "TOPLEFT", 3, -3)
  itex:SetPoint("BOTTOMRIGHT", iconBox, "BOTTOMRIGHT", -3, 3)
  itex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  f.iconTex = itex

  local title = f:CreateFontString(nil, "OVERLAY")
  UI.SetFont(title, 15, "OUTLINE")
  title:SetTextColor(1.0, 0.84, 0.0)
  title:SetPoint("TOPLEFT", iconBox, "TOPRIGHT", 10, -2)
  title:SetPoint("TOPRIGHT", f, "TOPRIGHT", -42, -14)
  title:SetJustifyH("LEFT")
  f.title = title

  local sub = f:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sub, 12, "")
  sub:SetTextColor(0.72, 0.68, 0.60)
  sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -2)
  sub:SetJustifyH("LEFT")
  f.sub = sub

  local close = CreateFrame("Button", nil, f)
  close:SetSize(30, 30)
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -10)
  close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
  close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
  close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
  close:SetScript("OnClick", function() Core.CloseActionSheet() end)

  local div = f:CreateTexture(nil, "ARTWORK")
  div:SetHeight(1)
  div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -56)
  div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -56)
  div:SetTexture("Interface\\Buttons\\WHITE8X8")
  div:SetVertexColor(0.45, 0.40, 0.34, 0.9)

  local pinBtn = UI.CreateButton(f, "移出到小地图", 128, 36, function()
    if not activeSheetEntry then return end
    local cur = getPlacement(activeSheetEntry.key)
    local nextP = (cur == "minimap") and "drawer" or "minimap"
    Core.SetButtonPlacement(activeSheetEntry.key, nextP)
    UI.Toast(
      activeSheetEntry.name .. (nextP == "minimap" and " 已移出固定到小地图" or " 已重新收回收纳抽屉"),
      1.0, 0.85, 0.2
    )
    Core.CloseActionSheet()
  end, { fontSize = 13 })
  pinBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
  f.pinBtn = pinBtn

  local hideBtn = UI.CreateButton(f, "隐藏此按钮", 128, 36, function()
    if not activeSheetEntry then return end
    Core.SetButtonPlacement(activeSheetEntry.key, "hidden")
    UI.Toast(activeSheetEntry.name .. " 已隐藏（可在抽屉偏好随时恢复）", 0.95, 0.72, 0.42)
    Core.CloseActionSheet()
  end, { fontSize = 13, danger = true })
  hideBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)

  f:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, "AnillaAddonActionSheet") end
  sheetFrame = f
  return f
end

local function openActionSheet(entry)
  if not entry then return end
  local f = ensureActionSheet()
  activeSheetEntry = entry
  f.iconTex:SetTexture(resolveButtonIcon(entry.button, entry.ldbData))
  f.title:SetText(entry.name)

  local actions, subtitle = Core.BuildButtonActions(entry)
  f.sub:SetText(subtitle or "快捷功能")

  local bw = 266
  local bh = 38
  local gap = 6
  local y = -64
  for i, act in ipairs(actions) do
    local b = sheetButtons[i]
    if not b then
      b = UI.CreateButton(f, "", bw, bh, nil, { fontSize = 14 })
      sheetButtons[i] = b
    end
    b:SetSize(bw, bh)
    b:ClearAllPoints()
    b:SetPoint("TOP", f, "TOP", 0, y)
    b:SetText(act.label or "执行")
    local nt = b:GetNormalTexture()
    if nt and nt.SetVertexColor then
      if act.primary then nt:SetVertexColor(1.0, 1.0, 1.0) else nt:SetVertexColor(0.68, 0.65, 0.62) end
    end
    b:SetScript("OnClick", function()
      Core.CloseActionSheet()
      if Core.Prefs.autoCloseDrawer then Core.CloseDrawer() end
      if type(act.run) == "function" then pcall(act.run) end
    end)
    b:Show()
    y = y - (bh + gap)
  end
  for i = #actions + 1, #sheetButtons do
    sheetButtons[i]:Hide()
  end

  local totalH = 64 + #actions * (bh + gap) + 58
  f:SetSize(292, totalH)
  f.pinBtn:SetText(getPlacement(entry.key) == "minimap" and "收回收纳抽屉" or "移出到小地图")

  f:ClearAllPoints()
  if drawerFrame and drawerFrame:IsShown() then
    f:SetPoint("TOPRIGHT", drawerFrame, "TOPLEFT", -8, 0)
  elseif badgeBtn then
    f:SetPoint("TOPRIGHT", badgeBtn, "BOTTOMLEFT", -8, -4)
  else
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
  end
  f:Show()
end

lpFrame:SetScript("OnUpdate", function(self, dt)
  if not lpTarget then self:Hide(); return end
  lpElapsed = lpElapsed + (dt or 0)
  if lpElapsed >= 0.40 then
    local cell = lpTarget
    stopLongPress()
    cell._longFired = true
    if cell._entry then
      openActionSheet(cell._entry)
    end
  end
end)

local function ensureDrawerUI()
  if drawerFrame then return drawerFrame end

  local catcher = CreateFrame("Button", "AnillaDrawerCatcher", UIParent)
  catcher:SetAllPoints(UIParent)
  catcher:SetFrameStrata("FULLSCREEN_DIALOG")
  catcher:SetFrameLevel(32)
  catcher:EnableMouse(true)
  catcher:SetScript("OnClick", function() Core.CloseDrawer() end)
  catcher:Hide()
  drawerCatcher = catcher

  local f = CreateFrame("Frame", "AnillaMinimapDrawer", UIParent)
  f:SetSize(356, 316)
  f:SetFrameStrata("FULLSCREEN_DIALOG")
  f:SetFrameLevel(40)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:SetBackdrop(UI.BACKDROP_WINDOW)
  f:SetBackdropColor(0.085, 0.076, 0.07, 0.97)
  f:SetBackdropBorderColor(0.78, 0.72, 0.62, 1)

  -- 顶栏
  local header = CreateFrame("Frame", nil, f)
  header:SetHeight(40)
  header:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -8)
  header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -8)
  local hbg = header:CreateTexture(nil, "BACKGROUND")
  hbg:SetAllPoints(header)
  hbg:SetTexture("Interface\\Buttons\\WHITE8X8")
  hbg:SetVertexColor(0.16, 0.14, 0.12, 0.95)

  local title = header:CreateFontString(nil, "OVERLAY")
  UI.SetFont(title, 14, "OUTLINE")
  title:SetTextColor(1.0, 0.84, 0.0)
  title:SetPoint("LEFT", header, "LEFT", 8, 0)
  title:SetText("插件按钮 (0)")
  f.title = title

  local close = CreateFrame("Button", nil, header)
  close:SetSize(32, 32)
  close:SetPoint("RIGHT", header, "RIGHT", -2, 0)
  close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
  close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
  close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
  close:SetScript("OnClick", function() Core.CloseDrawer() end)

  local viewBtn = UI.CreateButton(header, "列表", 48, 28, function()
    Core.Prefs.drawerView = (Core.Prefs.drawerView == "list") and "grid" or "list"
    Core.MarkPrefsDirty()
    Core.RefreshDrawer()
  end, { fontSize = 12 })
  viewBtn:SetPoint("RIGHT", close, "LEFT", -4, 0)
  f.viewBtn = viewBtn

  local setBtn = UI.CreateButton(header, "设置", 52, 28, function()
    Core.CloseDrawer()
    if UI.OpenAddonHub then UI.OpenAddonHub("settings") end
  end, { fontSize = 12 })
  setBtn:SetPoint("RIGHT", viewBtn, "LEFT", -4, 0)

  local layBtn = UI.CreateButton(header, "调位置", 62, 28, function()
    Core.CloseDrawer()
    Core.EnterLayoutMode()
  end, { fontSize = 12 })
  layBtn:SetPoint("RIGHT", setBtn, "LEFT", -4, 0)

  -- 中部单指滑屏区
  local scroll = UI.CreateScrollBox(f, 336, 224)
  scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -54)
  scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 30)
  f.scroll = scroll

  -- 底部操作提示
  local hint = f:CreateFontString(nil, "OVERLAY")
  UI.SetFont(hint, 12, "")
  hint:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
  hint:SetTextColor(0.75, 0.70, 0.60)
  hint:SetText("轻点：直接打开 · 长按或点「⋯」：更多功能")

  f:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, "AnillaMinimapDrawer") end
  drawerFrame = f
  return f
end

local function ensureDrawerCell(idx, parent)
  if drawerCells[idx] then return drawerCells[idx] end
  local cell = CreateFrame("Button", nil, parent)
  cell:SetBackdrop(UI.BACKDROP_INSET)
  cell:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
  cell:SetBackdropBorderColor(0.46, 0.42, 0.36, 1)

  local icon = cell:CreateTexture(nil, "ARTWORK")
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  cell.icon = icon

  local label = cell:CreateFontString(nil, "OVERLAY")
  UI.SetFont(label, 12, "OUTLINE")
  label:SetTextColor(0.95, 0.91, 0.82)
  cell.label = label

  local sub = cell:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sub, 11, "")
  sub:SetTextColor(0.68, 0.64, 0.56)
  cell.sub = sub

  local more = CreateFrame("Button", nil, cell)
  more:SetSize(24, 22)
  more:SetFrameLevel(cell:GetFrameLevel() + 3)
  more:SetBackdrop(UI.BACKDROP_INSET)
  more:SetBackdropColor(0.16, 0.13, 0.11, 0.95)
  more:SetBackdropBorderColor(0.65, 0.58, 0.45, 1)
  local mtxt = more:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mtxt, 12, "OUTLINE")
  mtxt:SetPoint("CENTER", more, "CENTER", 0, 1)
  mtxt:SetTextColor(1.0, 0.84, 0.0)
  mtxt:SetText("...")
  more:SetScript("OnClick", function()
    stopLongPress()
    if cell._entry then openActionSheet(cell._entry) end
  end)
  cell.moreBtn = more

  cell:SetScript("OnMouseDown", function(self)
    self._longFired = false
    lpTarget = self
    lpElapsed = 0
    lpFrame:Show()
  end)
  cell:SetScript("OnMouseUp", function()
    stopLongPress()
  end)
  cell:SetScript("OnHide", function()
    if lpTarget == cell then stopLongPress() end
  end)
  cell:SetScript("OnClick", function(self)
    stopLongPress()
    if self._longFired then
      self._longFired = false
      return
    end
    local entry = self._entry
    if not entry then return end
    if Core.Prefs.autoCloseDrawer then Core.CloseDrawer() end
    Core.AtomicClick(entry.button, "LeftButton", 0)
  end)

  drawerCells[idx] = cell
  return cell
end

local function ensureBadgeButton()
  if badgeBtn then return badgeBtn end
  local anchorParent = _G.MinimapCluster or _G.Minimap or UIParent
  local b = CreateFrame("Button", "AnillaMinimapDrawerBtn", anchorParent)
  b:SetSize(44, 44)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel((anchorParent.GetFrameLevel and anchorParent:GetFrameLevel() or 2) + 12)
  b:ClearAllPoints()
  if _G.Minimap then
    b:SetPoint("BOTTOMLEFT", _G.Minimap, "BOTTOMLEFT", -10, -6)
  else
    b:SetPoint("BOTTOMLEFT", anchorParent, "BOTTOMLEFT", -4, 6)
  end

  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(34, 34)
  bg:SetPoint("CENTER", b, "CENTER", 0, 0)
  bg:SetTexture("Interface\\Buttons\\WHITE8X8")
  bg:SetVertexColor(0.32, 0.07, 0.07, 0.94)

  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetSize(26, 26)
  icon:SetPoint("CENTER", b, "CENTER", 0, 0)
  if SetPortraitToTexture then
    pcall(SetPortraitToTexture, icon, "Interface\\Icons\\INV_Misc_Gear_01")
  else
    icon:SetTexture("Interface\\Icons\\INV_Misc_Gear_01")
  end

  local ring = b:CreateTexture(nil, "OVERLAY")
  ring:SetSize(42, 42)
  ring:SetPoint("CENTER", b, "CENTER", 0, 0)
  ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  ring:SetTexCoord(0.015625, 0.5625, 0.015625, 0.5625)

  local cntBg = CreateFrame("Frame", nil, b)
  cntBg:SetSize(20, 18)
  cntBg:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 2, -1)
  cntBg:SetFrameLevel(b:GetFrameLevel() + 2)
  cntBg:SetBackdrop(UI.BACKDROP_INSET)
  cntBg:SetBackdropColor(0.58, 0.10, 0.10, 0.98)
  cntBg:SetBackdropBorderColor(0.95, 0.80, 0.25, 1)
  local cnt = cntBg:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cnt, 11, "OUTLINE")
  cnt:SetPoint("CENTER", cntBg, "CENTER", 0, 0)
  cnt:SetTextColor(1.0, 0.94, 0.65)
  cnt:SetText("0")
  b.countText = cnt

  b:SetScript("OnClick", function()
    Core.HideContextBubble()
    if Core.IsLayoutMode and Core.IsLayoutMode() then
      Core.ExitLayoutMode(true)
    end
    local df = ensureDrawerUI()
    if df:IsShown() then
      Core.CloseDrawer()
    else
      Core.RefreshDrawer()
      df:ClearAllPoints()
      df:SetPoint("TOPRIGHT", b, "BOTTOMRIGHT", 10, -4)
      drawerCatcher:Show()
      df:Show()
    end
  end)

  b:Hide()
  badgeBtn = b
  return b
end

function Core.RefreshDrawer()
  local visible = {}
  for _, entry in ipairs(collected) do
    if getPlacement(entry.key) == "drawer" then
      visible[#visible + 1] = entry
    end
  end

  local b = ensureBadgeButton()
  b.countText:SetText(tostring(#visible))
  if #visible > 0 or (drawerFrame and drawerFrame:IsShown()) then
    b:Show()
  else
    b:Hide()
  end

  if not drawerFrame then return end
  drawerFrame.title:SetText("插件按钮 (" .. #visible .. ")")
  local isList = (Core.Prefs.drawerView == "list")
  drawerFrame.viewBtn:SetText(isList and "网格" or "列表")

  local content = drawerFrame.scroll.content
  local contentH = 40
  if isList then
    drawerFrame:SetWidth(332)
    local rowW = 294
    local rowH = 52
    for i, entry in ipairs(visible) do
      local cell = ensureDrawerCell(i, content)
      cell._entry = entry
      cell:ClearAllPoints()
      cell:SetSize(rowW, rowH)
      cell:SetPoint("TOPLEFT", content, "TOPLEFT", 2, -(2 + (i - 1) * (rowH + 6)))
      cell.icon:ClearAllPoints()
      cell.icon:SetSize(38, 38)
      cell.icon:SetPoint("LEFT", cell, "LEFT", 7, 0)
      cell.icon:SetTexture(resolveButtonIcon(entry.button, entry.ldbData))
      cell.label:ClearAllPoints()
      cell.label:SetPoint("TOPLEFT", cell.icon, "TOPRIGHT", 10, -2)
      cell.label:SetWidth(194)
      cell.label:SetJustifyH("LEFT")
      cell.label:SetText(entry.name)
      local prof = Core.FindProfile(entry.key)
      cell.sub:ClearAllPoints()
      cell.sub:SetPoint("BOTTOMLEFT", cell.icon, "BOTTOMRIGHT", 10, 2)
      cell.sub:SetWidth(194)
      cell.sub:SetJustifyH("LEFT")
      cell.sub:SetText((prof and prof.subtitle) or "轻点打开 · 点「...」更多功能")
      cell.sub:Show()
      cell.moreBtn:ClearAllPoints()
      cell.moreBtn:SetPoint("RIGHT", cell, "RIGHT", -6, 0)
      cell:Show()
    end
    contentH = math.max(56, #visible * (rowH + 6) + 8)
    local panelH = math.min(430, math.max(150, contentH + 92))
    drawerFrame:SetHeight(panelH)
  else
    drawerFrame:SetWidth(356)
    local cols = 4
    local cellW, cellH, gap = 76, 78, 6
    for i, entry in ipairs(visible) do
      local cell = ensureDrawerCell(i, content)
      cell._entry = entry
      local col = (i - 1) % cols
      local row = math.floor((i - 1) / cols)
      cell:ClearAllPoints()
      cell:SetSize(cellW, cellH)
      cell:SetPoint("TOPLEFT", content, "TOPLEFT", 2 + col * (cellW + gap), -(2 + row * (cellH + gap)))
      cell.icon:ClearAllPoints()
      cell.icon:SetSize(46, 46)
      cell.icon:SetPoint("TOP", cell, "TOP", 0, -6)
      cell.icon:SetTexture(resolveButtonIcon(entry.button, entry.ldbData))
      cell.label:ClearAllPoints()
      cell.label:SetPoint("BOTTOMLEFT", cell, "BOTTOMLEFT", 3, 5)
      cell.label:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", -3, 5)
      cell.label:SetJustifyH("CENTER")
      cell.label:SetText(entry.name)
      cell.sub:Hide()
      cell.moreBtn:ClearAllPoints()
      cell.moreBtn:SetPoint("TOPRIGHT", cell, "TOPRIGHT", -2, -2)
      cell:Show()
    end
    local rows = math.max(1, math.ceil(#visible / cols))
    contentH = rows * (cellH + gap) + 8
    local panelH = math.min(410, math.max(166, contentH + 92))
    drawerFrame:SetHeight(panelH)
  end

  for i = #visible + 1, #drawerCells do
    drawerCells[i]:Hide()
  end
  drawerFrame.scroll:SetContentHeight(contentH)
end

--------------------------------------------------------------------------------
-- 4. 热门插件屏幕框体长按（0.45s）自动弹出纯中文情境操作气泡
--------------------------------------------------------------------------------
local hookedWorldFrames = {}
local worldLpFrame = CreateFrame("Frame")
worldLpFrame:Hide()
local worldLpTarget = nil
local worldLpElapsed = 0

worldLpFrame:SetScript("OnUpdate", function(self, dt)
  if not worldLpTarget then self:Hide(); return end
  worldLpElapsed = worldLpElapsed + (dt or 0)
  if worldLpElapsed >= 0.45 then
    local info = worldLpTarget
    worldLpTarget = nil
    worldLpElapsed = 0
    self:Hide()
    if Core.IsLayoutMode() or (InCombatLockdown and InCombatLockdown()) then return end
    if not Core.Prefs.longPressBubble then return end
    local prof = Core.FindProfile(info.key)
    local items = {}
    if prof and prof.openSettings then
      items[#items + 1] = {
        label = "打开 " .. (prof.displayName or info.label) .. " 设置",
        primary = true,
        run = function() prof.openSettings() end,
      }
    end
    items[#items + 1] = {
      label = "移动此窗口位置",
      run = function() Core.EnterLayoutMode(info.frameName) end,
    }
    items[#items + 1] = {
      label = "打开快捷菜单",
      run = function() Core.AtomicClick(info.frame, "RightButton", 0) end,
    }
    Core.ShowContextBubble(info.label, info.frame, items)
  end
end)

local WORLD_LONGPRESS_HOOKS = {
  { frameName = "Recount_MainWindow", key = "recount", label = "Recount 伤害统计" },
  { frameName = "SkadaBarWindowSkada", key = "skada", label = "Skada 战斗统计" },
  { frameName = "Grid2LayoutFrame", key = "grid2", label = "Grid2 团队框体" },
  { frameName = "GridLayoutFrame", key = "grid", label = "Grid 团队框体" },
  { frameName = "OmenAnchor", key = "omen", label = "Omen 仇恨监视" },
  { frameName = "DBT_Bar_Frame", key = "dbm", label = "DBM 首领计时条" },
}

local function hookKnownWorldFrames()
  for _, spec in ipairs(WORLD_LONGPRESS_HOOKS) do
    local f = _G[spec.frameName]
    if f and not hookedWorldFrames[f] and f.HookScript then
      hookedWorldFrames[f] = true
      f:HookScript("OnMouseDown", function(self, btn)
        if btn and btn ~= "LeftButton" then return end
        if Core.IsLayoutMode() or not Core.Prefs.longPressBubble then return end
        worldLpTarget = { frame = self, frameName = spec.frameName, key = spec.key, label = spec.label }
        worldLpElapsed = 0
        worldLpFrame:Show()
      end)
      f:HookScript("OnMouseUp", function()
        worldLpTarget = nil
        worldLpFrame:Hide()
      end)
    end
  end
end

--------------------------------------------------------------------------------
-- 5. 自动扫描生命周期（进世界 + 插件延迟加载 + 1.5s / 4.5s 二次补扫）
--------------------------------------------------------------------------------
local scanDriver = CreateFrame("Frame")
scanDriver:RegisterEvent("PLAYER_ENTERING_WORLD")
scanDriver:RegisterEvent("ADDON_LOADED")
local scanTimer = 0
local scanPhase = 0

local function armDelayedScan()
  scanTimer = 0
  scanPhase = 0
  scanDriver:SetScript("OnUpdate", function(self, dt)
    scanTimer = scanTimer + (dt or 0)
    if scanPhase == 0 and scanTimer >= 1.5 then
      scanPhase = 1
      scanMinimapButtons()
      hookKnownWorldFrames()
    elseif scanPhase == 1 and scanTimer >= 4.5 then
      scanPhase = 2
      scanMinimapButtons()
      hookKnownWorldFrames()
      self:SetScript("OnUpdate", nil)
    end
  end)
end

scanDriver:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_ENTERING_WORLD" then
    scanMinimapButtons()
    hookKnownWorldFrames()
    armDelayedScan()
  elseif event == "ADDON_LOADED" then
    scanMinimapButtons()
    hookKnownWorldFrames()
  end
end)

-- 若模块在已经进入世界后热注入，立即执行一次首扫并启动延迟补扫
scanMinimapButtons()
hookKnownWorldFrames()
armDelayedScan()
