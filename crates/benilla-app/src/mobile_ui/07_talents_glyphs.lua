-- DRWOW Mobile UI P1 · 07 天赋树、雕文与双天赋切换（纯原生 3.3.5a，经典魔兽石铁暗红风格）
-- 共存规则（策略 A）：检测到启用 DragonUI talents 时严格退让显示巨龙界面；无巨龙 UI 时启用本套原生手游界面。

if ANILLA_P1_TALENTS_BOOTED then return end
ANILLA_P1_TALENTS_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local tf = nil
local tState = {
  tab = 1,          -- 1..3 专精天赋, 4=雕文, 5=宠物天赋
  selIdx = 1,       -- 当前选中的天赋索引
  selSocket = 1,    -- 当前选中的雕文槽 1..6
  selBagGlyph = nil,-- { bag, slot, name, link }
}

local MAJOR_SOCKETS = { 1, 4, 6 }
local MINOR_SOCKETS = { 2, 3, 5 }

-- 二次确认弹窗：双天赋切换与正式学习预览天赋
if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_LEARN_TALENTS"] = {
    text = "确定正式学习已预览分配的 %d 点天赋吗？学习后将无法免费撤回。",
    button1 = "确认学习",
    button2 = "取消",
    OnAccept = function(self, isPet)
      if LearnPreviewTalentPoints then pcall(LearnPreviewTalentPoints, isPet and true or false) end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_CONFIRM_DUALSPEC"] = {
    text = "切换到另一套天赋将需要 5 秒施法并清空当前法力/怒气/符能，确定切换吗？",
    button1 = "确定切换",
    button2 = "取消",
    OnAccept = function(self, group)
      if SetActiveTalentGroup then pcall(SetActiveTalentGroup, group) end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
end

local function isPetTab()
  return tState.tab == 5
end

local function activeTalentTabIndex()
  return isPetTab() and 1 or math.max(1, math.min(3, tState.tab))
end

