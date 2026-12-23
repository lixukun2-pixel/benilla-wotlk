-- DRWOW Mobile UI P2 · 14 免拖拽双栏玩家交易（TradeFrame）与免拖拽宝石镶嵌（ItemSocketingFrame）
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红风格。
-- 共存规则（策略 C）：DragonUI 无交易/宝石界面模块，双环境常驻启用。

if ANILLA_P2_TRADE_SOCKET_BOOTED then return end
ANILLA_P2_TRADE_SOCKET_BOOTED = true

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
  end
end

local function alwaysTrue() return true end

local function makeNumBox(parent, name, w, h)
  local eb = CreateFrame("EditBox", name, parent)
  eb:SetSize(w, h)
  eb:SetAutoFocus(false)
  eb:SetBackdrop(UI.BACKDROP_INSET)
  eb:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  eb:SetBackdropBorderColor(0.46, 0.42, 0.36, 1)
  eb:SetTextInsets(6, 6, 0, 0)
  UI.SetFont(eb, 14, ""); eb:SetTextColor(1, 1, 1)
  if eb.SetNumeric then eb:SetNumeric(true) end
  eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return eb
end

--------------------------------------------------------------------------------
-- PART A: 免拖拽双栏玩家交易窗口（AnillaTradeFrame）
--------------------------------------------------------------------------------
local trdf = nil
local trdState = {
  bagCat = "all",    -- "all" | "gear" | "mat" | "consumable"
  targetSlot7 = false, -- false=放入 1..6 交易槽, true=放入第 7 格「不被交易(附魔/开锁)」
  playerAccepted = false,
  targetAccepted = false,
  scamWarnText = "",
  syncingMoney = false,
}

local function matchesTradeBagCat(itemType)
  if trdState.bagCat == "all" then return true end
  local t = itemType or ""
  if trdState.bagCat == "gear" then
    return t == "武器" or t == "护甲" or t == "Weapon" or t == "Armor"
  elseif trdState.bagCat == "mat" then
    return t == "商品" or t == "宝石" or t == "Trade Goods" or t == "Gem"
  elseif trdState.bagCat == "consumable" then
    return t == "消耗品" or t == "Consumable"
  end
  return true
end

local function pushTradeMoneyFromInputs()
  if not trdf or trdState.syncingMoney then return end
  local g = tonumber(trdf.inGold:GetText()) or 0
  local s = tonumber(trdf.inSilver:GetText()) or 0
  local copper = math.max(0, g * 10000 + s * 100)
  local myMoney = GetMoney and GetMoney() or 0
  if copper > myMoney then copper = myMoney end
  if SetTradeMoney then pcall(SetTradeMoney, copper) end
end

