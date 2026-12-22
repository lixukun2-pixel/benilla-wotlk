-- DRWOW Mobile UI P1 · 10 拍卖行（自动算单价 + 免拖寄售）与邮箱（安全一键全收跳过 C.O.D. + 免拖发信）
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红与羊皮纸风格。
-- 共存规则：
--   · 拍卖行（AuctionFrame）：策略 C —— DragonUI 无拍卖行模块，双环境直接启用。
--   · 邮箱（MailFrame）：策略 A —— 检测到启用 DragonUI mail 时严格退让显示巨龙界面；无巨龙 UI 时启用本界面。

if ANILLA_P1_AUCTION_MAIL_BOOTED then return end
ANILLA_P1_AUCTION_MAIL_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local INK_R, INK_G, INK_B = 0.17, 0.11, 0.05

local function syncStockSuppress(frame, shouldSuppressFn)
  if not frame then return end
  if not frame.__anillaSuppHook and frame.HookScript then
    frame.__anillaSuppHook = true
    frame:HookScript("OnShow", function(self)
      if shouldSuppressFn() then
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
  if shouldSuppressFn() then
    frame:SetAlpha(0)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2500, 2500)
    if frame.EnableMouse then frame:EnableMouse(false) end
  else
    frame:SetAlpha(1)
    if frame.EnableMouse then frame:EnableMouse(true) end
  end
end

local function makeEditBox(parent, name, w, h, numeric)
  local eb = CreateFrame("EditBox", name, parent)
  eb:SetSize(w, h)
  eb:SetAutoFocus(false)
  eb:SetBackdrop(UI.BACKDROP_INSET)
  eb:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  eb:SetBackdropBorderColor(0.46, 0.42, 0.36, 1)
  eb:SetTextInsets(8, 8, 0, 0)
  UI.SetFont(eb, 14, "")
  eb:SetTextColor(1, 1, 1)
  if numeric and eb.SetNumeric then eb:SetNumeric(true) end
  eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return eb
end

local function countNormalBagFreeSlots()
  local free = 0
  for b = 0, 4 do
    if GetContainerNumFreeSlots then
      local nf, btype = GetContainerNumFreeSlots(b)
      if (btype or 0) == 0 then
        free = free + (nf or 0)
      end
    end
  end
  return free
end

--------------------------------------------------------------------------------
-- PART A: 拍卖行手游三页签宽窗（策略 C：双环境直接启用）
--------------------------------------------------------------------------------
local ahf = nil
local ahState = {
  tab = 1,             -- 1=浏览, 2=竞标, 3=出售/寄售
  query = "",
  classIdx = nil,      -- nil=全部
  qualityIdx = 0,      -- 0=全部, 2=绿+, 3=蓝+, 4=紫+
  onlyBuyout = false,
  page = 0,
  selList = "list",    -- "list" | "bidder"
  selIdx = nil,
  runTime = 2,         -- 1=12h, 2=24h, 3=48h
  compareShown = false,
  sortAsc = true,
}

local QUALITY_CYCLE = {
  { 0, "品质: 全部" },
  { 2, "品质: 精良+" },
  { 3, "品质: 稀有+" },
  { 4, "品质: 史诗+" },
}

local TIME_LEFT_TEXT = {
  [1] = "|cffff4444极短|r",
  [2] = "|cffffcc33中|r",
  [3] = "|cff55ee55长|r",
  [4] = "|cff88ccff极长|r",
}

local function alwaysSuppressAH()
  return true
end

if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_AH_BUYOUT"] = {
    text = "确认以一口价购买该物品吗？\n%s",
    button1 = "确认购买",
    button2 = "取消",
    OnAccept = function(self, data)
      if data and PlaceAuctionBid then
        pcall(PlaceAuctionBid, data.list, data.idx, data.price)
      end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_CONFIRM_AH_BID"] = {
    text = "确认对该物品出价竞标吗？\n%s",
    button1 = "确认出价",
    button2 = "取消",
    OnAccept = function(self, data)
      if data and PlaceAuctionBid then
        pcall(PlaceAuctionBid, data.list, data.idx, data.price)
      end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_CONFIRM_AH_CANCEL"] = {
    text = "确定取消该拍卖吗？若已有竞标将扣除手续费。",
    button1 = "确认取消",
    button2 = "取消",
    OnAccept = function(self, idx)
      if idx and CancelAuction then pcall(CancelAuction, idx) end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
end

local function computeNextBid(minBid, minInc, bidAmount)
  if (bidAmount or 0) > 0 then
    return bidAmount + math.max(1, minInc or 1)
  end
  return math.max(1, minBid or 1)
end

local function doAuctionQuery(page)
  if CanSendAuctionQuery and not CanSendAuctionQuery() then
    UI.Toast("拍卖行查询冷却中，请稍候再试", 1.0, 0.78, 0.25)
    return
  end
  ahState.page = math.max(0, page or 0)
  ahState.selIdx = nil
  if QueryAuctionItems then
    local qVal = QUALITY_CYCLE[ahState.qualityIdx + 1] and QUALITY_CYCLE[ahState.qualityIdx + 1][1] or 0
    pcall(QueryAuctionItems, ahState.query or "", nil, nil, 0, ahState.classIdx or 0, 0, ahState.page, 0, qVal, false)
  end
end

local function refreshAuctionSelectionBar()
  if not ahf then return end
  ahf.moneyText:SetText(UI.FormatMoney(GetMoney and GetMoney() or 0))
  local listType = (ahState.tab == 2) and "bidder" or "list"
  local idx = ahState.selIdx
  local batch = (GetNumAuctionItems and select(1, GetNumAuctionItems(listType))) or 0
  if not idx or idx < 1 or idx > batch then
    ahf.selSlot.icon:Hide()
    ahf.selTitle:SetText("请在上方列表轻点选择商品（竞标/一口价均有二次确认）")
    ahf.selTitle:SetTextColor(0.75, 0.72, 0.65)
    ahf.selSub:SetText("")
    ahf.btnCmp:Disable()
    ahf.btnBid:Disable()
    ahf.btnBuyout:Disable()
    return
  end

  local name, tex, count, quality, _, _, minBid, minInc, buyout, bidAmt, highBidder, owner = GetAuctionItemInfo(listType, idx)
  if not name then
    ahState.selIdx = nil
    refreshAuctionSelectionBar()
    return
  end
  count = math.max(1, tonumber(count) or 1)
  local qr, qg, qb = UI.QualityColor(quality)
  ahf.selSlot.icon:SetTexture(tex or "Interface\\Icons\\INV_Misc_QuestionMark")
  ahf.selSlot.icon:Show()
  ahf.selSlot:SetBorderColor(qr, qg, qb, 1, 2)
  ahf.selTitle:SetText(name .. (count > 1 and (" ×" .. count) or ""))
  ahf.selTitle:SetTextColor(qr, qg, qb)
  ahf.selSub:SetText("卖家: " .. (owner or "未知") .. (highBidder and "  |cff44ff44[当前最高出价]|r" or ""))

  ahf.btnCmp:Enable()
  local nextBid = computeNextBid(minBid, minInc, bidAmt)
  local money = GetMoney and GetMoney() or 0
  ahf.btnBid:SetText("竞标 (" .. UI.FormatMoney(nextBid) .. ")")
  if nextBid <= money and not highBidder then ahf.btnBid:Enable() else ahf.btnBid:Disable() end

  if (buyout or 0) > 0 then
    ahf.btnBuyout:SetText("一口价 (" .. UI.FormatMoney(buyout) .. ")")
    if buyout <= money then ahf.btnBuyout:Enable() else ahf.btnBuyout:Disable() end
  else
    ahf.btnBuyout:SetText("无一口价")
    ahf.btnBuyout:Disable()
  end
end

