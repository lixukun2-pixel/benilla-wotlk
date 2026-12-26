-- DRWOW Mobile UI P3 · 15 飞行路线双栏窗口（TaxiFrame）与纯原生大地图底部触控条（WorldMapFrame）
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红风格。
-- 共存规则（双项均采用策略 A，严格尊重 ec4715c 恢复的巨龙 UI 大地图与 4x 高清飞行图）：
--   · 飞行路线：检测到 DragonUI taxiframe 启用时严格退让显示巨龙 4x 超清飞行图；无巨龙 UI 时启用本双栏直飞窗。
--   · 世界大地图：检测到 DragonUI worldmap 启用时严格退让显示巨龙现代大地图；无巨龙 UI 时外挂底部触控增强条。

if ANILLA_P3_TAXI_MAP_BOOTED then return end
ANILLA_P3_TAXI_MAP_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local function syncStockSuppress(frame, activeFn)
  if not frame then return end
  if not frame.__anillaSuppHook and frame.HookScript then
    frame.__anillaSuppHook = true
    frame:HookScript("OnShow", function(self)
      if activeFn() then
        self:SetAlpha(0)
        self:ClearAllPoints()
        self:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2500, 2500)
        if self.EnableMouse then self:EnableMouse(false) end
      else
        self:SetAlpha(1)
        if self.EnableMouse then self:EnableMouse(true) end
      end
    end)
  end
  if activeFn() then
    frame:SetAlpha(0)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2500, 2500)
    if frame.EnableMouse then frame:EnableMouse(false) end
  else
    frame:SetAlpha(1)
    if frame.EnableMouse then frame:EnableMouse(true) end
  end
end

--------------------------------------------------------------------------------
-- PART A: 飞行路线双栏窗口（AnillaTaxiFrame，策略 A）
--------------------------------------------------------------------------------
local txf = nil
local txState = {
  query = "",
  selIdx = nil,
}

local function shouldUseAnillaTaxi()
  return not UI.YieldIfDuiActive("taxiframe")
end