local function refreshTrade()
  if not trdf or not trdf:IsShown() then return end
  local targetName = (UnitName and UnitName("NPC")) or (UnitName and UnitName("target")) or "对方玩家"
  trdf.titleText:SetText("玩家交易 · 对方：" .. targetName)
  trdf.targetHdr:SetText("对方：" .. targetName .. (trdState.targetAccepted and "  |cff44ff44[已锁定 ✓]|r" or ""))
  trdf.playerHdr:SetText("我方交易物" .. (trdState.playerAccepted and "  |cff44ff44[已锁定 ✓]|r" or "（点物品可取回）"))
  trdf.balanceText:SetText("余额: " .. UI.FormatMoney(GetMoney and GetMoney() or 0))

  -- 锁定绿框反馈
  if trdState.playerAccepted then
    trdf.pCol:SetBackdropBorderColor(0.25, 0.90, 0.30, 1)
    trdf.btnAccept:SetText("已确认 (等待对方)")
  else
    trdf.pCol:SetBackdropBorderColor(0.42, 0.38, 0.34, 1)
    trdf.btnAccept:SetText("确 认 交 易")
  end
  if trdState.targetAccepted then
    trdf.tCol:SetBackdropBorderColor(0.25, 0.90, 0.30, 1)
  else
    trdf.tCol:SetBackdropBorderColor(0.42, 0.38, 0.34, 1)
  end

  if trdState.scamWarnText ~= "" then
    trdf.warnBar:SetText(trdState.scamWarnText)
    trdf.warnBar:Show()
  else
    trdf.warnBar:Hide()
  end

  -- 1..7 我方与对方交易槽
  for i = 1, 7 do
    local pRow = trdf.pRows[i]
    local pName, pTex, pCnt, _, pEnch = GetTradePlayerItemInfo(i)
    if pName then
      local link = GetTradePlayerItemLink and GetTradePlayerItemLink(i)
      local q = link and select(3, GetItemInfo(link)) or 1
      local qr, qg, qb = UI.QualityColor(q)
      pRow.slot.icon:SetTexture(pTex); pRow.slot.icon:Show()
      pRow.slot:SetBorderColor(qr, qg, qb, 1, 2)
      pRow.slot.countText:SetText((pCnt or 1) > 1 and tostring(pCnt) or "")
      pRow.nameText:SetText(pName .. (pEnch and (" |cff44ff44[" .. pEnch .. "]|r") or ""))
      pRow.nameText:SetTextColor(qr, qg, qb)
    else
      pRow.slot.icon:Hide()
      pRow.slot:SetBorderColor(0.38, 0.35, 0.31, 1, 2)
      pRow.slot.countText:SetText("")
      pRow.nameText:SetText(i == 7 and "不被交易（附魔 / 开锁）" or "空交易槽")
      pRow.nameText:SetTextColor(0.58, 0.55, 0.50)
    end

    local tRow = trdf.tRows[i]
    local tName, tTex, tCnt, tQual, _, tEnch = GetTradeTargetItemInfo(i)
    if tName then
      local qr, qg, qb = UI.QualityColor(tQual or 1)
      tRow.slot.icon:SetTexture(tTex); tRow.slot.icon:Show()
      tRow.slot:SetBorderColor(qr, qg, qb, 1, 2)
      tRow.slot.countText:SetText((tCnt or 1) > 1 and tostring(tCnt) or "")
      tRow.nameText:SetText(tName .. (tEnch and (" |cff44ff44[" .. tEnch .. "]|r") or ""))
      tRow.nameText:SetTextColor(qr, qg, qb)
    else
      tRow.slot.icon:Hide()
      tRow.slot:SetBorderColor(0.38, 0.35, 0.31, 1, 2)
      tRow.slot.countText:SetText("")
      tRow.nameText:SetText(i == 7 and "对方不被交易槽" or "空")
      tRow.nameText:SetTextColor(0.55, 0.52, 0.48)
    end
  end

  local tMoney = GetTargetTradeMoney and GetTargetTradeMoney() or 0
  trdf.targetMoneyText:SetText("对方金币：" .. UI.FormatMoney(tMoney))

  -- 右侧模式切换高亮
  trdf.btnModeNormal:SetActive(not trdState.targetSlot7)
  trdf.btnModeEnchant:SetActive(trdState.targetSlot7)

  -- 右侧紧凑随身背包（点击直接放进交易槽，零拖拽！）
  local items = {}
  for b = 0, 4 do
    local nSlots = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for s = 1, nSlots do
      local tex, cnt, locked, qual = GetContainerItemInfo(b, s)
      local link = GetContainerItemLink and GetContainerItemLink(b, s)
      if tex and link then
        local itemType = select(6, GetItemInfo(link))
        if matchesTradeBagCat(itemType) then
          items[#items + 1] = { b = b, s = s, tex = tex, cnt = cnt or 1, locked = locked, q = qual }
        end
      end
    end
  end
  local sc = trdf.bagScroll.content
  local aw = (trdf.bagScroll:GetWidth() or 430) - 12
  local cell, gap = 52, 6
  local cols = math.max(5, math.floor((aw + gap) / (cell + gap)))
  for k, it in ipairs(items) do
    local btn = trdf.bagPool[k]
    if not btn then
      btn = UI.CreateItemSlot(sc, cell)
      btn:SetScript("OnClick", function(self)
        local d = self._item
        if not d then return end
        local dst = nil
        if trdState.targetSlot7 then
          dst = 7
        else
          for slot = 1, 6 do
            if not (GetTradePlayerItemInfo and GetTradePlayerItemInfo(slot)) then
              dst = slot; break
            end
          end
        end
        if not dst then
          UI.Toast("6 个交易槽已满，请先点左侧取回或切换到第 7 格附魔槽", 1.0, 0.65, 0.25)
          return
        end
        if ClearCursor then pcall(ClearCursor) end
        if PickupContainerItem then pcall(PickupContainerItem, d.b, d.s) end
        if ClickTradeButton then pcall(ClickTradeButton, dst) end
        if ClearCursor then pcall(ClearCursor) end
        refreshTrade()
      end)
      trdf.bagPool[k] = btn
    end
    btn._item = it
    local c = (k - 1) % cols
    local r = math.floor((k - 1) / cols)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", sc, "TOPLEFT", c * (cell + gap), -(r * (cell + gap)))
    btn.icon:SetTexture(it.tex); btn.icon:Show()
    if btn.icon.SetDesaturated then btn.icon:SetDesaturated(it.locked and true or false) end
    local qr, qg, qb = UI.QualityColor(it.q)
    btn:SetBorderColor(qr, qg, qb, 1, 2)
    btn.countText:SetText(it.cnt > 1 and tostring(it.cnt) or "")
    btn:Show()
  end
  for k = #items + 1, #trdf.bagPool do trdf.bagPool[k]:Hide() end
  trdf.bagScroll:SetContentHeight(math.max(1, math.ceil(#items / cols)) * (cell + gap) + 10)
end

local function ensureTradeFrame()
  if trdf then return trdf end
  local W, H = UI.SafeSize(1160, 668)
  local f = CreateFrame("Frame", "AnillaTradeFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 8)
  UI.ApplyWindowStyle(f, {
    title = "玩家交易",
    portraitTex = "Interface\\Icons\\INV_Misc_Coin_02",
    onClose = function(self)
      self:Hide()
      if CloseTrade then pcall(CloseTrade) end
    end,
  })

  local bal = f.header:CreateFontString(nil, "OVERLAY")
  UI.SetFont(bal, 14, "OUTLINE"); bal:SetTextColor(1, 0.92, 0.72)
  bal:SetPoint("RIGHT", f.closeBtn, "LEFT", -14, 0)
  f.balanceText = bal

  local leftW = math.floor((W - 34) * 0.56)
  local rightW = W - 34 - leftW
  local colW = math.floor((leftW - 10) / 2)

  -- 防骗警示条
  local warn = f:CreateFontString(nil, "OVERLAY")
  UI.SetFont(warn, 14, "OUTLINE"); warn:SetTextColor(1.0, 0.28, 0.25)
  warn:SetPoint("TOP", f, "TOP", -rightW / 2, -62)
  warn:Hide()
  f.warnBar = warn

  -- 左侧双方交易列
  local pCol = UI.CreateInsetBox(f, false)
  pCol:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -82)
  pCol:SetSize(colW, H - 196)
  f.pCol = pCol

  f.playerHdr = pCol:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.playerHdr, 14, "OUTLINE"); f.playerHdr:SetTextColor(1, 0.85, 0.20)
  f.playerHdr:SetPoint("TOP", pCol, "TOP", 0, -8)

  local tCol = UI.CreateInsetBox(f, false)
  tCol:SetPoint("TOPLEFT", pCol, "TOPRIGHT", 10, 0)
  tCol:SetSize(colW, H - 196)
  f.tCol = tCol

  f.targetHdr = tCol:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.targetHdr, 14, "OUTLINE"); f.targetHdr:SetTextColor(1, 0.85, 0.20)
  f.targetHdr:SetPoint("TOP", tCol, "TOP", 0, -8)

  f.pRows, f.tRows = {}, {}
  local rowH = 54
  for i = 1, 7 do
    local yOff = -(32 + (i - 1) * (rowH + 5) + (i == 7 and 10 or 0))
    local pr = CreateFrame("Button", nil, pCol)
    pr:SetSize(colW - 16, rowH)
    pr:SetPoint("TOPLEFT", pCol, "TOPLEFT", 8, yOff)
    pr:SetBackdrop(UI.BACKDROP_INSET)
    pr:SetBackdropColor(0.11, 0.10, 0.09, 0.95)
    local psl = UI.CreateItemSlot(pr, 44); psl:SetPoint("LEFT", pr, "LEFT", 5, 0); psl:EnableMouse(false)
    pr.slot = psl
    local pnf = pr:CreateFontString(nil, "OVERLAY")
    UI.SetFont(pnf, 13, ""); pnf:SetJustifyH("LEFT")
    pnf:SetPoint("LEFT", psl, "RIGHT", 8, 0); pnf:SetPoint("RIGHT", pr, "RIGHT", -6, 0)
    pr.nameText = pnf
    pr:SetScript("OnClick", function()
      if ClickTradeButton then pcall(ClickTradeButton, i) end
      if ClearCursor then pcall(ClearCursor) end
      refreshTrade()
    end)
    f.pRows[i] = pr

    local tr = CreateFrame("Button", nil, tCol)
    tr:SetSize(colW - 16, rowH)
    tr:SetPoint("TOPLEFT", tCol, "TOPLEFT", 8, yOff)
    tr:SetBackdrop(UI.BACKDROP_INSET)
    tr:SetBackdropColor(0.11, 0.10, 0.09, 0.95)
    local tsl = UI.CreateItemSlot(tr, 44); tsl:SetPoint("LEFT", tr, "LEFT", 5, 0); tsl:EnableMouse(false)
    tr.slot = tsl
    local tnf = tr:CreateFontString(nil, "OVERLAY")
    UI.SetFont(tnf, 13, ""); tnf:SetJustifyH("LEFT")
    tnf:SetPoint("LEFT", tsl, "RIGHT", 8, 0); tnf:SetPoint("RIGHT", tr, "RIGHT", -6, 0)
    tr.nameText = tnf
    tr:SetScript("OnClick", function(self)
      if GetTradeTargetItemInfo and GetTradeTargetItemInfo(i) then
        UI.ShowCompare(self, function(tt) tt:SetTradeTargetItem(i) end, "RIGHT")
      end
    end)
    f.tRows[i] = tr
  end

  -- 左下：金币输入 + 确认 / 取消
  local mBox = UI.CreateInsetBox(f, false)
  mBox:SetPoint("TOPLEFT", pCol, "BOTTOMLEFT", 0, -8)
  mBox:SetSize(leftW, 100)

  local ml = mBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(ml, 14, "OUTLINE"); ml:SetTextColor(1, 0.85, 0.20)
  ml:SetPoint("TOPLEFT", mBox, "TOPLEFT", 10, -14)
  ml:SetText("我方金币:")

  f.inGold = makeNumBox(mBox, "AnillaTradeGold", 76, 30)
  f.inGold:SetPoint("LEFT", ml, "RIGHT", 6, 0)
  f.inGold:SetScript("OnTextChanged", pushTradeMoneyFromInputs)
  local gLbl = mBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(gLbl, 13, ""); gLbl:SetTextColor(1, 0.85, 0.15); gLbl:SetPoint("LEFT", f.inGold, "RIGHT", 4, 0); gLbl:SetText("金")

  f.inSilver = makeNumBox(mBox, "AnillaTradeSilver", 50, 30)
  f.inSilver:SetPoint("LEFT", gLbl, "RIGHT", 6, 0)
  f.inSilver:SetScript("OnTextChanged", pushTradeMoneyFromInputs)
  local sLbl = mBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sLbl, 13, ""); sLbl:SetTextColor(0.84, 0.86, 0.90); sLbl:SetPoint("LEFT", f.inSilver, "RIGHT", 4, 0); sLbl:SetText("银")

  local bP10 = UI.CreateButton(mBox, "+10金", 58, 30, function()
    f.inGold:SetText(tostring((tonumber(f.inGold:GetText()) or 0) + 10))
  end, { fontSize = 12 })
  bP10:SetPoint("LEFT", sLbl, "RIGHT", 8, 0)

  f.targetMoneyText = mBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.targetMoneyText, 14, "OUTLINE"); f.targetMoneyText:SetTextColor(1, 0.92, 0.72)
  f.targetMoneyText:SetPoint("TOPRIGHT", mBox, "TOPRIGHT", -12, -14)

  local abw = math.floor((leftW - 30) / 2)
  f.btnAccept = UI.CreateButton(mBox, "确 认 交 易", abw, 42, function()
    if trdState.playerAccepted then
      if CancelTradeAccept then pcall(CancelTradeAccept) end
    else
      if AcceptTrade then pcall(AcceptTrade) end
    end
  end, { fontSize = 15 })
  f.btnAccept:SetPoint("BOTTOMLEFT", mBox, "BOTTOMLEFT", 10, 8)

  local btnCancel = UI.CreateButton(mBox, "取 消 交 易", abw, 42, function()
    f:Hide()
    if CloseTrade then pcall(CloseTrade) end
  end, { fontSize = 15, danger = true })
  btnCancel:SetPoint("BOTTOMRIGHT", mBox, "BOTTOMRIGHT", -10, 8)

  -- 右侧：免拖拽随身背包直选区
  local bCats = { { "all", "全部" }, { "gear", "装备" }, { "mat", "材料" }, { "consumable", "消耗" } }
  f.bagTabs = {}
  for i, bc in ipairs(bCats) do
    local t = UI.CreateTab(f, bc[2], 90, 32, function()
      trdState.bagCat = bc[1]
      for k, ot in ipairs(f.bagTabs) do ot:SetActive(k == i) end
      refreshTrade()
    end)
    t:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + leftW + 10 + (i - 1) * 94, -68)
    t:SetActive(i == 1)
    f.bagTabs[i] = t
  end

  local bBox = UI.CreateInsetBox(f, false)
  bBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + leftW + 10, -102)
  bBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 58)
  f.bagScroll = UI.CreateScrollBox(bBox, rightW - 14, H - 174)
  f.bagScroll:SetPoint("TOPLEFT", bBox, "TOPLEFT", 7, -7)
  f.bagScroll:SetPoint("BOTTOMRIGHT", bBox, "BOTTOMRIGHT", -7, 7)
  f.bagPool = {}

  local mw = math.floor((rightW - 8) / 2)
  f.btnModeNormal = UI.CreateTab(f, "放入普通交易槽", mw, 38, function() trdState.targetSlot7 = false; refreshTrade() end)
  f.btnModeNormal:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12 + leftW + 10, 14)
  f.btnModeEnchant = UI.CreateTab(f, "放入不被交易槽(附魔)", mw, 38, function() trdState.targetSlot7 = true; refreshTrade() end)
  f.btnModeEnchant:SetPoint("LEFT", f.btnModeNormal, "RIGHT", 8, 0)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseTrade then pcall(CloseTrade) end
    end,
  })
  trdf = f
  return f