local function renderAuctionList(listType, scrollBox, pool, emptyLabel)
  local batch, total = 0, 0
  if GetNumAuctionItems then
    batch, total = GetNumAuctionItems(listType)
  end
  batch = batch or 0
  total = total or 0

  local rows = {}
  for i = 1, batch do
    local name, tex, count, quality, _, lvl, minBid, minInc, buyout, bidAmt, highBidder, owner = GetAuctionItemInfo(listType, i)
    if name then
      if not (listType == "list" and ahState.onlyBuyout and (buyout or 0) <= 0) then
        local tl = GetAuctionItemTimeLeft and GetAuctionItemTimeLeft(listType, i) or 3
        count = math.max(1, tonumber(count) or 1)
        local unitPrice = ((buyout or 0) > 0) and math.floor(buyout / count) or 0
        rows[#rows + 1] = {
          idx = i, name = name, tex = tex, count = count, quality = quality, lvl = lvl or 0,
          minBid = minBid or 0, minInc = minInc or 0, buyout = buyout or 0, bidAmt = bidAmt or 0,
          highBidder = highBidder, owner = owner or "未知", timeLeft = tl, unitPrice = unitPrice,
        }
      end
    end
  end

  local content = scrollBox.content
  local cw = (scrollBox:GetWidth() or 860) - 14
  local rowH = 58
  for k, r in ipairs(rows) do
    local card = pool[k]
    if not card then
      card = CreateFrame("Button", nil, content)
      card:SetBackdrop(UI.BACKDROP_INSET)
      local sl = UI.CreateItemSlot(card, 46)
      sl:SetPoint("LEFT", card, "LEFT", 6, 0)
      sl:EnableMouse(false)
      card.slot = sl

      local nf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 15, "OUTLINE"); nf:SetJustifyH("LEFT")
      nf:SetPoint("TOPLEFT", sl, "TOPRIGHT", 10, -4)
      nf:SetPoint("RIGHT", card, "RIGHT", -350, 0)
      card.nameText = nf

      local mf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(mf, 13, ""); mf:SetJustifyH("LEFT")
      mf:SetTextColor(0.76, 0.72, 0.64)
      mf:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 10, 4)
      card.metaText = mf

      local uf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(uf, 14, "OUTLINE"); uf:SetJustifyH("RIGHT")
      uf:SetPoint("RIGHT", card, "RIGHT", -180, 0)
      card.unitText = uf

      local bf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(bf, 14, "OUTLINE"); bf:SetJustifyH("RIGHT")
      bf:SetPoint("TOPRIGHT", card, "TOPRIGHT", -12, -8)
      card.buyText = bf

      local df = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(df, 12, ""); df:SetJustifyH("RIGHT")
      df:SetTextColor(0.80, 0.78, 0.70)
      df:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -12, 8)
      card.bidText = df

      card:SetScript("OnClick", function(self)
        if not self._idx then return end
        ahState.selList = listType
        ahState.selIdx = self._idx
        renderAuctionList(listType, scrollBox, pool, emptyLabel)
        refreshAuctionSelectionBar()
      end)
      pool[k] = card
    end
    card._idx = r.idx
    card:SetSize(cw, rowH)
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))

    local qr, qg, qb = UI.QualityColor(r.quality)
    card.slot.icon:SetTexture(r.tex or "Interface\\Icons\\INV_Misc_QuestionMark")
    card.slot.icon:Show()
    card.slot:SetBorderColor(qr, qg, qb, 1, 2)
    card.slot.countText:SetText(r.count > 1 and tostring(r.count) or "")

    card.nameText:SetText(r.name .. (r.count > 1 and (" ×" .. r.count) or ""))
    card.nameText:SetTextColor(qr, qg, qb)
    local tag = ""
    if listType == "bidder" then
      tag = r.highBidder and " · |cff44ff44[领先]|r" or " · |cffff4444[已被超过]|r"
    end
    card.metaText:SetText("卖家: " .. r.owner .. "  ·  剩余: " .. (TIME_LEFT_TEXT[r.timeLeft] or "中") .. tag)

    if r.unitPrice > 0 then
      card.unitText:SetText("单价: " .. UI.FormatMoney(r.unitPrice))
      card.unitText:SetTextColor(0.55, 0.96, 1.0)
    else
      card.unitText:SetText("仅竞标")
      card.unitText:SetTextColor(0.68, 0.65, 0.58)
    end

    if r.buyout > 0 then
      card.buyText:SetText("一口价: " .. UI.FormatMoney(r.buyout))
      card.buyText:SetTextColor(1.0, 0.86, 0.18)
    else
      card.buyText:SetText("无一口价")
      card.buyText:SetTextColor(0.62, 0.60, 0.56)
    end
    local curBid = (r.bidAmt > 0) and r.bidAmt or r.minBid
    card.bidText:SetText("竞标: " .. UI.FormatMoney(curBid))

    local isSel = (ahState.selList == listType and ahState.selIdx == r.idx)
    card:SetBackdropColor(isSel and 0.24 or 0.10, isSel and 0.19 or 0.09, isSel and 0.13 or 0.08, 0.96)
    card:SetBackdropBorderColor(isSel and 1.0 or 0.38, isSel and 0.84 or 0.34, isSel and 0.15 or 0.30, 1)
    card:Show()
  end
  for k = #rows + 1, #pool do pool[k]:Hide() end
  scrollBox:SetContentHeight(#rows * (rowH + 4) + 10)
  if emptyLabel then if #rows == 0 then emptyLabel:Show() else emptyLabel:Hide() end end
  return batch, total
end

local function refreshAuctionSellTab()
  if not ahf then return end
  -- 1. 左侧紧凑随身背包（点击直接装载进拍卖行寄售格，零拖拽！）
  local items = {}
  for b = 0, 4 do
    local slots = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for s = 1, slots do
      local tex, cnt, locked, quality = GetContainerItemInfo(b, s)
      local link = GetContainerItemLink and GetContainerItemLink(b, s)
      if tex and link then
        items[#items + 1] = { b = b, s = s, tex = tex, cnt = cnt or 1, locked = locked, q = quality, link = link }
      end
    end
  end

  local sc = ahf.sellBagScroll.content
  local aw = (ahf.sellBagScroll:GetWidth() or 460) - 12
  local cell, gap = 54, 6
  local cols = math.max(5, math.floor((aw + gap) / (cell + gap)))
  for k, it in ipairs(items) do
    local btn = ahf.sellBagPool[k]
    if not btn then
      btn = UI.CreateItemSlot(sc, cell)
      btn:SetScript("OnClick", function(self)
        local d = self._item
        if not d then return end
        if ClearCursor then pcall(ClearCursor) end
        if PickupContainerItem then pcall(PickupContainerItem, d.b, d.s) end
        if ClickAuctionSellItemButton then pcall(ClickAuctionSellItemButton) end
        if ClearCursor then pcall(ClearCursor) end
        refreshAuctionSellTab()
      end)
      ahf.sellBagPool[k] = btn
    end
    btn._item = it
    local c = (k - 1) % cols
    local r = math.floor((k - 1) / cols)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", sc, "TOPLEFT", c * (cell + gap), -(r * (cell + gap)))
    btn.icon:SetTexture(it.tex); btn.icon:Show()
    local qr, qg, qb = UI.QualityColor(it.q)
    btn:SetBorderColor(qr, qg, qb, 1, 2)
    btn.countText:SetText(it.cnt > 1 and tostring(it.cnt) or "")
    btn:Show()
  end
  for k = #items + 1, #ahf.sellBagPool do ahf.sellBagPool[k]:Hide() end
  ahf.sellBagScroll:SetContentHeight(math.max(1, math.ceil(#items / cols)) * (cell + gap) + 10)

  -- 2. 右上寄售槽信息
  local sName, sTex, sCnt, sQual, _, sPrice = nil, nil, nil, nil, nil, nil
  if GetAuctionSellItemInfo then
    sName, sTex, sCnt, sQual, _, sPrice = GetAuctionSellItemInfo()
  end
  if sName then
    local qr, qg, qb = UI.QualityColor(sQual)
    ahf.sellSlot.icon:SetTexture(sTex); ahf.sellSlot.icon:Show()
    ahf.sellSlot:SetBorderColor(qr, qg, qb, 1, 2)
    ahf.sellSlot.countText:SetText((sCnt or 1) > 1 and tostring(sCnt) or "")
    ahf.sellItemName:SetText(sName .. ((sCnt or 1) > 1 and (" ×" .. sCnt) or ""))
    ahf.sellItemName:SetTextColor(qr, qg, qb)
    -- 若价格框为空则按商价智能填充起拍与一口价（方便用户微调）
    local sg = tonumber(ahf.startGold:GetText()) or 0
    local ss = tonumber(ahf.startSilver:GetText()) or 0
    if sg == 0 and ss == 0 then
      local base = math.max(100, math.floor((sPrice or 500) * 1.5))
      ahf.startGold:SetText(tostring(math.floor(base / 10000)))
      ahf.startSilver:SetText(tostring(math.floor((base % 10000) / 100)))
      local buy = math.floor(base * 1.25)
      ahf.buyGold:SetText(tostring(math.floor(buy / 10000)))
      ahf.buySilver:SetText(tostring(math.floor((buy % 10000) / 100)))
    end
    local dep = (CalculateAuctionDeposit and CalculateAuctionDeposit(ahState.runTime)) or 0
    ahf.depositText:SetText("保管费: " .. UI.FormatMoney(dep))
    ahf.btnPost:Enable()
  else
    ahf.sellSlot.icon:Hide()
    ahf.sellSlot.countText:SetText("")
    ahf.sellSlot:SetBorderColor(0.42, 0.38, 0.34, 1, 2)
    ahf.sellItemName:SetText("轻点左侧背包物品装入寄售格")
    ahf.sellItemName:SetTextColor(0.75, 0.72, 0.64)
    ahf.depositText:SetText("保管费: --")
    ahf.btnPost:Disable()
  end

  for dIdx, btn in ipairs(ahf.durBtns) do
    btn:SetActive(ahState.runTime == dIdx)
  end

  -- 3. 右下我当前在售列表
  local obatch = (GetNumAuctionItems and select(1, GetNumAuctionItems("owner"))) or 0
  local oc = ahf.ownerScroll.content
  local ow = (ahf.ownerScroll:GetWidth() or 560) - 14
  local orowH = 48
  local shown = 0
  for i = 1, obatch do
    local name, tex, cnt, qual, _, _, minBid, _, buyout, bidAmt, _, _, saleStatus = GetAuctionItemInfo("owner", i)
    if name then
      shown = shown + 1
      local row = ahf.ownerPool[shown]
      if not row then
        row = CreateFrame("Frame", nil, oc)
        row:SetBackdrop(UI.BACKDROP_INSET)
        row:SetBackdropColor(0.10, 0.09, 0.08, 0.96)
        row:SetBackdropBorderColor(0.38, 0.34, 0.30, 1)
        local sl = UI.CreateItemSlot(row, 38)
        sl:SetPoint("LEFT", row, "LEFT", 6, 0); sl:EnableMouse(false)
        row.slot = sl
        local nf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 14, ""); nf:SetJustifyH("LEFT")
        nf:SetPoint("TOPLEFT", sl, "TOPRIGHT", 8, -2)
        nf:SetPoint("RIGHT", row, "RIGHT", -96, 0)
        row.nameText = nf
        local pf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(pf, 12, ""); pf:SetJustifyH("LEFT")
        pf:SetTextColor(0.84, 0.80, 0.68)
        pf:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 8, 2)
        row.priceText = pf
        local cb = UI.CreateButton(row, "取消", 74, 34, function(self)
          if not self._oIdx then return end
          if (self._hasBid) and StaticPopup_Show then
            StaticPopup_Show("ANILLA_CONFIRM_AH_CANCEL", nil, nil, self._oIdx)
          elseif CancelAuction then
            pcall(CancelAuction, self._oIdx)
          end
        end, { fontSize = 13, danger = true })
        cb:SetPoint("RIGHT", row, "RIGHT", -8, 0)
        row.cancelBtn = cb
        ahf.ownerPool[shown] = row
      end
      row:SetSize(ow, orowH)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", oc, "TOPLEFT", 0, -((shown - 1) * (orowH + 4)))
      local qr, qg, qb = UI.QualityColor(qual)
      row.slot.icon:SetTexture(tex); row.slot.icon:Show()
      row.slot:SetBorderColor(qr, qg, qb, 1, 2)
      row.nameText:SetText(name .. ((cnt or 1) > 1 and (" ×" .. cnt) or "") .. (saleStatus == 1 and " |cff44ff44[已售出]|r" or ""))
      row.nameText:SetTextColor(qr, qg, qb)
      row.priceText:SetText("起拍: " .. UI.FormatMoney(minBid) .. " · 一口价: " .. ((buyout or 0) > 0 and UI.FormatMoney(buyout) or "无"))
      row.cancelBtn._oIdx = i
      row.cancelBtn._hasBid = (bidAmt or 0) > 0
      if saleStatus ~= 1 then row.cancelBtn:Show() else row.cancelBtn:Hide() end
      row:Show()
    end
  end
  for k = shown + 1, #ahf.ownerPool do ahf.ownerPool[k]:Hide() end
  ahf.ownerScroll:SetContentHeight(shown * (orowH + 4) + 8)
end

local function refreshAuction()
  if not ahf or not ahf:IsShown() then return end
  local bidCnt = (GetNumAuctionItems and select(1, GetNumAuctionItems("bidder"))) or 0
  local ownCnt = (GetNumAuctionItems and select(1, GetNumAuctionItems("owner"))) or 0
  ahf.tabs[1].label:SetText("浏览拍卖")
  ahf.tabs[2].label:SetText("我的竞标 (" .. bidCnt .. ")")
  ahf.tabs[3].label:SetText("出售 / 寄售 (" .. ownCnt .. ")")
  for i = 1, 3 do ahf.tabs[i]:SetActive(ahState.tab == i) end

  if ahState.tab == 1 then ahf.browsePane:Show() else ahf.browsePane:Hide() end
  if ahState.tab == 2 then ahf.bidderPane:Show() else ahf.bidderPane:Hide() end
  if ahState.tab == 3 then ahf.sellPane:Show() else ahf.sellPane:Hide() end
  if ahState.tab == 1 or ahState.tab == 2 then ahf.bottomBar:Show() else ahf.bottomBar:Hide() end

  if ahState.tab == 1 then
    local batch, total = renderAuctionList("list", ahf.browseScroll, ahf.browsePool, ahf.browseEmpty)
    local totalPages = math.max(1, math.ceil((total or 0) / 50))
    ahf.pageText:SetText(string.format("第 %d / %d 页 (共 %d 件)", ahState.page + 1, totalPages, total or batch))
    if ahState.page > 0 then ahf.btnPrev:Enable() else ahf.btnPrev:Disable() end
    if (ahState.page + 1) < totalPages then ahf.btnNext:Enable() else ahf.btnNext:Disable() end
    refreshAuctionSelectionBar()
  elseif ahState.tab == 2 then
    renderAuctionList("bidder", ahf.bidderScroll, ahf.bidderPool, ahf.bidderEmpty)
    refreshAuctionSelectionBar()
  else
    refreshAuctionSellTab()
  end
end

local function ensureAuctionFrame()
  if ahf then return ahf end
  local W, H = UI.SafeSize(1240, 680)
  local f = CreateFrame("Frame", "AnillaAuctionFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 12)
  UI.ApplyWindowStyle(f, {
    title = "拍卖行",
    portraitTex = "Interface\\Icons\\INV_Misc_Coin_02",
    onClose = function(self)
      self:Hide()
      if CloseAuctionHouse then pcall(CloseAuctionHouse) end
    end,
  })

  -- 顶栏搜索 + 品质筛选 + 仅一口价 + 搜索大键（浏览页生效）
  local search = makeEditBox(f.header, "AnillaAuctionSearch", 240, 34, false)
  search:SetPoint("LEFT", f.header, "LEFT", 180, 0)
  search:SetScript("OnTextChanged", function(self) ahState.query = self:GetText() or "" end)
  search:SetScript("OnEnterPressed", function(self) self:ClearFocus(); doAuctionQuery(0) end)

  local btnClr = UI.CreateButton(f.header, "×", 32, 34, function()
    search:SetText(""); ahState.query = ""
  end, { fontSize = 14 })
  btnClr:SetPoint("LEFT", search, "RIGHT", 4, 0)

  local btnQual = UI.CreateButton(f.header, "品质: 全部", 112, 34, function(self)
    ahState.qualityIdx = (ahState.qualityIdx + 1) % #QUALITY_CYCLE
    self:SetText(QUALITY_CYCLE[ahState.qualityIdx + 1][2])
  end, { fontSize = 13 })
  btnQual:SetPoint("LEFT", btnClr, "RIGHT", 8, 0)

  local btnOnlyBuy = UI.CreateButton(f.header, "仅一口价: 关", 118, 34, function(self)
    ahState.onlyBuyout = not ahState.onlyBuyout
    self:SetText(ahState.onlyBuyout and "仅一口价: 开" or "仅一口价: 关")
    refreshAuction()
  end, { fontSize = 13 })
  btnOnlyBuy:SetPoint("LEFT", btnQual, "RIGHT", 8, 0)

  local btnSort = UI.CreateButton(f.header, "按一口价排序", 116, 34, function()
    if SortAuctionItems then pcall(SortAuctionItems, "list", "buyout") end
    doAuctionQuery(0)
  end, { fontSize = 13 })
  btnSort:SetPoint("LEFT", btnOnlyBuy, "RIGHT", 8, 0)

  local btnSearch = UI.CreateButton(f.header, "搜 索", 112, 36, function()
    search:ClearFocus()
    if ahState.tab ~= 1 then ahState.tab = 1 end
    doAuctionQuery(0)
  end, { fontSize = 15 })
  btnSearch:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)
  f.btnSearch = btnSearch

  -- 1. 浏览页容器
  local bp = CreateFrame("Frame", nil, f)
  bp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  bp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 80)
  f.browsePane = bp

  local catW = 200
  local catBox = UI.CreateInsetBox(bp, false)
  catBox:SetPoint("TOPLEFT", bp, "TOPLEFT", 0, 0)
  catBox:SetPoint("BOTTOMLEFT", bp, "BOTTOMLEFT", 0, 0)
  catBox:SetWidth(catW)
  local catScroll = UI.CreateScrollBox(catBox, catW - 12, H - 160)
  catScroll:SetPoint("TOPLEFT", catBox, "TOPLEFT", 6, -6)
  catScroll:SetPoint("BOTTOMRIGHT", catBox, "BOTTOMRIGHT", -6, 6)

  -- 填充 3.3.5a 拍卖行主分类
  local classes = GetAuctionItemClasses and { GetAuctionItemClasses() } or {}
  local catBtns = {}
  local function updateCatHighlight()
    for _, cb in ipairs(catBtns) do
      local act = (cb._cIdx == ahState.classIdx)
      cb:SetBackdropColor(act and 0.25 or 0.10, act and 0.20 or 0.09, act and 0.13 or 0.08, 0.96)
      cb:SetBackdropBorderColor(act and 1.0 or 0.36, act and 0.84 or 0.32, act and 0.15 or 0.28, 1)
      cb.lbl:SetTextColor(act and 1.0 or 0.88, act and 0.88 or 0.82, act and 0.15 or 0.68)
    end
  end
  local catList = { { nil, "全部商品" } }
  for ci, cname in ipairs(classes) do catList[#catList + 1] = { ci, cname } end
  for idx, cd in ipairs(catList) do
    local cb = CreateFrame("Button", nil, catScroll.content)
    cb:SetSize(catW - 24, 36)
    cb:SetPoint("TOPLEFT", catScroll.content, "TOPLEFT", 0, -((idx - 1) * 40))
    cb:SetBackdrop(UI.BACKDROP_INSET)
    local fs = cb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(fs, 14, ""); fs:SetPoint("LEFT", cb, "LEFT", 10, 0)
    fs:SetText(cd[2])
    cb.lbl = fs
    cb._cIdx = cd[1]
    cb:SetScript("OnClick", function(self)
      ahState.classIdx = self._cIdx
      updateCatHighlight()
      doAuctionQuery(0)
    end)
    catBtns[idx] = cb
  end
  catScroll:SetContentHeight(#catList * 40 + 8)
  updateCatHighlight()

  local resBox = UI.CreateInsetBox(bp, false)
  resBox:SetPoint("TOPLEFT", catBox, "TOPRIGHT", 10, 0)
  resBox:SetPoint("BOTTOMRIGHT", bp, "BOTTOMRIGHT", 0, 0)

  local resW = W - 34 - catW
  f.browseScroll = UI.CreateScrollBox(resBox, resW - 14, H - 208)
  f.browseScroll:SetPoint("TOPLEFT", resBox, "TOPLEFT", 7, -7)
  f.browseScroll:SetPoint("BOTTOMRIGHT", resBox, "BOTTOMRIGHT", -7, 44)
  f.browsePool = {}

  local bEmpty = resBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(bEmpty, 15, ""); bEmpty:SetTextColor(0.72, 0.68, 0.60)
  bEmpty:SetPoint("CENTER", f.browseScroll, "CENTER", 0, 0)
  bEmpty:SetText("点击右上「搜 索」或选择左侧分类浏览拍卖商品")
  f.browseEmpty = bEmpty

  f.btnPrev = UI.CreateButton(resBox, "< 上一页", 108, 34, function() doAuctionQuery(ahState.page - 1) end, { fontSize = 13 })
  f.btnPrev:SetPoint("BOTTOMLEFT", resBox, "BOTTOMLEFT", 10, 6)
  f.btnNext = UI.CreateButton(resBox, "下一页 >", 108, 34, function() doAuctionQuery(ahState.page + 1) end, { fontSize = 13 })
  f.btnNext:SetPoint("BOTTOMRIGHT", resBox, "BOTTOMRIGHT", -10, 6)
  local pTxt = resBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(pTxt, 14, "OUTLINE"); pTxt:SetTextColor(1, 0.85, 0.20)
  pTxt:SetPoint("BOTTOM", resBox, "BOTTOM", 0, 14)
  pTxt:SetText("第 1 / 1 页")
  f.pageText = pTxt

  -- 2. 我的竞标页容器
  local bidP = UI.CreateInsetBox(f, false)
  bidP:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  bidP:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 80)
  f.bidderScroll = UI.CreateScrollBox(bidP, W - 38, H - 162)
  f.bidderScroll:SetPoint("TOPLEFT", bidP, "TOPLEFT", 7, -7)
  f.bidderScroll:SetPoint("BOTTOMRIGHT", bidP, "BOTTOMRIGHT", -7, 7)
  f.bidderPool = {}
  local bidEmpty = bidP:CreateFontString(nil, "OVERLAY")
  UI.SetFont(bidEmpty, 15, ""); bidEmpty:SetTextColor(0.72, 0.68, 0.60)
  bidEmpty:SetPoint("CENTER", bidP, "CENTER", 0, 0)
  bidEmpty:SetText("您当前没有参与竞标的物品")
  f.bidderEmpty = bidEmpty
  bidP:Hide()
  f.bidderPane = bidP

  -- 3. 出售 / 寄售页容器（免拖拽左包右表单！）
  local sp = CreateFrame("Frame", nil, f)
  sp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  sp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  sp:Hide()
  f.sellPane = sp

  local sLeftW = math.floor((W - 34) * 0.43)
  local sRightW = W - 34 - sLeftW
  local sBagBox = UI.CreateInsetBox(sp, false)
  sBagBox:SetPoint("TOPLEFT", sp, "TOPLEFT", 0, 0)
  sBagBox:SetPoint("BOTTOMLEFT", sp, "BOTTOMLEFT", 0, 0)
  sBagBox:SetWidth(sLeftW)

  local sbHdr = sBagBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sbHdr, 14, "OUTLINE"); sbHdr:SetTextColor(1, 0.82, 0)
  sbHdr:SetPoint("TOPLEFT", sBagBox, "TOPLEFT", 10, -10)
  sbHdr:SetText("随身背包（轻点物品一键装入寄售格，免拖拽）")

  f.sellBagScroll = UI.CreateScrollBox(sBagBox, sLeftW - 14, H - 122)
  f.sellBagScroll:SetPoint("TOPLEFT", sBagBox, "TOPLEFT", 7, -34)
  f.sellBagScroll:SetPoint("BOTTOMRIGHT", sBagBox, "BOTTOMRIGHT", -7, 7)
  f.sellBagPool = {}

  -- 右上：寄售设置表单（高 262px）
  local formBox = UI.CreateInsetBox(sp, false)
  formBox:SetPoint("TOPLEFT", sBagBox, "TOPRIGHT", 10, 0)
  formBox:SetPoint("TOPRIGHT", sp, "TOPRIGHT", 0, 0)
  formBox:SetHeight(262)

  local sSlot = UI.CreateItemSlot(formBox, 52)
  sSlot:SetPoint("TOPLEFT", formBox, "TOPLEFT", 12, -12)
  sSlot:SetScript("OnClick", function()
    if ClickAuctionSellItemButton then pcall(ClickAuctionSellItemButton) end
    if ClearCursor then pcall(ClearCursor) end
    refreshAuctionSellTab()
  end)
  f.sellSlot = sSlot

  local sNameT = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sNameT, 16, "OUTLINE"); sNameT:SetJustifyH("LEFT")
  sNameT:SetPoint("LEFT", sSlot, "RIGHT", 10, 6)
  sNameT:SetPoint("RIGHT", formBox, "RIGHT", -96, 0)
  f.sellItemName = sNameT

  local bTakeBack = UI.CreateButton(formBox, "取回", 76, 34, function()
    if ClickAuctionSellItemButton then pcall(ClickAuctionSellItemButton) end
    if ClearCursor then pcall(ClearCursor) end
    f.startGold:SetText(""); f.startSilver:SetText("")
    f.buyGold:SetText(""); f.buySilver:SetText("")
    refreshAuctionSellTab()
  end, { fontSize = 13 })
  bTakeBack:SetPoint("TOPRIGHT", formBox, "TOPRIGHT", -12, -14)

  -- 起拍价 & 一口价输入
  local lbl1 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(lbl1, 14, "OUTLINE"); lbl1:SetTextColor(1, 0.85, 0.25)
  lbl1:SetPoint("TOPLEFT", formBox, "TOPLEFT", 14, -80)
  lbl1:SetText("起拍价：")
  f.startGold = makeEditBox(formBox, "AnillaAhStartG", 84, 32, true)
  f.startGold:SetPoint("LEFT", lbl1, "RIGHT", 6, 0)
  local g1 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(g1, 14, ""); g1:SetTextColor(1, 0.84, 0.15); g1:SetPoint("LEFT", f.startGold, "RIGHT", 4, 0); g1:SetText("金")
  f.startSilver = makeEditBox(formBox, "AnillaAhStartS", 58, 32, true)
  f.startSilver:SetPoint("LEFT", g1, "RIGHT", 6, 0)
  local s1 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(s1, 14, ""); s1:SetTextColor(0.84, 0.86, 0.90); s1:SetPoint("LEFT", f.startSilver, "RIGHT", 4, 0); s1:SetText("银")

  local bAddG = UI.CreateButton(formBox, "+1金", 62, 32, function()
    local v = (tonumber(f.startGold:GetText()) or 0) + 1
    f.startGold:SetText(tostring(v))
  end, { fontSize = 13 })
  bAddG:SetPoint("LEFT", s1, "RIGHT", 12, 0)
  local bAdd10G = UI.CreateButton(formBox, "+10金", 68, 32, function()
    local v = (tonumber(f.startGold:GetText()) or 0) + 10
    f.startGold:SetText(tostring(v))
  end, { fontSize = 13 })
  bAdd10G:SetPoint("LEFT", bAddG, "RIGHT", 6, 0)

  local lbl2 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(lbl2, 14, "OUTLINE"); lbl2:SetTextColor(1, 0.85, 0.25)
  lbl2:SetPoint("TOPLEFT", formBox, "TOPLEFT", 14, -122)
  lbl2:SetText("一口价：")
  f.buyGold = makeEditBox(formBox, "AnillaAhBuyG", 84, 32, true)
  f.buyGold:SetPoint("LEFT", lbl2, "RIGHT", 6, 0)
  local g2 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(g2, 14, ""); g2:SetTextColor(1, 0.84, 0.15); g2:SetPoint("LEFT", f.buyGold, "RIGHT", 4, 0); g2:SetText("金")
  f.buySilver = makeEditBox(formBox, "AnillaAhBuyS", 58, 32, true)
  f.buySilver:SetPoint("LEFT", g2, "RIGHT", 6, 0)
  local s2 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(s2, 14, ""); s2:SetTextColor(0.84, 0.86, 0.90); s2:SetPoint("LEFT", f.buySilver, "RIGHT", 4, 0); s2:SetText("银")

  local bSame = UI.CreateButton(formBox, "同起拍价", 88, 32, function()
    f.buyGold:SetText(f.startGold:GetText() or "0")
    f.buySilver:SetText(f.startSilver:GetText() or "0")
  end, { fontSize = 13 })
  bSame:SetPoint("LEFT", s2, "RIGHT", 12, 0)

  -- 时长三选一
  local lbl3 = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(lbl3, 14, "OUTLINE"); lbl3:SetTextColor(1, 0.85, 0.25)
  lbl3:SetPoint("TOPLEFT", formBox, "TOPLEFT", 14, -166)
  lbl3:SetText("时  长：")
  f.durBtns = {}
  local durLabels = { "12小时", "24小时", "48小时" }
  for i = 1, 3 do
    local db = UI.CreateTab(formBox, durLabels[i], 96, 34, function()
      ahState.runTime = i
      refreshAuctionSellTab()
    end)
    db:SetPoint("LEFT", lbl3, "RIGHT", 6 + (i - 1) * 102, 0)
    f.durBtns[i] = db
  end

  local depTxt = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(depTxt, 14, ""); depTxt:SetTextColor(0.90, 0.86, 0.75)
  depTxt:SetPoint("BOTTOMLEFT", formBox, "BOTTOMLEFT", 14, 18)
  f.depositText = depTxt

  f.btnPost = UI.CreateButton(formBox, "发布拍卖", 180, 44, function()
    local sName, _, sCnt = GetAuctionSellItemInfo and GetAuctionSellItemInfo()
    if not sName then
      UI.Toast("请先点击左侧背包物品装入寄售格", 1.0, 0.65, 0.25)
      return
    end
    local minBid = (tonumber(f.startGold:GetText()) or 0) * 10000 + (tonumber(f.startSilver:GetText()) or 0) * 100
    local buyOut = (tonumber(f.buyGold:GetText()) or 0) * 10000 + (tonumber(f.buySilver:GetText()) or 0) * 100
    if minBid <= 0 then
      UI.Toast("请填写大于 0 的起拍价", 1.0, 0.45, 0.35)
      return
    end
    if buyOut > 0 and buyOut < minBid then
      UI.Toast("一口价不能低于起拍价", 1.0, 0.45, 0.35)
      return
    end
    if StartAuction then
      pcall(StartAuction, minBid, buyOut, ahState.runTime, sCnt or 1, 1)
      f.startGold:SetText(""); f.startSilver:SetText("")
      f.buyGold:SetText(""); f.buySilver:SetText("")
      UI.Toast("已发布拍卖：" .. sName, 0.35, 1.0, 0.35)
    end
  end, { fontSize = 15 })
  f.btnPost:SetPoint("BOTTOMRIGHT", formBox, "BOTTOMRIGHT", -12, 10)

  -- 右下：我的在售拍卖
  local ownBox = UI.CreateInsetBox(sp, false)
  ownBox:SetPoint("TOPLEFT", formBox, "BOTTOMLEFT", 0, -8)
  ownBox:SetPoint("BOTTOMRIGHT", sp, "BOTTOMRIGHT", 0, 0)
  local oHdr = ownBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(oHdr, 14, "OUTLINE"); oHdr:SetTextColor(1, 0.82, 0)
  oHdr:SetPoint("TOPLEFT", ownBox, "TOPLEFT", 10, -8)
  oHdr:SetText("当前正在寄售的物品")
  f.ownerScroll = UI.CreateScrollBox(ownBox, sRightW - 14, H - 394)
  f.ownerScroll:SetPoint("TOPLEFT", ownBox, "TOPLEFT", 7, -30)
  f.ownerScroll:SetPoint("BOTTOMRIGHT", ownBox, "BOTTOMRIGHT", -7, 7)
  f.ownerPool = {}

  -- 底部共享选中商品操作条（浏览/竞标页展示）
  local bBar = UI.CreateInsetBox(f, false)
  bBar:SetHeight(62)
  bBar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
  bBar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
  f.bottomBar = bBar

  f.selSlot = UI.CreateItemSlot(bBar, 46)
  f.selSlot:SetPoint("LEFT", bBar, "LEFT", 8, 0)
  f.selSlot:EnableMouse(false)

  local sTitle = bBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sTitle, 15, "OUTLINE"); sTitle:SetJustifyH("LEFT")
  sTitle:SetPoint("TOPLEFT", f.selSlot, "TOPRIGHT", 10, -3)
  sTitle:SetWidth(360)
  f.selTitle = sTitle

  local sSub = bBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sSub, 13, ""); sSub:SetJustifyH("LEFT"); sSub:SetTextColor(0.80, 0.76, 0.66)
  sSub:SetPoint("BOTTOMLEFT", f.selSlot, "BOTTOMRIGHT", 10, 3)
  f.selSub = sSub

  f.moneyText = bBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.moneyText, 14, "OUTLINE"); f.moneyText:SetTextColor(1, 0.92, 0.72)
  f.moneyText:SetPoint("RIGHT", bBar, "RIGHT", -12, 0)

  f.btnBuyout = UI.CreateButton(bBar, "一口价购买", 174, 42, function()
    local lt = (ahState.tab == 2) and "bidder" or "list"
    local idx = ahState.selIdx
    if not idx then return end
    local name, _, cnt, _, _, _, _, _, buyout = GetAuctionItemInfo(lt, idx)
    if not name or (buyout or 0) <= 0 then return end
    cnt = math.max(1, tonumber(cnt) or 1)
    local unit = math.floor(buyout / cnt)
    local desc = string.format("%s ×%d\n单价: %s · 总价: %s", name, cnt, UI.FormatMoney(unit), UI.FormatMoney(buyout))
    if StaticPopup_Show then
      StaticPopup_Show("ANILLA_CONFIRM_AH_BUYOUT", desc, nil, { list = lt, idx = idx, price = buyout })
    end
  end, { fontSize = 14 })
  f.btnBuyout:SetPoint("RIGHT", f.moneyText, "LEFT", -12, 0)

  f.btnBid = UI.CreateButton(bBar, "竞标", 156, 42, function()
    local lt = (ahState.tab == 2) and "bidder" or "list"
    local idx = ahState.selIdx
    if not idx then return end
    local name, _, cnt, _, _, _, minBid, minInc, _, bidAmt = GetAuctionItemInfo(lt, idx)
    if not name then return end
    cnt = math.max(1, tonumber(cnt) or 1)
    local amt = computeNextBid(minBid, minInc, bidAmt)
    local desc = string.format("%s ×%d\n本次竞标出价: %s", name, cnt, UI.FormatMoney(amt))
    if StaticPopup_Show then
      StaticPopup_Show("ANILLA_CONFIRM_AH_BID", desc, nil, { list = lt, idx = idx, price = amt })
    end
  end, { fontSize = 14 })
  f.btnBid:SetPoint("RIGHT", f.btnBuyout, "LEFT", -8, 0)

  f.btnCmp = UI.CreateButton(bBar, "查看对比", 104, 42, function()
    local lt = (ahState.tab == 2) and "bidder" or "list"
    if not ahState.selIdx then return end
    ahState.compareShown = not ahState.compareShown
    if ahState.compareShown then
      UI.ShowCompare(bBar, function(tt) tt:SetAuctionItem(lt, ahState.selIdx) end, "LEFT")
    else
      UI.HideCompare()
    end
  end, { fontSize = 13 })
  f.btnCmp:SetPoint("RIGHT", f.btnBid, "LEFT", -8, 0)

  -- 底部 3 个梯形页签
  f.tabs = {}
  local tNames = { "浏览拍卖", "我的竞标 (0)", "出售 / 寄售 (0)" }
  for i = 1, 3 do
    local tb = UI.CreateTab(f, tNames[i], 162, 36, function()
      ahState.tab = i
      ahState.selIdx = nil
      UI.HideCompare()
      refreshAuction()
    end)
    tb:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18 + (i - 1) * 168, 4)
    f.tabs[i] = tb
  end

  -- 监听 CanSendAuctionQuery 节流状态更新搜索按钮文本
  f:SetScript("OnUpdate", function(self)
    if not self:IsShown() then return end
    local can = (not CanSendAuctionQuery) or CanSendAuctionQuery()
    if can then
      f.btnSearch:SetText("搜 索")
      f.btnSearch:Enable()
    else
      f.btnSearch:SetText("查询中...")
      f.btnSearch:Disable()
    end
  end)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseAuctionHouse then pcall(CloseAuctionHouse) end
    end,
  })
  ahf = f
  return f