local function refreshGlyphView()
  if not tf then return end
  local activeGroup = GetActiveTalentGroup and GetActiveTalentGroup(false, false) or 1

  local function updateSocketCard(btn, sockId, kindLabel)
    local enabled, gType, gSpell, icon = nil, nil, nil, nil
    if GetGlyphSocketInfo then
      enabled, gType, gSpell, icon = GetGlyphSocketInfo(sockId, activeGroup)
    end
    btn._socket = sockId
    if icon then
      btn.slot.icon:SetTexture(icon); btn.slot.icon:Show()
      local sname = (gSpell and GetSpellInfo and GetSpellInfo(gSpell)) or "已镶嵌雕文"
      btn.nameText:SetText(sname)
      btn.nameText:SetTextColor(1.0, 0.85, 0.15)
      btn.subText:SetText(kindLabel .. " · 已激活")
    elseif enabled then
      btn.slot.icon:Hide()
      btn.nameText:SetText("空雕文槽")
      btn.nameText:SetTextColor(0.75, 0.72, 0.65)
      btn.subText:SetText(kindLabel .. " · 可镶嵌")
    else
      btn.slot.icon:Hide()
      btn.nameText:SetText("未解锁")
      btn.nameText:SetTextColor(0.55, 0.45, 0.45)
      btn.subText:SetText(kindLabel .. " · 等级不足")
    end
    if tState.selSocket == sockId then
      btn:SetBackdropColor(0.24, 0.20, 0.14, 0.96)
      btn:SetBackdropBorderColor(1.0, 0.84, 0.12, 1)
    else
      btn:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
      btn:SetBackdropBorderColor(0.38, 0.35, 0.31, 1)
    end
  end

  for i, sid in ipairs(MAJOR_SOCKETS) do updateSocketCard(tf.majorCards[i], sid, "大型雕文") end
  for i, sid in ipairs(MINOR_SOCKETS) do updateSocketCard(tf.minorCards[i], sid, "小型雕文") end

  -- 右侧选中雕文槽详情
  local s = tState.selSocket or 1
  local enabled, _, gSpell = GetGlyphSocketInfo and GetGlyphSocketInfo(s, activeGroup)
  if gSpell then
    local lines = UI.ScanTooltip(function(tt) tt:SetGlyph(s, activeGroup) end)
    tf.glyphViewer:SetLines(lines)
  elseif enabled then
    tf.glyphViewer:Clear("当前雕文槽为空。\n\n请在下方「背包雕文」中选择本职业雕文一键镶嵌。")
  else
    tf.glyphViewer:Clear("该雕文槽尚未解锁，随角色升级自动开启。")
  end

  -- 扫描背包 0..4 中所有雕文物品供一步镶嵌
  local bagGlyphs = {}
  for b = 0, 4 do
    local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for sl = 1, num do
      local tex, _, _, q, _, _, link = GetContainerItemInfo(b, sl)
      if tex and link and GetItemInfo then
        local name, _, _, _, _, itemType, itemSubType = GetItemInfo(link)
        if itemType == "雕文" or itemType == "Glyph" then
          bagGlyphs[#bagGlyphs + 1] = {
            bag = b, slot = sl, tex = tex, name = name or "雕文", sub = itemSubType or "", q = q or 1, link = link
          }
        end
      end
    end
  end

  local sc = tf.bagGlyphScroll.content
  local rw = (tf.bagGlyphScroll:GetWidth() or 344) - 12
  for i, g in ipairs(bagGlyphs) do
    local row = tf.bagGlyphPool[i]
    if not row then
      row = CreateFrame("Button", nil, sc)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local ic = row:CreateTexture(nil, "ARTWORK")
      ic:SetSize(38, 38); ic:SetPoint("LEFT", row, "LEFT", 6, 0)
      ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
      row.ic = ic
      local nm = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 14, "OUTLINE")
      nm:SetPoint("TOPLEFT", ic, "TOPRIGHT", 8, -2)
      nm:SetPoint("TOPRIGHT", row, "TOPRIGHT", -8, -2)
      nm:SetJustifyH("LEFT")
      row.nm = nm
      local sub = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(sub, 12, "")
      sub:SetPoint("BOTTOMLEFT", ic, "BOTTOMRIGHT", 8, 2)
      sub:SetTextColor(0.75, 0.72, 0.64)
      row.sub = sub
      row:SetScript("OnClick", function(self)
        tState.selBagGlyph = self._g
        refreshGlyphView()
      end)
      tf.bagGlyphPool[i] = row
    end
    row:ClearAllPoints()
    row:SetSize(rw, 48)
    row:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, -(2 + (i - 1) * 52))
    row._g = g
    row.ic:SetTexture(g.tex)
    row.nm:SetText(g.name)
    local qr, qg, qb = UI.QualityColor(g.q)
    row.nm:SetTextColor(qr, qg, qb)
    row.sub:SetText(g.sub)
    local sel = tState.selBagGlyph and tState.selBagGlyph.bag == g.bag and tState.selBagGlyph.slot == g.slot
    row:SetBackdropColor(sel and 0.25 or 0.11, sel and 0.20 or 0.10, sel and 0.12 or 0.09, 0.95)
    row:SetBackdropBorderColor(sel and 1.0 or 0.36, sel and 0.84 or 0.33, sel and 0.12 or 0.29, 1)
    row:Show()
  end
  for i = #bagGlyphs + 1, #tf.bagGlyphPool do tf.bagGlyphPool[i]:Hide() end
  tf.bagGlyphScroll:SetContentHeight(math.max(1, #bagGlyphs) * 52 + 8)
  if #bagGlyphs == 0 then tf.bagGlyphEmpty:Show() else tf.bagGlyphEmpty:Hide() end

  local inCombat = InCombatLockdown and InCombatLockdown()
  if tState.selBagGlyph and enabled and not inCombat then
    tf.btnApplyGlyph:Enable()
  else
    tf.btnApplyGlyph:Disable()
  end
end

local function refreshTalentView()
  if not tf or not tf:IsShown() then return end

  local activeGroup = GetActiveTalentGroup and GetActiveTalentGroup(false, false) or 1
  local numGroups = GetNumTalentGroups and GetNumTalentGroups(false, false) or 1
  local petMode = isPetTab()
  local unspent = GetUnspentTalentPoints and GetUnspentTalentPoints(false, petMode, activeGroup) or 0
  local previewSpent = GetGroupPreviewTalentPointsSpent and GetGroupPreviewTalentPointsSpent(petMode, activeGroup) or 0
  local remain = math.max(0, unspent - previewSpent)

  tf.titleText:SetText("天赋与雕文  ·  剩余点数: " .. remain)
  if remain > 0 then tf.titleText:SetTextColor(0.35, 1.0, 0.35) else tf.titleText:SetTextColor(1.0, 0.82, 0.0) end

  -- 双天赋按钮
  if numGroups > 1 then
    tf.btnSpec1:Show(); tf.btnSpec2:Show()
    tf.btnSpec1:SetText(activeGroup == 1 and "主天赋 ✓" or "切主天赋")
    tf.btnSpec2:SetText(activeGroup == 2 and "副天赋 ✓" or "切副天赋")
    if InCombatLockdown and InCombatLockdown() then
      tf.btnSpec1:Disable(); tf.btnSpec2:Disable()
    else
      if activeGroup == 1 then tf.btnSpec1:Disable(); tf.btnSpec2:Enable()
      else tf.btnSpec1:Enable(); tf.btnSpec2:Disable() end
    end
  else
    tf.btnSpec1:Hide(); tf.btnSpec2:Hide()
  end

  -- 更新底部页签文本（三系点数 + 雕文数 + 宠物天赋）
  for ti = 1, 3 do
    local tname, _, spent, _, pSpent = nil, nil, 0, nil, 0
    if GetTalentTabInfo then
      tname, _, spent, _, pSpent = GetTalentTabInfo(ti, false, false, activeGroup)
    end
    local totalSpent = (spent or 0) + (pSpent or 0)
    tf.bottomTabs[ti].label:SetText((tname or ("专精" .. ti)) .. " (" .. totalSpent .. ")")
    tf.bottomTabs[ti]:SetActive(tState.tab == ti)
  end
  local glyphFilled = 0
  if GetGlyphSocketInfo then
    for gs = 1, 6 do
      local _, _, gSpell = GetGlyphSocketInfo(gs, activeGroup)
      if gSpell then glyphFilled = glyphFilled + 1 end
    end
  end
  tf.bottomTabs[4].label:SetText("雕文 (" .. glyphFilled .. "/6)")
  tf.bottomTabs[4]:SetActive(tState.tab == 4)

  local hasPetTalents = (GetNumTalentTabs and (GetNumTalentTabs(false, true) or 0) > 0) and (HasPetUI and HasPetUI())
  if hasPetTalents then
    tf.bottomTabs[5]:Show()
    tf.bottomTabs[5]:SetActive(tState.tab == 5)
  else
    tf.bottomTabs[5]:Hide()
    if tState.tab == 5 then tState.tab = 1 end
  end

  if tState.tab == 4 then
    tf.treePane:Hide(); tf.glyphPane:Show()
    refreshGlyphView()
    return
  end
  tf.treePane:Show(); tf.glyphPane:Hide()

  -- 渲染天赋树网格（56×56 节点 + 前置箭头线）
  local tabIdx = activeTalentTabIndex()
  local numTalents = GetNumTalents and GetNumTalents(tabIdx, false, petMode) or 0
  if tState.selIdx < 1 or tState.selIdx > numTalents then tState.selIdx = 1 end

  local sc = tf.treeScroll.content
  local cell, colStep, rowStep = 56, 152, 76
  local maxTier = 1
  local posByTierCol = {}

  for i = 1, numTalents do
    local name, iconTex, tier, column, rank, maxRank, _, meetsPrereq, previewRank, meetsPreview =
      GetTalentInfo(tabIdx, i, false, petMode, activeGroup)
    tier = tier or 1; column = column or 1
    if tier > maxTier then maxTier = tier end
    local effRank = (previewRank ~= nil and previewRank > 0) and previewRank or (rank or 0)
    local canLearn = (meetsPreview ~= nil) and meetsPreview or meetsPrereq
    local px = 38 + (column - 1) * colStep
    local py = -(16 + (tier - 1) * rowStep)
    posByTierCol[tier .. ":" .. column] = { x = px, y = py, active = (effRank > 0) }

    local btn = tf.nodePool[i]
    if not btn then
      btn = UI.CreateItemSlot(sc, cell)
      btn:SetScript("OnClick", function(self)
        local now = GetTime and GetTime() or 0
        local dbl = ANILLA_DOUBLE_TAP_ACTION and tState._lk == self._tIdx and (now - (tState._lt or 0)) <= 0.35
        tState._lk, tState._lt = self._tIdx, now
        tState.selIdx = self._tIdx
        if dbl and AddPreviewTalentPoints and not (InCombatLockdown and InCombatLockdown()) then
          -- 双击仅写入安全预览池，绝不直接永久扣点！
          pcall(AddPreviewTalentPoints, activeTalentTabIndex(), self._tIdx, 1, isPetTab(), activeGroup)
        end
        refreshTalentView()
      end)
      tf.nodePool[i] = btn
    end
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", sc, "TOPLEFT", px, py)
    btn._tIdx = i
    if iconTex then btn.icon:SetTexture(iconTex); btn.icon:Show() else btn.icon:Hide() end
    local desat = (effRank == 0 and not canLearn)
    if btn.icon.SetDesaturated then btn.icon:SetDesaturated(desat) end

    local added = (previewRank or 0) - (rank or 0)
    btn.countText:SetText(effRank .. "/" .. (maxRank or 1))
    if added > 0 then
      btn.countText:SetTextColor(0.2, 1.0, 0.25)
      btn.ilvlText:SetText("+" .. added)
      btn.ilvlText:SetTextColor(0.2, 1.0, 0.25)
      btn:SetBorderColor(0.2, 1.0, 0.25, 1, 2)
    elseif effRank >= (maxRank or 1) and (maxRank or 1) > 0 then
      btn.countText:SetTextColor(1.0, 0.84, 0.12)
      btn.ilvlText:SetText("")
      btn:SetBorderColor(1.0, 0.84, 0.12, 1, 2)
    elseif canLearn and remain > 0 then
      btn.countText:SetTextColor(0.3, 1.0, 0.3)
      btn.ilvlText:SetText("")
      btn:SetBorderColor(0.25, 0.85, 0.25, 1, 2)
    else
      btn.countText:SetTextColor(0.65, 0.62, 0.58)
      btn.ilvlText:SetText("")
      btn:SetBorderColor(0.32, 0.30, 0.28, 0.9, 2)
    end
    if tState.selIdx == i then
      btn.selGlow:Show()
      btn:SetBorderColor(1.0, 0.86, 0.15, 1, 3)
    else
      btn.selGlow:Hide()
    end
    btn:Show()
  end
  for i = numTalents + 1, #tf.nodePool do tf.nodePool[i]:Hide() end

  -- 绘制前置依赖连接线（竖线/横线）
  local lineIdx = 0
  local function drawLine(x1, y1, w, h, gold)
    lineIdx = lineIdx + 1
    local t = tf.linePool[lineIdx]
    if not t then
      t = sc:CreateTexture(nil, "BORDER")
      t:SetTexture("Interface\\Buttons\\WHITE8X8")
      tf.linePool[lineIdx] = t
    end
    t:ClearAllPoints()
    t:SetPoint("TOPLEFT", sc, "TOPLEFT", x1, y1)
    t:SetSize(math.max(4, w), math.max(4, h))
    if gold then t:SetVertexColor(0.95, 0.78, 0.18, 0.92) else t:SetVertexColor(0.42, 0.38, 0.34, 0.75) end
    t:Show()
  end
  if GetTalentPrereqs then
    for i = 1, numTalents do
      local _, _, dstT, dstC = GetTalentInfo(tabIdx, i, false, petMode, activeGroup)
      local pre = { GetTalentPrereqs(tabIdx, i, false, petMode, activeGroup) }
      for p = 1, #pre, 3 do
        local srcT, srcC, isMet = pre[p], pre[p + 1], pre[p + 2]
        local sp = posByTierCol[(srcT or 0) .. ":" .. (srcC or 0)]
        local dp = posByTierCol[(dstT or 0) .. ":" .. (dstC or 0)]
        if sp and dp then
          if srcC == dstC then
            drawLine(sp.x + cell / 2 - 2, sp.y - cell, 4, (dstT - srcT) * rowStep - cell, isMet)
          elseif srcT == dstT then
            local leftX = math.min(sp.x, dp.x) + cell
            drawLine(leftX, sp.y - cell / 2 + 2, math.abs(dp.x - sp.x) - cell, 4, isMet)
          else
            drawLine(sp.x + cell / 2 - 2, sp.y - cell, 4, (dstT - srcT) * rowStep - cell / 2, isMet)
          end
        end
      end
    end
  end
  for i = lineIdx + 1, #tf.linePool do tf.linePool[i]:Hide() end
  tf.treeScroll:SetContentHeight(maxTier * rowStep + 26)

  -- 更新右侧选中天赋详情与预览控制区
  if numTalents >= 1 then
    local name, iconTex, _, _, rank, maxRank, _, meetsPrereq, previewRank, meetsPreview =
      GetTalentInfo(tabIdx, tState.selIdx, false, petMode, activeGroup)
    local effRank = (previewRank ~= nil and previewRank > 0) and previewRank or (rank or 0)
    tf.detIcon:SetTexture(iconTex or "Interface\\Icons\\INV_Misc_QuestionMark"); tf.detIcon:Show()
    tf.detName:SetText(name or "天赋")
    tf.detSub:SetText(string.format("当前等级: %d / %d", effRank, maxRank or 1))
    local lines = UI.ScanTooltip(function(tt) tt:SetTalent(tabIdx, tState.selIdx, false, petMode, activeGroup) end)
    tf.detViewer:SetLines(lines)

    local inCombat = InCombatLockdown and InCombatLockdown()
    local canAdd = (not inCombat) and remain > 0 and effRank < (maxRank or 1) and ((meetsPreview ~= nil) and meetsPreview or meetsPrereq)
    local canSub = (not inCombat) and ((previewRank or 0) > (rank or 0))
    if canAdd then tf.btnPlus:Enable() else tf.btnPlus:Disable() end
    if canSub then tf.btnMinus:Enable() else tf.btnMinus:Disable() end
    tf.previewSummary:SetText(previewSpent > 0
      and ("本次预览已分配: " .. previewSpent .. " 点（点击确认学习后正式生效）")
      or "提示：轻点左侧天赋仅查看说明，通过 +1/-1 自由预览配点")
    if previewSpent > 0 and not inCombat then
      tf.btnResetPrev:Enable()
      tf.btnLearn:SetText("确认学习 (" .. previewSpent .. "点)")
      tf.btnLearn:Enable()
    else
      tf.btnResetPrev:Disable()
      tf.btnLearn:SetText("确认学习")
      tf.btnLearn:Disable()
    end
  end
end

local function ensureTalentFrame()
  if tf then return tf end
  local W, H = UI.SafeSize(1140, 668)
  local f = CreateFrame("Frame", "AnillaTalentFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 14)
  UI.ApplyWindowStyle(f, {
    title = "天赋与雕文",
    portraitTex = "Interface\\Icons\\Ability_Marksmanship",
    onClose = function(self) self:Hide() end,
  })

  f.btnSpec2 = UI.CreateButton(f.header, "切副天赋", 118, 36, function()
    if StaticPopup_Show then StaticPopup_Show("ANILLA_CONFIRM_DUALSPEC", nil, nil, 2) end
  end, { fontSize = 14 })
  f.btnSpec2:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  f.btnSpec1 = UI.CreateButton(f.header, "主天赋 ✓", 118, 36, function()
    if StaticPopup_Show then StaticPopup_Show("ANILLA_CONFIRM_DUALSPEC", nil, nil, 1) end
  end, { fontSize = 14 })
  f.btnSpec1:SetPoint("RIGHT", f.btnSpec2, "LEFT", -8, 0)

  -- 底部经典金属梯形页签
  f.bottomTabs = {}
  local tabLabels = { "专精一", "专精二", "专精三", "雕文", "宠物天赋" }
  for i = 1, 5 do
    local bt = UI.CreateTab(f, tabLabels[i], 144, 38, function()
      tState.tab = i
      tState.selIdx = 1
      refreshTalentView()
    end)
    bt:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18 + (i - 1) * 150, 4)
    f.bottomTabs[i] = bt
  end

  -- ── 天赋树双栏视图 ──
  local tp = CreateFrame("Frame", nil, f)
  tp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
  tp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
  f.treePane = tp

  local leftW = math.floor((W - 34) * 0.61)
  local rightW = (W - 34) - leftW
  local leftBox = UI.CreateInsetBox(tp, false)
  leftBox:SetPoint("TOPLEFT", tp, "TOPLEFT", 0, 0)
  leftBox:SetPoint("BOTTOMLEFT", tp, "BOTTOMLEFT", 0, 0)
  leftBox:SetWidth(leftW)
  f.treeScroll = UI.CreateScrollBox(leftBox, leftW - 10, H - 92)
  f.treeScroll:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 5, -5)
  f.treeScroll:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -5, 5)
  f.nodePool = {}
  f.linePool = {}

  local rightBox = UI.CreateInsetBox(tp, false)
  rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
  rightBox:SetPoint("BOTTOMRIGHT", tp, "BOTTOMRIGHT", 0, 0)

  f.detIcon = rightBox:CreateTexture(nil, "ARTWORK")
  f.detIcon:SetSize(48, 48); f.detIcon:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 12, -12)
  f.detIcon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  f.detName = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detName, 17, "OUTLINE"); f.detName:SetTextColor(1, 0.85, 0.15)
  f.detName:SetPoint("TOPLEFT", f.detIcon, "TOPRIGHT", 10, -2)
  f.detSub = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detSub, 13, ""); f.detSub:SetTextColor(0.84, 0.80, 0.70)
  f.detSub:SetPoint("TOPLEFT", f.detName, "BOTTOMLEFT", 0, -4)

  f.detViewer = UI.CreateTooltipViewer(rightBox, rightW - 20, H - 314)
  f.detViewer:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 10, -70)
  f.detViewer:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -10, -70)
  f.detViewer:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 148)

  local bw = math.floor((rightW - 30) / 2)
  f.btnMinus = UI.CreateButton(rightBox, "-1 撤回", bw, 42, function()
    local g = GetActiveTalentGroup and GetActiveTalentGroup(false, false) or 1
    if AddPreviewTalentPoints then pcall(AddPreviewTalentPoints, activeTalentTabIndex(), tState.selIdx, -1, isPetTab(), g) end
    refreshTalentView()
  end, { fontSize = 15 })
  f.btnMinus:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 96)

  f.btnPlus = UI.CreateButton(rightBox, "+1 加点", bw, 42, function()
    local g = GetActiveTalentGroup and GetActiveTalentGroup(false, false) or 1
    if AddPreviewTalentPoints then pcall(AddPreviewTalentPoints, activeTalentTabIndex(), tState.selIdx, 1, isPetTab(), g) end
    refreshTalentView()
  end, { fontSize = 15 })
  f.btnPlus:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 96)

  f.previewSummary = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.previewSummary, 13, "")
  f.previewSummary:SetTextColor(0.90, 0.86, 0.72)
  f.previewSummary:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 68)

  f.btnResetPrev = UI.CreateButton(rightBox, "撤销全部预览", bw, 44, function()
    local g = GetActiveTalentGroup and GetActiveTalentGroup(false, false) or 1
    if ResetGroupPreviewTalentPoints then pcall(ResetGroupPreviewTalentPoints, isPetTab(), g) end
    refreshTalentView()
  end, { fontSize = 14 })
  f.btnResetPrev:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 14)

  f.btnLearn = UI.CreateButton(rightBox, "确认学习", bw, 44, function()
    local g = GetActiveTalentGroup and GetActiveTalentGroup(false, false) or 1
    local spent = GetGroupPreviewTalentPointsSpent and GetGroupPreviewTalentPointsSpent(isPetTab(), g) or 0
    if spent <= 0 then return end
    if StaticPopup_Show then
      StaticPopup_Show("ANILLA_CONFIRM_LEARN_TALENTS", spent, nil, isPetTab())
    elseif LearnPreviewTalentPoints then
      pcall(LearnPreviewTalentPoints, isPetTab())
    end
  end, { fontSize = 15 })
  f.btnLearn:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 14)

  -- ── 雕文视图（左 3大+3小雕文槽卡片，右详情+背包雕文直装） ──
  local gp = CreateFrame("Frame", nil, f)
  gp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
  gp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
  gp:Hide()
  f.glyphPane = gp

  local gLeft = UI.CreateInsetBox(gp, false)
  gLeft:SetPoint("TOPLEFT", gp, "TOPLEFT", 0, 0)
  gLeft:SetPoint("BOTTOMLEFT", gp, "BOTTOMLEFT", 0, 0)
  gLeft:SetWidth(leftW)

  local majHdr = gLeft:CreateFontString(nil, "OVERLAY")
  UI.SetFont(majHdr, 16, "OUTLINE"); majHdr:SetTextColor(1, 0.82, 0)
  majHdr:SetPoint("TOPLEFT", gLeft, "TOPLEFT", 16, -16); majHdr:SetText("— 大型雕文（3 槽）—")

  local minHdr = gLeft:CreateFontString(nil, "OVERLAY")
  UI.SetFont(minHdr, 16, "OUTLINE"); minHdr:SetTextColor(1, 0.82, 0)
  minHdr:SetPoint("TOPLEFT", gLeft, "TOPLEFT", 16, -240); minHdr:SetText("— 小型雕文（3 槽）—")

  local function makeGlyphCard(parent, w, h)
    local c = CreateFrame("Button", nil, parent)
    c:SetSize(w, h)
    c:SetBackdrop(UI.BACKDROP_INSET)
    local sl = UI.CreateItemSlot(c, 52)
    sl:SetPoint("TOP", c, "TOP", 0, -14); sl:EnableMouse(false)
    c.slot = sl
    local nm = c:CreateFontString(nil, "OVERLAY")
    UI.SetFont(nm, 14, "OUTLINE")
    nm:SetPoint("TOP", sl, "BOTTOM", 0, -8)
    nm:SetWidth(w - 16)
    c.nameText = nm
    local sub = c:CreateFontString(nil, "OVERLAY")
    UI.SetFont(sub, 12, "")
    sub:SetPoint("BOTTOM", c, "BOTTOM", 0, 10)
    sub:SetTextColor(0.75, 0.72, 0.65)
    c.subText = sub
    c:SetScript("OnClick", function(self)
      tState.selSocket = self._socket
      refreshGlyphView()
    end)
    return c
  end

  local cw = math.floor((leftW - 56) / 3)
  f.majorCards, f.minorCards = {}, {}
  for i = 1, 3 do
    local mc = makeGlyphCard(gLeft, cw, 156)
    mc:SetPoint("TOPLEFT", gLeft, "TOPLEFT", 16 + (i - 1) * (cw + 12), -48)
    f.majorCards[i] = mc
    local sc2 = makeGlyphCard(gLeft, cw, 156)
    sc2:SetPoint("TOPLEFT", gLeft, "TOPLEFT", 16 + (i - 1) * (cw + 12), -272)
    f.minorCards[i] = sc2
  end

  local gRight = UI.CreateInsetBox(gp, false)
  gRight:SetPoint("TOPLEFT", gLeft, "TOPRIGHT", 10, 0)
  gRight:SetPoint("BOTTOMRIGHT", gp, "BOTTOMRIGHT", 0, 0)

  f.glyphViewer = UI.CreateTooltipViewer(gRight, rightW - 20, 170)
  f.glyphViewer:SetPoint("TOPLEFT", gRight, "TOPLEFT", 10, -10)
  f.glyphViewer:SetPoint("TOPRIGHT", gRight, "TOPRIGHT", -10, -10)

  local bgHdr = gRight:CreateFontString(nil, "OVERLAY")
  UI.SetFont(bgHdr, 14, "OUTLINE"); bgHdr:SetTextColor(1, 0.82, 0)
  bgHdr:SetPoint("TOPLEFT", f.glyphViewer, "BOTTOMLEFT", 2, -10)
  bgHdr:SetText("— 背包中的雕文（轻点选择一键镶嵌）—")

  f.bagGlyphScroll = UI.CreateScrollBox(gRight, rightW - 20, H - 356)
  f.bagGlyphScroll:SetPoint("TOPLEFT", bgHdr, "BOTTOMLEFT", -2, -6)
  f.bagGlyphScroll:SetPoint("BOTTOMRIGHT", gRight, "BOTTOMRIGHT", -10, 68)
  f.bagGlyphPool = {}

  f.bagGlyphEmpty = gRight:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.bagGlyphEmpty, 14, ""); f.bagGlyphEmpty:SetTextColor(0.68, 0.65, 0.58)
  f.bagGlyphEmpty:SetPoint("CENTER", f.bagGlyphScroll, "CENTER", 0, 0)
  f.bagGlyphEmpty:SetText("背包中暂无雕文物品")

  f.btnApplyGlyph = UI.CreateButton(gRight, "镶嵌到此槽", rightW - 24, 46, function()
    local g = tState.selBagGlyph
    if not g or not tState.selSocket then return end
    if UseContainerItem then pcall(UseContainerItem, g.bag, g.slot) end
    if PlaceGlyphInSocket then pcall(PlaceGlyphInSocket, tState.selSocket) end
  end, { fontSize = 15 })
  f.btnApplyGlyph:SetPoint("BOTTOM", gRight, "BOTTOM", 0, 12)

  f:SetScript("OnShow", function()
    if SetCVar then pcall(SetCVar, "previewTalents", "1") end
    if PlayerTalentFrame and PlayerTalentFrame:IsShown() then PlayerTalentFrame:Hide() end
    refreshTalentView()
  end)
  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  tf = f
  return f
