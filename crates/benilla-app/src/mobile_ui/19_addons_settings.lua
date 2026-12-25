-- DRWOW Android 第三方插件纯手游化适配底座 · 19 插件管理与设置中心 + 通用配置框架手游化
-- 覆盖：AnillaAddonHub（插件设置聚合 / 插件管理 / 抽屉与手势偏好）+ InterfaceOptionsFrame + AceGUI-3.0 + ColorPickerFrame。

if ANILLA_ADDONS_SETTINGS_BOOTED then return end
ANILLA_ADDONS_SETTINGS_BOOTED = true

local UI = _G.AnillaUI
local Core = _G.AnillaAddons
if not UI or not Core then return end

--------------------------------------------------------------------------------
-- 1. 扩展全局大面板检测，使 AceConfigDialog / ColorPickerFrame 打开时战斗 HUD 也自动退让
--------------------------------------------------------------------------------
local activeAceFrames = {}
if type(_G.ANILLA_HAS_MODAL_PANEL) == "function" and not ANILLA_ADDON_MODAL_WRAPPED then
  ANILLA_ADDON_MODAL_WRAPPED = true
  local origHasModal = _G.ANILLA_HAS_MODAL_PANEL
  _G.ANILLA_HAS_MODAL_PANEL = function()
    if origHasModal() then return true end
    for f in pairs(activeAceFrames) do
      if f and f.IsShown and f:IsShown() and (not f.GetAlpha or f:GetAlpha() > 0.05) then
        return true
      end
    end
    if _G.ColorPickerFrame and _G.ColorPickerFrame:IsShown() then
      return true
    end
    return false
  end
end

--------------------------------------------------------------------------------
-- 2. 插件设置聚合源收集（AceConfigRegistry-3.0 + INTERFACEOPTIONS_ADDONCATEGORIES + 已知独立插件）
--------------------------------------------------------------------------------
local function stripColor(s)
  if type(s) ~= "string" then return "" end
  s = string.gsub(s, "|c%x%x%x%x%x%x%x%x", "")
  s = string.gsub(s, "|r", "")
  s = string.gsub(s, "|T.-|t", "")
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function collectConfigurableAddons()
  local list = {}
  local seen = {}

  local function addEntry(key, title, sourceTag, desc, openFn, layoutFrame)
    local norm = string.lower(stripColor(key or title or ""))
    if norm == "" or seen[norm] then return end
    seen[norm] = true
    list[#list + 1] = {
      key = norm,
      title = stripColor(title or key),
      sourceTag = sourceTag or "插件",
      desc = stripColor(desc or ""),
      openFn = openFn,
      layoutFrame = layoutFrame,
    }
  end

  -- A. DragonUI 设置（若有安装）
  if _G.DragonUI and type(_G.DragonUI.ToggleOptionsUI) == "function" then
    addEntry("dragonui", "DragonUI 界面美化", "DragonUI", "头像、施法条、小地图与大地图设置", function()
      pcall(_G.DragonUI.ToggleOptionsUI, _G.DragonUI)
    end, nil)
  end

  -- B. 已加载且已知语义配置的独立热门插件
  for k, prof in pairs(Core.Profiles) do
    if k ~= "dragonui" and type(prof.openSettings) == "function" then
      local loaded = false
      if _G.IsAddOnLoaded then
        local ok, isL = pcall(_G.IsAddOnLoaded, prof.displayName or k)
        if ok and isL then loaded = true end
      end
      if not loaded and prof.frames then
        for _, fn in ipairs(prof.frames) do
          if _G[fn] then loaded = true; break end
        end
      end
      if loaded then
        local firstFrame = prof.frames and prof.frames[1] or nil
        addEntry(k, prof.displayName or k, "热门插件", prof.subtitle or "点击直接打开手机适配配置", prof.openSettings, firstFrame)
      end
    end
  end

  -- C. AceConfigRegistry-3.0 注册的所有 Ace3 插件
  if _G.LibStub then
    local okR, reg = pcall(_G.LibStub, "AceConfigRegistry-3.0", true)
    local okD, dlg = pcall(_G.LibStub, "AceConfigDialog-3.0", true)
    if okR and type(reg) == "table" and type(reg.IterateOptionsTables) == "function" and okD and type(dlg) == "table" then
      for appName in reg:IterateOptionsTables() do
        if type(appName) == "string" and appName ~= "" then
          local appCopy = appName
          local prof = Core.FindProfile(appCopy)
          local firstFrame = prof and prof.frames and prof.frames[1] or nil
          addEntry(appCopy, appCopy, "Ace3 配置", "由移动端 AceGUI 通用底座自动放大与滑屏适配", function()
            pcall(dlg.Open, dlg, appCopy)
          end, firstFrame)
        end
      end
    end
  end

  -- D. 暴雪原生「界面 -> 插件」注册分类
  if type(_G.INTERFACEOPTIONS_ADDONCATEGORIES) == "table" then
    for _, panel in ipairs(_G.INTERFACEOPTIONS_ADDONCATEGORIES) do
      if type(panel) == "table" and panel.name and not panel.parent then
        local panelRef = panel
        local prof = Core.FindProfile(panelRef.name)
        local firstFrame = prof and prof.frames and prof.frames[1] or nil
        addEntry(panelRef.name, panelRef.name, "原生插件页", "在移动端增强后的界面插件选项中打开", function()
          if _G.InterfaceOptionsFrame_OpenToCategory then
            pcall(_G.InterfaceOptionsFrame_OpenToCategory, panelRef)
            pcall(_G.InterfaceOptionsFrame_OpenToCategory, panelRef)
          elseif _G.InterfaceOptionsFrame then
            _G.InterfaceOptionsFrame:Show()
          end
        end, firstFrame)
      end
    end
  end

  table.sort(list, function(a, b)
    return string.lower(a.title) < string.lower(b.title)
  end)
  return list
end

--------------------------------------------------------------------------------
-- 3. 统一「插件管理与设置中心」（AnillaAddonHub）
--------------------------------------------------------------------------------
local hub = nil
local hubTab = "settings" -- "settings" | "manager" | "prefs"
local mgrFilter = "all" -- "all" | "enabled" | "disabled"
local mgrDirty = false
local selectedCfgKey = nil
local cfgRows = {}
local mgrRows = {}
local prefBtnRows = {}