end

local ahevt = CreateFrame("Frame")
ahevt:RegisterEvent("AUCTION_HOUSE_SHOW")
ahevt:RegisterEvent("AUCTION_HOUSE_CLOSED")
ahevt:RegisterEvent("AUCTION_ITEM_LIST_UPDATE")
ahevt:RegisterEvent("AUCTION_BIDDER_LIST_UPDATE")
ahevt:RegisterEvent("AUCTION_OWNED_LIST_UPDATE")
ahevt:RegisterEvent("NEW_AUCTION_UPDATE")
ahevt:RegisterEvent("BAG_UPDATE")
ahevt:RegisterEvent("PLAYER_MONEY")
ahevt:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then
    syncStockSuppress(_G.AuctionFrame, alwaysSuppressAH)
    ahState.tab = 1
    ahState.page = 0
    ahState.selIdx = nil
    ensureAuctionFrame():Show()
    refreshAuction()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    if ahf and ahf:IsShown() then ahf:Hide() end
  elseif ahf and ahf:IsShown() then
    refreshAuction()
  end
end)

--------------------------------------------------------------------------------
-- PART B: 邮箱双栏羊皮纸手游界面（策略 A：有巨龙 UI 显示巨龙界面，无巨龙 UI 启用本界面）
--------------------------------------------------------------------------------
local mlf = nil
local mlState = {
  tab = 1,             -- 1=收件箱, 2=发送邮件
  selIdx = nil,
  lootingAll = false,
  lootTimer = 0,
  lootedMails = 0,
  skippedCod = 0,
  stallTicks = 0,
  lastSig = nil,
  sendCod = false,
  lastRecipient = "",
  lastAttTap = 0,
  lastAttIdx = nil,
}