end

-- 策略 A 入口：检测到 DragonUI talents 启用时直接走原/巨龙通道，绝不抢接管！
local origToggleTalentFrame = _G.ToggleTalentFrame
function UI.ToggleTalents()
  if UI.YieldIfDuiActive("talents", "DragonUI_TalentFrame") then
    if origToggleTalentFrame then return origToggleTalentFrame() end
    return
  end
  local lvl = UnitLevel and UnitLevel("player") or 80
  local minLvl = SHOW_TALENT_LEVEL or 10
  if lvl < minLvl then
    UI.Toast("需要达到 " .. minLvl .. " 级才能解锁天赋", 1.0, 0.82, 0.1)
    return
  end
  local f = ensureTalentFrame()
  if f:IsShown() then f:Hide() else f:Show() end
end

_G.ToggleTalentFrame = function()
  UI.ToggleTalents()
end

local tevt = CreateFrame("Frame")
tevt:RegisterEvent("CHARACTER_POINTS_CHANGED")
tevt:RegisterEvent("PLAYER_TALENT_UPDATE")
tevt:RegisterEvent("ACTIVE_TALENT_GROUP_CHANGED")
tevt:RegisterEvent("PREVIEW_TALENT_POINTS_CHANGED")
tevt:RegisterEvent("PREVIEW_PET_TALENT_POINTS_CHANGED")
tevt:RegisterEvent("GLYPH_ADDED")
tevt:RegisterEvent("GLYPH_REMOVED")
tevt:RegisterEvent("GLYPH_UPDATED")
tevt:RegisterEvent("BAG_UPDATE")
tevt:SetScript("OnEvent", function()
  if tf and tf:IsShown() then refreshTalentView() end
end)