local function refreshSettingsTab()
  if not hub or hubTab ~= "settings" then return end
  local q = string.lower(hub.cfgSearch:GetText() or "")
  local all = collectConfigurableAddons()
  local filtered = {}
  for _, item in ipairs(all) do
    if q == "" or string.find(string.lower(item.title), q, 1, true)
      or string.find(string.lower(item.sourceTag), q, 1, true)
    then
      filtered[#filtered + 1] = item
    end
  end

  local selItem = nil
  for _, it in ipairs(filtered) do
    if it.key == selectedCfgKey then selItem = it; break end
  end
  if not selItem and #filtered > 0 then
    selItem = filtered[1]
    selectedCfgKey = selItem.key
  end

  local sc = hub.cfgTreeScroll.content
  local rw = math.max(180, (hub.cfgTreeScroll:GetWidth() or 250) - 14)
  for i, it in ipairs(filtered) do
    local row = cfgRows[i]
    if not row then
      row = CreateFrame("Button", nil, sc)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local nm = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 16, "")
      if nm.SetShadowOffset then nm:SetShadowOffset(1, -1) end
      if nm.SetShadowColor then nm:SetShadowColor(0, 0, 0, 0.92) end
      nm:SetPoint("LEFT", row, "LEFT", 10, 0)
      nm:SetJustifyH("LEFT")
      row.nameText = nm
      local tag = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(tag, 12, "")
      tag:SetPoint("RIGHT", row, "RIGHT", -8, 0)
      tag:SetTextColor(0.76, 0.70, 0.58)
      row.tagText = tag
      cfgRows[i] = row
    end
    local active = (selItem and selItem.key == it.key)
    row:ClearAllPoints()
    row:SetSize(rw, 42)
    row:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, -(2 + (i - 1) * 46))
    if active then
      row:SetBackdropColor(0.36, 0.08, 0.08, 0.96)
      row:SetBackdropBorderColor(1.0, 0.84, 0.14, 1)
      row.nameText:SetTextColor(1.0, 0.86, 0.15)
    else
      row:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
      row:SetBackdropBorderColor(0.42, 0.38, 0.33, 1)
      row.nameText:SetTextColor(0.92, 0.88, 0.78)
    end
    row.nameText:SetWidth(math.max(90, rw - 82))
    row.nameText:SetText(it.title)
    row.tagText:SetText(it.sourceTag)
    row:SetScript("OnClick", function()
      selectedCfgKey = it.key
      refreshSettingsTab()
    end)
    row:Show()
  end
  for i = #filtered + 1, #cfgRows do cfgRows[i]:Hide() end
  hub.cfgTreeScroll:SetContentHeight(math.max(48, #filtered * 46 + 8))

  if selItem then
    hub.cfgDetailTitle:SetText(selItem.title)
    hub.cfgDetailTag:SetText("配置来源：" .. selItem.sourceTag)
    hub.cfgDetailDesc:SetText(
      (selItem.desc ~= "" and selItem.desc or "已接入 Android 手机端通用配置适配（自动居中、单指滑屏、滑条步进与软键盘避让）。")
      .. "\n\n• 点击「打开插件设置」直接进入配置面板\n• 点击「调整框体位置」单指拖放该插件屏幕位置与大小"
    )
    hub.cfgOpenBtn:Enable()
    hub.cfgOpenBtn:SetScript("OnClick", function()
      hub:Hide()
      if type(selItem.openFn) == "function" then
        pcall(selItem.openFn)
      end
    end)
    hub.cfgLayoutBtn:SetScript("OnClick", function()
      hub:Hide()
      Core.EnterLayoutMode(selItem.layoutFrame)
    end)
  else
    hub.cfgDetailTitle:SetText("未发现已加载的可配置第三方插件")
    hub.cfgDetailTag:SetText("提示：放入 Interface/AddOns 并在「插件管理」启用后自动出现")
    hub.cfgDetailDesc:SetText("您可以点击下方「打开原生插件界面」查看暴雪界面选项，或切换到「插件管理」页签管理已安装插件。")
    hub.cfgOpenBtn:Disable()
  end
end

local function refreshManagerTab()
  if not hub or hubTab ~= "manager" then return end
  local q = string.lower(hub.mgrSearch:GetText() or "")
  local num = GetNumAddOns and GetNumAddOns() or 0
  local items = {}
  for i = 1, num do
    local name, title, notes, enabled, loadable, reason = GetAddOnInfo(i)
    if name and string.sub(name, 1, 9) ~= "Blizzard_" then
      local isEnabled = (enabled == 1 or enabled == true)
      local passFilter = (mgrFilter == "all")
        or (mgrFilter == "enabled" and isEnabled)
        or (mgrFilter == "disabled" and not isEnabled)
      local cleanTitle = stripColor(title or name)
      local passSearch = (q == "")
        or string.find(string.lower(name), q, 1, true)
        or string.find(string.lower(cleanTitle), q, 1, true)
      if passFilter and passSearch then
        items[#items + 1] = {
          index = i,
          name = name,
          title = cleanTitle ~= "" and cleanTitle or name,
          notes = stripColor(notes or ""),
          enabled = isEnabled,
          loaded = IsAddOnLoaded and IsAddOnLoaded(i) and true or false,
          lod = IsAddOnLoadOnDemand and IsAddOnLoadOnDemand(i) and true or false,
          loadable = (loadable == 1 or loadable == true),
          reason = reason,
        }
      end
    end
  end

  local sc = hub.mgrScroll.content
  local totalW = math.max(360, (hub.mgrScroll:GetWidth() or 700) - 14)
  local cols = (totalW >= 620) and 2 or 1
  local gap = 8
  local cardW = math.floor((totalW - (cols - 1) * gap - 4) / cols)
  local cardH = 58

  for idx, a in ipairs(items) do
    local row = mgrRows[idx]
    if not row then
      row = CreateFrame("Frame", nil, sc)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local nm = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 16, "")
      if nm.SetShadowOffset then nm:SetShadowOffset(1, -1) end
      if nm.SetShadowColor then nm:SetShadowColor(0, 0, 0, 0.92) end
      nm:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -8)
      nm:SetJustifyH("LEFT")
      row.nameText = nm
      local sub = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(sub, 12, "")
      sub:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 10, 8)
      sub:SetJustifyH("LEFT")
      sub:SetTextColor(0.70, 0.66, 0.58)
      row.subText = sub
      local toggleBtn = UI.CreateButton(row, "已启", 68, 34, nil, { fontSize = 13 })
      toggleBtn:SetPoint("RIGHT", row, "RIGHT", -8, 0)
      row.toggleBtn = toggleBtn
      local lodBtn = UI.CreateButton(row, "加载", 60, 34, nil, { fontSize = 12 })
      lodBtn:SetPoint("RIGHT", toggleBtn, "LEFT", -6, 0)
      row.lodBtn = lodBtn
      mgrRows[idx] = row
    end

    local col = (idx - 1) % cols
    local r = math.floor((idx - 1) / cols)
    row:ClearAllPoints()
    row:SetSize(cardW, cardH)
    row:SetPoint("TOPLEFT", sc, "TOPLEFT", 2 + col * (cardW + gap), -(2 + r * (cardH + gap)))
    row:SetBackdropColor(a.enabled and 0.12 or 0.08, a.enabled and 0.10 or 0.075, a.enabled and 0.09 or 0.07, 0.95)
    row:SetBackdropBorderColor(a.enabled and 0.50 or 0.34, a.enabled and 0.45 or 0.31, a.enabled and 0.38 or 0.28, 1)

    local showLod = a.enabled and a.lod and not a.loaded
    local textMaxW = math.max(100, cardW - (showLod and 156 or 92))
    row.nameText:SetWidth(textMaxW)
    row.nameText:SetText(a.title)
    row.nameText:SetTextColor(a.enabled and 1.0 or 0.58, a.enabled and 0.85 or 0.56, a.enabled and 0.15 or 0.52)

    local stText = a.loaded and "已加载" or (a.enabled and (a.lod and "按需加载" or "已启用") or "已禁用")
    row.subText:SetWidth(textMaxW)
    row.subText:SetText(a.notes ~= "" and (stText .. " · " .. a.notes) or stText)

    row.toggleBtn:SetText(a.enabled and "已启" or "禁用")
    local nt = row.toggleBtn:GetNormalTexture()
    if nt and nt.SetVertexColor then
      if a.enabled then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.45, 0.43, 0.42) end
    end
    row.toggleBtn:SetScript("OnClick", function()
      if a.enabled then
        if DisableAddOn then pcall(DisableAddOn, a.index) end
      else
        if EnableAddOn then pcall(EnableAddOn, a.index) end
      end
      mgrDirty = true
      hub.reloadBtn:Enable()
      hub.mgrHint:SetText("插件状态已更改 · 点右下角「保存并重载」生效")
      hub.mgrHint:SetTextColor(1.0, 0.85, 0.15)
      refreshManagerTab()
    end)

    if showLod then
      row.lodBtn:Show()
      row.lodBtn:SetScript("OnClick", function()
        if LoadAddOn then
          local ok, loaded, why = pcall(LoadAddOn, a.index)
          if ok and loaded then
            UI.Toast("已加载插件：" .. a.title, 0.35, 0.95, 0.45)
          else
            UI.Toast("加载失败：" .. tostring(why or "未知原因"), 1.0, 0.35, 0.25)
          end
        end
        refreshManagerTab()
      end)
    else
      row.lodBtn:Hide()
    end
    row:Show()
  end
  for i = #items + 1, #mgrRows do mgrRows[i]:Hide() end

  local rowsCount = math.max(1, math.ceil(#items / cols))
  hub.mgrScroll:SetContentHeight(rowsCount * (cardH + gap) + 10)
  if mgrDirty then
    hub.reloadBtn:Enable()
    hub.mgrHint:SetText("插件状态已更改 · 点右下角「保存并重载」生效")
    hub.mgrHint:SetTextColor(1.0, 0.85, 0.15)
  else
    hub.reloadBtn:Disable()
    hub.mgrHint:SetText("启用/禁用插件后点「保存并重载」生效")
    hub.mgrHint:SetTextColor(0.74, 0.70, 0.62)
  end
end

local function refreshPrefsTab()
  if not hub then return end
  if hub.prefChecks then
    hub.prefChecks.autoClose:SetText(Core.Prefs.autoCloseDrawer and "已开启" or "已关闭")
    hub.prefChecks.combatExit:SetText(Core.Prefs.combatExitLayout and "已开启" or "已关闭")
    hub.prefChecks.longPress:SetText(Core.Prefs.longPressBubble and "已开启" or "已关闭")
    hub.prefChecks.snap:SetText(Core.Prefs.layoutSnap and "已开启" or "已关闭")
  end
  if hubTab ~= "prefs" then return end

  local btns = Core.GetCollectedButtons and Core.GetCollectedButtons() or {}
  local sc = hub.prefBtnScroll.content
  local rw = math.max(240, (hub.prefBtnScroll:GetWidth() or 380) - 14)

  for i, entry in ipairs(btns) do
    local row = prefBtnRows[i]
    if not row then
      row = CreateFrame("Frame", nil, sc)
      row:SetBackdrop(UI.BACKDROP_INSET)
      row:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
      row:SetBackdropBorderColor(0.42, 0.38, 0.33, 1)
      local nm = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 15, "")
      if nm.SetShadowOffset then nm:SetShadowOffset(1, -1) end
      if nm.SetShadowColor then nm:SetShadowColor(0, 0, 0, 0.92) end
      nm:SetPoint("LEFT", row, "LEFT", 10, 0)
      nm:SetJustifyH("LEFT")
      nm:SetTextColor(0.95, 0.90, 0.80)
      row.nameText = nm

      local bHide = UI.CreateButton(row, "隐藏", 52, 30, nil, { fontSize = 12 })
      bHide:SetPoint("RIGHT", row, "RIGHT", -6, 0)
      local bMap = UI.CreateButton(row, "小地图", 62, 30, nil, { fontSize = 12 })
      bMap:SetPoint("RIGHT", bHide, "LEFT", -4, 0)
      local bDrw = UI.CreateButton(row, "抽屉", 52, 30, nil, { fontSize = 12 })
      bDrw:SetPoint("RIGHT", bMap, "LEFT", -4, 0)
      row.bDrw, row.bMap, row.bHide = bDrw, bMap, bHide
      prefBtnRows[i] = row
    end

    local place = Core.GetButtonPlacement(entry.key)
    row:ClearAllPoints()
    row:SetSize(rw, 42)
    row:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, -(2 + (i - 1) * 46))
    row.nameText:SetWidth(math.max(60, rw - 196))
    row.nameText:SetText(entry.name)

    local function stylePick(btn, on)
      local nt = btn:GetNormalTexture()
      if nt and nt.SetVertexColor then
        if on then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.42, 0.40, 0.38) end
      end
    end
    stylePick(row.bDrw, place == "drawer")
    stylePick(row.bMap, place == "minimap")
    stylePick(row.bHide, place == "hidden")

    row.bDrw:SetScript("OnClick", function() Core.SetButtonPlacement(entry.key, "drawer") end)
    row.bMap:SetScript("OnClick", function() Core.SetButtonPlacement(entry.key, "minimap") end)
    row.bHide:SetScript("OnClick", function() Core.SetButtonPlacement(entry.key, "hidden") end)
    row:Show()
  end
  for i = #btns + 1, #prefBtnRows do prefBtnRows[i]:Hide() end
  hub.prefBtnScroll:SetContentHeight(math.max(48, #btns * 46 + 8))
end

Core.RefreshHubPrefs = refreshPrefsTab

local function switchHubTab(tab)
  hubTab = tab
  if not hub then return end
  hub.tabSettings:SetActive(tab == "settings")
  hub.tabManager:SetActive(tab == "manager")
  hub.tabPrefs:SetActive(tab == "prefs")
  hub.pageSettings:Hide()
  hub.pageManager:Hide()
  hub.pagePrefs:Hide()
  if tab == "settings" then
    hub.pageSettings:Show()
    refreshSettingsTab()
  elseif tab == "manager" then
    hub.pageManager:Show()
    refreshManagerTab()
  else
    hub.pagePrefs:Show()
    refreshPrefsTab()
  end
end

local function ensureAddonHub()
  if hub then return hub end
  local w, h = UI.SafeSize(1160, 660)
  local f = CreateFrame("Frame", "AnillaAddonHub", UIParent)
  f:SetSize(w, h)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  UI.ApplyWindowStyle(f, {
    title = "插件管理与设置中心",
    portraitTex = "Interface\\Icons\\INV_Misc_Gear_01",
    strata = "HIGH",
    headerH = 52,
  })

  -- 顶栏经典金属梯形页签
  local tabSet = UI.CreateTab(f, "插件设置", 142, 38, function() switchHubTab("settings") end)
  tabSet:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -64)
  local tabMgr = UI.CreateTab(f, "插件管理", 142, 38, function() switchHubTab("manager") end)
  tabMgr:SetPoint("LEFT", tabSet, "RIGHT", 6, 0)
  local tabPrf = UI.CreateTab(f, "抽屉与手势偏好", 162, 38, function() switchHubTab("prefs") end)
  tabPrf:SetPoint("LEFT", tabMgr, "RIGHT", 6, 0)
  f.tabSettings, f.tabManager, f.tabPrefs = tabSet, tabMgr, tabPrf

  local body = CreateFrame("Frame", nil, f)
  body:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -106)
  body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 62)

  -- ── 页签 1：插件设置聚合 ──
  local pSet = CreateFrame("Frame", nil, body)
  pSet:SetAllPoints(body)
  local leftBox = UI.CreateInsetBox(pSet, false)
  leftBox:SetWidth(286)
  leftBox:SetPoint("TOPLEFT", pSet, "TOPLEFT", 0, 0)
  leftBox:SetPoint("BOTTOMLEFT", pSet, "BOTTOMLEFT", 0, 0)

  local cfgSearch = CreateFrame("EditBox", "AnillaAddonCfgSearch", leftBox)
  cfgSearch:SetSize(266, 34)
  cfgSearch:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 10, -10)
  cfgSearch:SetAutoFocus(false)
  cfgSearch:SetBackdrop(UI.BACKDROP_INSET)
  cfgSearch:SetBackdropColor(0.04, 0.038, 0.035, 0.98)
  cfgSearch:SetBackdropBorderColor(0.58, 0.52, 0.44, 1)
  if cfgSearch.SetTextInsets then pcall(cfgSearch.SetTextInsets, cfgSearch, 10, 10, 0, 0) end
  UI.SetFont(cfgSearch, 15, "")
  cfgSearch:SetTextColor(1, 1, 1)
  local cfgPh = cfgSearch:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cfgPh, 14, "")
  cfgPh:SetPoint("LEFT", cfgSearch, "LEFT", 10, 0)
  cfgPh:SetTextColor(0.56, 0.52, 0.46)
  cfgPh:SetText("搜索插件名称...")
  local function updateCfgPh()
    local txt = cfgSearch:GetText() or ""
    if txt == "" and not (cfgSearch.HasFocus and cfgSearch:HasFocus()) then cfgPh:Show() else cfgPh:Hide() end
  end
  cfgSearch:SetScript("OnEditFocusGained", function() cfgPh:Hide() end)
  cfgSearch:SetScript("OnEditFocusLost", updateCfgPh)
  cfgSearch:SetScript("OnTextChanged", function() updateCfgPh(); refreshSettingsTab() end)
  cfgSearch:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  f.cfgSearch = cfgSearch

  local cfgTree = UI.CreateScrollBox(leftBox, 266, h - 230)
  cfgTree:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 10, -52)
  cfgTree:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -10, 10)
  f.cfgTreeScroll = cfgTree

  local rightBox = UI.CreateInsetBox(pSet, false)
  rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
  rightBox:SetPoint("BOTTOMRIGHT", pSet, "BOTTOMRIGHT", 0, 0)

  local dTitle = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(dTitle, 20, "")
  if dTitle.SetShadowOffset then dTitle:SetShadowOffset(1, -1) end
  if dTitle.SetShadowColor then dTitle:SetShadowColor(0, 0, 0, 0.95) end
  dTitle:SetTextColor(1.0, 0.85, 0.10)
  dTitle:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 20, -20)
  f.cfgDetailTitle = dTitle

  local dTag = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(dTag, 14, "")
  dTag:SetTextColor(0.75, 0.70, 0.60)
  dTag:SetPoint("TOPLEFT", dTitle, "BOTTOMLEFT", 0, -6)
  f.cfgDetailTag = dTag

  local dDesc = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(dDesc, 15, "")
  dDesc:SetTextColor(0.92, 0.88, 0.80)
  dDesc:SetPoint("TOPLEFT", dTag, "BOTTOMLEFT", 0, -18)
  dDesc:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -20, 84)
  dDesc:SetJustifyH("LEFT")
  if dDesc.SetJustifyV then dDesc:SetJustifyV("TOP") end
  dDesc:SetWordWrap(true)
  if dDesc.SetNonSpaceWrap then dDesc:SetNonSpaceWrap(true) end
  f.cfgDetailDesc = dDesc

  local openBtn = UI.CreateButton(rightBox, "打开插件设置", 176, 46, nil, { fontSize = 15 })
  openBtn:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 20, 20)
  f.cfgOpenBtn = openBtn

  local layoutBtn = UI.CreateButton(rightBox, "调整框体位置", 168, 46, function()
    f:Hide()
    Core.EnterLayoutMode()
  end, { fontSize = 15 })
  layoutBtn:SetPoint("LEFT", openBtn, "RIGHT", 12, 0)
  f.cfgLayoutBtn = layoutBtn

  local stockOptBtn = UI.CreateButton(rightBox, "原生插件界面", 156, 46, function()
    f:Hide()
    if _G.InterfaceOptionsFrame then
      _G.InterfaceOptionsFrame:Show()
      if _G.InterfaceOptionsFrameTab2 and _G.InterfaceOptionsFrameTab2.Click then
        pcall(_G.InterfaceOptionsFrameTab2.Click, _G.InterfaceOptionsFrameTab2)
      end
    end
  end, { fontSize = 14 })
  stockOptBtn:SetPoint("LEFT", layoutBtn, "RIGHT", 12, 0)
  f.pageSettings = pSet

  -- ── 页签 2：插件管理 ──
  local pMgr = CreateFrame("Frame", nil, body)
  pMgr:SetAllPoints(body)
  local mgrTop = CreateFrame("Frame", nil, pMgr)
  mgrTop:SetHeight(42)
  mgrTop:SetPoint("TOPLEFT", pMgr, "TOPLEFT", 0, 0)
  mgrTop:SetPoint("TOPRIGHT", pMgr, "TOPRIGHT", 0, 0)

  local fAll = UI.CreateButton(mgrTop, "全部", 82, 34, function() mgrFilter = "all"; refreshManagerTab() end, { fontSize = 13 })
  fAll:SetPoint("LEFT", mgrTop, "LEFT", 0, 0)
  local fEn = UI.CreateButton(mgrTop, "已启用", 88, 34, function() mgrFilter = "enabled"; refreshManagerTab() end, { fontSize = 13 })
  fEn:SetPoint("LEFT", fAll, "RIGHT", 8, 0)
  local fDis = UI.CreateButton(mgrTop, "已禁用", 88, 34, function() mgrFilter = "disabled"; refreshManagerTab() end, { fontSize = 13 })
  fDis:SetPoint("LEFT", fEn, "RIGHT", 8, 0)

  local mgrSearch = CreateFrame("EditBox", "AnillaAddonMgrSearch", mgrTop)
  mgrSearch:SetSize(220, 34)
  mgrSearch:SetPoint("LEFT", fDis, "RIGHT", 14, 0)
  mgrSearch:SetAutoFocus(false)
  mgrSearch:SetBackdrop(UI.BACKDROP_INSET)
  mgrSearch:SetBackdropColor(0.04, 0.038, 0.035, 0.98)
  mgrSearch:SetBackdropBorderColor(0.58, 0.52, 0.44, 1)
  if mgrSearch.SetTextInsets then pcall(mgrSearch.SetTextInsets, mgrSearch, 10, 10, 0, 0) end
  UI.SetFont(mgrSearch, 15, "")
  mgrSearch:SetTextColor(1, 1, 1)
  local mgrPh = mgrSearch:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mgrPh, 14, "")
  mgrPh:SetPoint("LEFT", mgrSearch, "LEFT", 10, 0)
  mgrPh:SetTextColor(0.56, 0.52, 0.46)
  mgrPh:SetText("搜索已装插件...")
  local function updateMgrPh()
    local txt = mgrSearch:GetText() or ""
    if txt == "" and not (mgrSearch.HasFocus and mgrSearch:HasFocus()) then mgrPh:Show() else mgrPh:Hide() end
  end
  mgrSearch:SetScript("OnEditFocusGained", function() mgrPh:Hide() end)
  mgrSearch:SetScript("OnEditFocusLost", updateMgrPh)
  mgrSearch:SetScript("OnTextChanged", function() updateMgrPh(); refreshManagerTab() end)
  mgrSearch:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  f.mgrSearch = mgrSearch

  local mgrHint = mgrTop:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mgrHint, 13, "")
  mgrHint:SetPoint("RIGHT", mgrTop, "RIGHT", -4, 0)
  mgrHint:SetTextColor(0.74, 0.70, 0.62)
  mgrHint:SetText("启用/禁用插件后点「保存并重载」生效")
  f.mgrHint = mgrHint

  local mgrBox = UI.CreateInsetBox(pMgr, false)
  mgrBox:SetPoint("TOPLEFT", pMgr, "TOPLEFT", 0, -48)
  mgrBox:SetPoint("BOTTOMRIGHT", pMgr, "BOTTOMRIGHT", 0, 0)
  local mgrScroll = UI.CreateScrollBox(mgrBox, w - 52, h - 224)
  mgrScroll:SetPoint("TOPLEFT", mgrBox, "TOPLEFT", 10, -10)
  mgrScroll:SetPoint("BOTTOMRIGHT", mgrBox, "BOTTOMRIGHT", -10, 10)
  f.mgrScroll = mgrScroll
  pMgr:Hide()
  f.pageManager = pMgr

  -- ── 页签 3：抽屉与手势偏好 ──
  local pPrf = CreateFrame("Frame", nil, body)
  pPrf:SetAllPoints(body)
  local prfLeft = UI.CreateInsetBox(pPrf, false)
  prfLeft:SetPoint("TOPLEFT", pPrf, "TOPLEFT", 0, 0)
  prfLeft:SetPoint("BOTTOMRIGHT", pPrf, "BOTTOM", -5, 0)

  local plTitle = prfLeft:CreateFontString(nil, "OVERLAY")
  UI.SetFont(plTitle, 16, "")
  if plTitle.SetShadowOffset then plTitle:SetShadowOffset(1, -1) end
  if plTitle.SetShadowColor then plTitle:SetShadowColor(0, 0, 0, 0.95) end
  plTitle:SetTextColor(1.0, 0.85, 0.15)
  plTitle:SetPoint("TOPLEFT", prfLeft, "TOPLEFT", 12, -12)
  plTitle:SetText("小地图插件按钮收纳分配（实时生效）")

  local prefBtnScroll = UI.CreateScrollBox(prfLeft, (w / 2) - 40, h - 216)
  prefBtnScroll:SetPoint("TOPLEFT", prfLeft, "TOPLEFT", 10, -40)
  prefBtnScroll:SetPoint("BOTTOMRIGHT", prfLeft, "BOTTOMRIGHT", -10, 10)
  f.prefBtnScroll = prefBtnScroll

  local prfRight = UI.CreateInsetBox(pPrf, false)
  prfRight:SetPoint("TOPLEFT", pPrf, "TOP", 5, 0)
  prfRight:SetPoint("BOTTOMRIGHT", pPrf, "BOTTOMRIGHT", 0, 0)

  local prTitle = prfRight:CreateFontString(nil, "OVERLAY")
  UI.SetFont(prTitle, 16, "")
  if prTitle.SetShadowOffset then prTitle:SetShadowOffset(1, -1) end
  if prTitle.SetShadowColor then prTitle:SetShadowColor(0, 0, 0, 0.95) end
  prTitle:SetTextColor(1.0, 0.85, 0.15)
  prTitle:SetPoint("TOPLEFT", prfRight, "TOPLEFT", 14, -12)
  prTitle:SetText("纯手游交互偏好")

  local function makePrefRow(yOff, label, subText, getter, toggler)
    local row = CreateFrame("Frame", nil, prfRight)
    row:SetHeight(56)
    row:SetPoint("TOPLEFT", prfRight, "TOPLEFT", 12, yOff)
    row:SetPoint("TOPRIGHT", prfRight, "TOPRIGHT", -12, yOff)
    row:SetBackdrop(UI.BACKDROP_INSET)
    row:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
    row:SetBackdropBorderColor(0.42, 0.38, 0.33, 1)
    local t1 = row:CreateFontString(nil, "OVERLAY")
    UI.SetFont(t1, 15, "")
    if t1.SetShadowOffset then t1:SetShadowOffset(1, -1) end
    if t1.SetShadowColor then t1:SetShadowColor(0, 0, 0, 0.92) end
    t1:SetTextColor(0.96, 0.92, 0.82)
    t1:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -8)
    t1:SetText(label)
    local t2 = row:CreateFontString(nil, "OVERLAY")
    UI.SetFont(t2, 12, "")
    t2:SetTextColor(0.68, 0.64, 0.56)
    t2:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 12, 8)
    t2:SetText(subText)
    local b = UI.CreateButton(row, getter() and "已开启" or "已关闭", 84, 34, function()
      toggler()
      Core.MarkPrefsDirty()
      refreshPrefsTab()
    end, { fontSize = 13 })
    b:SetPoint("RIGHT", row, "RIGHT", -10, 0)
    return b
  end

  f.prefChecks = {
    autoClose = makePrefRow(-44, "轻点抽屉按钮后自动收起", "打开插件界面后自动让出视野", function() return Core.Prefs.autoCloseDrawer end, function() Core.Prefs.autoCloseDrawer = not Core.Prefs.autoCloseDrawer end),
    combatExit = makePrefRow(-108, "进战自动保存并退出布局编辑", "防止开怪时编辑网格遮挡战斗技能", function() return Core.Prefs.combatExitLayout end, function() Core.Prefs.combatExitLayout = not Core.Prefs.combatExitLayout end),
    longPress = makePrefRow(-172, "长按插件框体弹出快捷操作卡", "长按 0.45 秒打开菜单、设置或移动位置", function() return Core.Prefs.longPressBubble end, function() Core.Prefs.longPressBubble = not Core.Prefs.longPressBubble end),
    snap = makePrefRow(-236, "插件布局拖动开启网格吸附", "自动对齐 16px 网格，排版更整齐", function() return Core.Prefs.layoutSnap end, function() Core.Prefs.layoutSnap = not Core.Prefs.layoutSnap end),
  }

  local prfLayoutBtn = UI.CreateButton(prfRight, "进入插件布局编辑模式", 216, 44, function()
    f:Hide()
    Core.EnterLayoutMode()
  end, { fontSize = 14 })
  prfLayoutBtn:SetPoint("BOTTOMLEFT", prfRight, "BOTTOMLEFT", 14, 16)
  pPrf:Hide()
  f.pagePrefs = pPrf

  -- 底部统一栏
  local reloadBtn = UI.CreateButton(f, "保存并重载 (/reload)", 186, 42, function()
    if ReloadUI then pcall(ReloadUI) end
  end, { fontSize = 14 })
  reloadBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -148, 12)
  reloadBtn:Disable()
  f.reloadBtn = reloadBtn

  local doneBtn = UI.CreateButton(f, "完 成", 120, 42, function() f:Hide() end, { fontSize = 14 })
  doneBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -16, 12)

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  hub = f
  return f