local function refreshTaxi()
  if not txf or not txf:IsShown() then return end
  txf.moneyText:SetText("余额: " .. UI.FormatMoney(GetMoney and GetMoney() or 0))

  -- 刷新原版大陆飞行底图
  if SetTaxiMap and txf.mapTex then
    pcall(SetTaxiMap, txf.mapTex)
  end

  local n = NumTaxiNodes and NumTaxiNodes() or 0
  local curName = "当前位置"
  local reachable = {}
  local qlow = string.lower(txState.query or "")
  local mapW = txf.mapBox:GetWidth() or 540
  local mapH = txf.mapBox:GetHeight() or 560

  for i = 1, n do
    local nType = TaxiNodeGetType and TaxiNodeGetType(i) or "NONE"
    local name = TaxiNodeName and TaxiNodeName(i) or ("航点 #" .. i)
    local x, y = 0.5, 0.5
    if TaxiNodePosition then x, y = TaxiNodePosition(i) end
    local cost = (TaxiNodeCost and TaxiNodeCost(i)) or 0

    if nType == "CURRENT" then curName = name end
    if nType == "REACHABLE" then
      if qlow == "" or string.find(string.lower(name), qlow, 1, true) then
        reachable[#reachable + 1] = { idx = i, name = name, cost = cost }
      end
    end

    -- 地图大热区节点（30×30，点击仅选中预览，绝不一点就秒飞！）
    local pin = txf.pinPool[i]
    if not pin then
      pin = CreateFrame("Button", nil, txf.mapBox)
      pin:SetSize(30, 30)
      local tex = pin:CreateTexture(nil, "ARTWORK")
      tex:SetAllPoints(pin)
      pin.icon = tex
      local glow = pin:CreateTexture(nil, "OVERLAY")
      glow:SetSize(44, 44); glow:SetPoint("CENTER", pin, "CENTER", 0, 0)
      glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
      glow:SetBlendMode("ADD"); glow:SetVertexColor(1.0, 0.86, 0.15, 0.95); glow:Hide()
      pin.glow = glow
      txf.pinPool[i] = pin
    end
    if nType ~= "NONE" and x and y then
      pin:ClearAllPoints()
      pin:SetPoint("CENTER", txf.mapBox, "BOTTOMLEFT", x * mapW, y * mapH)
      if nType == "CURRENT" then
        pin.icon:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Icon-Green")
        pin.glow:Hide()
      elseif nType == "REACHABLE" then
        pin.icon:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Icon-Yellow")
        if txState.selIdx == i then pin.glow:Show() else pin.glow:Hide() end
      else
        pin.icon:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Icon-Gray")
        pin.glow:Hide()
      end
      pin:SetScript("OnClick", function()
        if nType == "REACHABLE" then
          txState.selIdx = i
          refreshTaxi()
        elseif nType == "CURRENT" then
          UI.Toast("当前位置：" .. name, 0.35, 1.0, 0.42)
        else
          UI.Toast("尚未解锁航线：" .. name, 0.85, 0.72, 0.45)
        end
      end)
      pin:Show()
    else
      pin:Hide()
    end
  end
  for i = n + 1, #txf.pinPool do txf.pinPool[i]:Hide() end

  txf.titleText:SetText("飞行管理员 · " .. curName)

  -- 右侧可达航点搜索列表
  table.sort(reachable, function(a, b) return a.cost < b.cost end)
  local selInfo = nil
  for _, r in ipairs(reachable) do
    if r.idx == txState.selIdx then selInfo = r; break end
  end
  if not selInfo and reachable[1] then
    txState.selIdx = reachable[1].idx
    selInfo = reachable[1]
    -- 同步高亮左侧选中的地图大点
    if txf.pinPool[selInfo.idx] then txf.pinPool[selInfo.idx].glow:Show() end
  end

  local content = txf.listScroll.content
  local cw = (txf.listScroll:GetWidth() or 430) - 14
  local rowH = 48
  for k, r in ipairs(reachable) do
    local row = txf.rowPool[k]
    if not row then
      row = CreateFrame("Button", nil, content)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local nf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 14, "OUTLINE"); nf:SetJustifyH("LEFT")
      nf:SetPoint("LEFT", row, "LEFT", 12, 0); nf:SetPoint("RIGHT", row, "RIGHT", -96, 0)
      row.nameText = nf
      local cf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cf, 13, "OUTLINE"); cf:SetJustifyH("RIGHT")
      cf:SetPoint("RIGHT", row, "RIGHT", -12, 0)
      row.costText = cf
      txf.rowPool[k] = row
    end
    row:SetSize(cw, rowH)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))
    local isSel = (txState.selIdx == r.idx)
    row:SetBackdropColor(isSel and 0.25 or 0.10, isSel and 0.19 or 0.09, isSel and 0.12 or 0.08, 0.96)
    row:SetBackdropBorderColor(isSel and 1.0 or 0.38, isSel and 0.84 or 0.34, isSel and 0.15 or 0.30, 1)
    row.nameText:SetText(r.name)
    row.nameText:SetTextColor(isSel and 1.0 or 0.94, isSel and 0.88 or 0.90, isSel and 0.18 or 0.80)
    row.costText:SetText(r.cost > 0 and UI.FormatMoney(r.cost) or "免费")
    row.costText:SetTextColor(1, 0.92, 0.72)
    row:SetScript("OnClick", function()
      txState.selIdx = r.idx
      refreshTaxi()
    end)
    row:Show()
  end
  for k = #reachable + 1, #txf.rowPool do txf.rowPool[k]:Hide() end
  txf.listScroll:SetContentHeight(#reachable * (rowH + 4) + 10)

  if selInfo then
    txf.selText:SetText("已选目的地：" .. selInfo.name .. "  ·  航费 " .. (selInfo.cost > 0 and UI.FormatMoney(selInfo.cost) or "免费"))
    local money = GetMoney and GetMoney() or 0
    if money >= selInfo.cost then
      txf.btnFly:SetText("起 飞 前 往 此 地")
      txf.btnFly:Enable()
    else
      txf.btnFly:SetText("金币不足")
      txf.btnFly:Disable()
    end
  else
    txf.selText:SetText("暂无可直达的目的地")
    txf.btnFly:SetText("无可飞航点")
    txf.btnFly:Disable()
  end
end

local function ensureTaxiFrame()
  if txf then return txf end
  local W, H = UI.SafeSize(1060, 660)
  local f = CreateFrame("Frame", "AnillaTaxiFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 8)
  UI.ApplyWindowStyle(f, {
    title = "飞行管理员",
    portraitTex = "Interface\\Icons\\Ability_Mount_Gryphon_01",
    onClose = function(self)
      self:Hide()
      if CloseTaxiMap then pcall(CloseTaxiMap) end
    end,
  })

  local mTxt = f.header:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mTxt, 14, "OUTLINE"); mTxt:SetTextColor(1, 0.92, 0.72)
  mTxt:SetPoint("RIGHT", f.closeBtn, "LEFT", -14, 0)
  f.moneyText = mTxt

  local leftW = math.floor((W - 34) * 0.54)
  local rightW = W - 34 - leftW

  -- 左侧经典飞行路线地图容器
  local mapBox = UI.CreateInsetBox(f, false)
  mapBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  mapBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  mapBox:SetWidth(leftW)
  local mTex = mapBox:CreateTexture(nil, "BACKGROUND")
  mTex:SetPoint("TOPLEFT", mapBox, "TOPLEFT", 4, -4)
  mTex:SetPoint("BOTTOMRIGHT", mapBox, "BOTTOMRIGHT", -4, 4)
  f.mapBox = mapBox
  f.mapTex = mTex
  f.pinPool = {}

  -- 右侧搜索 + 航点列表 + 两段式确认起飞
  local rBox = UI.CreateInsetBox(f, false)
  rBox:SetPoint("TOPLEFT", mapBox, "TOPRIGHT", 10, 0)
  rBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  local search = CreateFrame("EditBox", "AnillaTaxiSearchBox", rBox)
  search:SetSize(rightW - 20, 34)
  search:SetPoint("TOPLEFT", rBox, "TOPLEFT", 10, -10)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  search:SetTextInsets(8, 8, 0, 0)
  UI.SetFont(search, 14, ""); search:SetTextColor(1, 1, 1)
  search:SetScript("OnTextChanged", function(self) txState.query = self:GetText() or ""; refreshTaxi() end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  f.listScroll = UI.CreateScrollBox(rBox, rightW - 14, H - 230)
  f.listScroll:SetPoint("TOPLEFT", rBox, "TOPLEFT", 7, -50)
  f.listScroll:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -7, 102)
  f.rowPool = {}

  f.selText = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.selText, 13, "OUTLINE"); f.selText:SetTextColor(1, 0.88, 0.35)
  f.selText:SetPoint("BOTTOM", rBox, "BOTTOM", 0, 68)
  f.selText:SetWidth(rightW - 24)

  f.btnFly = UI.CreateButton(rBox, "起 飞 前 往 此 地", rightW - 24, 48, function()
    if txState.selIdx and TakeTaxiNode then
      pcall(TakeTaxiNode, txState.selIdx)
    end
  end, { fontSize = 16 })
  f.btnFly:SetPoint("BOTTOM", rBox, "BOTTOM", 0, 12)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseTaxiMap then pcall(CloseTaxiMap) end
    end,
  })
  txf = f
  return f