end

--------------------------------------------------------------------------------
-- PART B: 免拖拽宝石镶嵌窗口（AnillaSocketFrame）
--------------------------------------------------------------------------------
local skf = nil
local skState = {
  selSocket = 1,
  colorFilter = "all", -- "all" | "Red" | "Yellow" | "Blue" | "Meta"
}

local SOCKET_COLOR_META = {
  Red       = { label = "红色插槽", r = 0.95, g = 0.25, b = 0.25 },
  Yellow    = { label = "黄色插槽", r = 0.98, g = 0.85, b = 0.18 },
  Blue      = { label = "蓝色插槽", r = 0.25, g = 0.58, b = 0.98 },
  Meta      = { label = "多彩插槽", r = 0.75, g = 0.45, b = 0.98 },
  Prismatic = { label = "棱彩插槽", r = 0.92, g = 0.92, b = 0.96 },
}

if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_SOCKET_APPLY"] = {
    text = "确认永久镶嵌已预览的宝石吗？\n（被替换的旧宝石将被摧毁，且装备可能变为灵魂绑定）",
    button1 = "确认镶嵌",
    button2 = "取消",
    OnAccept = function()
      if AcceptSockets then pcall(AcceptSockets) end
      UI.Toast("宝石镶嵌完成！", 0.35, 1.0, 0.35)
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
end