end

function UI.OpenAddonHub(initialTab)
  if Core.CloseDrawer then pcall(Core.CloseDrawer) end
  if Core.HideContextBubble then pcall(Core.HideContextBubble) end
  local f = ensureAddonHub()
  f:Show()
  switchHubTab(initialTab or "settings")
end

--------------------------------------------------------------------------------
-- 4. 暴雪原生 InterfaceOptionsFrame 移动端安全区与热区增强
--------------------------------------------------------------------------------
local function enhanceInterfaceOptions()
  local f = _G.InterfaceOptionsFrame
  if not f then return end
  pcall(function()
    local w, h = UI.SafeSize(1020, 668)
    f:SetClampedToScreen(true)
    if (f:GetWidth() or 0) > w then f:SetWidth(w) end
    if (f:GetHeight() or 0) > h then f:SetHeight(h) end
    f:ClearAllPoints()
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

    -- 仅补充增强插件子列表行高与滚轮滑屏（基础分类列表与底部确定/取消大键已由 16_achievement_macro_options.lua 统一处理）
    for i = 1, 24 do
      local b = _G["InterfaceOptionsFrameAddOnsButton" .. i]
      if b and b.SetHeight and (b:GetHeight() or 0) < 28 then
        b:SetHeight(28)
      end
    end
    for _, listName in ipairs({ "InterfaceOptionsFrameCategoriesList", "InterfaceOptionsFrameAddOnsList" }) do
      local sf = _G[listName]
      if sf and sf.EnableMouseWheel then sf:EnableMouseWheel(true) end
    end
  end)