end

local txevt = CreateFrame("Frame")
txevt:RegisterEvent("TAXIMAP_OPENED")
txevt:RegisterEvent("TAXIMAP_CLOSED")
txevt:RegisterEvent("PLAYER_MONEY")
txevt:SetScript("OnEvent", function(_, event)
  if event == "TAXIMAP_OPENED" then
    local useNative = shouldUseAnillaTaxi()
    syncStockSuppress(_G.TaxiFrame, shouldUseAnillaTaxi)
    if not useNative then
      if txf and txf:IsShown() then txf:Hide() end
      return
    end
    txState.selIdx = nil
    txState.query = ""
    ensureTaxiFrame():Show()
    refreshTaxi()
  elseif event == "TAXIMAP_CLOSED" then
    if txf and txf:IsShown() then txf:Hide() end
  elseif txf and txf:IsShown() then
    refreshTaxi()
  end
end)

--------------------------------------------------------------------------------
-- PART B: 纯原生世界大地图底部轻量触控条（策略 A：有巨龙 UI worldmap 时完全退让！）
--------------------------------------------------------------------------------
local wmBar = nil

local function isDragonWorldMapEnabled()
  local dui = _G.DragonUI
  if dui and dui.WorldMap and type(dui.WorldMap.IsApplied) == "function" then
    local ok, app = pcall(dui.WorldMap.IsApplied)
    if ok and app then return true end
  end
  return UI.YieldIfDuiActive("worldmap", "DragonUIWorldMapBorder")
