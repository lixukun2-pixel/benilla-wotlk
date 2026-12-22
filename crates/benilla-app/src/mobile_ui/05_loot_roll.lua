-- DRWOW Mobile UI P0 · 05 拾取浮窗与团队 Roll 点（非阻塞轻量战斗浮层）
-- 纯原生 3.3.5a API，经典魔兽石铁暗红风格；完全不隐藏战斗 HUD，独立容器彻底免疫 lootroll.lua。

if ANILLA_P0_LOOT_BOOTED then return end
ANILLA_P0_LOOT_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

--------------------------------------------------------------------------------
-- A. 非阻塞轻量拾取浮窗（AnillaLootFrame）+ 25人团分装选择器
--------------------------------------------------------------------------------
if UI.ShouldTakeOver("loot_skin") then
  local lf = nil
  local mlFrame = nil
  local activeMlSlot = nil
  local activeLootCmpSlot = nil

  local function clampLootPos(f, lx, ly)
    local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1280
    local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 720
    local fw = (f and f.GetWidth and f:GetWidth()) or 388
    local fh = (f and f.GetHeight and f:GetHeight()) or 200
    local maxX = math.max(8, uiW - fw - 8)
    local minY = -math.max(120, uiH - math.max(138, fh) - 8)
    lx = math.floor(math.max(8, math.min(maxX, tonumber(lx) or 58)) + 0.5)
    ly = math.floor(math.max(minY, math.min(-8, tonumber(ly) or -110)) + 0.5)
    return lx, ly
  end

  local function applyLootPos(f)
    if not f then return end
    local lx, ly = clampLootPos(f, ANILLA_LOOT_X, ANILLA_LOOT_Y)
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", lx, ly)
  end

  local function startLootDrag(f)
    if not f or f._moving then return end
    UI.HideCompare()
    activeLootCmpSlot = nil
    f._moving = true
    pcall(f.StartMoving, f)
  end

  local function stopAndSaveLootPos(f)
    if not f or not f._moving then return end
    f._moving = false
    pcall(f.StopMovingOrSizing, f)
    local left = f.GetLeft and f:GetLeft()
    local top = f.GetTop and f:GetTop()
    local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 720
    if left and top and uiH then
      local lx, ly = clampLootPos(f, left, top - uiH)
      ANILLA_LOOT_X = lx
      ANILLA_LOOT_Y = ly
      f:ClearAllPoints()
      f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", lx, ly)
    end
  end

  local function bindLootDrag(region, targetFrame, onlyWhenNotScrollable)
    if not region or not targetFrame then return end
    if region.EnableMouse then region:EnableMouse(true) end
    if region.RegisterForDrag then region:RegisterForDrag("LeftButton") end
    if region.SetScript then
      region:SetScript("OnDragStart", function()
        if onlyWhenNotScrollable and targetFrame.scroll and targetFrame.scroll.GetVerticalScrollRange then
          local rng = targetFrame.scroll:GetVerticalScrollRange() or 0
          if rng > 2 then return end
        end
        startLootDrag(targetFrame)
      end)
      region:SetScript("OnDragStop", function() stopAndSaveLootPos(targetFrame) end)
    end
    if region.HookScript then
      region:HookScript("OnMouseUp", function() stopAndSaveLootPos(targetFrame) end)
    end
  end

  local function toggleLootCompare(slot)
    if not lf or not slot then return end
    if LootSlotIsCoin and LootSlotIsCoin(slot) then
      UI.HideCompare()
      activeLootCmpSlot = nil
      if LootSlot then pcall(LootSlot, slot) end
      return
    end
    if UI.IsCompareShown and UI.IsCompareShown() and activeLootCmpSlot == slot then
      UI.HideCompare()
      activeLootCmpSlot = nil
      return
    end
    local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1280
    local cx = (lf.GetCenter and lf:GetCenter()) or 260
    local side = (cx > uiW * 0.52) and "LEFT" or "RIGHT"
    local link = GetLootSlotLink and GetLootSlotLink(slot)
    local shown = UI.ShowCompare(lf, function(tt) tt:SetLootItem(slot) end, side, { link = link, compareOnly = false })
    if shown then
      activeLootCmpSlot = slot
    else
      activeLootCmpSlot = nil
    end
  end

  UI.ApplyLootPos = function()
    if lf and not lf._moving then
      applyLootPos(lf)
    end
  end

  local function openMasterLootPicker(slot)
    activeMlSlot = slot
    if not mlFrame then
      local f = CreateFrame("Frame", "AnillaMasterLootFrame", UIParent)
      f:SetSize(460, 440)
      f:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
      UI.ApplyWindowStyle(f, { title = "队长分配 · 选择获得者", portrait = false, strata = "DIALOG", headerH = 46 })
      f.scroll = UI.CreateScrollBox(f, 432, 368)
      f.scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -60)
      f.scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 12)
      f.pool = {}
      f:Hide()
      mlFrame = f
    end
    local cands = {}
    for ci = 1, 40 do
      local cname = GetMasterLootCandidate and GetMasterLootCandidate(ci)
      if cname then cands[#cands + 1] = { idx = ci, name = cname } end
    end
    local content = mlFrame.scroll.content
    local colW = 202
    for i, cd in ipairs(cands) do
      local b = mlFrame.pool[i]
      if not b then
        b = UI.CreateButton(content, "", colW, 40, function(self)
          if activeMlSlot and GiveMasterLoot then
            pcall(GiveMasterLoot, activeMlSlot, self._candIdx)
          end
          mlFrame:Hide()
        end, { fontSize = 14 })
        mlFrame.pool[i] = b
      end
      local col = (i - 1) % 2
      local row = math.floor((i - 1) / 2)
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", content, "TOPLEFT", 4 + col * (colW + 8), -(4 + row * 46))
      b._candIdx = cd.idx
      b:SetText(cd.name)
      b:Show()
    end
    for i = #cands + 1, #mlFrame.pool do mlFrame.pool[i]:Hide() end
    mlFrame.scroll:SetContentHeight(math.max(1, math.ceil(#cands / 2)) * 46 + 10)
    mlFrame:Show()
  end

  local function refreshLoot()
    if not lf or not lf:IsShown() then return end
    local num = GetNumLootItems and GetNumLootItems() or 0
    local entries = {}
    for i = 1, num do
      local icon, name, qty, quality, locked = GetLootSlotInfo(i)
      if icon then
        entries[#entries + 1] = { slot = i, icon = icon, name = name or "", qty = qty or 0, q = quality or 1, locked = locked }
      end
    end
    if #entries == 0 then
      lf:Hide()
      return
    end
    lf.titleText:SetText("战利品 (" .. #entries .. "件)")
    local visRows = math.min(5, #entries)
    lf:SetHeight(math.max(138, 72 + visRows * 66))

    local sc = lf.scroll.content
    local rw = math.max(180, (lf.scroll:GetWidth() or 364) - 4)
    for i, e in ipairs(entries) do
      local row = lf.pool[i]
      if not row then
        row = CreateFrame("Button", nil, sc)
        row:SetBackdrop(UI.BACKDROP_INSET)
        local sl = UI.CreateItemSlot(row, 48)
        sl:SetPoint("LEFT", row, "LEFT", 6, 0)
        sl:EnableMouse(true)
        sl:SetFrameLevel(row:GetFrameLevel() + 2)
        sl:SetScript("OnClick", function(self)
          local p = self:GetParent()
          if p and p._slot then
            toggleLootCompare(p._slot)
          end
        end)
        bindLootDrag(sl, lf, true)
        row.slot = sl
        local nm = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nm, 15, "OUTLINE")
        nm:SetPoint("LEFT", sl, "RIGHT", 10, 8)
        nm:SetJustifyH("LEFT")
        row.nameText = nm
        local sub = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(sub, 12, "")
        sub:SetPoint("LEFT", sl, "RIGHT", 10, -10)
        sub:SetJustifyH("LEFT")
        sub:SetTextColor(0.78, 0.74, 0.66)
        row.subText = sub
        row:SetScript("OnClick", function(self)
          UI.HideCompare()
          activeLootCmpSlot = nil
          if self._slot and LootSlot then
            pcall(LootSlot, self._slot)
          end
        end)
        bindLootDrag(row, lf, true)
        lf.pool[i] = row
      end
      row:ClearAllPoints()
      row:SetSize(rw, 60)
      row:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, -(2 + (i - 1) * 66))
      row._slot = e.slot
      row:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
      row:SetBackdropBorderColor(0.42, 0.38, 0.33, 1)
      row.slot.icon:SetTexture(e.icon); row.slot.icon:Show()
      local qr, qg, qb = UI.QualityColor(e.q)
      row.slot:SetBorderColor(e.q >= 2 and qr or 0.55, e.q >= 2 and qg or 0.52, e.q >= 2 and qb or 0.47, 1, 2)
      row.slot.countText:SetText(e.qty > 1 and tostring(e.qty) or "")
      local isCoin = LootSlotIsCoin and LootSlotIsCoin(e.slot)
      local textW = math.max(120, rw - 72)
      row.nameText:SetWidth(textW)
      row.subText:SetWidth(textW)
      row.nameText:SetText(string.gsub(e.name, "\n", " "))
      row.nameText:SetTextColor(isCoin and 1 or qr, isCoin and 0.85 or qg, isCoin and 0.1 or qb)
      if isCoin then
        row.subText:SetText("金币掉落 · 点击拾取")
      else
        local link = GetLootSlotLink and GetLootSlotLink(e.slot)
        local ilvl = link and GetItemInfo and select(4, GetItemInfo(link)) or 0
        row.subText:SetText(ilvl > 1 and ("装等 " .. ilvl .. " · 点图标对比 / 点此拾取") or "点图标对比 · 点此拾取")
      end
      row:Show()
    end
    for i = #entries + 1, #lf.pool do lf.pool[i]:Hide() end
    lf.scroll:SetContentHeight(#entries * 66 + 8)
    if not lf._moving then
      applyLootPos(lf)
    end
  end

  local function ensureLootFrame()
    if lf then return lf end
    local f = CreateFrame("Frame", "AnillaLootFrame", UIParent)
    f:SetSize(388, 360)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    UI.ApplyWindowStyle(f, {
      title = "战利品",
      portraitTex = "Interface\\Icons\\INV_Misc_Bag_07",
      strata = "HIGH",
      headerH = 48,
      onClose = function(self)
        stopAndSaveLootPos(self)
        self:Hide()
        UI.HideCompare()
        activeLootCmpSlot = nil
        if CloseLoot then pcall(CloseLoot) end
      end,
    })
    applyLootPos(f)
    bindLootDrag(f, f)
    bindLootDrag(f.header, f)
    if f.portraitBadge then bindLootDrag(f.portraitBadge, f) end
    f:HookScript("OnHide", function(self)
      stopAndSaveLootPos(self)
      activeLootCmpSlot = nil
    end)

    local btnAll = UI.CreateButton(f.header, "全部拾取", 96, 34, function()
      UI.HideCompare()
      activeLootCmpSlot = nil
      local n = GetNumLootItems and GetNumLootItems() or 0
      for i = 1, n do
        if LootSlot then pcall(LootSlot, i) end
      end
    end, { fontSize = 14 })
    btnAll:SetPoint("RIGHT", f.closeBtn, "LEFT", -8, 0)

    f.scroll = UI.CreateScrollBox(f, 364, 290, { hideScrollbar = true })
    f.scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -60)
    f.scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    f.pool = {}
    f:Hide()
    -- 注意：不注册为阻塞大面板，彻底保留摇杆与技能操作！
    lf = f
    return f
  end

  local levt = CreateFrame("Frame")
  levt:RegisterEvent("LOOT_OPENED")
  levt:RegisterEvent("LOOT_SLOT_CLEARED")
  levt:RegisterEvent("LOOT_CLOSED")
  levt:RegisterEvent("OPEN_MASTER_LOOT_LIST")
  levt:SetScript("OnEvent", function(_, event, arg1)
    if event == "LOOT_OPENED" then
      if LootFrame then
        LootFrame:SetAlpha(0)
        LootFrame:ClearAllPoints()
        LootFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000)
      end
      local num = GetNumLootItems and GetNumLootItems() or 0
      if num > 0 then
        activeLootCmpSlot = nil
        local f = ensureLootFrame()
        if f.scroll and f.scroll.SetVerticalScroll then
          f.scroll:SetVerticalScroll(0)
        end
        f:Show()
        refreshLoot()
      end
    elseif event == "LOOT_SLOT_CLEARED" then
      if arg1 and activeLootCmpSlot == arg1 then
        UI.HideCompare()
        activeLootCmpSlot = nil
      end
      if lf and lf:IsShown() then refreshLoot() end
    elseif event == "LOOT_CLOSED" then
      activeLootCmpSlot = nil
      if lf then
        stopAndSaveLootPos(lf)
        lf:Hide()
      end
      if mlFrame then mlFrame:Hide() end
      UI.HideCompare()
    elseif event == "OPEN_MASTER_LOOT_LIST" then
      local slot = (LootFrame and LootFrame.selectedSlot) or arg1 or 1
      openMasterLootPicker(slot)
    end
  end)
end

--------------------------------------------------------------------------------
-- B. 防误触团队 Roll 点浮层（AnillaGroupLootStack，完全独立免疫 lootroll.lua）
--------------------------------------------------------------------------------
local rollOrder = {}
local rollData = {} -- [rollID] = { duration, ... }
local rollExpanded = false
local rollStack = nil
local rollCards = {}
local rollCollapseBar = nil
local activeRollCmpID = nil

local function toggleRollCompare(card)
  local rid = card and card._rollID
  if not rid then return end
  if UI.IsCompareShown and UI.IsCompareShown() and activeRollCmpID == rid then
    UI.HideCompare()
    activeRollCmpID = nil
    return
  end
  local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1280
  local cx = (card.GetCenter and card:GetCenter()) or (uiW * 0.55)
  local side = (cx >= uiW * 0.45) and "LEFT" or "RIGHT"
  local link = GetLootRollItemLink and GetLootRollItemLink(rid)
  local shown = UI.ShowCompare(card, function(tt) tt:SetLootRollItem(rid) end, side, { link = link, compareOnly = false })
  if shown then
    activeRollCmpID = rid
  else
    activeRollCmpID = nil
  end
end

local function hideStockGroupLoot()
  for i = 1, 4 do
    local gf = _G["GroupLootFrame" .. i]
    if gf then
      gf:SetAlpha(0)
      gf:ClearAllPoints()
      gf:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000)
    end
  end
end

local function createRollCard(parent, idx)
  local card = CreateFrame("Button", "AnillaGroupRollCard" .. idx, parent)
  card:SetSize(560, 114)
  card:SetBackdrop(UI.BACKDROP_WINDOW)
  card:SetBackdropColor(0.09, 0.08, 0.075, 0.96)
  card:SetBackdropBorderColor(0.72, 0.68, 0.62, 1)
  card:EnableMouse(true)
  card:RegisterForClicks("LeftButtonUp")
  card:SetScript("OnClick", function(self)
    toggleRollCompare(self)
  end)

  local topBar = card:CreateTexture(nil, "OVERLAY")
  topBar:SetHeight(3)
  topBar:SetPoint("TOPLEFT", card, "TOPLEFT", 6, -5)
  topBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -5)
  topBar:SetTexture("Interface\\Buttons\\WHITE8X8")
  card.qualityBar = topBar

  local sl = UI.CreateItemSlot(card, 48)
  sl:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -12)
  sl:EnableMouse(true)
  sl:SetFrameLevel(card:GetFrameLevel() + 2)
  sl:SetScript("OnClick", function(self)
    toggleRollCompare(self:GetParent())
  end)
  card.slot = sl

  local nm = card:CreateFontString(nil, "OVERLAY")
  UI.SetFont(nm, 16, "OUTLINE")
  nm:SetPoint("TOPLEFT", sl, "TOPRIGHT", 10, -2)
  nm:SetJustifyH("LEFT")
  nm:SetWidth(388)
  card.nameText = nm

  local sub = card:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sub, 12, "")
  sub:SetPoint("TOPLEFT", nm, "BOTTOMLEFT", 0, -4)
  sub:SetJustifyH("LEFT")
  sub:SetWidth(388)
  sub:SetTextColor(0.80, 0.76, 0.68)
  card.subText = sub

  local timerText = card:CreateFontString(nil, "OVERLAY")
  UI.SetFont(timerText, 15, "OUTLINE")
  timerText:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, -18)
  timerText:SetTextColor(1.0, 0.84, 0.1)
  card.timerText = timerText

  -- 经典倒计时进度条
  local pbar = CreateFrame("StatusBar", nil, card)
  pbar:SetHeight(7)
  pbar:SetPoint("TOPLEFT", sl, "BOTTOMLEFT", 0, -4)
  pbar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, -64)
  pbar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  pbar:SetStatusBarColor(0.30, 0.85, 0.25)
  local pbg = pbar:CreateTexture(nil, "BACKGROUND")
  pbg:SetAllPoints(pbar)
  pbg:SetTexture("Interface\\Buttons\\WHITE8X8")
  pbg:SetVertexColor(0.05, 0.05, 0.05, 0.9)
  card.progress = pbar

  local function castRoll(btn, rollType)
    local rid = btn:GetParent()._rollID
    if activeRollCmpID and activeRollCmpID == rid then
      UI.HideCompare()
      activeRollCmpID = nil
    end
    if rid and RollOnLoot then pcall(RollOnLoot, rid, rollType) end
  end

  -- 底部四颗防误触大热区按钮：需求 / 贪婪 / 分解  [隔离空白 52px]  放弃
  local bNeed = UI.CreateButton(card, "需求", 104, 38, function(self) castRoll(self, 1) end, { fontSize = 15 })
  bNeed:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 12, 10)
  bNeed:SetFrameLevel(card:GetFrameLevel() + 2)

  local bGreed = UI.CreateButton(card, "贪婪", 104, 38, function(self) castRoll(self, 2) end, { fontSize = 15 })
  bGreed:SetPoint("LEFT", bNeed, "RIGHT", 10, 0)
  bGreed:SetFrameLevel(card:GetFrameLevel() + 2)

  local bDe = UI.CreateButton(card, "分解", 104, 38, function(self) castRoll(self, 3) end, { fontSize = 15 })
  bDe:SetPoint("LEFT", bGreed, "RIGHT", 10, 0)
  bDe:SetFrameLevel(card:GetFrameLevel() + 2)

  local bPass = UI.CreateButton(card, "放 弃", 104, 38, function(self) castRoll(self, 0) end, { fontSize = 14 })
  bPass:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -12, 10)
  bPass:SetFrameLevel(card:GetFrameLevel() + 2)

  card.btnNeed, card.btnGreed, card.btnDe, card.btnPass = bNeed, bGreed, bDe, bPass
  card:Hide()
  return card