end

if _G.InterfaceOptionsFrame and _G.InterfaceOptionsFrame.HookScript and not ANILLA_IOPT_HOOKED then
  ANILLA_IOPT_HOOKED = true
  _G.InterfaceOptionsFrame:HookScript("OnShow", enhanceInterfaceOptions)
end

--------------------------------------------------------------------------------
-- 5. AceGUI-3.0 / AceConfigDialog-3.0 通用无侵入移动端增强（兼容 DragonUI_Options）
--------------------------------------------------------------------------------
local aceGuiHooked = false

local function clampAceWindow(frame)
  if not frame or not frame.GetWidth then return end
  pcall(function()
    frame:SetClampedToScreen(true)
    local safeW, safeH = UI.SafeSize(1240, 688)
    local curW = frame:GetWidth() or 700
    local curH = frame:GetHeight() or 500
    if curW < 200 then curW = 700 end
    if curH < 200 then curH = 500 end
    -- 等比将整个 AceGUI 配置窗放大以填满手机横屏安全区（上限 1.36x）：
    -- 既同步放大左树/页签/勾选框/下拉框/滑条与文字热区，又 100% 保持原插件精巧布局零溢出、零重叠！
    local fitScale = math.min(safeW / curW, safeH / curH)
    local targetScale = math.max(0.85, math.min(1.36, fitScale))
    if frame.SetScale then
      frame:SetScale(targetScale)
    end
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 2)
  end)