local function extractGemStatSummary(bag, slot)
  local lines = UI.ScanTooltip(function(tt) tt:SetBagItem(bag, slot) end)
  for i = 2, #lines do
    local t = lines[i].left or ""
    if string.find(t, "+", 1, true) or string.find(t, "提高", 1, true) or string.find(t, "爆击", 1, true) then
      return t
    end
  end
  return lines[2] and lines[2].left or ""
end

local function isGemItem(itemType, itemSubType)
  if itemType == "宝石" or itemType == "Gem" then return true end
  if itemSubType and (string.find(itemSubType, "宝石", 1, true) or string.find(itemSubType, "Gem", 1, true)) then
    return true
  end
  return false
end

local function matchesGemColor(subType, filter)
  if filter == "all" then return true end
  local s = string.lower(subType or "")
  if filter == "Red" then return string.find(s, "红", 1, true) or string.find(s, "橙", 1, true) or string.find(s, "紫", 1, true) or string.find(s, "red", 1, true) or string.find(s, "orange", 1, true) or string.find(s, "purple", 1, true) end
  if filter == "Yellow" then return string.find(s, "黄", 1, true) or string.find(s, "橙", 1, true) or string.find(s, "绿", 1, true) or string.find(s, "yellow", 1, true) or string.find(s, "orange", 1, true) or string.find(s, "green", 1, true) end
  if filter == "Blue" then return string.find(s, "蓝", 1, true) or string.find(s, "紫", 1, true) or string.find(s, "绿", 1, true) or string.find(s, "blue", 1, true) or string.find(s, "purple", 1, true) or string.find(s, "green", 1, true) end
  if filter == "Meta" then return string.find(s, "多彩", 1, true) or string.find(s, "meta", 1, true) end
  return true
