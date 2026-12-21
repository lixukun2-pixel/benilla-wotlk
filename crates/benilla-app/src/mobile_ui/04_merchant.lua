-- DRWOW Mobile UI P0 · 04 商人双栏联动界面（购买/回购/修理/纹章兑换 + 紧凑随身背包）
-- 纯原生 3.3.5a API，经典魔兽石铁暗红配色；自动处理 DragonUI merchant 冲突。

if ANILLA_P0_MERCHANT_BOOTED then return end
ANILLA_P0_MERCHANT_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end
if not UI.ShouldTakeOver("merchant") then return end

local mf = nil
local mState = {
  tab = 1, -- 1=购买 2=回购
  onlyUsable = false,
  query = "",
  bagCat = "all",
  selKind = nil, -- "buy" | "buyback" | "bag"
  selIdx = nil,
  selBag = nil,
  selSlot = nil,
}

local function clearMerchantSearchFocus()
  if mf and mf.searchBox and mf.searchBox.ClearFocus then
    if not mf.searchBox.HasFocus or mf.searchBox:HasFocus() then
      mf.searchBox:ClearFocus()
    end
  end
end

local function formatMerchantCost(idx)
  local _, _, price, _, _, _, extCost = GetMerchantItemInfo(idx)
  local parts = {}
  if price and price > 0 then
    parts[#parts + 1] = UI.FormatMoney(price)
  end
  if extCost and GetMerchantItemCostInfo then
    local hon, arena, itemCnt = GetMerchantItemCostInfo(idx)
    if hon and hon > 0 then
      parts[#parts + 1] = "|cffffd100荣誉×" .. hon .. "|r"
    end
    if arena and arena > 0 then
      parts[#parts + 1] = "|cff66ccff竞技场×" .. arena .. "|r"
    end
    if itemCnt and itemCnt > 0 and GetMerchantItemCostItem then
      for ci = 1, itemCnt do
        local ctex, cval, clink = GetMerchantItemCostItem(idx, ci)
        local cname = clink and GetItemInfo and GetItemInfo(clink) or "代币"
        if ctex and ctex ~= "" then
          parts[#parts + 1] = "|T" .. ctex .. ":15:15:0:0|t |cff79d2ff" .. cname .. "×" .. tostring(cval or 1) .. "|r"
        else
          parts[#parts + 1] = "|cff79d2ff" .. cname .. "×" .. tostring(cval or 1) .. "|r"
        end
      end
    end
  end
  return (#parts > 0) and table.concat(parts, "  ") or "免费"
end

local function refreshMerchantDetail()
  if not mf then return end
  if mState.selKind == "buy" and mState.selIdx then
    local idx = mState.selIdx
    local name, tex, price, qty, numAvail, _, extCost = GetMerchantItemInfo(idx)
    local link = GetMerchantItemLink(idx)
    if not name then mState.selKind = nil else
      local lines = UI.ScanTooltip(function(tt) tt:SetMerchantItem(idx) end)
      lines[#lines + 1] = { left = "购买所需", lr = 0.85, lg = 0.82, lb = 0.72, right = formatMerchantCost(idx), rr = 1, rg = 1, rb = 1 }
      mf.detailViewer:SetLines(lines)
      mf.btnPrimary:SetText("购 买 (×" .. tostring(qty or 1) .. ")")
      mf.btnPrimary:Enable()
      local maxStack = GetMerchantItemMaxStack and GetMerchantItemMaxStack(idx) or 1
      if maxStack > 1 then mf.btnBulk:Enable() else mf.btnBulk:Disable() end
      local equipLoc = link and GetItemInfo and select(9, GetItemInfo(link))
      if equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG" then
        mf.btnTry:Enable(); mf.btnCmp:Enable()
      else
        mf.btnTry:Disable(); mf.btnCmp:Disable()
      end
      return
    end
  elseif mState.selKind == "buyback" and mState.selIdx then
    local idx = mState.selIdx
    local name, _, price = GetBuybackItemInfo(idx)
    if name then
      local lines = UI.ScanTooltip(function(tt) tt:SetBuybackItem(idx) end)
      lines[#lines + 1] = { left = "回购价格", lr = 0.85, lg = 0.82, lb = 0.72, right = UI.FormatMoney(price or 0), rr = 1, rg = 1, rb = 1 }
      mf.detailViewer:SetLines(lines)
      mf.btnPrimary:SetText("回购物品")
      mf.btnPrimary:Enable()
      mf.btnBulk:Disable(); mf.btnTry:Disable(); mf.btnCmp:Enable()
      return
    end
  elseif mState.selKind == "bag" and mState.selBag ~= nil and mState.selSlot ~= nil then
    local tex, cnt, _, _, _, _, link = GetContainerItemInfo(mState.selBag, mState.selSlot)
    if tex and link then
      local sellPrice = select(11, GetItemInfo(link)) or 0
      local lines = UI.ScanTooltip(function(tt) tt:SetBagItem(mState.selBag, mState.selSlot) end)
      lines[#lines + 1] = { left = "出售可得", lr = 0.85, lg = 0.82, lb = 0.72, right = sellPrice > 0 and UI.FormatMoney(sellPrice * (cnt or 1)) or "不可出售", rr = 1, rg = 1, rb = 1 }
      mf.detailViewer:SetLines(lines)
      if sellPrice > 0 then
        mf.btnPrimary:SetText("出 售 (+" .. UI.FormatMoney(sellPrice * (cnt or 1)) .. ")")
        mf.btnPrimary:Enable()
      else
        mf.btnPrimary:SetText("不可出售")
        mf.btnPrimary:Disable()
      end
      mf.btnBulk:Disable(); mf.btnTry:Disable(); mf.btnCmp:Enable()
      return
    end
  end
  mf.detailViewer:Clear("轻点左侧商品查看属性与装备对比（防止误花金币或纹章）\n\n点击右侧随身背包物品可安全出售，或点顶栏「一键卖灰」。")
  mf.btnPrimary:SetText("请选择商品或物品")
  mf.btnPrimary:Disable()
  mf.btnBulk:Disable(); mf.btnTry:Disable(); mf.btnCmp:Disable()
end

local function refreshMerchant()
  if not mf or not mf:IsShown() then return end
  local npcName = UnitName("npc") or "商人"
  mf.titleText:SetText(npcName .. " · 商人")
  if SetPortraitTexture and mf.portraitBadge then
    pcall(SetPortraitTexture, mf.portraitBadge.icon, "npc")
  end

  local numMerch = GetMerchantNumItems and GetMerchantNumItems() or 0
  local numBB = GetNumBuybackItems and GetNumBuybackItems() or 0
  mf.tabBuy.label:SetText("商品购买 (" .. numMerch .. ")")
  mf.tabBB.label:SetText("回购 (" .. numBB .. ")")

  -- 1. 左侧商品/回购 2 列滑屏大卡片（淘汰原版 10 件翻页箭头）
  local items = {}
  local qlow = string.lower(mState.query or "")
  if mState.tab == 1 then
    for i = 1, numMerch do
      local name, tex, price, qty, numAvail, isUsable, extCost = GetMerchantItemInfo(i)
      local link = GetMerchantItemLink(i)
      if name then
        local pass = true
        if mState.onlyUsable and not isUsable then pass = false end
        if pass and qlow ~= "" and not string.find(string.lower(name), qlow, 1, true) then pass = false end
        if pass then
          local quality = link and GetItemInfo and select(3, GetItemInfo(link)) or 1
          local ilvl = link and GetItemInfo and select(4, GetItemInfo(link)) or 0
          items[#items + 1] = {
            kind = "buy", idx = i, name = name, tex = tex, qty = qty or 1,
            numAvail = numAvail or -1, isUsable = isUsable, q = quality, ilvl = ilvl,
            costStr = formatMerchantCost(i),
          }
        end
      end
    end
  else
    for i = 1, numBB do
      local name, tex, price, qty = GetBuybackItemInfo(i)
      local link = GetBuybackItemLink(i)
      if name then
        local quality = link and GetItemInfo and select(3, GetItemInfo(link)) or 1
        items[#items + 1] = {
          kind = "buyback", idx = i, name = name, tex = tex, qty = qty or 1,
          numAvail = -1, isUsable = true, q = quality, ilvl = 0,
          costStr = UI.FormatMoney(price or 0),
        }
      end
    end
  end

  local sc = mf.merchScroll.content
  local cardW = math.floor(((mf.merchScroll:GetWidth() or 640) - 24) / 2)
  local cardH, gap = 74, 8
  for i, it in ipairs(items) do
    local c = mf.cardPool[i]
    if not c then
      c = CreateFrame("Button", nil, sc)
      c:SetBackdrop(UI.BACKDROP_INSET)
      local slot = UI.CreateItemSlot(c, 52)
      slot:SetPoint("LEFT", c, "LEFT", 8, 0)
      slot:EnableMouse(false)
      c.slot = slot
      local nm = c:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 15, "OUTLINE")
      nm:SetPoint("TOPLEFT", slot, "TOPRIGHT", 10, -2)
      nm:SetPoint("TOPRIGHT", c, "TOPRIGHT", -8, -2)
      nm:SetJustifyH("LEFT")
      c.nameText = nm
      local cost = c:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cost, 13, "OUTLINE")
      cost:SetPoint("BOTTOMLEFT", slot, "BOTTOMRIGHT", 10, 4)
      cost:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -8, 4)
      cost:SetJustifyH("LEFT")
      c.costText = cost
      c:SetScript("OnClick", function(self)
        clearMerchantSearchFocus()
        mState.selKind = self._kind
        mState.selIdx = self._idx
        mState.selBag, mState.selSlot = nil, nil
        UI.HideCompare()
        refreshMerchant()
      end)
      mf.cardPool[i] = c
    end
    local col = (i - 1) % 2
    local row = math.floor((i - 1) / 2)
    c:ClearAllPoints()
    c:SetSize(cardW, cardH)
    c:SetPoint("TOPLEFT", sc, "TOPLEFT", 4 + col * (cardW + gap), -(4 + row * (cardH + gap)))
    c._kind, c._idx = it.kind, it.idx
    c.slot.icon:SetTexture(it.tex); c.slot.icon:Show()
    local qr, qg, qb = UI.QualityColor(it.q)
    c.slot:SetBorderColor(it.q >= 2 and qr or 0.55, it.q >= 2 and qg or 0.52, it.q >= 2 and qb or 0.47, 1, 2)
    c.slot.countText:SetText(it.qty > 1 and tostring(it.qty) or "")
    c.slot.ilvlText:SetText(it.ilvl > 1 and tostring(it.ilvl) or "")
    if not it.isUsable then c.slot.unusableTint:Show() else c.slot.unusableTint:Hide() end
    local availTag = (it.numAvail and it.numAvail >= 0) and (" |cffffd100[剩" .. it.numAvail .. "]|r") or ""
    c.nameText:SetText(it.name .. availTag)
    c.nameText:SetTextColor(qr, qg, qb)
    c.costText:SetText(it.costStr)
    local sel = (mState.selKind == it.kind and mState.selIdx == it.idx)
    if sel then
      c:SetBackdropColor(0.24, 0.20, 0.14, 0.96)
      c:SetBackdropBorderColor(1.0, 0.84, 0.12, 1)
    else
      c:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
      c:SetBackdropBorderColor(0.38, 0.35, 0.31, 1)
    end
    c:Show()
  end
  for i = #items + 1, #mf.cardPool do mf.cardPool[i]:Hide() end
  mf.merchScroll:SetContentHeight(math.max(1, math.ceil(#items / 2)) * (cardH + gap) + 12)

  -- 底部修理按钮与资产余额
  if CanMerchantRepair and CanMerchantRepair() then
    local cost, canRep = GetRepairAllCost and GetRepairAllCost() or 0, false
    if GetRepairAllCost then cost, canRep = GetRepairAllCost() end
    if canRep and cost and cost > 0 then
      mf.btnRepair:SetText("全身修理(" .. UI.FormatMoney(cost) .. ")")
      mf.btnRepair:Enable()
    else
      mf.btnRepair:SetText("无需修理")
      mf.btnRepair:Disable()
    end
    mf.btnRepair:Show()
    if CanGuildBankRepair and CanGuildBankRepair() and canRep and cost and cost > 0 then
      mf.btnGuildRepair:Show(); mf.btnGuildRepair:Enable()
    else
      mf.btnGuildRepair:Hide()
    end
  else
    mf.btnRepair:Hide(); mf.btnGuildRepair:Hide()
  end
  mf.moneyText:SetText(UI.FormatMoney(GetMoney and GetMoney() or 0))

  -- 2. 右侧紧凑随身背包（8 列滑屏）
  local used, total, junkCnt = 0, 0, 0
  local invEntries = {}
  for b = 0, 4 do
    local n = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    local free = GetContainerNumFreeSlots and GetContainerNumFreeSlots(b) or 0
    total = total + n; used = used + math.max(0, n - free)
    for s = 1, n do
      local tex, cnt, locked, q, _, _, link = GetContainerItemInfo(b, s)
      if q == 0 and link then
        local sp = select(11, GetItemInfo(link)) or 0
        if sp > 0 then junkCnt = junkCnt + 1 end
      end
      local keep = true
      if mState.bagCat == "junk" then keep = (link ~= nil and q == 0)
      elseif mState.bagCat == "gear" then
        local eq = link and GetItemInfo and select(9, GetItemInfo(link))
        keep = (eq ~= nil and eq ~= "" and eq ~= "INVTYPE_BAG")
      elseif mState.bagCat == "consumable" then
        local it = link and GetItemInfo and select(6, GetItemInfo(link))
        keep = (it == "消耗品" or it == "Consumable")
      end
      if keep then
        invEntries[#invEntries + 1] = { b = b, s = s, tex = tex, cnt = cnt or 0, q = q, link = link }
      end
    end
  end
  mf.bagTitle:SetText("随身背包 " .. used .. "/" .. total)
  mf.btnSellJunk:SetText(junkCnt > 0 and ("一键卖灰(" .. junkCnt .. ")") or "无灰装")
  if junkCnt > 0 then mf.btnSellJunk:Enable() else mf.btnSellJunk:Disable() end

  local bc = mf.bagScroll.content
  local cols, cell, bgap = 8, 52, 5
  for i, e in ipairs(invEntries) do
    local btn = mf.bagPool[i]
    if not btn then
      btn = UI.CreateItemSlot(bc, cell)
      btn:SetScript("OnClick", function(self)
        clearMerchantSearchFocus()
        UI.HideCompare()
        local now = GetTime and GetTime() or 0
        local key = self._bag .. ":" .. self._slot
        local dbl = ANILLA_DOUBLE_TAP_ACTION and mState._lk == key and (now - (mState._lt or 0)) <= 0.35
        mState._lk, mState._lt = key, now
        mState.selKind = "bag"; mState.selBag = self._bag; mState.selSlot = self._slot; mState.selIdx = nil
        refreshMerchant()
        if dbl and GetContainerItemInfo(self._bag, self._slot) then
          pcall(UseContainerItem, self._bag, self._slot)
        end
      end)
      mf.bagPool[i] = btn
    end
    local col = (i - 1) % cols
    local row = math.floor((i - 1) / cols)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", bc, "TOPLEFT", 4 + col * (cell + bgap), -(4 + row * (cell + bgap)))
    btn._bag, btn._slot = e.b, e.s
    if e.tex then
      btn.icon:SetTexture(e.tex); btn.icon:Show()
      btn.countText:SetText(e.cnt > 1 and tostring(e.cnt) or "")
      local qr, qg, qb = UI.QualityColor(e.q)
      btn:SetBorderColor(e.q and e.q >= 2 and qr or 0.55, e.q and e.q >= 2 and qg or 0.52, e.q and e.q >= 2 and qb or 0.47, 1, 2)
    else
      btn.icon:Hide(); btn.countText:SetText("")
      btn:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
    end
    if mState.selKind == "bag" and mState.selBag == e.b and mState.selSlot == e.s then
      btn.selGlow:Show()
    else
      btn.selGlow:Hide()
    end
    btn:Show()
  end
  for i = #invEntries + 1, #mf.bagPool do mf.bagPool[i]:Hide() end
  mf.bagScroll:SetContentHeight(math.max(1, math.ceil(#invEntries / cols)) * (cell + bgap) + 10)

  refreshMerchantDetail()
end

local function ensureMerchantFrame()
  if mf then return mf end
  local W, H = UI.SafeSize(1232, 680)
  local f = CreateFrame("Frame", "AnillaMerchantFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 4)
  UI.ApplyWindowStyle(f, {
    title = "商人",
    portraitTex = "Interface\\Icons\\INV_Misc_Coin_01",
    onClose = function(self)
      self:Hide()
      if CloseMerchant then pcall(CloseMerchant) end
    end,
  })

  local leftW = math.floor((W - 34) * 0.56)
  local rightW = W - 34 - leftW

  -- 顶栏：只看可用（对齐左栏右缘）+ 搜索框（含放大镜图标、占位提示与清除/取消光标 ×）+ 标题自动防重叠
  local chkBtn = UI.CreateButton(f.header, "只看可用: 关", 122, 34, function(self)
    clearMerchantSearchFocus()
    mState.onlyUsable = not mState.onlyUsable
    self:SetText(mState.onlyUsable and "只看可用: 开" or "只看可用: 关")
    refreshMerchant()
  end, { fontSize = 13 })
  chkBtn:SetPoint("RIGHT", f.header, "LEFT", leftW + 4, 0)

  local searchW = math.min(220, math.max(176, leftW - 360))
  local search = CreateFrame("EditBox", "AnillaMerchantSearchBox", f.header)
  search:SetSize(searchW, 34)
  search:SetPoint("RIGHT", chkBtn, "LEFT", -8, 0)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.95)
  search:SetBackdropBorderColor(0.45, 0.41, 0.36, 1)
  search:SetTextInsets(28, 30, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetTextColor(1, 1, 1)

  -- 限制商人名字右边界位于搜索框左侧，彻底避免长 NPC 名字与搜索框重叠
  f.titleText:SetPoint("RIGHT", search, "LEFT", -12, 0)
  f.titleText:SetJustifyH("LEFT")
  f.titleText:SetWordWrap(false)

  -- 搜索框左侧 3.3.5a 原生放大镜图样
  local mag = search:CreateTexture(nil, "ARTWORK")
  mag:SetSize(18, 18)
  mag:SetPoint("LEFT", search, "LEFT", 7, 0)
  mag:SetTexture("Interface\\Minimap\\Tracking\\None")
  mag:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  mag:SetVertexColor(0.86, 0.80, 0.68, 0.92)

  -- 搜索框占位提示文字
  local ph = search:CreateFontString(nil, "ARTWORK")
  UI.SetFont(ph, 13, "")
  ph:SetPoint("LEFT", search, "LEFT", 28, 0)
  ph:SetPoint("RIGHT", search, "RIGHT", -30, 0)
  ph:SetJustifyH("LEFT")
  ph:SetWordWrap(false)
  ph:SetText("搜索商品名称...")
  ph:SetTextColor(0.55, 0.52, 0.47)

  search:SetScript("OnTextChanged", function(self)
    local txt = self:GetText() or ""
    mState.query = txt
    if txt == "" then ph:Show() else ph:Hide() end
    refreshMerchant()
  end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  search:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  search:SetScript("OnEditFocusGained", function(self)
    UI.HideCompare()
    self:SetBackdropBorderColor(0.86, 0.74, 0.38, 1)
  end)
  search:SetScript("OnEditFocusLost", function(self)
    self:SetBackdropBorderColor(0.45, 0.41, 0.36, 1)
  end)

  -- 搜索框右侧 × 按钮：清空输入并移除光标焦点（与背包搜索框一致）
  local clr = CreateFrame("Button", nil, search)
  clr:SetSize(28, 28)
  clr:SetPoint("RIGHT", search, "RIGHT", -2, 0)
  clr:SetFrameLevel(search:GetFrameLevel() + 2)
  clr:EnableMouse(true)
  local clrFs = clr:CreateFontString(nil, "OVERLAY")
  UI.SetFont(clrFs, 15, "OUTLINE")
  clrFs:SetPoint("CENTER", clr, "CENTER", 0, 0)
  clrFs:SetText("×")
  clrFs:SetTextColor(0.85, 0.78, 0.65)
  clr:SetScript("OnClick", function()
    search:SetText("")
    mState.query = ""
    ph:Show()
    search:ClearFocus()
    refreshMerchant()
  end)
  f.searchBox = search
  f.searchPlaceholder = ph

  -- 点击商店窗口或顶栏空白处也能自然取消搜索框光标
  f:HookScript("OnMouseDown", clearMerchantSearchFocus)
  if f.header then f.header:HookScript("OnMouseDown", clearMerchantSearchFocus) end

  local bSell = UI.CreateButton(f.header, "一键卖灰", 120, 36, function()
    clearMerchantSearchFocus()
    UI.SellAllJunk()
  end, { fontSize = 14 })
  bSell:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)
  f.btnSellJunk = bSell

  local bTitle = f.header:CreateFontString(nil, "OVERLAY")
  UI.SetFont(bTitle, 15, "OUTLINE")
  bTitle:SetTextColor(1, 0.82, 0)
  bTitle:SetPoint("RIGHT", bSell, "LEFT", -12, 0)
  f.bagTitle = bTitle

  -- 左侧商人页签 + 商品列表 + 修理底栏
  f.tabBuy = UI.CreateTab(f, "商品购买", 150, 34, function()
    clearMerchantSearchFocus()
    UI.HideCompare()
    mState.tab = 1; f.tabBuy:SetActive(true); f.tabBB:SetActive(false); refreshMerchant()
  end)
  f.tabBuy:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -66)
  f.tabBuy:SetActive(true)

  f.tabBB = UI.CreateTab(f, "回购", 120, 34, function()
    clearMerchantSearchFocus()
    UI.HideCompare()
    mState.tab = 2; f.tabBuy:SetActive(false); f.tabBB:SetActive(true); refreshMerchant()
  end)
  f.tabBB:SetPoint("LEFT", f.tabBuy, "RIGHT", 6, 0)

  local mBox = UI.CreateInsetBox(f, false)
  mBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -100)
  mBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 68)
  mBox:SetWidth(leftW)
  f.merchScroll = UI.CreateScrollBox(mBox, leftW - 10, H - 180)
  f.merchScroll:SetPoint("TOPLEFT", mBox, "TOPLEFT", 5, -5)
  f.merchScroll:SetPoint("BOTTOMRIGHT", mBox, "BOTTOMRIGHT", -5, 5)
  f.cardPool = {}

  -- 左底修理与金币栏
  f.btnRepair = UI.CreateButton(f, "全身修理", 168, 42, function()
    if RepairAllItems then pcall(RepairAllItems, false); UI.Toast("已完成全身修理", 0.35, 1.0, 0.35) end
  end, { fontSize = 14 })
  f.btnRepair:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 14)

  f.btnGuildRepair = UI.CreateButton(f, "公会修理", 110, 42, function()
    if RepairAllItems then pcall(RepairAllItems, true); UI.Toast("已使用公会资金修理", 0.35, 1.0, 0.35) end
  end, { fontSize = 14 })
  f.btnGuildRepair:SetPoint("LEFT", f.btnRepair, "RIGHT", 8, 0)

  f.moneyText = f:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.moneyText, 15, "OUTLINE")
  f.moneyText:SetPoint("BOTTOMRIGHT", mBox, "BOTTOMRIGHT", -4, -40)

  -- 右侧：紧凑随身背包 + 下方详情确认卡
  local bCats = { { "all", "全部" }, { "gear", "装备" }, { "junk", "垃圾" }, { "consumable", "消耗" } }
  f.bagTabs = {}
  for i, bc in ipairs(bCats) do
    local t = UI.CreateTab(f, bc[2], 84, 34, function()
      mState.bagCat = bc[1]
      for k, ot in ipairs(f.bagTabs) do ot:SetActive(k == i) end
      refreshMerchant()
    end)
    t:SetPoint("TOPLEFT", mBox, "TOPRIGHT", 12 + (i - 1) * 88, 34)
    t:SetActive(i == 1)
    f.bagTabs[i] = t
  end

  local bBoxH = math.floor((H - 120) * 0.48)
  local bBox = UI.CreateInsetBox(f, false)
  bBox:SetPoint("TOPLEFT", mBox, "TOPRIGHT", 10, 0)
  bBox:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -100)
  bBox:SetHeight(bBoxH)
  f.bagScroll = UI.CreateScrollBox(bBox, rightW - 10, bBoxH - 10)
  f.bagScroll:SetPoint("TOPLEFT", bBox, "TOPLEFT", 5, -5)
  f.bagScroll:SetPoint("BOTTOMRIGHT", bBox, "BOTTOMRIGHT", -5, 5)
  f.bagPool = {}

  local dBoxH = math.max(200, H - 122 - bBoxH)
  local dBox = UI.CreateInsetBox(f, false)
  dBox:SetPoint("TOPLEFT", bBox, "BOTTOMLEFT", 0, -8)
  dBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  f.detailViewer = UI.CreateTooltipViewer(dBox, rightW - 16, dBoxH - 110)
  f.detailViewer:SetPoint("TOPLEFT", dBox, "TOPLEFT", 8, -8)
  f.detailViewer:SetPoint("TOPRIGHT", dBox, "TOPRIGHT", -8, -8)
  f.detailViewer:SetPoint("BOTTOM", dBox, "BOTTOM", 0, 96)

  f.btnCmp = UI.CreateButton(dBox, "对比当前装备", 136, 32, function()
    clearMerchantSearchFocus()
    if UI.IsCompareShown and UI.IsCompareShown() then
      UI.HideCompare()
      return
    end
    if mState.selKind == "buy" and mState.selIdx then
      local link = GetMerchantItemLink and GetMerchantItemLink(mState.selIdx) or nil
      UI.ShowCompare(dBox, function(tt) tt:SetMerchantItem(mState.selIdx) end, "LEFT", { link = link, compareOnly = true })
    elseif mState.selKind == "buyback" and mState.selIdx then
      local link = GetBuybackItemLink and GetBuybackItemLink(mState.selIdx) or nil
      UI.ShowCompare(dBox, function(tt) tt:SetBuybackItem(mState.selIdx) end, "LEFT", { link = link, compareOnly = true })
    elseif mState.selKind == "bag" and mState.selBag ~= nil then
      local link = GetContainerItemLink and GetContainerItemLink(mState.selBag, mState.selSlot) or nil
      UI.ShowCompare(dBox, function(tt) tt:SetBagItem(mState.selBag, mState.selSlot) end, "LEFT", { link = link, compareOnly = true })
    end
  end, { fontSize = 13 })
  f.btnCmp:SetPoint("BOTTOMRIGHT", dBox, "BOTTOMRIGHT", -8, 58)

  local bw = math.floor((rightW - 32) / 3)
  f.btnPrimary = UI.CreateButton(dBox, "购 买", bw + 26, 44, function()
    if mState.selKind == "buy" and mState.selIdx then
      pcall(BuyMerchantItem, mState.selIdx, 1)
    elseif mState.selKind == "buyback" and mState.selIdx then
      pcall(BuybackItem, mState.selIdx)
    elseif mState.selKind == "bag" and mState.selBag ~= nil then
      pcall(UseContainerItem, mState.selBag, mState.selSlot)
    end
  end, { fontSize = 15 })
  f.btnPrimary:SetPoint("BOTTOMLEFT", dBox, "BOTTOMLEFT", 8, 8)

  f.btnBulk = UI.CreateButton(dBox, "批量购买", bw - 12, 44, function()
    if mState.selKind ~= "buy" or not mState.selIdx then return end
    local idx = mState.selIdx
    local maxS = GetMerchantItemMaxStack and GetMerchantItemMaxStack(idx) or 20
    UI.OpenSplit(math.min(200, maxS * 5), "批量购买数量", "确认购买", function(qty)
      pcall(BuyMerchantItem, idx, qty)
    end, math.min(20, maxS))
  end, { fontSize = 14 })
  f.btnBulk:SetPoint("LEFT", f.btnPrimary, "RIGHT", 8, 0)

  f.btnTry = UI.CreateButton(dBox, "试穿外观", bw - 14, 44, function()
    if mState.selKind == "buy" and mState.selIdx then
      local link = GetMerchantItemLink(mState.selIdx)
      if link and DressUpItemLink then DressUpItemLink(link) end
    end
  end, { fontSize = 14 })
  f.btnTry:SetPoint("LEFT", f.btnBulk, "RIGHT", 8, 0)

  f:SetScript("OnHide", function()
    clearMerchantSearchFocus()
  end)
  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      clearMerchantSearchFocus()
      self:Hide()
      if CloseMerchant then pcall(CloseMerchant) end
    end,
  })
  mf = f
  return f
end

local mevt = CreateFrame("Frame")
mevt:RegisterEvent("MERCHANT_SHOW")
mevt:RegisterEvent("MERCHANT_CLOSED")
mevt:RegisterEvent("MERCHANT_UPDATE")
mevt:RegisterEvent("BAG_UPDATE")
mevt:RegisterEvent("PLAYER_MONEY")
mevt:RegisterEvent("UPDATE_INVENTORY_DURABILITY")
mevt:SetScript("OnEvent", function(_, event)
  if event == "MERCHANT_SHOW" then
    -- 视觉隐藏原生 MerchantFrame 但保留会话（绝不调用 CloseMerchant）
    if MerchantFrame then
      MerchantFrame:SetAlpha(0)
      MerchantFrame:ClearAllPoints()
      MerchantFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000)
    end
    if UI.CloseBags then UI.CloseBags() end
    mState.tab = 1; mState.selKind = nil; mState.query = ""
    local f = ensureMerchantFrame()
    if f.searchBox then
      f.searchBox:SetText("")
      f.searchBox:ClearFocus()
    end
    if f.searchPlaceholder then f.searchPlaceholder:Show() end
    f:Show()
    refreshMerchant()
  elseif event == "MERCHANT_CLOSED" then
    if mf then mf:Hide() end
  elseif mf and mf:IsShown() then
    refreshMerchant()
  end
end)