end

local function shiftParentForIme(widgetFrame, up)
  local cur = widgetFrame
  local root = nil
  for _ = 1, 10 do
    if not cur or not cur.GetParent then break end
    local p = cur:GetParent()
    if p == UIParent then root = cur; break end
    cur = p
  end
  if not root or not root.SetPoint then return end
  pcall(function()
    local sc = (root.GetScale and root:GetScale()) or 1.0
    if sc < 0.1 then sc = 1.0 end
    if up then
      if not root.__anillaImeShifted then
        root.__anillaImeShifted = true
        root:ClearAllPoints()
        root:SetPoint("CENTER", UIParent, "CENTER", 0, 112 / sc)
      end
    elseif root.__anillaImeShifted then
      root.__anillaImeShifted = nil
      root:ClearAllPoints()
      root:SetPoint("CENTER", UIParent, "CENTER", 0, 2)
    end
  end)
end

local function enhanceAceWidget(widgetType, widget)
  if type(widget) ~= "table" or widget.__anillaEnhanced then return end
  widget.__anillaEnhanced = true
  local wf = widget.frame

  if (widgetType == "Frame" or widgetType == "Window") and wf then
    activeAceFrames[wf] = true
    clampAceWindow(wf)
    if wf.HookScript then
      wf:HookScript("OnShow", function(self) clampAceWindow(self) end)
      wf:HookScript("OnSizeChanged", function(self)
        if not self.__anillaSizing then
          self.__anillaSizing = true
          clampAceWindow(self)
          self.__anillaSizing = nil
        end
      end)
    end
    if widget.closebutton and widget.closebutton.SetHeight then
      widget.closebutton:SetHeight(28)
    end
  elseif (widgetType == "ScrollFrame" or widgetType == "TreeGroup") and wf then
    -- 仅开启单指滚轮滑屏，严禁破坏性篡改 TreeGroup 单行高度（否则会导致左树底部 8 行溢穿出窗口）
    if widget.scrollframe and widget.scrollframe.EnableMouseWheel then
      widget.scrollframe:EnableMouseWheel(true)
    end
    if widget.treeframe and widget.treeframe.EnableMouseWheel then
      widget.treeframe:EnableMouseWheel(true)
    end
    -- 手机无鼠标悬停：关闭 TreeGroup 冗余悬停提示框，避免点击后小黑条滞留盖住右侧页签（兼容对象池 OnAcquire 复用）
    if widgetType == "TreeGroup" and type(widget.EnableButtonTooltips) == "function" then
      pcall(widget.EnableButtonTooltips, widget, false)
      local origEnableTT = widget.EnableButtonTooltips
      widget.EnableButtonTooltips = function(self)
        return origEnableTT(self, false)
      end
    end
  elseif widgetType == "Slider" and widget.slider and wf then
    local sl = widget.slider
    -- 将滑条左右两端各内缩 24px，把 − / + 步进按钮精准放在滑条轨道正左/正右两侧，
    -- 彻底避免盖住下方 lowtext / hightext 数值与 editbox！
    local function layoutSliderTrack()
      if widget.label then
        sl:ClearAllPoints()
        sl:SetPoint("TOP", widget.label, "BOTTOM", 0, -1)
        sl:SetPoint("LEFT", wf, "LEFT", 24, 0)
        sl:SetPoint("RIGHT", wf, "RIGHT", -24, 0)
      end
    end
    layoutSliderTrack()
    local function stepSlider(dir)
      if widget.disabled or not sl.GetMinMaxValues or not sl.GetValue then return end
      local lo, hi = sl:GetMinMaxValues()
      local cur = sl:GetValue() or lo or 0
      local step = (sl.GetValueStep and sl:GetValueStep()) or 0
      if not step or step <= 0 then
        step = ((hi or 1) - (lo or 0)) / 20
        if step <= 0 then step = 1 end
      end
      local nv = cur + dir * step
      if lo and nv < lo then nv = lo end
      if hi and nv > hi then nv = hi end
      sl:SetValue(nv)
      if widget.Fire then
        pcall(widget.Fire, widget, "OnValueChanged", nv)
        pcall(widget.Fire, widget, "OnMouseUp", nv)
      end
    end
    if not widget.__anillaSteppers then
      widget.__anillaSteppers = true
      local bM = UI.CreateButton(wf, "-", 20, 18, function() stepSlider(-1) end, { fontSize = 13 })
      bM:SetPoint("RIGHT", sl, "LEFT", -2, 0)
      if bM.SetHitRectInsets then bM:SetHitRectInsets(-4, -2, -6, -6) end
      local bP = UI.CreateButton(wf, "+", 20, 18, function() stepSlider(1) end, { fontSize = 13 })
      bP:SetPoint("LEFT", sl, "RIGHT", 2, 0)
      if bP.SetHitRectInsets then bP:SetHitRectInsets(-2, -4, -6, -6) end
    end
  elseif widgetType == "EditBox" and widget.editbox then
    local eb = widget.editbox
    if eb.HookScript then
      eb:HookScript("OnEditFocusGained", function(self) shiftParentForIme(self, true) end)
      eb:HookScript("OnEditFocusLost", function(self) shiftParentForIme(self, false) end)
    end
  elseif widgetType == "Dropdown-Pullout" and wf then
    wf:SetClampedToScreen(true)
    if widget.scrollFrame and widget.scrollFrame.EnableMouseWheel then
      widget.scrollFrame:EnableMouseWheel(true)
    end
  end