end

local function layoutRolls()
  if not rollStack then return end
  if #rollOrder == 0 then
    rollStack:Hide()
    return
  end
  rollStack:Show()
  local maxShow = rollExpanded and 4 or 2
  local shown = math.min(maxShow, #rollOrder)
  local y = 0
  for i = 1, 4 do
    local card = rollCards[i]
    local rid = (i <= shown) and rollOrder[i] or nil
    if rid and rollData[rid] then
      local tex, name, cnt, q, bop, canNeed, canGreed, canDe = GetLootRollItemInfo(rid)
      if tex then
        card._rollID = rid
        card:ClearAllPoints()
        card:SetPoint("TOP", rollStack, "TOP", 0, -y)
        card.slot.icon:SetTexture(tex); card.slot.icon:Show()
        local qr, qg, qb = UI.QualityColor(q)
        card.slot:SetBorderColor(qr, qg, qb, 1, 2)
        card.qualityBar:SetVertexColor(qr, qg, qb, 0.95)
        card.slot.countText:SetText((cnt or 0) > 1 and tostring(cnt) or "")
        card.nameText:SetText(name or "战利品")
        card.nameText:SetTextColor(qr, qg, qb)
        local link = GetLootRollItemLink and GetLootRollItemLink(rid)
        local ilvl = link and GetItemInfo and select(4, GetItemInfo(link)) or 0
        card.subText:SetText((ilvl > 1 and ("装等 " .. ilvl .. " · ") or "") .. (bop and "拾取后绑定" or "装备后绑定") .. " · 点击对比")
        if canNeed then card.btnNeed:Enable() else card.btnNeed:Disable() end
        if canGreed then card.btnGreed:Enable() else card.btnGreed:Disable() end
        if canDe then card.btnDe:Enable() else card.btnDe:Disable() end
        local dur = math.max(1, rollData[rid].duration or 60000)
        card.progress:SetMinMaxValues(0, dur)
        card:Show()
        y = y + 120
      else
        card:Hide()
      end
    else
      card:Hide()
    end
  end

  local hidden = #rollOrder - shown
  if hidden > 0 or (rollExpanded and #rollOrder > 2) then
    rollCollapseBar:ClearAllPoints()
    rollCollapseBar:SetPoint("TOP", rollStack, "TOP", 0, -y)
    if hidden > 0 then
      rollCollapseBar.text:SetText("还有 +" .. hidden .. " 件待 Roll 装备（点击展开）")
    else
      rollCollapseBar.text:SetText("收起多余 Roll 点条 ▲")
    end
    rollCollapseBar:Show()
  else
    rollCollapseBar:Hide()
  end
end

local function ensureRollStack()
  if rollStack then return rollStack end
  local f = CreateFrame("Frame", "AnillaGroupLootStack", UIParent)
  f:SetSize(560, 480)
  f:SetPoint("TOP", UIParent, "TOP", 60, -82)
  f:SetFrameStrata("HIGH")
  for i = 1, 4 do
    rollCards[i] = createRollCard(f, i)
  end
  local bar = CreateFrame("Button", nil, f)
  bar:SetSize(560, 38)
  bar:SetBackdrop(UI.BACKDROP_INSET)
  bar:SetBackdropColor(0.14, 0.12, 0.10, 0.94)
  bar:SetBackdropBorderColor(0.65, 0.58, 0.48, 1)
  local fs = bar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(fs, 14, "OUTLINE")
  fs:SetTextColor(1.0, 0.84, 0.1)
  fs:SetPoint("CENTER", bar, "CENTER", 0, 0)
  bar.text = fs
  bar:SetScript("OnClick", function()
    rollExpanded = not rollExpanded
    layoutRolls()
  end)
  bar:Hide()
  rollCollapseBar = bar

  -- 10Hz 节流刷新倒计时条（杜绝每帧 60Hz Lua 消耗）
  local accum = 0
  f:SetScript("OnUpdate", function(_, dt)
    accum = accum + dt
    if accum < 0.10 then return end
    accum = 0
    for i = 1, 4 do
      local c = rollCards[i]
      if c and c:IsShown() and c._rollID then
        local left = GetLootRollTimeLeft and GetLootRollTimeLeft(c._rollID) or 0
        c.progress:SetValue(left)
        c.timerText:SetText("剩 " .. math.ceil(left / 1000) .. "秒")
      end
    end
  end)
  f:Hide()
  rollStack = f
  return f
end

local function removeRoll(rid)
  if activeRollCmpID and activeRollCmpID == rid then
    UI.HideCompare()
    activeRollCmpID = nil
  end
  rollData[rid] = nil
  for i = #rollOrder, 1, -1 do
    if rollOrder[i] == rid then table.remove(rollOrder, i) end
  end
  layoutRolls()
end

local revt = CreateFrame("Frame")
revt:RegisterEvent("START_LOOT_ROLL")
revt:RegisterEvent("CANCEL_LOOT_ROLL")
revt:SetScript("OnEvent", function(_, event, rollID, rollTime)
  if event == "START_LOOT_ROLL" and rollID then
    hideStockGroupLoot()
    ensureRollStack()
    if not rollData[rollID] then
      rollData[rollID] = { duration = rollTime or 60000 }
      rollOrder[#rollOrder + 1] = rollID
    end
    layoutRolls()
  elseif event == "CANCEL_LOOT_ROLL" and rollID then
    removeRoll(rollID)
  end
end)