local function shouldUseAnillaMail()
  return not UI.YieldIfDuiActive("mail")
end

if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_MAIL_COD"] = {
    text = "该邮件为付费取信 (C.O.D.)！\n确认支付 %s 来收取附件吗？",
    button1 = "确认付款收取",
    button2 = "取消",
    OnAccept = function(self, data)
      if not data then return end
      if data.attIdx and TakeInboxItem then
        pcall(TakeInboxItem, data.mailIdx, data.attIdx)
      elseif AutoLootMailItem then
        pcall(AutoLootMailItem, data.mailIdx)
      end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
end

local function refreshMailReader()
  if not mlf then return end
  local idx = mlState.selIdx
  local n = GetInboxNumItems and GetInboxNumItems() or 0
  if not idx or idx < 1 or idx > n then
    mlf.rdSubject:SetText("请在左侧选择一封邮件阅读")
    mlf.rdMeta:SetText("")
    mlf.rdBody:SetText("")
    mlf.rdBodyScroll:SetContentHeight(40)
    mlf.rdMoneyText:SetText("")
    mlf.btnTakeMoney:Hide()
    for _, sl in ipairs(mlf.attSlots) do sl:Hide() end
    mlf.btnTakeAllAtt:Disable()
    mlf.btnReply:Disable()
    mlf.btnReturn:Disable()
    mlf.btnDelete:Disable()
    return
  end

  local _, _, sender, subject, money, codAmt, daysLeft, hasItem, _, wasReturned, _, canReply = GetInboxHeaderInfo(idx)
  money = tonumber(money) or 0
  codAmt = tonumber(codAmt) or 0
  hasItem = tonumber(hasItem) or 0
  local bodyText = (GetInboxText and select(1, GetInboxText(idx))) or ""

  mlf.rdSubject:SetText(subject or "(无主题)")
  mlf.rdMeta:SetText(string.format("发件人: %s   ·   剩余 %.0f 天%s", sender or "未知", tonumber(daysLeft) or 0, wasReturned and " (已退回)" or ""))
  mlf.rdBody:SetText(bodyText ~= "" and bodyText or "(本邮件无文字正文)")
  local bh = (mlf.rdBody.GetStringHeight and mlf.rdBody:GetStringHeight()) or 60
  mlf.rdBodyScroll:SetContentHeight(math.max(60, bh + 16))

  if codAmt > 0 then
    mlf.rdMoneyText:SetText("|cffff3333[C.O.D. 付费取信] 需支付: " .. UI.FormatMoney(codAmt) .. "|r")
    mlf.btnTakeMoney:SetText("付款收取")
    mlf.btnTakeMoney:Show()
  elseif money > 0 then
    mlf.rdMoneyText:SetText("附带金币: " .. UI.FormatMoney(money))
    mlf.btnTakeMoney:SetText("收取金币")
    mlf.btnTakeMoney:Show()
  else
    mlf.rdMoneyText:SetText("附带金币: 无")
    mlf.btnTakeMoney:Hide()
  end

  -- 12 个附件槽
  local attCount = 0
  for a = 1, 12 do
    local sl = mlf.attSlots[a]
    local aName, aTex, aCnt, aQual = nil, nil, nil, nil
    if GetInboxItem then
      aName, aTex, aCnt, aQual = GetInboxItem(idx, a)
    end
    if aName then
      attCount = attCount + 1
      local qr, qg, qb = UI.QualityColor(aQual)
      sl.icon:SetTexture(aTex); sl.icon:Show()
      sl:SetBorderColor(qr, qg, qb, 1, 2)
      sl.countText:SetText((aCnt or 1) > 1 and tostring(aCnt) or "")
      sl._mailIdx = idx; sl._attIdx = a; sl._cod = codAmt
      sl:Show()
    else
      sl._mailIdx = nil; sl._attIdx = nil
      sl:Hide()
    end
  end

  if codAmt > 0 and attCount > 0 then
    mlf.btnTakeAllAtt:SetText("付款取附件")
    mlf.btnTakeAllAtt:Enable()
  elseif money > 0 or attCount > 0 then
    mlf.btnTakeAllAtt:SetText("收取全部附件")
    mlf.btnTakeAllAtt:Enable()
  else
    mlf.btnTakeAllAtt:SetText("无附件可收")
    mlf.btnTakeAllAtt:Disable()
  end

  if sender and sender ~= "" and canReply then mlf.btnReply:Enable() else mlf.btnReply:Disable() end
  if InboxItemCanDelete and not InboxItemCanDelete(idx) then
    mlf.btnReturn:Enable()
  else
    mlf.btnReturn:Disable()
  end
  if money == 0 and attCount == 0 then
    mlf.btnDelete:Enable()
  else
    mlf.btnDelete:Disable()
  end