end

local function refreshSocket()
  if not skf or not skf:IsShown() then return end
  local itemName, itemIcon, itemQual = nil, nil, 1
  if GetSocketItemInfo then itemName, itemIcon, itemQual = GetSocketItemInfo() end
  skf.titleText:SetText("宝石镶嵌 · " .. (itemName or "装备"))
  if itemIcon then skf.itemSlot.icon:SetTexture(itemIcon); skf.itemSlot.icon:Show() else skf.itemSlot.icon:Hide() end
  local qr, qg, qb = UI.QualityColor(itemQual)
  skf.itemSlot:SetBorderColor(qr, qg, qb, 1, 2)
  skf.itemName:SetText(itemName or "未检测到镶嵌装备")
  skf.itemName:SetTextColor(qr, qg, qb)

  local numSockets = GetNumSockets and GetNumSockets() or 0
  if skState.selSocket > numSockets then skState.selSocket = 1 end
  local hasNewGem = false

  for i = 1, 3 do
    local sb = skf.sockBtns[i]
    if i <= numSockets then
      local sType = (GetSocketTypes and GetSocketTypes(i)) or "Prismatic"
      local meta = SOCKET_COLOR_META[sType] or SOCKET_COLOR_META.Prismatic
      local exName, exIcon = GetExistingSocketInfo and GetExistingSocketInfo(i)
      local newName, newIcon = GetNewSocketInfo and GetNewSocketInfo(i)
      if newName then hasNewGem = true end

      local showIcon = newIcon or exIcon
      if showIcon then sb.slot.icon:SetTexture(showIcon); sb.slot.icon:Show() else sb.slot.icon:Hide() end
      sb.typeText:SetText(meta.label)
      sb.typeText:SetTextColor(meta.r, meta.g, meta.b)
      if newName then
        sb.gemText:SetText("待镶: " .. newName)
        sb.gemText:SetTextColor(0.35, 1.0, 0.42)
      elseif exName then
        sb.gemText:SetText("已有: " .. exName)
        sb.gemText:SetTextColor(0.92, 0.88, 0.76)
      else
        sb.gemText:SetText("空插槽")
        sb.gemText:SetTextColor(0.58, 0.55, 0.50)
      end
      local isSel = (skState.selSocket == i)
      sb:SetBackdropColor(isSel and 0.24 or 0.10, isSel and 0.19 or 0.09, isSel and 0.12 or 0.08, 0.96)
      sb:SetBackdropBorderColor(isSel and 1.0 or meta.r, isSel and 0.85 or meta.g, isSel and 0.15 or meta.b, 1)
      sb:Show()
    else
      sb:Hide()
    end
  end

  -- 扫描当前选中插槽的原生属性说明
  if numSockets >= 1 and skState.selSocket <= numSockets then
    local lines = UI.ScanTooltip(function(tt)
      if GetNewSocketInfo and GetNewSocketInfo(skState.selSocket) then
        tt:SetSocketGem(skState.selSocket)
      elseif GetExistingSocketInfo and GetExistingSocketInfo(skState.selSocket) then
        tt:SetExistingSocketGem(skState.selSocket)
      end
    end)
    if #lines > 0 then
      skf.sockViewer:SetLines(lines)
    else
      skf.sockViewer:Clear("请点击右侧背包中的宝石预填入当前选中插槽")
    end
  end

  if hasNewGem then skf.btnApply:Enable() else skf.btnApply:Disable() end

  -- 右侧自动筛选背包 0..4 内全部宝石并展示属性摘要
  local gems = {}
  for b = 0, 4 do
    local nSlots = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for s = 1, nSlots do
      local tex, cnt, _, qual = GetContainerItemInfo(b, s)
      local link = GetContainerItemLink and GetContainerItemLink(b, s)
      if tex and link then
        local gName, _, _, _, _, iType, iSub = GetItemInfo(link)
        if isGemItem(iType, iSub) and matchesGemColor(iSub, skState.colorFilter) then
          gems[#gems + 1] = {
            b = b, s = s, name = gName or "宝石", tex = tex, cnt = cnt or 1,
            q = qual or 1, sub = iSub or "", stat = extractGemStatSummary(b, s),
          }
        end
      end
    end
  end
  local gc = skf.gemScroll.content
  local gw = (skf.gemScroll:GetWidth() or 450) - 14
  local rowH = 54
  for k, g in ipairs(gems) do
    local row = skf.gemPool[k]
    if not row then
      row = CreateFrame("Button", nil, gc)
      row:SetBackdrop(UI.BACKDROP_INSET)
      row:SetBackdropColor(0.11, 0.10, 0.09, 0.96)
      row:SetBackdropBorderColor(0.42, 0.38, 0.34, 1)
      local sl = UI.CreateItemSlot(row, 42); sl:SetPoint("LEFT", row, "LEFT", 6, 0); sl:EnableMouse(false)
      row.slot = sl
      local nf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 14, "OUTLINE"); nf:SetJustifyH("LEFT")
      nf:SetPoint("TOPLEFT", sl, "TOPRIGHT", 8, -4); nf:SetPoint("RIGHT", row, "RIGHT", -48, 0)
      row.nameText = nf
      local sf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(sf, 12, ""); sf:SetJustifyH("LEFT"); sf:SetTextColor(0.45, 0.96, 0.45)
      sf:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 8, 4); sf:SetPoint("RIGHT", row, "RIGHT", -48, 0)
      row.statText = sf
      local cf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cf, 13, "OUTLINE"); cf:SetTextColor(1, 0.92, 0.72)
      cf:SetPoint("RIGHT", row, "RIGHT", -10, 0)
      row.cntText = cf
      skf.gemPool[k] = row
    end
    row:SetSize(gw, rowH)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", gc, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))
    local gr, gg, gb = UI.QualityColor(g.q)
    row.slot.icon:SetTexture(g.tex); row.slot.icon:Show()
    row.slot:SetBorderColor(gr, gg, gb, 1, 2)
    row.nameText:SetText(g.name); row.nameText:SetTextColor(gr, gg, gb)
    row.statText:SetText(g.stat ~= "" and g.stat or g.sub)
    row.cntText:SetText("×" .. g.cnt)
    row:SetScript("OnClick", function()
      if numSockets <= 0 then return end
      if ClearCursor then pcall(ClearCursor) end
      if PickupContainerItem then pcall(PickupContainerItem, g.b, g.s) end
      if ClickSocketButton then pcall(ClickSocketButton, skState.selSocket) end
      if ClearCursor then pcall(ClearCursor) end
      refreshSocket()
    end)
    row:Show()
  end
  for k = #gems + 1, #skf.gemPool do skf.gemPool[k]:Hide() end
  skf.gemScroll:SetContentHeight(#gems * (rowH + 4) + 10)
  if #gems == 0 then skf.gemEmpty:Show() else skf.gemEmpty:Hide() end
end

local function ensureSocketFrame()
  if skf then return skf end
  local W, H = UI.SafeSize(1020, 624)
  local f = CreateFrame("Frame", "AnillaSocketFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 8)
  UI.ApplyWindowStyle(f, {
    title = "宝石镶嵌",
    portraitTex = "Interface\\Icons\\INV_Jewelcrafting_Gem_28",
    onClose = function(self)
      self:Hide()
      if CloseSocketInfo then pcall(CloseSocketInfo) end
    end,
  })

  local leftW = math.floor((W - 34) * 0.49)
  local rightW = W - 34 - leftW

  local lBox = UI.CreateInsetBox(f, false)
  lBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  lBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  lBox:SetWidth(leftW)

  f.itemSlot = UI.CreateItemSlot(lBox, 54)
  f.itemSlot:SetPoint("TOPLEFT", lBox, "TOPLEFT", 14, -14)
  f.itemSlot:EnableMouse(false)

  f.itemName = lBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.itemName, 17, "OUTLINE"); f.itemName:SetJustifyH("LEFT")
  f.itemName:SetPoint("LEFT", f.itemSlot, "RIGHT", 12, 0)
  f.itemName:SetPoint("RIGHT", lBox, "RIGHT", -12, 0)

  local sHdr = lBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sHdr, 14, "OUTLINE"); sHdr:SetTextColor(1, 0.84, 0.15)
  sHdr:SetPoint("TOPLEFT", lBox, "TOPLEFT", 14, -82)
  sHdr:SetText("1. 轻点选中插槽（点右侧宝石仅预览，点底部确认才镶嵌）")

  f.sockBtns = {}
  local sbW = math.floor((leftW - 36) / 3)
  for i = 1, 3 do
    local sb = CreateFrame("Button", nil, lBox)
    sb:SetSize(sbW, 122)
    sb:SetPoint("TOPLEFT", lBox, "TOPLEFT", 12 + (i - 1) * (sbW + 6), -106)
    sb:SetBackdrop(UI.BACKDROP_INSET)
    local sl = UI.CreateItemSlot(sb, 50); sl:SetPoint("TOP", sb, "TOP", 0, -10); sl:EnableMouse(false)
    sb.slot = sl
    local tt = sb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(tt, 13, "OUTLINE"); tt:SetPoint("TOP", sl, "BOTTOM", 0, -6)
    sb.typeText = tt
    local gt = sb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(gt, 11, ""); gt:SetPoint("BOTTOM", sb, "BOTTOM", 0, 8); gt:SetWidth(sbW - 10)
    sb.gemText = gt
    sb:SetScript("OnClick", function() skState.selSocket = i; refreshSocket() end)
    f.sockBtns[i] = sb
  end

  f.sockViewer = UI.CreateTooltipViewer(lBox, leftW - 24, H - 384)
  f.sockViewer:SetPoint("TOPLEFT", lBox, "TOPLEFT", 12, -238)
  f.sockViewer:SetPoint("TOPRIGHT", lBox, "TOPRIGHT", -12, -238)
  f.sockViewer:SetPoint("BOTTOM", lBox, "BOTTOM", 0, 66)

  f.btnApply = UI.CreateButton(lBox, "确认永久镶嵌", leftW - 24, 46, function()
    if StaticPopup_Show then
      StaticPopup_Show("ANILLA_CONFIRM_SOCKET_APPLY")
    elseif AcceptSockets then
      pcall(AcceptSockets)
    end
  end, { fontSize = 16 })
  f.btnApply:SetPoint("BOTTOMLEFT", lBox, "BOTTOMLEFT", 12, 10)
  f.btnApply:SetPoint("BOTTOMRIGHT", lBox, "BOTTOMRIGHT", -12, 10)

  -- 右侧自动筛选背包宝石列表
  local gFilters = { { "all", "全部" }, { "Red", "红" }, { "Yellow", "黄" }, { "Blue", "蓝" }, { "Meta", "多彩" } }
  f.gemTabs = {}
  local fw = math.floor((rightW - 16) / 5)
  for i, gf in ipairs(gFilters) do
    local t = UI.CreateTab(f, gf[2], fw, 32, function()
      skState.colorFilter = gf[1]
      for k, ot in ipairs(f.gemTabs) do ot:SetActive(k == i) end
      refreshSocket()
    end)
    t:SetPoint("TOPLEFT", lBox, "TOPRIGHT", 10 + (i - 1) * (fw + 4), 0)
    t:SetActive(i == 1)
    f.gemTabs[i] = t
  end

  local rBox = UI.CreateInsetBox(f, false)
  rBox:SetPoint("TOPLEFT", lBox, "TOPRIGHT", 10, -36)
  rBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  f.gemScroll = UI.CreateScrollBox(rBox, rightW - 14, H - 134)
  f.gemScroll:SetPoint("TOPLEFT", rBox, "TOPLEFT", 7, -7)
  f.gemScroll:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -7, 7)
  f.gemPool = {}

  local gEmpty = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(gEmpty, 14, ""); gEmpty:SetTextColor(0.72, 0.68, 0.60)
  gEmpty:SetPoint("CENTER", rBox, "CENTER", 0, 0)
  gEmpty:SetText("当前背包中暂无匹配颜色的宝石")
  f.gemEmpty = gEmpty

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseSocketInfo then pcall(CloseSocketInfo) end
    end,
  })
  skf = f
  return f
