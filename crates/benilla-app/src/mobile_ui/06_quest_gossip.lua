-- DRWOW Mobile UI P0 · 06 经典羊皮纸 NPC 对话、任务接交、双栏任务日志与追踪增强
-- 纯原生 3.3.5a API，经典魔兽石铁外框 + 做旧羊皮纸（Parchment）与深棕墨字；兼容 DragonUI。

if ANILLA_P0_QUEST_BOOTED then return end
ANILLA_P0_QUEST_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local INK_R, INK_G, INK_B = 0.17, 0.11, 0.05

--------------------------------------------------------------------------------
-- A. 经典羊皮纸 NPC 对话（AnillaGossipFrame）与任务接交（AnillaQuestFrame）
--------------------------------------------------------------------------------
if UI.ShouldTakeOver("questdialog") then
  -- 1. NPC 对话窗口（48px 大选项卡片，杜绝误点旅店/飞行/任务）
  local gf = nil

  local function hideStockGossip()
    if GossipFrame then
      GossipFrame:SetAlpha(0)
      GossipFrame:ClearAllPoints()
      GossipFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000)
    end
  end

  local function refreshGossip()
    if not gf or not gf:IsShown() then return end
    gf.titleText:SetText(UnitName("npc") or "对话")
    if SetPortraitTexture and gf.portraitBadge then
      pcall(SetPortraitTexture, gf.portraitBadge.icon, "npc")
    end
    gf.greetText:SetText(GetGossipText and GetGossipText() or "")

    local rows = {}
    -- 1) 已接/可交任务（GetGossipActiveQuests: 3.3.5a 每条 4 返回值 title, level, isTrivial, isComplete）
    if GetGossipActiveQuests then
      local a = { GetGossipActiveQuests() }
      local step = (#a % 4 == 0 and #a >= 4) and 4 or 3
      local qIdx = 0
      for i = 1, #a, step do
        qIdx = qIdx + 1
        local title, lvl, _, isComp = a[i], a[i + 1], a[i + 2], a[i + 3]
        local icon = isComp and "Interface\\GossipFrame\\ActiveQuestIcon" or "Interface\\GossipFrame\\IncompleteQuestIcon"
        local prefix = isComp and "[可交] " or "[进行中] "
        local idxCopy = qIdx
        rows[#rows + 1] = {
          priority = isComp and 1 or 3,
          icon = icon,
          text = prefix .. ((lvl and lvl > 0) and ("[" .. lvl .. "] ") or "") .. tostring(title or ""),
          onClick = function() pcall(SelectGossipActiveQuest, idxCopy) end,
        }
      end
    end
    -- 2) 可接任务（GetGossipAvailableQuests: 每条 5 返回值 title, level, isTrivial, isDaily, isRepeatable）
    if GetGossipAvailableQuests then
      local v = { GetGossipAvailableQuests() }
      local step = (#v % 5 == 0 and #v >= 5) and 5 or ((#v % 3 == 0) and 3 or 5)
      local qIdx = 0
      for i = 1, #v, step do
        qIdx = qIdx + 1
        local title, lvl = v[i], v[i + 1]
        local idxCopy = qIdx
        rows[#rows + 1] = {
          priority = 2,
          icon = "Interface\\GossipFrame\\AvailableQuestIcon",
          text = "[可接] " .. ((lvl and lvl > 0) and ("[" .. lvl .. "] ") or "") .. tostring(title or ""),
          onClick = function() pcall(SelectGossipAvailableQuest, idxCopy) end,
        }
      end
    end
    -- 3) 普通服务与对话选项（GetGossipOptions: 成对返回 text, kind）
    if GetGossipOptions then
      local o = { GetGossipOptions() }
      local ICON_MAP = {
        vendor = "Interface\\GossipFrame\\VendorGossipIcon",
        taxi = "Interface\\GossipFrame\\TaxiGossipIcon",
        trainer = "Interface\\GossipFrame\\TrainerGossipIcon",
        banker = "Interface\\GossipFrame\\BankerGossipIcon",
        binder = "Interface\\GossipFrame\\BinderGossipIcon",
        battlemaster = "Interface\\GossipFrame\\BattleMasterGossipIcon",
        healer = "Interface\\GossipFrame\\HealerGossipIcon",
        tabard = "Interface\\GossipFrame\\TabardGossipIcon",
        petition = "Interface\\GossipFrame\\PetitionGossipIcon",
      }
      local oIdx = 0
      for i = 1, #o, 2 do
        oIdx = oIdx + 1
        local text, kind = o[i], o[i + 1]
        local idxCopy = oIdx
        rows[#rows + 1] = {
          priority = 4,
          icon = ICON_MAP[kind] or "Interface\\GossipFrame\\GossipGossipIcon",
          text = tostring(text or ""),
          onClick = function() pcall(SelectGossipOption, idxCopy) end,
        }
      end
    end

    table.sort(rows, function(x, y) return x.priority < y.priority end)

    local sc = gf.optScroll.content
    local rw = (gf.optScroll:GetWidth() or 680) - 14
    for i, r in ipairs(rows) do
      local btn = gf.optPool[i]
      if not btn then
        btn = CreateFrame("Button", nil, sc)
        btn:SetBackdrop(UI.BACKDROP_INSET)
        local ic = btn:CreateTexture(nil, "ARTWORK")
        ic:SetSize(26, 26); ic:SetPoint("LEFT", btn, "LEFT", 12, 0)
        btn.ic = ic
        local fs = btn:CreateFontString(nil, "OVERLAY")
        UI.SetFont(fs, 16, "")
        fs:SetPoint("LEFT", ic, "RIGHT", 10, 0)
        fs:SetPoint("RIGHT", btn, "RIGHT", -12, 0)
        fs:SetJustifyH("LEFT")
        btn.text = fs
        gf.optPool[i] = btn
      end
      btn:ClearAllPoints()
      btn:SetSize(rw, 48)
      btn:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, -(4 + (i - 1) * 54))
      btn:SetBackdropColor(0.82, 0.74, 0.56, 0.96)
      btn:SetBackdropBorderColor(0.48, 0.36, 0.22, 1)
      btn.ic:SetTexture(r.icon)
      btn.text:SetText(r.text)
      btn.text:SetTextColor(INK_R, INK_G, INK_B)
      btn:SetScript("OnClick", r.onClick)
      btn:Show()
    end
    for i = #rows + 1, #gf.optPool do gf.optPool[i]:Hide() end
    gf.optScroll:SetContentHeight(#rows * 54 + 10)
  end

  local function ensureGossipFrame()
    if gf then return gf end
    local W, H = UI.SafeSize(760, 600)
    local f = CreateFrame("Frame", "AnillaGossipFrame", UIParent)
    f:SetSize(W, H)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 6)
    UI.ApplyWindowStyle(f, {
      title = "对话",
      portraitTex = "Interface\\Icons\\INV_Misc_Note_01",
      onClose = function(self)
        self:Hide()
        if CloseGossip then pcall(CloseGossip) end
      end,
    })

    local paper = UI.CreateInsetBox(f, true)
    paper:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    paper:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 66)

    local greet = paper:CreateFontString(nil, "OVERLAY")
    UI.SetFont(greet, 15, "")
    greet:SetPoint("TOPLEFT", paper, "TOPLEFT", 16, -14)
    greet:SetPoint("TOPRIGHT", paper, "TOPRIGHT", -16, -14)
    greet:SetJustifyH("LEFT")
    greet:SetWordWrap(true)
    greet:SetTextColor(INK_R, INK_G, INK_B)
    f.greetText = greet

    f.optScroll = UI.CreateScrollBox(paper, W - 44, H - 270)
    f.optScroll:SetPoint("TOPLEFT", paper, "TOPLEFT", 10, -138)
    f.optScroll:SetPoint("BOTTOMRIGHT", paper, "BOTTOMRIGHT", -10, 10)
    f.optPool = {}

    local bClose = UI.CreateButton(f, "再 见", 180, 44, function()
      f:Hide()
      if CloseGossip then pcall(CloseGossip) end
    end)
    bClose:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -18, 12)

    f:Hide()
    UI.RegisterModal(f, {
      exclusive = true,
      combatClose = false,
      onClose = function(self) self:Hide(); if CloseGossip then pcall(CloseGossip) end end,
    })
    gf = f
    return f
  end

  -- 2. 经典羊皮纸任务接交窗口（AnillaQuestFrame，含奖励对比防误选）
  local qf = nil
  local qState = { mode = "DETAIL", selChoice = nil }

  local function hideStockQuest()
    if QuestFrame then
      QuestFrame:SetAlpha(0)
      QuestFrame:ClearAllPoints()
      QuestFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000)
    end
  end

  local function refreshQuestDialog()
    if not qf or not qf:IsShown() then return end
    qf.titleText:SetText(UnitName("npc") or "任务")
    if SetPortraitTexture and qf.portraitBadge then
      pcall(SetPortraitTexture, qf.portraitBadge.icon, "npc")
    end

    local mode = qState.mode
    local qTitle = GetTitleText and GetTitleText() or ""
    local bodyText = ""
    if mode == "DETAIL" then
      bodyText = (GetQuestText and GetQuestText() or "") .. "\n\n【任务目标】\n" .. (GetObjectiveText and GetObjectiveText() or "")
      qf.btnLeft:SetText("拒 绝")
      qf.btnRight:SetText("接受任务")
      qf.btnRight:Enable()
    elseif mode == "PROGRESS" then
      bodyText = GetProgressText and GetProgressText() or ""
      qf.btnLeft:SetText("返 回")
      qf.btnRight:SetText("继 续")
      if IsQuestCompletable and IsQuestCompletable() then qf.btnRight:Enable() else qf.btnRight:Disable() end
    elseif mode == "COMPLETE" then
      bodyText = GetRewardText and GetRewardText() or ""
      qf.btnLeft:SetText("返 回")
      qf.btnRight:SetText("完成任务")
    end

    qf.qHeader:SetText((mode == "COMPLETE" and "? " or "! ") .. qTitle)
    qf.qBody:SetText(bodyText)

    -- 渲染可选奖励与固定奖励卡片（轻点选中并展开自动装备对比，绝不直接盲交！）
    local numChoices = (mode == "DETAIL" or mode == "COMPLETE") and (GetNumQuestChoices and GetNumQuestChoices() or 0) or 0
    local numFixed = (mode == "DETAIL" or mode == "COMPLETE") and (GetNumQuestRewards and GetNumQuestRewards() or 0) or 0
    local cards = {}
    for i = 1, numChoices do
      local name, tex, cnt, q = GetQuestItemInfo("choice", i)
      cards[#cards + 1] = { rtype = "choice", idx = i, name = name or "", tex = tex, cnt = cnt or 1, q = q or 1 }
    end
    for i = 1, numFixed do
      local name, tex, cnt, q = GetQuestItemInfo("reward", i)
      cards[#cards + 1] = { rtype = "reward", idx = i, name = name or "", tex = tex, cnt = cnt or 1, q = q or 1 }
    end

    local bh = (qf.qBody.GetStringHeight and qf.qBody:GetStringHeight()) or 120
    local y = -(50 + bh + 18)
    local cw = (qf.scroll:GetWidth() or 680) - 24
    local cardW = math.floor((cw - 12) / 2)

    if #cards > 0 then
      qf.rewardHdr:ClearAllPoints()
      qf.rewardHdr:SetPoint("TOPLEFT", qf.scroll.content, "TOPLEFT", 12, y)
      qf.rewardHdr:SetText(numChoices > 1 and "请从以下奖励中选择一件（轻点查看属性与对比）：" or "任务奖励（轻点查看属性）：")
      qf.rewardHdr:Show()
      y = y - 26
    else
      qf.rewardHdr:Hide()
    end

    for i, c in ipairs(cards) do
      local btn = qf.cardPool[i]
      if not btn then
        btn = CreateFrame("Button", nil, qf.scroll.content)
        btn:SetBackdrop(UI.BACKDROP_INSET)
        local sl = UI.CreateItemSlot(btn, 48)
        sl:SetPoint("LEFT", btn, "LEFT", 8, 0); sl:EnableMouse(false)
        btn.slot = sl
        local nm = btn:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nm, 15, "OUTLINE")
        nm:SetPoint("TOPLEFT", sl, "TOPRIGHT", 10, -4)
        nm:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -8, -4)
        nm:SetJustifyH("LEFT")
        btn.nameText = nm
        local sub = btn:CreateFontString(nil, "OVERLAY")
        UI.SetFont(sub, 12, "")
        sub:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 10, 4)
        btn.subText = sub
        btn:SetScript("OnClick", function(self)
          if self._rtype == "choice" then
            qState.selChoice = self._idx
            refreshQuestDialog()
          end
          UI.ShowCompare(qf, function(tt) tt:SetQuestItem(self._rtype, self._idx) end, "RIGHT")
        end)
        qf.cardPool[i] = btn
      end
      local col = (i - 1) % 2
      local row = math.floor((i - 1) / 2)
      btn:ClearAllPoints()
      btn:SetSize(cardW, 64)
      btn:SetPoint("TOPLEFT", qf.scroll.content, "TOPLEFT", 12 + col * (cardW + 12), y - row * 72)
      btn._rtype, btn._idx = c.rtype, c.idx
      btn.slot.icon:SetTexture(c.tex); btn.slot.icon:Show()
      btn.slot.countText:SetText(c.cnt > 1 and tostring(c.cnt) or "")
      local qr, qg, qb = UI.QualityColor(c.q)
      btn.slot:SetBorderColor(c.q >= 2 and qr or 0.55, c.q >= 2 and qg or 0.52, c.q >= 2 and qb or 0.47, 1, 2)
      btn.nameText:SetText(c.name)
      btn.nameText:SetTextColor(c.q >= 2 and qr or INK_R, c.q >= 2 and qg or INK_G, c.q >= 2 and qb or INK_B)
      btn.subText:SetText(c.rtype == "choice" and "可选奖励 · 轻点对比" or "固定奖励")
      btn.subText:SetTextColor(0.32, 0.22, 0.12)
      if c.rtype == "choice" and qState.selChoice == c.idx then
        btn:SetBackdropColor(0.98, 0.90, 0.62, 1)
        btn:SetBackdropBorderColor(1.0, 0.78, 0.05, 1)
      else
        btn:SetBackdropColor(0.80, 0.72, 0.54, 0.96)
        btn:SetBackdropBorderColor(0.48, 0.36, 0.22, 1)
      end
      btn:Show()
    end
    for i = #cards + 1, #qf.cardPool do qf.cardPool[i]:Hide() end
    if #cards > 0 then y = y - math.ceil(#cards / 2) * 72 - 8 end

    -- 经验与金钱摘要
    local xp = GetRewardXP and GetRewardXP() or 0
    local money = GetRewardMoney and GetRewardMoney() or 0
    local sumParts = {}
    if xp > 0 then sumParts[#sumParts + 1] = "经验 " .. xp end
    if money > 0 then sumParts[#sumParts + 1] = UI.FormatMoney(money) end
    qf.summaryText:ClearAllPoints()
    qf.summaryText:SetPoint("TOPLEFT", qf.scroll.content, "TOPLEFT", 12, y)
    qf.summaryText:SetText(#sumParts > 0 and ("固定获得：" .. table.concat(sumParts, "  ·  ")) or "")
    y = y - 34

    if mode == "COMPLETE" then
      if numChoices > 1 and not qState.selChoice then
        qf.btnRight:SetText("请先选一件奖励")
        qf.btnRight:Disable()
      else
        qf.btnRight:SetText("完成任务")
        qf.btnRight:Enable()
      end
    end

    qf.scroll:SetContentHeight(-y + 16)
  end

  local function ensureQuestFrame()
    if qf then return qf end
    local W, H = UI.SafeSize(760, 620)
    local f = CreateFrame("Frame", "AnillaQuestFrame", UIParent)
    f:SetSize(W, H)
    f:SetPoint("CENTER", UIParent, "CENTER", -70, 6)
    UI.ApplyWindowStyle(f, {
      title = "任务",
      portraitTex = "Interface\\Icons\\INV_Misc_Book_09",
      onClose = function(self) self:Hide(); if CloseQuest then pcall(CloseQuest) end end,
    })

    local paper = UI.CreateInsetBox(f, true)
    paper:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    paper:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 68)

    f.scroll = UI.CreateScrollBox(paper, W - 36, H - 146)
    f.scroll:SetPoint("TOPLEFT", paper, "TOPLEFT", 6, -6)
    f.scroll:SetPoint("BOTTOMRIGHT", paper, "BOTTOMRIGHT", -6, 6)

    local sc = f.scroll.content
    f.qHeader = sc:CreateFontString(nil, "OVERLAY")
    UI.SetFont(f.qHeader, 19, "")
    f.qHeader:SetPoint("TOPLEFT", sc, "TOPLEFT", 12, -12)
    f.qHeader:SetPoint("TOPRIGHT", sc, "TOPRIGHT", -12, -12)
    f.qHeader:SetJustifyH("LEFT")
    f.qHeader:SetTextColor(0.22, 0.10, 0.03)

    f.qBody = sc:CreateFontString(nil, "OVERLAY")
    UI.SetFont(f.qBody, 16, "")
    f.qBody:SetPoint("TOPLEFT", sc, "TOPLEFT", 12, -46)
    f.qBody:SetWidth(W - 70)
    f.qBody:SetJustifyH("LEFT")
    f.qBody:SetWordWrap(true)
    f.qBody:SetTextColor(INK_R, INK_G, INK_B)

    f.rewardHdr = sc:CreateFontString(nil, "OVERLAY")
    UI.SetFont(f.rewardHdr, 15, "")
    f.rewardHdr:SetTextColor(0.28, 0.14, 0.04)

    f.summaryText = sc:CreateFontString(nil, "OVERLAY")
    UI.SetFont(f.summaryText, 15, "")
    f.summaryText:SetTextColor(0.24, 0.14, 0.05)

    f.cardPool = {}

    f.btnLeft = UI.CreateButton(f, "返 回", 172, 46, function()
      if qState.mode == "DETAIL" and DeclineQuest then pcall(DeclineQuest) else if CloseQuest then pcall(CloseQuest) end end
      f:Hide()
    end)
    f.btnLeft:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 20, 12)

    f.btnRight = UI.CreateButton(f, "接受任务", 210, 46, function()
      if qState.mode == "DETAIL" and AcceptQuest then
        pcall(AcceptQuest)
      elseif qState.mode == "PROGRESS" and CompleteQuest then
        pcall(CompleteQuest)
      elseif qState.mode == "COMPLETE" and GetQuestReward then
        local nc = GetNumQuestChoices and GetNumQuestChoices() or 0
        local pick = (nc > 1) and qState.selChoice or 1
        if nc > 1 and not pick then return end
        pcall(GetQuestReward, pick)
      end
    end, { fontSize = 16 })
    f.btnRight:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -20, 12)

    f:Hide()
    UI.RegisterModal(f, {
      exclusive = true,
      combatClose = false,
      onClose = function(self) self:Hide(); if CloseQuest then pcall(CloseQuest) end end,
    })
    qf = f
    return f
  end

  local function refreshQuestGreeting()
    if not gf or not gf:IsShown() then return end
    gf.titleText:SetText(UnitName("npc") or "任务")
    if SetPortraitTexture and gf.portraitBadge then
      pcall(SetPortraitTexture, gf.portraitBadge.icon, "npc")
    end
    gf.greetText:SetText(GetGreetingText and GetGreetingText() or "")
    local rows = {}
    local nAct = GetNumActiveQuests and GetNumActiveQuests() or 0
    for i = 1, nAct do
      local title, isComp = GetActiveTitle(i)
      local idxCopy = i
      rows[#rows + 1] = {
        priority = isComp and 1 or 3,
        icon = isComp and "Interface\\GossipFrame\\ActiveQuestIcon" or "Interface\\GossipFrame\\IncompleteQuestIcon",
        text = (isComp and "[可交] " or "[进行中] ") .. tostring(title or ""),
        onClick = function() pcall(SelectActiveQuest, idxCopy) end,
      }
    end
    local nAvail = GetNumAvailableQuests and GetNumAvailableQuests() or 0
    for i = 1, nAvail do
      local title = GetAvailableTitle(i)
      local idxCopy = i
      rows[#rows + 1] = {
        priority = 2,
        icon = "Interface\\GossipFrame\\AvailableQuestIcon",
        text = "[可接] " .. tostring(title or ""),
        onClick = function() pcall(SelectAvailableQuest, idxCopy) end,
      }
    end
    table.sort(rows, function(x, y) return x.priority < y.priority end)
    local sc = gf.optScroll.content
    local rw = (gf.optScroll:GetWidth() or 680) - 14
    for i, r in ipairs(rows) do
      local btn = gf.optPool[i]
      if not btn then
        btn = CreateFrame("Button", nil, sc)
        btn:SetBackdrop(UI.BACKDROP_INSET)
        local ic = btn:CreateTexture(nil, "ARTWORK")
        ic:SetSize(26, 26); ic:SetPoint("LEFT", btn, "LEFT", 12, 0)
        btn.ic = ic
        local fs = btn:CreateFontString(nil, "OVERLAY")
        UI.SetFont(fs, 16, "")
        fs:SetPoint("LEFT", ic, "RIGHT", 10, 0)
        fs:SetPoint("RIGHT", btn, "RIGHT", -12, 0)
        fs:SetJustifyH("LEFT")
        btn.text = fs
        gf.optPool[i] = btn
      end
      btn:ClearAllPoints()
      btn:SetSize(rw, 48)
      btn:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, -(4 + (i - 1) * 54))
      btn:SetBackdropColor(0.82, 0.74, 0.56, 0.96)
      btn:SetBackdropBorderColor(0.48, 0.36, 0.22, 1)
      btn.ic:SetTexture(r.icon)
      btn.text:SetText(r.text)
      btn.text:SetTextColor(INK_R, INK_G, INK_B)
      btn:SetScript("OnClick", r.onClick)
      btn:Show()
    end
    for i = #rows + 1, #gf.optPool do gf.optPool[i]:Hide() end
    gf.optScroll:SetContentHeight(#rows * 54 + 10)
  end

  local qevt = CreateFrame("Frame")
  qevt:RegisterEvent("GOSSIP_SHOW")
  qevt:RegisterEvent("GOSSIP_CLOSED")
  qevt:RegisterEvent("QUEST_GREETING")
  qevt:RegisterEvent("QUEST_DETAIL")
  qevt:RegisterEvent("QUEST_PROGRESS")
  qevt:RegisterEvent("QUEST_COMPLETE")
  qevt:RegisterEvent("QUEST_FINISHED")
  qevt:SetScript("OnEvent", function(_, event)
    if event == "GOSSIP_SHOW" then
      hideStockGossip()
      ensureGossipFrame():Show()
      refreshGossip()
    elseif event == "GOSSIP_CLOSED" then
      if gf then gf:Hide() end
    elseif event == "QUEST_GREETING" then
      hideStockQuest()
      ensureGossipFrame():Show()
      refreshQuestGreeting()
    elseif event == "QUEST_DETAIL" then
      hideStockQuest()
      if gf then gf:Hide() end
      qState.mode = "DETAIL"; qState.selChoice = nil
      ensureQuestFrame():Show()
      refreshQuestDialog()
    elseif event == "QUEST_PROGRESS" then
      hideStockQuest()
      if gf then gf:Hide() end
      qState.mode = "PROGRESS"; qState.selChoice = nil
      ensureQuestFrame():Show()
      refreshQuestDialog()
    elseif event == "QUEST_COMPLETE" then
      hideStockQuest()
      if gf then gf:Hide() end
      qState.mode = "COMPLETE"; qState.selChoice = nil
      ensureQuestFrame():Show()
      refreshQuestDialog()
    elseif event == "QUEST_FINISHED" then
      if qf then qf:Hide() end
      if gf then gf:Hide() end
    end
  end)
end

--------------------------------------------------------------------------------
-- B. 双栏任务日志（AnillaQuestLogFrame，手机精简版 DragonUI 零冲突）
--------------------------------------------------------------------------------
local qlf = nil
local qlQuery = ""

local function refreshQuestLog()
  if not qlf or not qlf:IsShown() then return end
  local numEntries, numQuests = GetNumQuestLogEntries and GetNumQuestLogEntries() or 0, 0
  if GetNumQuestLogEntries then numEntries, numQuests = GetNumQuestLogEntries() end
  qlf.titleText:SetText("任务日志 (" .. tostring(numQuests or 0) .. " / 25)")

  local selIdx = GetQuestLogSelection and GetQuestLogSelection() or 0
  local firstQuest = nil
  local rows = {}
  local qlow = string.lower(qlQuery or "")
  for i = 1, numEntries do
    local title, level, qTag, _, isHdr, isCol, isComp = GetQuestLogTitle(i)
    if title then
      if not isHdr and not firstQuest then firstQuest = i end
      if isHdr or qlow == "" or string.find(string.lower(title), qlow, 1, true) then
        rows[#rows + 1] = { idx = i, title = title, level = level, tag = qTag, isHdr = isHdr, isCol = isCol, isComp = isComp }
      end
    end
  end
  if (selIdx == 0 or selIdx > numEntries) and firstQuest and SelectQuestLogEntry then
    SelectQuestLogEntry(firstQuest)
    selIdx = firstQuest
  end

  local sc = qlf.listScroll.content
  local rw = (qlf.listScroll:GetWidth() or 388) - 12
  local y = -4
  for i, r in ipairs(rows) do
    local btn = qlf.listPool[i]
    if not btn then
      btn = CreateFrame("Button", nil, sc)
      btn:SetBackdrop(UI.BACKDROP_INSET)
      local nm = btn:CreateFontString(nil, "OVERLAY")
      nm:SetPoint("LEFT", btn, "LEFT", 10, 0)
      nm:SetJustifyH("LEFT")
      btn.nameText = nm
      local wBtn = CreateFrame("Button", nil, btn)
      wBtn:SetSize(42, 42)
      wBtn:SetPoint("RIGHT", btn, "RIGHT", -4, 0)
      wBtn:SetBackdrop(UI.BACKDROP_INSET)
      local wf = wBtn:CreateFontString(nil, "OVERLAY")
      UI.SetFont(wf, 14, "OUTLINE")
      wf:SetPoint("CENTER", wBtn, "CENTER", 0, 0)
      wBtn.txt = wf
      btn.watchBtn = wBtn
      qlf.listPool[i] = btn
    end
    local h = r.isHdr and 36 or 50
    btn:ClearAllPoints()
    btn:SetSize(rw, h)
    btn:SetPoint("TOPLEFT", sc, "TOPLEFT", 2, y)
    y = y - (h + 4)

    if r.isHdr then
      btn:SetBackdropColor(0.22, 0.17, 0.12, 0.94)
      btn:SetBackdropBorderColor(0.48, 0.42, 0.34, 1)
      UI.SetFont(btn.nameText, 15, "OUTLINE")
      btn.nameText:SetTextColor(1, 0.82, 0)
      btn.nameText:SetWidth(rw - 20)
      btn.nameText:SetText((r.isCol and "▶ " or "▼ ") .. r.title)
      btn.watchBtn:Hide()
      btn:SetScript("OnClick", function()
        if r.isCol then pcall(ExpandQuestHeader, r.idx) else pcall(CollapseQuestHeader, r.idx) end
        refreshQuestLog()
      end)
    else
      local active = (selIdx == r.idx)
      btn:SetBackdropColor(active and 0.28 or 0.11, active and 0.22 or 0.10, active and 0.13 or 0.09, 0.95)
      btn:SetBackdropBorderColor(active and 1.0 or 0.36, active and 0.84 or 0.33, active and 0.12 or 0.29, 1)
      UI.SetFont(btn.nameText, 14, active and "OUTLINE" or "")
      local dc = GetQuestDifficultyColor and GetQuestDifficultyColor(r.level or 80)
      btn.nameText:SetTextColor(dc and dc.r or 1, dc and dc.g or 0.85, dc and dc.b or 0.2)
      btn.nameText:SetWidth(rw - 60)
      local doneTag = (r.isComp == 1) and " |cff33ff33[完成]|r" or (r.tag and (" |cffaaa090(" .. r.tag .. ")|r") or "")
      btn.nameText:SetText("[" .. tostring(r.level or "") .. "] " .. r.title .. doneTag)
      local watched = IsQuestWatched and IsQuestWatched(r.idx)
      btn.watchBtn:Show()
      btn.watchBtn:SetBackdropColor(watched and 0.30 or 0.08, watched and 0.24 or 0.08, 0.07, 0.95)
      btn.watchBtn.txt:SetText(watched and "✓" or "")
      btn.watchBtn.txt:SetTextColor(1, 0.85, 0.1)
      btn.watchBtn:SetScript("OnClick", function()
        if IsQuestWatched and IsQuestWatched(r.idx) then
          if RemoveQuestWatch then pcall(RemoveQuestWatch, r.idx) end
        else
          if AddQuestWatch then pcall(AddQuestWatch, r.idx) end
        end
        if WatchFrame_Update then pcall(WatchFrame_Update) end
        refreshQuestLog()
      end)
      btn:SetScript("OnClick", function()
        if SelectQuestLogEntry then SelectQuestLogEntry(r.idx) end
        refreshQuestLog()
      end)
    end
    btn:Show()
  end
  for i = #rows + 1, #qlf.listPool do qlf.listPool[i]:Hide() end
  qlf.listScroll:SetContentHeight(-y + 10)

  -- 右侧羊皮纸详情
  if selIdx > 0 then
    local qTitle, qLevel, qTag = GetQuestLogTitle(selIdx)
    local desc, objs = GetQuestLogQuestText and GetQuestLogQuestText() or "", ""
    local lines = {}
    local nlb = GetNumQuestLeaderBoards and GetNumQuestLeaderBoards(selIdx) or 0
    for j = 1, nlb do
      local txt, _, finished = GetQuestLogLeaderBoard(j, selIdx)
      if txt then
        lines[#lines + 1] = (finished and "✔ " or "• ") .. txt
      end
    end
    local objBlock = (#lines > 0) and table.concat(lines, "\n") or (objs or "")
    qlf.detTitle:SetText("[" .. tostring(qLevel or "") .. (qTag and (" " .. qTag) or "") .. "] " .. tostring(qTitle or ""))
    local xp = GetQuestLogRewardXP and GetQuestLogRewardXP() or 0
    local money = GetQuestLogRewardMoney and GetQuestLogRewardMoney() or 0
    local rewStr = ""
    if xp > 0 or money > 0 then
      rewStr = "\n\n【任务报酬】  " .. (xp > 0 and ("经验 " .. xp .. "   ") or "") .. (money > 0 and UI.FormatMoney(money) or "")
    end
    qlf.detBody:SetText("【任务目标】\n" .. objBlock .. "\n\n【任务描述】\n" .. (desc or "") .. rewStr)
    local bh = (qlf.detBody.GetStringHeight and qlf.detBody:GetStringHeight()) or 260
    qlf.detScroll:SetContentHeight(bh + 90)

    local watched = IsQuestWatched and IsQuestWatched(selIdx)
    qlf.btnWatch:SetText(watched and "取消追踪" or "追踪任务")
    qlf.btnWatch:Enable()
    if GetQuestLogPushable and GetQuestLogPushable() and ((GetNumPartyMembers and GetNumPartyMembers() > 0) or (GetNumRaidMembers and GetNumRaidMembers() > 0)) then
      qlf.btnShare:Enable()
    else
      qlf.btnShare:Disable()
    end
    qlf.btnMap:Enable()
    qlf.btnAbandon:Enable()
  else
    qlf.detTitle:SetText("暂无任务")
    qlf.detBody:SetText("当前任务日志为空。")
    qlf.btnWatch:Disable(); qlf.btnShare:Disable(); qlf.btnMap:Disable(); qlf.btnAbandon:Disable()
  end
end

local function ensureQuestLogFrame()
  if qlf then return qlf end
  local W, H = UI.SafeSize(1120, 672)
  local f = CreateFrame("Frame", "AnillaQuestLogFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 4)
  UI.ApplyWindowStyle(f, {
    title = "任务日志",
    portraitTex = "Interface\\Icons\\INV_Misc_Book_09",
    onClose = function(self) self:Hide() end,
  })

  local search = CreateFrame("EditBox", "AnillaQuestLogSearchBox", f.header)
  search:SetSize(210, 34)
  search:SetPoint("LEFT", f.header, "LEFT", 250, 0)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.95)
  search:SetTextInsets(10, 10, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetScript("OnTextChanged", function(self) qlQuery = self:GetText() or ""; refreshQuestLog() end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  local leftW = 416
  local leftBox = UI.CreateInsetBox(f, false)
  leftBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
  leftBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  leftBox:SetWidth(leftW)
  f.listScroll = UI.CreateScrollBox(leftBox, leftW - 10, H - 92)
  f.listScroll:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 5, -5)
  f.listScroll:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -5, 5)
  f.listPool = {}

  local rightBox = UI.CreateInsetBox(f, true)
  rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
  rightBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 66)
  local rw = W - leftW - 34
  f.detScroll = UI.CreateScrollBox(rightBox, rw - 14, H - 148)
  f.detScroll:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 7, -7)
  f.detScroll:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -7, 7)

  local dsc = f.detScroll.content
  f.detTitle = dsc:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detTitle, 19, "")
  f.detTitle:SetPoint("TOPLEFT", dsc, "TOPLEFT", 12, -10)
  f.detTitle:SetWidth(rw - 46)
  f.detTitle:SetJustifyH("LEFT")
  f.detTitle:SetTextColor(0.22, 0.10, 0.03)

  f.detBody = dsc:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detBody, 15, "")
  f.detBody:SetPoint("TOPLEFT", dsc, "TOPLEFT", 12, -44)
  f.detBody:SetWidth(rw - 46)
  f.detBody:SetJustifyH("LEFT")
  f.detBody:SetWordWrap(true)
  f.detBody:SetTextColor(INK_R, INK_G, INK_B)

  -- 右下 4 颗经典暗红大按钮
  f.btnWatch = UI.CreateButton(f, "追踪任务", 126, 42, function()
    local s = GetQuestLogSelection and GetQuestLogSelection() or 0
    if s > 0 then
      if IsQuestWatched and IsQuestWatched(s) then pcall(RemoveQuestWatch, s) else pcall(AddQuestWatch, s) end
      if WatchFrame_Update then pcall(WatchFrame_Update) end
      refreshQuestLog()
    end
  end, { fontSize = 14 })
  f.btnWatch:SetPoint("BOTTOMLEFT", leftBox, "BOTTOMRIGHT", 12, 2)

  f.btnShare = UI.CreateButton(f, "分享任务", 126, 42, function()
    if QuestLogPushQuest then pcall(QuestLogPushQuest); UI.Toast("已向队友分享该任务", 0.35, 1.0, 0.35) end
  end, { fontSize = 14 })
  f.btnShare:SetPoint("LEFT", f.btnWatch, "RIGHT", 10, 0)

  f.btnMap = UI.CreateButton(f, "地图查看", 126, 42, function()
    f:Hide()
    if ToggleWorldMap then pcall(ToggleWorldMap) end
  end, { fontSize = 14 })
  f.btnMap:SetPoint("LEFT", f.btnShare, "RIGHT", 10, 0)

  f.btnAbandon = UI.CreateButton(f, "放弃任务", 126, 42, function()
    if SetAbandonQuest then pcall(SetAbandonQuest) end
    if StaticPopup_Show and GetAbandonQuestName then
      StaticPopup_Show("ABANDON_QUEST", GetAbandonQuestName())
    end
  end, { fontSize = 14, danger = true })
  f.btnAbandon:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 16)

  f:SetScript("OnShow", function()
    if QuestLogFrame and QuestLogFrame:IsShown() then QuestLogFrame:Hide() end
    refreshQuestLog()
  end)
  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  qlf = f
  return f