end

local function refreshMailSendTab()
  if not mlf then return end
  -- 1. 左侧已放上的 12 个发送附件槽
  for a = 1, 12 do
    local sl = mlf.sendAttSlots[a]
    local name, tex, cnt, qual = nil, nil, nil, nil
    if GetSendMailItem then
      name, tex, cnt, qual = GetSendMailItem(a)
    end
    if name then
      local qr, qg, qb = UI.QualityColor(qual)
      sl.icon:SetTexture(tex); sl.icon:Show()
      sl:SetBorderColor(qr, qg, qb, 1, 2)
      sl.countText:SetText((cnt or 1) > 1 and tostring(cnt) or "")
    else
      sl.icon:Hide()
      sl:SetBorderColor(0.42, 0.38, 0.34, 1, 2)
      sl.countText:SetText("")
    end
  end

  local price = (GetSendMailPrice and GetSendMailPrice()) or 30
  mlf.postageText:SetText("邮资: " .. UI.FormatMoney(price))
  mlf.btnModeMoney:SetActive(not mlState.sendCod)
  mlf.btnModeCod:SetActive(mlState.sendCod)

  -- 2. 右侧紧凑随身背包（点击直接添加到空附件槽，免拖拽！）
  local items = {}
  for b = 0, 4 do
    local slots = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for s = 1, slots do
      local tex, cnt, _, qual = GetContainerItemInfo(b, s)
      local link = GetContainerItemLink and GetContainerItemLink(b, s)
      if tex and link then
        items[#items + 1] = { b = b, s = s, tex = tex, cnt = cnt or 1, q = qual }
      end
    end
  end
  local sc = mlf.sendBagScroll.content
  local aw = (mlf.sendBagScroll:GetWidth() or 420) - 12
  local cell, gap = 52, 6
  local cols = math.max(5, math.floor((aw + gap) / (cell + gap)))
  for k, it in ipairs(items) do
    local btn = mlf.sendBagPool[k]
    if not btn then
      btn = UI.CreateItemSlot(sc, cell)
      btn:SetScript("OnClick", function(self)
        local d = self._item
        if not d then return end
        local freeAtt = nil
        for a = 1, 12 do
          if not (GetSendMailItem and GetSendMailItem(a)) then
            freeAtt = a; break
          end
        end
        if not freeAtt then
          UI.Toast("最多只能添加 12 个邮件附件", 1.0, 0.65, 0.25)
          return
        end
        if ClearCursor then pcall(ClearCursor) end
        if PickupContainerItem then pcall(PickupContainerItem, d.b, d.s) end
        if ClickSendMailItemButton then pcall(ClickSendMailItemButton, freeAtt) end
        if ClearCursor then pcall(ClearCursor) end
        refreshMailSendTab()
      end)
      mlf.sendBagPool[k] = btn
    end
    btn._item = it
    local c = (k - 1) % cols
    local r = math.floor((k - 1) / cols)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", sc, "TOPLEFT", c * (cell + gap), -(r * (cell + gap)))
    btn.icon:SetTexture(it.tex); btn.icon:Show()
    local qr, qg, qb = UI.QualityColor(it.q)
    btn:SetBorderColor(qr, qg, qb, 1, 2)
    btn.countText:SetText(it.cnt > 1 and tostring(it.cnt) or "")
    btn:Show()
  end
  for k = #items + 1, #mlf.sendBagPool do mlf.sendBagPool[k]:Hide() end
  mlf.sendBagScroll:SetContentHeight(math.max(1, math.ceil(#items / cols)) * (cell + gap) + 10)
end

local function refreshMail()
  if not mlf or not mlf:IsShown() then return end
  local n, total = 0, 0
  if GetInboxNumItems then n, total = GetInboxNumItems() end
  n = n or 0; total = total or n
  mlf.titleText:SetText(string.format("邮箱 · 收件箱 (%d封)", total))
  mlf.tabs[1].label:SetText("收件箱 (" .. n .. ")")
  mlf.tabs[1]:SetActive(mlState.tab == 1)
  mlf.tabs[2]:SetActive(mlState.tab == 2)
  if mlState.tab == 1 then
    mlf.inboxPane:Show(); mlf.sendPane:Hide()
    mlf.btnLootAll:Show(); mlf.btnRefreshMail:Show()
  else
    mlf.inboxPane:Hide(); mlf.sendPane:Show()
    mlf.btnLootAll:Hide(); mlf.btnRefreshMail:Hide()
  end

  if mlState.tab == 2 then
    refreshMailSendTab()
    return
  end

  if mlState.lootingAll then
    mlf.btnLootAll:SetText("停止收取...")
  else
    mlf.btnLootAll:SetText("全部收取 (跳过付费)")
  end

  if n > 0 and (not mlState.selIdx or mlState.selIdx > n) then
    mlState.selIdx = 1
  elseif n == 0 then
    mlState.selIdx = nil
  end

  local content = mlf.inboxScroll.content
  local cw = (mlf.inboxScroll:GetWidth() or 420) - 14
  local rowH = 64
  for i = 1, n do
    local pkgTex, statTex, sender, subject, money, codAmt, daysLeft, hasItem, wasRead = GetInboxHeaderInfo(i)
    local card = mlf.inboxPool[i]
    if not card then
      card = CreateFrame("Button", nil, content)
      card:SetBackdrop(UI.BACKDROP_INSET)
      local sl = UI.CreateItemSlot(card, 44)
      sl:SetPoint("LEFT", card, "LEFT", 6, 0); sl:EnableMouse(false)
      card.slot = sl
      local sf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(sf, 14, "OUTLINE"); sf:SetJustifyH("LEFT")
      sf:SetPoint("TOPLEFT", sl, "TOPRIGHT", 8, -4)
      sf:SetPoint("RIGHT", card, "RIGHT", -84, 0)
      card.subText = sf
      local mf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(mf, 12, ""); mf:SetJustifyH("LEFT")
      mf:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 8, 4)
      mf:SetPoint("RIGHT", card, "RIGHT", -74, 0)
      card.metaText = mf
      local df = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(df, 12, ""); df:SetJustifyH("RIGHT")
      df:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
      card.daysText = df
      local bf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(bf, 12, "OUTLINE"); bf:SetJustifyH("RIGHT")
      bf:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -8, 8)
      card.badgeText = bf
      card:SetScript("OnClick", function(self)
        mlState.selIdx = self._mIdx
        refreshMail()
      end)
      mlf.inboxPool[i] = card
    end
    card._mIdx = i
    card:SetSize(cw, rowH)
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((i - 1) * (rowH + 4)))

    card.slot.icon:SetTexture(pkgTex or statTex or "Interface\\Icons\\INV_Letter_15")
    card.slot.icon:Show()
    local isSel = (mlState.selIdx == i)
    local isCod = (tonumber(codAmt) or 0) > 0
    card:SetBackdropColor(isSel and 0.24 or 0.10, isSel and 0.19 or 0.09, isSel and 0.13 or 0.08, 0.96)
    if isSel then
      card:SetBackdropBorderColor(1.0, 0.84, 0.15, 1)
    elseif isCod then
      card:SetBackdropBorderColor(0.85, 0.24, 0.24, 1)
    else
      card:SetBackdropBorderColor(0.38, 0.34, 0.30, 1)
    end

    card.subText:SetText((wasRead and "" or "● ") .. (subject or "(无主题)"))
    if wasRead then
      card.subText:SetTextColor(0.76, 0.72, 0.65)
    else
      card.subText:SetTextColor(1.0, 0.88, 0.18)
    end

    local extra = sender or "未知"
    if (tonumber(money) or 0) > 0 then
      extra = extra .. " · " .. UI.FormatMoney(money)
    end
    card.metaText:SetText(extra)
    card.metaText:SetTextColor(0.80, 0.76, 0.68)

    local dnum = math.floor(tonumber(daysLeft) or 0)
    card.daysText:SetText("剩" .. dnum .. "天")
    card.daysText:SetTextColor(dnum < 3 and 1.0 or 0.72, dnum < 3 and 0.35 or 0.68, dnum < 3 and 0.32 or 0.60)

    if isCod then
      card.badgeText:SetText("[C.O.D.]")
      card.badgeText:SetTextColor(1.0, 0.28, 0.28)
    elseif (tonumber(hasItem) or 0) > 0 then
      card.badgeText:SetText("[附件 ×" .. hasItem .. "]")
      card.badgeText:SetTextColor(0.38, 0.96, 0.42)
    else
      card.badgeText:SetText("")
    end
    card:Show()
  end
  for i = n + 1, #mlf.inboxPool do mlf.inboxPool[i]:Hide() end
  mlf.inboxScroll:SetContentHeight(n * (rowH + 4) + 10)
  if n == 0 then mlf.inboxEmpty:Show() else mlf.inboxEmpty:Hide() end
  refreshMailReader()
end

local function ensureMailFrame()
  if mlf then return mlf end
  local W, H = UI.SafeSize(1140, 670)
  local f = CreateFrame("Frame", "AnillaMailFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 12)
  UI.ApplyWindowStyle(f, {
    title = "邮箱",
    portraitTex = "Interface\\Icons\\INV_Letter_15",
    onClose = function(self)
      mlState.lootingAll = false
      self:Hide()
      if CloseMail then pcall(CloseMail) end
    end,
  })

  -- 顶栏：全部收取（自动跳过 C.O.D.）+ 刷新邮箱
  f.btnRefreshMail = UI.CreateButton(f.header, "刷新邮箱", 104, 36, function()
    if CheckInbox then pcall(CheckInbox) end
    UI.Toast("已请求刷新收件箱", 0.85, 0.90, 1.0)
  end, { fontSize = 14 })
  f.btnRefreshMail:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  f.btnLootAll = UI.CreateButton(f.header, "全部收取 (跳过付费)", 186, 36, function()
    if mlState.lootingAll then
      mlState.lootingAll = false
      UI.Toast("已停止全部收取", 1.0, 0.78, 0.25)
      refreshMail()
      return
    end
    mlState.lootingAll = true
    mlState.lootTimer = 0
    mlState.lootedMails = 0
    mlState.skippedCod = 0
    mlState.stallTicks = 0
    mlState.lastSig = nil
    refreshMail()
  end, { fontSize = 14 })
  f.btnLootAll:SetPoint("RIGHT", f.btnRefreshMail, "LEFT", -8, 0)

  -- 1. 收件箱页容器
  local ip = CreateFrame("Frame", nil, f)
  ip:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  ip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  f.inboxPane = ip

  local leftW = math.floor((W - 34) * 0.42)
  local rightW = W - 34 - leftW

  local lBox = UI.CreateInsetBox(ip, false)
  lBox:SetPoint("TOPLEFT", ip, "TOPLEFT", 0, 0)
  lBox:SetPoint("BOTTOMLEFT", ip, "BOTTOMLEFT", 0, 0)
  lBox:SetWidth(leftW)

  f.inboxScroll = UI.CreateScrollBox(lBox, leftW - 14, H - 96)
  f.inboxScroll:SetPoint("TOPLEFT", lBox, "TOPLEFT", 7, -7)
  f.inboxScroll:SetPoint("BOTTOMRIGHT", lBox, "BOTTOMRIGHT", -7, 7)
  f.inboxPool = {}

  local iEmpty = lBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(iEmpty, 15, ""); iEmpty:SetTextColor(0.72, 0.68, 0.60)
  iEmpty:SetPoint("CENTER", lBox, "CENTER", 0, 0)
  iEmpty:SetText("收件箱为空")
  f.inboxEmpty = iEmpty

  -- 右侧经典羊皮纸读信区
  local rBox = UI.CreateInsetBox(ip, true)
  rBox:SetPoint("TOPLEFT", lBox, "TOPRIGHT", 10, 0)
  rBox:SetPoint("BOTTOMRIGHT", ip, "BOTTOMRIGHT", 0, 0)

  f.rdSubject = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.rdSubject, 18, ""); f.rdSubject:SetTextColor(INK_R, INK_G, INK_B)
  f.rdSubject:SetJustifyH("LEFT")
  f.rdSubject:SetPoint("TOPLEFT", rBox, "TOPLEFT", 16, -14)
  f.rdSubject:SetPoint("RIGHT", rBox, "RIGHT", -16, 0)

  f.rdMeta = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.rdMeta, 13, ""); f.rdMeta:SetTextColor(0.36, 0.24, 0.14)
  f.rdMeta:SetJustifyH("LEFT")
  f.rdMeta:SetPoint("TOPLEFT", f.rdSubject, "BOTTOMLEFT", 0, -4)

  local div = rBox:CreateTexture(nil, "ARTWORK")
  div:SetHeight(1); div:SetTexture("Interface\\Buttons\\WHITE8X8")
  div:SetVertexColor(0.55, 0.44, 0.30, 0.8)
  div:SetPoint("TOPLEFT", rBox, "TOPLEFT", 14, -62)
  div:SetPoint("TOPRIGHT", rBox, "TOPRIGHT", -14, -62)

  f.rdBodyScroll = UI.CreateScrollBox(rBox, rightW - 28, H - 364)
  f.rdBodyScroll:SetPoint("TOPLEFT", rBox, "TOPLEFT", 14, -70)
  f.rdBodyScroll:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -14, 214)

  f.rdBody = f.rdBodyScroll.content:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.rdBody, 15, ""); f.rdBody:SetTextColor(INK_R, INK_G, INK_B)
  f.rdBody:SetJustifyH("LEFT"); f.rdBody:SetWordWrap(true)
  f.rdBody:SetPoint("TOPLEFT", f.rdBodyScroll.content, "TOPLEFT", 2, -2)
  f.rdBody:SetWidth(rightW - 44)

  -- 金币 / C.O.D. 栏
  local mStrip = UI.CreateInsetBox(rBox, false)
  mStrip:SetHeight(42)
  mStrip:SetPoint("BOTTOMLEFT", rBox, "BOTTOMLEFT", 12, 166)
  mStrip:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -12, 166)

  f.rdMoneyText = mStrip:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.rdMoneyText, 14, "OUTLINE"); f.rdMoneyText:SetTextColor(1, 0.90, 0.65)
  f.rdMoneyText:SetPoint("LEFT", mStrip, "LEFT", 12, 0)

  f.btnTakeMoney = UI.CreateButton(mStrip, "收取金币", 116, 32, function()
    local idx = mlState.selIdx
    if not idx then return end
    local _, _, _, _, money, codAmt = GetInboxHeaderInfo(idx)
    if (tonumber(codAmt) or 0) > 0 then
      if StaticPopup_Show then
        StaticPopup_Show("ANILLA_CONFIRM_MAIL_COD", UI.FormatMoney(codAmt), nil, { mailIdx = idx })
      end
    elseif (tonumber(money) or 0) > 0 and TakeInboxMoney then
      pcall(TakeInboxMoney, idx)
    end
  end, { fontSize = 13 })
  f.btnTakeMoney:SetPoint("RIGHT", mStrip, "RIGHT", -8, 0)

  -- 12 格附件（6 列 × 2 行，轻点一次看对比、再点收取；C.O.D. 强制二次确认）
  f.attSlots = {}
  for a = 1, 12 do
    local col = (a - 1) % 6
    local row = math.floor((a - 1) / 6)
    local sl = UI.CreateItemSlot(rBox, 46)
    sl:SetPoint("BOTTOMLEFT", rBox, "BOTTOMLEFT", 14 + col * 54, 112 - row * 50)
    sl:SetScript("OnClick", function(self)
      if not self._mailIdx or not self._attIdx then return end
      local now = GetTime and GetTime() or 0
      if mlState.lastAttIdx == self._attIdx and (now - mlState.lastAttTap) < 1.2 then
        mlState.lastAttIdx = nil
        if (self._cod or 0) > 0 then
          if StaticPopup_Show then
            StaticPopup_Show("ANILLA_CONFIRM_MAIL_COD", UI.FormatMoney(self._cod), nil, { mailIdx = self._mailIdx, attIdx = self._attIdx })
          end
        elseif TakeInboxItem then
          pcall(TakeInboxItem, self._mailIdx, self._attIdx)
        end
      else
        mlState.lastAttIdx = self._attIdx
        mlState.lastAttTap = now
        UI.ShowCompare(self, function(tt) tt:SetInboxItem(self._mailIdx, self._attIdx) end, "LEFT")
      end
    end)
    sl:Hide()
    f.attSlots[a] = sl
  end

  -- 读信底部 4 颗大操作按钮
  f.btnTakeAllAtt = UI.CreateButton(rBox, "收取全部附件", 154, 42, function()
    local idx = mlState.selIdx
    if not idx then return end
    local _, _, _, _, money, codAmt = GetInboxHeaderInfo(idx)
    if (tonumber(codAmt) or 0) > 0 then
      if StaticPopup_Show then
        StaticPopup_Show("ANILLA_CONFIRM_MAIL_COD", UI.FormatMoney(codAmt), nil, { mailIdx = idx })
      end
      return
    end
    if (tonumber(money) or 0) > 0 and TakeInboxMoney then pcall(TakeInboxMoney, idx) end
    if AutoLootMailItem then pcall(AutoLootMailItem, idx) end
  end, { fontSize = 14 })
  f.btnTakeAllAtt:SetPoint("BOTTOMLEFT", rBox, "BOTTOMLEFT", 12, 10)

  f.btnReply = UI.CreateButton(rBox, "回 复", 104, 42, function()
    local idx = mlState.selIdx
    if not idx then return end
    local _, _, sender, subject = GetInboxHeaderInfo(idx)
    mlState.tab = 2
    f.sendTo:SetText(sender or "")
    f.sendSubj:SetText("RE: " .. (subject or ""))
    refreshMail()
  end, { fontSize = 14 })
  f.btnReply:SetPoint("LEFT", f.btnTakeAllAtt, "RIGHT", 8, 0)

  f.btnReturn = UI.CreateButton(rBox, "退 信", 104, 42, function()
    if mlState.selIdx and ReturnInboxItem then
      pcall(ReturnInboxItem, mlState.selIdx)
    end
  end, { fontSize = 14 })
  f.btnReturn:SetPoint("LEFT", f.btnReply, "RIGHT", 8, 0)

  f.btnDelete = UI.CreateButton(rBox, "删 除", 104, 42, function()
    if mlState.selIdx and DeleteInboxItem then
      pcall(DeleteInboxItem, mlState.selIdx)
    end
  end, { fontSize = 14, danger = true })
  f.btnDelete:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -12, 10)

  -- 2. 发送邮件页容器（左发信表单置顶避让软键盘 + 右紧凑随身背包一键填附件）
  local sp = CreateFrame("Frame", nil, f)
  sp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  sp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  sp:Hide()
  f.sendPane = sp

  local sfW = math.floor((W - 34) * 0.54)
  local sbW = W - 34 - sfW

  local formBox = UI.CreateInsetBox(sp, false)
  formBox:SetPoint("TOPLEFT", sp, "TOPLEFT", 0, 0)
  formBox:SetPoint("BOTTOMLEFT", sp, "BOTTOMLEFT", 0, 0)
  formBox:SetWidth(sfW)

  local lTo = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(lTo, 14, "OUTLINE"); lTo:SetTextColor(1, 0.84, 0.18)
  lTo:SetPoint("TOPLEFT", formBox, "TOPLEFT", 14, -18)
  lTo:SetText("收件人：")
  f.sendTo = makeEditBox(formBox, "AnillaMailTo", sfW - 196, 34, false)
  f.sendTo:SetPoint("LEFT", lTo, "RIGHT", 6, 0)

  local bRecent = UI.CreateButton(formBox, "最近", 84, 34, function()
    if mlState.lastRecipient ~= "" then
      f.sendTo:SetText(mlState.lastRecipient)
    else
      UI.Toast("暂无最近发信记录", 1.0, 0.78, 0.25)
    end
  end, { fontSize = 13 })
  bRecent:SetPoint("LEFT", f.sendTo, "RIGHT", 6, 0)

  local lSub = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(lSub, 14, "OUTLINE"); lSub:SetTextColor(1, 0.84, 0.18)
  lSub:SetPoint("TOPLEFT", formBox, "TOPLEFT", 14, -60)
  lSub:SetText("主  题：")
  f.sendSubj = makeEditBox(formBox, "AnillaMailSubj", sfW - 106, 34, false)
  f.sendSubj:SetPoint("LEFT", lSub, "RIGHT", 6, 0)

  -- 羊皮纸正文输入盒
  local bodyBox = UI.CreateInsetBox(formBox, true)
  bodyBox:SetPoint("TOPLEFT", formBox, "TOPLEFT", 12, -100)
  bodyBox:SetPoint("TOPRIGHT", formBox, "TOPRIGHT", -12, -100)
  bodyBox:SetHeight(160)

  local bodyEb = CreateFrame("EditBox", "AnillaMailBody", bodyBox)
  bodyEb:SetMultiLine(true)
  bodyEb:SetAutoFocus(false)
  bodyEb:SetMaxLetters(500)
  bodyEb:SetPoint("TOPLEFT", bodyBox, "TOPLEFT", 10, -8)
  bodyEb:SetPoint("BOTTOMRIGHT", bodyBox, "BOTTOMRIGHT", -10, 8)
  UI.SetFont(bodyEb, 15, "")
  bodyEb:SetTextColor(INK_R, INK_G, INK_B)
  bodyEb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  f.sendBody = bodyEb

  -- 12 个发送附件槽（轻点取回背包）
  local aHdr = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(aHdr, 13, "OUTLINE"); aHdr:SetTextColor(1, 0.82, 0)
  aHdr:SetPoint("TOPLEFT", bodyBox, "BOTTOMLEFT", 2, -8)
  aHdr:SetText("附件物品（轻点右侧背包添加，点下方槽位取回）：")

  f.sendAttSlots = {}
  for a = 1, 12 do
    local col = (a - 1) % 6
    local row = math.floor((a - 1) / 6)
    local sl = UI.CreateItemSlot(formBox, 44)
    sl:SetPoint("TOPLEFT", bodyBox, "BOTTOMLEFT", 2 + col * 50, -30 - row * 48)
    sl:SetScript("OnClick", function()
      if ClickSendMailItemButton then pcall(ClickSendMailItemButton, a) end
      if ClearCursor then pcall(ClearCursor) end
      refreshMailSendTab()
    end)
    f.sendAttSlots[a] = sl
  end

  -- 寄送金币 vs 付费取信 C.O.D.
  f.btnModeMoney = UI.CreateTab(formBox, "寄送金币", 104, 32, function() mlState.sendCod = false; refreshMailSendTab() end)
  f.btnModeMoney:SetPoint("BOTTOMLEFT", formBox, "BOTTOMLEFT", 12, 62)
  f.btnModeCod = UI.CreateTab(formBox, "付费取信 C.O.D.", 132, 32, function() mlState.sendCod = true; refreshMailSendTab() end)
  f.btnModeCod:SetPoint("LEFT", f.btnModeMoney, "RIGHT", 6, 0)

  f.sendGold = makeEditBox(formBox, "AnillaMailGold", 78, 32, true)
  f.sendGold:SetPoint("LEFT", f.btnModeCod, "RIGHT", 10, 0)
  local mg = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mg, 14, ""); mg:SetTextColor(1, 0.84, 0.15); mg:SetPoint("LEFT", f.sendGold, "RIGHT", 4, 0); mg:SetText("金")
  f.sendSilver = makeEditBox(formBox, "AnillaMailSilver", 56, 32, true)
  f.sendSilver:SetPoint("LEFT", mg, "RIGHT", 6, 0)
  local ms = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(ms, 14, ""); ms:SetTextColor(0.84, 0.86, 0.90); ms:SetPoint("LEFT", f.sendSilver, "RIGHT", 4, 0); ms:SetText("银")

  f.postageText = formBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.postageText, 14, "OUTLINE"); f.postageText:SetTextColor(0.92, 0.88, 0.76)
  f.postageText:SetPoint("BOTTOMLEFT", formBox, "BOTTOMLEFT", 14, 18)

  local btnSend = UI.CreateButton(formBox, "发送邮件", 172, 44, function()
    local target = string.gsub(f.sendTo:GetText() or "", "^%s*(.-)%s*$", "%1")
    if target == "" then
      UI.Toast("请填写收件人角色名称", 1.0, 0.45, 0.35)
      return
    end
    local subj = f.sendSubj:GetText() or ""
    if subj == "" then subj = "邮件" end
    local body = f.sendBody:GetText() or ""
    local copper = (tonumber(f.sendGold:GetText()) or 0) * 10000 + (tonumber(f.sendSilver:GetText()) or 0) * 100
    if mlState.sendCod then
      if SetSendMailMoney then pcall(SetSendMailMoney, 0) end
      if SetSendMailCOD then pcall(SetSendMailCOD, copper) end
    else
      if SetSendMailCOD then pcall(SetSendMailCOD, 0) end
      if SetSendMailMoney then pcall(SetSendMailMoney, copper) end
    end
    mlState.lastRecipient = target
    if SendMail then
      pcall(SendMail, target, subj, body)
    end
  end, { fontSize = 15 })
  btnSend:SetPoint("BOTTOMRIGHT", formBox, "BOTTOMRIGHT", -12, 10)

  -- 右侧紧凑随身背包（免拖添加附件）
  local sBagBox = UI.CreateInsetBox(sp, false)
  sBagBox:SetPoint("TOPLEFT", formBox, "TOPRIGHT", 10, 0)
  sBagBox:SetPoint("BOTTOMRIGHT", sp, "BOTTOMRIGHT", 0, 0)

  local sbHdr = sBagBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sbHdr, 14, "OUTLINE"); sbHdr:SetTextColor(1, 0.82, 0)
  sbHdr:SetPoint("TOPLEFT", sBagBox, "TOPLEFT", 10, -10)
  sbHdr:SetText("随身背包（轻点物品一键加入附件）")

  f.sendBagScroll = UI.CreateScrollBox(sBagBox, sbW - 14, H - 122)
  f.sendBagScroll:SetPoint("TOPLEFT", sBagBox, "TOPLEFT", 7, -34)
  f.sendBagScroll:SetPoint("BOTTOMRIGHT", sBagBox, "BOTTOMRIGHT", -7, 7)
  f.sendBagPool = {}

  -- 底部 2 个梯形页签
  f.tabs = {}
  local mTabs = { "收件箱 (0)", "发送邮件" }
  for i = 1, 2 do
    local tb = UI.CreateTab(f, mTabs[i], 164, 36, function()
      mlState.tab = i
      UI.HideCompare()
      refreshMail()
    end)
    tb:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18 + (i - 1) * 170, 4)
    f.tabs[i] = tb
  end

  -- 0.25s 安全节流「全部收取」状态机（严格跳过任何 CODAmount > 0 付费取信，背包满立即停手！）
  f:SetScript("OnUpdate", function(self, dt)
    if not mlState.lootingAll then return end
    if not self:IsShown() or mlState.tab ~= 1 then
      mlState.lootingAll = false
      return
    end
    mlState.lootTimer = mlState.lootTimer + dt
    if mlState.lootTimer < 0.25 then return end
    mlState.lootTimer = 0

    local n = GetInboxNumItems and GetInboxNumItems() or 0
    local targetIdx, wantMoney, wantItem, codCnt = nil, false, false, 0
    for i = 1, n do
      local _, _, _, _, money, codAmt, _, hasItem = GetInboxHeaderInfo(i)
      money = tonumber(money) or 0
      codAmt = tonumber(codAmt) or 0
      hasItem = tonumber(hasItem) or 0
      if codAmt > 0 then
        codCnt = codCnt + 1
      elseif money > 0 then
        targetIdx = i; wantMoney = true; break
      elseif hasItem > 0 then
        targetIdx = i; wantItem = true; break
      end
    end
    mlState.skippedCod = codCnt

    if not targetIdx then
      mlState.lootingAll = false
      local msg = "全部收取完成（共处理 " .. mlState.lootedMails .. " 步）"
      if codCnt > 0 then msg = msg .. "，已自动跳过 " .. codCnt .. " 封付费取信" end
      UI.Toast(msg, 0.35, 1.0, 0.35)
      refreshMail()
      return
    end

    if wantItem and countNormalBagFreeSlots() <= 0 then
      mlState.lootingAll = false
      UI.Toast("背包空间已满，已安全停止全部收取！", 1.0, 0.45, 0.30)
      refreshMail()
      return
    end

    local sig = string.format("%d|%d|%s|%s", n, targetIdx, tostring(wantMoney), tostring(wantItem))
    if sig == mlState.lastSig then
      mlState.stallTicks = mlState.stallTicks + 1
      if mlState.stallTicks >= 6 then
        mlState.lootingAll = false
        UI.Toast("部分附件无法自动收取（可能唯一物品冲突或背包满），已停止", 1.0, 0.72, 0.25)
        refreshMail()
        return
      end
    else
      mlState.lastSig = sig
      mlState.stallTicks = 0
      mlState.lootedMails = mlState.lootedMails + 1
    end

    if wantMoney and TakeInboxMoney then
      pcall(TakeInboxMoney, targetIdx)
    elseif wantItem and AutoLootMailItem then
      pcall(AutoLootMailItem, targetIdx)
    end
  end)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      mlState.lootingAll = false
      self:Hide()
      if CloseMail then pcall(CloseMail) end
    end,
  })
  mlf = f
  return f