end

local tsevt = CreateFrame("Frame")
tsevt:RegisterEvent("TRADE_SHOW")
tsevt:RegisterEvent("TRADE_CLOSED")
tsevt:RegisterEvent("TRADE_PLAYER_ITEM_CHANGED")
tsevt:RegisterEvent("TRADE_TARGET_ITEM_CHANGED")
tsevt:RegisterEvent("TRADE_MONEY_CHANGED")
tsevt:RegisterEvent("TRADE_ACCEPT_UPDATE")
tsevt:RegisterEvent("SOCKET_INFO_UPDATE")
tsevt:RegisterEvent("SOCKET_INFO_CLOSE")
tsevt:RegisterEvent("BAG_UPDATE")
tsevt:RegisterEvent("PLAYER_MONEY")
tsevt:SetScript("OnEvent", function(_, event, arg1, arg2)
  if event == "TRADE_SHOW" then
    syncStockSuppress(_G.TradeFrame, alwaysTrue)
    trdState.playerAccepted = false
    trdState.targetAccepted = false
    trdState.scamWarnText = ""
    trdState.targetSlot7 = false
    local f = ensureTradeFrame()
    trdState.syncingMoney = true
    f.inGold:SetText("0"); f.inSilver:SetText("0")
    trdState.syncingMoney = false
    f:Show()
    refreshTrade()
  elseif event == "TRADE_CLOSED" then
    if trdf and trdf:IsShown() then trdf:Hide() end
  elseif event == "TRADE_ACCEPT_UPDATE" then
    trdState.playerAccepted = (arg1 == 1)
    trdState.targetAccepted = (arg2 == 1)
    if trdf and trdf:IsShown() then refreshTrade() end
  elseif event == "TRADE_TARGET_ITEM_CHANGED" or event == "TRADE_MONEY_CHANGED" then
    if trdState.playerAccepted or trdState.targetAccepted then
      trdState.scamWarnText = "⚠ 对方已更改交易内容，请仔细核对后再点确认！"
      UI.Toast("注意：对方更改了交易物品或金币！", 1.0, 0.30, 0.25)
    end
    if trdf and trdf:IsShown() then refreshTrade() end
  elseif event == "SOCKET_INFO_UPDATE" then
    syncStockSuppress(_G.ItemSocketingFrame, alwaysTrue)
    local f = ensureSocketFrame()
    if not f:IsShown() then
      skState.selSocket = 1
      f:Show()
    end
    refreshSocket()
  elseif event == "SOCKET_INFO_CLOSE" then
    if skf and skf:IsShown() then skf:Hide() end
  else
    if trdf and trdf:IsShown() then refreshTrade() end
    if skf and skf:IsShown() then refreshSocket() end
  end
end)