end

local function tryHookAceGui()
  if aceGuiHooked or not _G.LibStub then return end
  local ok, aceGui = pcall(_G.LibStub, "AceGUI-3.0", true)
  if not ok or type(aceGui) ~= "table" or type(aceGui.Create) ~= "function" then return end
  aceGuiHooked = true
  local origCreate = aceGui.Create
  aceGui.Create = function(self, widgetType, ...)
    local widget = origCreate(self, widgetType, ...)
    if widget then
      pcall(enhanceAceWidget, widgetType, widget)
    end
    return widget
  end
end

--------------------------------------------------------------------------------
-- 6. 手游化 ColorPickerFrame（放大确认/取消键 + 10 枚高频魔兽快捷色块）
--------------------------------------------------------------------------------
local colorPalette = {
  { 0.85, 0.22, 0.16 }, { 0.90, 0.50, 0.13 }, { 1.00, 0.82, 0.00 }, { 0.18, 0.80, 0.44 }, { 0.10, 0.74, 0.61 },
  { 0.20, 0.60, 0.86 }, { 0.61, 0.35, 0.71 }, { 0.96, 0.55, 0.79 }, { 0.95, 0.95, 0.95 }, { 0.58, 0.60, 0.62 },
}

local function enhanceColorPicker()
  local cp = _G.ColorPickerFrame
  if not cp then return end
  cp:SetClampedToScreen(true)
  if cp.__anillaEnhanced then return end
  cp.__anillaEnhanced = true

  pcall(function()
    if (cp:GetHeight() or 200) < 268 then
      cp:SetHeight((cp:GetHeight() or 200) + 52)
    end
    if _G.ColorPickerOkayButton then
      _G.ColorPickerOkayButton:SetSize(136, 36)
    end
    if _G.ColorPickerCancelButton then
      _G.ColorPickerCancelButton:SetSize(136, 36)
    end
    local bar = CreateFrame("Frame", "AnillaColorSwatches", cp)
    bar:SetSize(316, 30)
    bar:SetPoint("BOTTOM", cp, "BOTTOM", 0, 50)
    for i, rgb in ipairs(colorPalette) do
      local sw = CreateFrame("Button", nil, bar)
      sw:SetSize(26, 26)
      sw:SetPoint("LEFT", bar, "LEFT", (i - 1) * 32, 0)
      sw:SetBackdrop(UI.BACKDROP_INSET)
      sw:SetBackdropBorderColor(0.85, 0.80, 0.70, 1)
      local tex = sw:CreateTexture(nil, "ARTWORK")
      tex:SetPoint("TOPLEFT", sw, "TOPLEFT", 2, -2)
      tex:SetPoint("BOTTOMRIGHT", sw, "BOTTOMRIGHT", -2, 2)
      tex:SetTexture("Interface\\Buttons\\WHITE8X8")
      tex:SetVertexColor(rgb[1], rgb[2], rgb[3], 1)
      sw:SetScript("OnClick", function()
        if cp.SetColorRGB then
          pcall(cp.SetColorRGB, cp, rgb[1], rgb[2], rgb[3])
        end
      end)
    end
  end)
end

if _G.ColorPickerFrame and _G.ColorPickerFrame.HookScript and not ANILLA_CP_HOOKED then
  ANILLA_CP_HOOKED = true
  _G.ColorPickerFrame:HookScript("OnShow", enhanceColorPicker)
end

-- 监听延迟加载插件，第一时间挂载 AceGUI Hook
local settingsWatch = CreateFrame("Frame")
settingsWatch:RegisterEvent("PLAYER_ENTERING_WORLD")
settingsWatch:RegisterEvent("ADDON_LOADED")
settingsWatch:SetScript("OnEvent", function()
  tryHookAceGui()
  if _G.InterfaceOptionsFrame and _G.InterfaceOptionsFrame.HookScript and not ANILLA_IOPT_HOOKED then
    ANILLA_IOPT_HOOKED = true
    _G.InterfaceOptionsFrame:HookScript("OnShow", enhanceInterfaceOptions)
  end
end)
tryHookAceGui()