end

local mlevt = CreateFrame("Frame")
mlevt:RegisterEvent("MAIL_SHOW")
mlevt:RegisterEvent("MAIL_CLOSED")
mlevt:RegisterEvent("MAIL_INBOX_UPDATE")
mlevt:RegisterEvent("MAIL_SEND_INFO_UPDATE")
mlevt:RegisterEvent("MAIL_SEND_SUCCESS")
mlevt:RegisterEvent("BAG_UPDATE")
mlevt:RegisterEvent("PLAYER_MONEY")
mlevt:SetScript("OnEvent", function(_, event)
  if event == "MAIL_SHOW" then
    local useNative = shouldUseAnillaMail()
    syncStockSuppress(_G.MailFrame, shouldUseAnillaMail)
    if not useNative then
      if mlf and mlf:IsShown() then mlf:Hide() end
      return
    end
    mlState.tab = 1
    mlState.selIdx = nil
    mlState.lootingAll = false
    if CheckInbox then pcall(CheckInbox) end
    ensureMailFrame():Show()
    refreshMail()
  elseif event == "MAIL_CLOSED" then
    mlState.lootingAll = false
    if mlf and mlf:IsShown() then mlf:Hide() end
  elseif event == "MAIL_SEND_SUCCESS" then
    if mlf and mlf:IsShown() then
      mlf.sendSubj:SetText("")
      mlf.sendBody:SetText("")
      mlf.sendGold:SetText("")
      mlf.sendSilver:SetText("")
      UI.Toast("邮件发送成功！", 0.35, 1.0, 0.35)
      refreshMail()
    end
  elseif mlf and mlf:IsShown() then
    refreshMail()
  end
end)