end

function UI.ToggleQuestLog()
  local f = ensureQuestLogFrame()
  if f:IsShown() then f:Hide() else f:Show() end
end

_G.ToggleQuestLog = function() UI.ToggleQuestLog() end

local qlevt = CreateFrame("Frame")
qlevt:RegisterEvent("QUEST_LOG_UPDATE")
qlevt:RegisterEvent("QUEST_WATCH_UPDATE")
qlevt:SetScript("OnEvent", function()
  if qlf and qlf:IsShown() then refreshQuestLog() end
end)

--------------------------------------------------------------------------------
-- C. 任务追踪栏（WatchFrame）触控增强（双轨兼容 DragonUI objectivetracker）
--------------------------------------------------------------------------------
local function enlargeWatchItems()
  if InCombatLockdown and InCombatLockdown() then return end
  for i = 1, 12 do
    local item = _G["WatchFrameItem" .. i]
    if item and item:IsShown() and item.SetSize then
      item:SetSize(40, 40)
    end
  end
end

if WatchFrame and not UI.IsDuiActive("objectivetracker") then
  if WatchFrameCollapseExpandButton then
    WatchFrameCollapseExpandButton:SetSize(34, 34)
  end
  if hooksecurefunc and WatchFrame_Update then
    pcall(hooksecurefunc, "WatchFrame_Update", enlargeWatchItems)
  end
end