end

local function ensureWorldMapBar()
  if wmBar or not WorldMapFrame then return wmBar end
  local bar = CreateFrame("Frame", "AnillaWorldMapBar", WorldMapFrame)
  bar:SetHeight(44)
  bar:SetPoint("TOPLEFT", WorldMapFrame, "BOTTOMLEFT", 6, -2)
  bar:SetPoint("TOPRIGHT", WorldMapFrame, "BOTTOMRIGHT", -6, -2)
  bar:SetBackdrop(UI.BACKDROP_INSET)
  bar:SetBackdropColor(0.09, 0.08, 0.075, 0.96)
  bar:SetBackdropBorderColor(0.68, 0.62, 0.50, 1)

  -- 返回上级大陆/世界（解决手机难触发右键缩出的核心痛点）
  local bOut = UI.CreateButton(bar, "返回上层", 104, 34, function()
    if GetCurrentMapZone and GetCurrentMapZone() > 0 then
      if SetMapZoom and GetCurrentMapContinent then pcall(SetMapZoom, GetCurrentMapContinent()) end
    elseif GetCurrentMapContinent and GetCurrentMapContinent() > 0 then
      if SetMapZoom then pcall(SetMapZoom, 0) end
    elseif SetMapZoom then
      pcall(SetMapZoom, -1)
    end
  end, { fontSize = 13 })
  bOut:SetPoint("LEFT", bar, "LEFT", 8, 0)

  local bHere = UI.CreateButton(bar, "回到当前位置", 122, 34, function()
    if SetMapToCurrentZone then pcall(SetMapToCurrentZone) end
  end, { fontSize = 13 })
  bHere:SetPoint("LEFT", bOut, "RIGHT", 8, 0)

  local bPoi = UI.CreateButton(bar, "任务点: 开", 104, 34, function(self)
    local cur = GetCVarBool and GetCVarBool("questPOI")
    local nxt = not cur
    if SetCVar then pcall(SetCVar, "questPOI", nxt and "1" or "0") end
    if WorldMapFrame_UpdateMap then pcall(WorldMapFrame_UpdateMap) end
    self:SetText(nxt and "任务点: 开" or "任务点: 关")
  end, { fontSize = 13 })
  bPoi:SetPoint("LEFT", bHere, "RIGHT", 8, 0)
  bar.btnPoi = bPoi

  local coords = bar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(coords, 14, "OUTLINE"); coords:SetTextColor(1, 0.88, 0.35)
  coords:SetPoint("CENTER", bar, "CENTER", 50, 0)
  coords:SetText("玩家坐标: --, --")
  bar.coordsText = coords

  local bClose = UI.CreateButton(bar, "关闭地图", 100, 34, function()
    if HideUIPanel and WorldMapFrame then
      pcall(HideUIPanel, WorldMapFrame)
    elseif WorldMapFrame then
      WorldMapFrame:Hide()
    end
  end, { fontSize = 13 })
  bClose:SetPoint("RIGHT", bar, "RIGHT", -8, 0)

  bar._elapsed = 0
  bar:SetScript("OnUpdate", function(self, dt)
    if not self:IsShown() then return end
    self._elapsed = self._elapsed + dt
    if self._elapsed < 0.25 then return end
    self._elapsed = 0
    if GetPlayerMapPosition then
      local px, py = GetPlayerMapPosition("player")
      if px and py and (px > 0 or py > 0) then
        self.coordsText:SetText(string.format("玩家坐标: %.1f, %.1f", px * 100, py * 100))
      else
        self.coordsText:SetText("玩家坐标: --, --")
      end
    end
  end)

  bar:Hide()
  wmBar = bar
  return bar
end

if WorldMapFrame and WorldMapFrame.HookScript and not WorldMapFrame.__anillaP3BarHook then
  WorldMapFrame.__anillaP3BarHook = true

  local function applyMobileWorldMapScale()
    if not WorldMapFrame or not WorldMapFrame:IsShown() then return end
    if InCombatLockdown and InCombatLockdown() then return end
    pcall(function()
      local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
      local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
      local w = (WorldMapFrame.GetWidth and WorldMapFrame:GetWidth()) or 0
      local h = (WorldMapFrame.GetHeight and WorldMapFrame:GetHeight()) or 0
      if w < 100 or h < 100 then return end
      if isDragonWorldMapEnabled() then
        -- 巨龙 UI 现代大地图窗口态默认仅 ~702×534，在手机屏显小；动态等比放大至铺满约 88% 安全屏高（最大化态不二次放大）
        local isMax = _G.DragonUI and _G.DragonUI.WorldMap
          and type(_G.DragonUI.WorldMap.Config) == "function"
          and _G.DragonUI.WorldMap:Config().maximized
        local targetScale = 1.0
        if not isMax and h < uiH * 0.80 then
          local maxH = uiH - 46
          local maxW = uiW - 76
          targetScale = math.min(1.34, maxH / h, maxW / w)
          if targetScale < 1.04 then targetScale = 1.0 end
        end
        if WorldMapFrame.SetScale then
          local cur = WorldMapFrame.GetScale and WorldMapFrame:GetScale() or 1.0
          if math.abs(cur - targetScale) > 0.015 then
            WorldMapFrame:SetScale(targetScale)
          end
        end
        if targetScale > 1.01 and WorldMapFrame.ClearAllPoints then
          WorldMapFrame:ClearAllPoints()
          WorldMapFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 4)
        end
      else
        -- 纯原生窗口化大地图：从 1.30 放大至动态铺满约 84% 安全屏高（下方留足 48px 给底部触控条）
        local maxH = uiH - 94
        local maxW = uiW - 76
        local targetScale = math.min(1.62, math.max(1.42, math.min(maxH / h, maxW / w)))
        if WorldMapFrame.SetScale then
          WorldMapFrame:SetScale(targetScale)
        end
        if not (WorldMapFrame.IsUserPlaced and WorldMapFrame:IsUserPlaced()) then
          WorldMapFrame:ClearAllPoints()
          WorldMapFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 18)
        end
      end
    end)
  end

  WorldMapFrame:HookScript("OnShow", function()
    local bar = ensureWorldMapBar()
    if bar then
      if isDragonWorldMapEnabled() then
        -- 严格尊重 ec4715c：启用巨龙 UI 现代大地图时彻底退让不挂载原生底条
        bar:Hide()
      else
        local poiOn = (not GetCVarBool) or GetCVarBool("questPOI")
        bar.btnPoi:SetText(poiOn and "任务点: 开" or "任务点: 关")
        bar:Show()
      end
    end
    applyMobileWorldMapScale()
  end)

  if hooksecurefunc then
    pcall(hooksecurefunc, "WorldMapFrame_UpdateMap", function()
      if WorldMapFrame and WorldMapFrame:IsShown() then
        applyMobileWorldMapScale()
      end
    end)
  end
end
