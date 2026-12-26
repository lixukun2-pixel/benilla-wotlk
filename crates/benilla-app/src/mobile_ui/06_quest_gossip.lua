-- DRWOW Mobile UI P0 · 06 经典羊皮纸 NPC 对话、任务接交、双栏任务日志与追踪增强
-- 纯原生 3.3.5a API，经典魔兽石铁外框 + 做旧羊皮纸（Parchment）与深棕墨字；兼容 DragonUI。

if ANILLA_P0_QUEST_BOOTED then return end
ANILLA_P0_QUEST_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local INK_R, INK_G, INK_B = 0.16, 0.09, 0.03

-- 通用辅助：从物品链接解析简洁副标题（部位 · 护甲/武器子类 · 装等），用于奖励大卡片
local function buildRewardSubLabel(link, fallback)
  if link and GetItemInfo then
    local _, _, _, ilvl, _, itemType, itemSubType, _, equipLoc = GetItemInfo(link)
    if equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG" then
      local locName = _G[equipLoc] or itemSubType or itemType or ""
      local parts = {}
      if locName ~= "" then parts[#parts + 1] = locName end
      if itemSubType and itemSubType ~= "" and itemSubType ~= locName then
        parts[#parts + 1] = itemSubType
      end
      if ilvl and ilvl > 1 then
        parts[#parts + 1] = "装等 " .. tostring(ilvl)
      end
      if #parts > 0 then
        return table.concat(parts, " · ")
      end
    end
  end
  return fallback
end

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

  local function renderGossipView(titleStr, greetStr, rows)
    if not gf or not gf:IsShown() then return end
    gf.titleText:SetText(titleStr or "对话")
    if gf.portraitBadge then
      local hasNpcUnit = UnitExists and UnitExists("npc")
      if hasNpcUnit and SetPortraitTexture then
        pcall(SetPortraitTexture, gf.portraitBadge.icon, "npc")
      else
        local fallbackIcon = (titleStr and string.find(titleStr, "炉石", 1, true))
          and "Interface\\Icons\\INV_Misc_Rune_01"
          or "Interface\\Icons\\INV_Misc_Note_01"
        if SetPortraitToTexture then
          pcall(SetPortraitToTexture, gf.portraitBadge.icon, fallbackIcon)
        else
          gf.portraitBadge.icon:SetTexture(fallbackIcon)
        end
      end
    end

    -- 按问候语真实高度动态贴合选项区顶部（如仅一行「你好，Lii。」不再浪费大片空白）
    local paperW = (gf.paper and gf.paper.GetWidth and gf.paper:GetWidth()) or 736
    if paperW < 200 then paperW = 736 end
    local gtxt = greetStr or ""
    gf.greetText:SetWidth(paperW - 32)
    gf.greetText:SetText(gtxt)
    local topY = -12
    if gtxt ~= "" then
      gf.greetText:Show()
      local gh = (gf.greetText.GetStringHeight and gf.greetText:GetStringHeight()) or 0
      if gh < 14 then
        local nlCount = 1
        for _ in string.gmatch(gtxt, "\n") do nlCount = nlCount + 1 end
        local estLines = math.max(nlCount, math.ceil(#gtxt / 60))
        gh = estLines * 20
      end
      gh = math.min(156, math.max(20, gh))
      topY = -(14 + gh + 12)
    else
      gf.greetText:Hide()
    end

    gf.optScroll:ClearAllPoints()
    gf.optScroll:SetPoint("TOPLEFT", gf.paper, "TOPLEFT", 10, topY)
    gf.optScroll:SetPoint("BOTTOMRIGHT", gf.paper, "BOTTOMRIGHT", -10, 10)
    -- 每次打开或切入子菜单时立即复位滚动位置至顶部，避免残留上次滚动偏移导致子菜单选项藏在上方看不见
    gf.optScroll:SetVerticalScroll(0)

    local sc = gf.optScroll.content
    local rw = math.max(260, (gf.optScroll:GetWidth() or (paperW - 20)) - 14)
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
      btn:SetBackdropColor(0.96, 0.88, 0.68, 0.68)
      btn:SetBackdropBorderColor(0.59, 0.44, 0.23, 0.92)
      btn.ic:SetTexture(r.icon)
      btn.text:SetText(r.text)
      btn.text:SetTextColor(INK_R, INK_G, INK_B)
      btn:SetScript("OnClick", r.onClick)
      btn:Show()
    end
    for i = #rows + 1, #gf.optPool do gf.optPool[i]:Hide() end
    gf.optScroll:SetContentHeight(#rows * 54 + 10)
    gf.optScroll:SetVerticalScroll(0)
  end

  local function refreshGossip()
    if not gf or not gf:IsShown() then return end
    local rows = {}
    -- 严格遵循 3.3.5a 原版 GossipFrame_Update 顺序与服务端下发原序（绝不做不稳定排序打乱炉石/NPC 菜单）
    -- 1) 可接任务（GetGossipAvailableQuests: 每条 5 返回值 title, level, isTrivial, isDaily, isRepeatable）
    if GetGossipAvailableQuests then
      local v = { GetGossipAvailableQuests() }
      local step = (#v % 5 == 0 and #v >= 5) and 5 or ((#v % 3 == 0) and 3 or 5)
      local qIdx = 0
      for i = 1, #v, step do
        qIdx = qIdx + 1
        local title, lvl = v[i], v[i + 1]
        local idxCopy = qIdx
        rows[#rows + 1] = {
          icon = "Interface\\GossipFrame\\AvailableQuestIcon",
          text = "[可接] " .. ((lvl and lvl > 0) and ("[" .. lvl .. "] ") or "") .. tostring(title or ""),
          onClick = function() pcall(SelectGossipAvailableQuest, idxCopy) end,
        }
      end
    end
    -- 2) 已接/可交任务（GetGossipActiveQuests: 3.3.5a 每条 4 返回值 title, level, isTrivial, isComplete）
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
          icon = icon,
          text = prefix .. ((lvl and lvl > 0) and ("[" .. lvl .. "] ") or "") .. tostring(title or ""),
          onClick = function() pcall(SelectGossipActiveQuest, idxCopy) end,
        }
      end
    end
    -- 3) 普通服务与对话选项（GetGossipOptions: 成对返回 text, kind，100% 保持服务端原始顺序）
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
          icon = ICON_MAP[kind] or "Interface\\GossipFrame\\GossipGossipIcon",
          text = tostring(text or ""),
          onClick = function() pcall(SelectGossipOption, idxCopy) end,
        }
      end
    end

    renderGossipView(UnitName("npc") or "对话", GetGossipText and GetGossipText() or "", rows)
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
    f.paper = paper

    local greet = paper:CreateFontString(nil, "OVERLAY")
    UI.SetFont(greet, 15, "")
    greet:SetPoint("TOPLEFT", paper, "TOPLEFT", 16, -14)
    greet:SetPoint("TOPRIGHT", paper, "TOPRIGHT", -16, -14)
    greet:SetJustifyH("LEFT")
    greet:SetWordWrap(true)
    greet:SetTextColor(INK_R, INK_G, INK_B)
    f.greetText = greet

    f.optScroll = UI.CreateScrollBox(paper, W - 44, H - 190)
    f.optScroll:SetPoint("TOPLEFT", paper, "TOPLEFT", 10, -56)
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

  -- 2. 经典做旧羊皮纸任务接交窗口（AnillaQuestFrame，含奖励自动补刷与对比防误选）
  local qf = nil
  local qState = { mode = "DETAIL", selChoice = nil, retryLeft = 0, retryAccum = 0 }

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

    local cw = math.max(360, (qf.scroll:GetWidth() or 680) - 24)
    qf.qBody:SetWidth(cw - 8)
    qf.qHeader:SetText((mode == "COMPLETE" and "? " or "! ") .. qTitle)
    qf.qBody:SetText(bodyText)

    -- 渲染可选奖励与固定奖励卡片（物品缓存未落地时自动启动补刷并在 QUEST_ITEM_UPDATE 秒出，轻点展开自动装备对比）
    local numChoices = (mode == "DETAIL" or mode == "COMPLETE") and (GetNumQuestChoices and GetNumQuestChoices() or 0) or 0
    local numFixed = (mode == "DETAIL" or mode == "COMPLETE") and (GetNumQuestRewards and GetNumQuestRewards() or 0) or 0
    local cards = {}
    local anyPending = false
    for i = 1, numChoices do
      local name, tex, cnt, q = GetQuestItemInfo("choice", i)
      local link = GetQuestItemLink and GetQuestItemLink("choice", i) or nil
      if (not name or name == "") or (not tex or tex == "") then
        anyPending = true
      end
      cards[#cards + 1] = {
        rtype = "choice", idx = i,
        name = (name and name ~= "") and name or "读取奖励中...",
        tex = (tex and tex ~= "") and tex or "Interface\\Icons\\INV_Misc_QuestionMark",
        cnt = cnt or 1, q = q or 1, link = link,
      }
    end
    for i = 1, numFixed do
      local name, tex, cnt, q = GetQuestItemInfo("reward", i)
      local link = GetQuestItemLink and GetQuestItemLink("reward", i) or nil
      if (not name or name == "") or (not tex or tex == "") then
        anyPending = true
      end
      cards[#cards + 1] = {
        rtype = "reward", idx = i,
        name = (name and name ~= "") and name or "读取奖励中...",
        tex = (tex and tex ~= "") and tex or "Interface\\Icons\\INV_Misc_QuestionMark",
        cnt = cnt or 1, q = q or 1, link = link,
      }
    end

    if anyPending and qState.retryLeft > 0 then
      qState.retryAccum = 0
      if qf.retryTicker then qf.retryTicker:Show() end
    else
      if qf.retryTicker then qf.retryTicker:Hide() end
    end

    local bh = (qf.qBody.GetStringHeight and qf.qBody:GetStringHeight()) or 0
    if bh < 32 then bh = math.max(48, math.ceil((#bodyText / 38)) * 22) end
    local y = -(50 + bh + 18)
    local cardW = math.floor((cw - 12) / 2)

    if #cards > 0 then
      qf.rewardHdr:ClearAllPoints()
      qf.rewardHdr:SetPoint("TOPLEFT", qf.scroll.content, "TOPLEFT", 12, y)
      qf.rewardHdr:SetText(numChoices > 1 and "请从以下奖励中选择一件（轻点查看属性与对比）：" or "任务奖励（轻点查看属性与对比）：")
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
        sub:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -8, 4)
        sub:SetJustifyH("LEFT")
        btn.subText = sub
        btn:SetScript("OnClick", function(self)
          if self._rtype == "choice" then
            qState.selChoice = self._idx
            refreshQuestDialog()
          end
          local itemLink = (GetQuestItemLink and GetQuestItemLink(self._rtype, self._idx)) or self._link
          UI.ShowCompare(qf, function(tt) tt:SetQuestItem(self._rtype, self._idx) end, "RIGHT", {
            link = itemLink,
            compareOnly = false,
          })
        end)
        qf.cardPool[i] = btn
      end
      local col = (i - 1) % 2
      local row = math.floor((i - 1) / 2)
      btn:ClearAllPoints()
      btn:SetSize(cardW, 64)
      btn:SetPoint("TOPLEFT", qf.scroll.content, "TOPLEFT", 12 + col * (cardW + 12), y - row * 72)
      btn._rtype, btn._idx, btn._link = c.rtype, c.idx, c.link
      btn.slot.icon:SetTexture(c.tex); btn.slot.icon:Show()
      btn.slot.countText:SetText(c.cnt > 1 and tostring(c.cnt) or "")
      local qr, qg, qb = UI.QualityColor(c.q)
      btn.slot:SetBorderColor(c.q >= 2 and qr or 0.55, c.q >= 2 and qg or 0.52, c.q >= 2 and qb or 0.47, 1, 2)
      btn.nameText:SetText(c.name)
      btn.nameText:SetTextColor(c.q >= 2 and qr or INK_R, c.q >= 2 and qg or INK_G, c.q >= 2 and qb or INK_B)
      btn.subText:SetText(buildRewardSubLabel(c.link, c.rtype == "choice" and "可选奖励 · 轻点对比" or "固定奖励 · 轻点对比"))
      btn.subText:SetTextColor(0.28, 0.17, 0.08)
      if c.rtype == "choice" and qState.selChoice == c.idx then
        btn:SetBackdropColor(0.99, 0.92, 0.66, 0.92)
        btn:SetBackdropBorderColor(0.91, 0.68, 0.10, 1)
      else
        btn:SetBackdropColor(0.96, 0.87, 0.67, 0.74)
        btn:SetBackdropBorderColor(0.58, 0.43, 0.22, 0.95)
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

    qf.scroll:SetContentHeight(-y + 18)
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

    -- 奖励模板异步回包兜底补刷（收到完整信息或重试完毕自动停止，平时零开销）
    local rt = CreateFrame("Frame", nil, f)
    rt:Hide()
    rt:SetScript("OnUpdate", function(self, dt)
      if not f:IsShown() or qState.retryLeft <= 0 then
        self:Hide()
        return
      end
      qState.retryAccum = qState.retryAccum + dt
      if qState.retryAccum >= 0.15 then
        qState.retryAccum = 0
        qState.retryLeft = qState.retryLeft - 1
        refreshQuestDialog()
      end
    end)
    f.retryTicker = rt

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

    f:SetScript("OnHide", function()
      qState.retryLeft = 0
      if f.retryTicker then f.retryTicker:Hide() end
    end)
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
    local rows = {}
    -- 严格遵循 3.3.5a 原版 QuestFrameGreetingPanel 顺序：已接任务（原序） -> 可接任务（原序）
    local nAct = GetNumActiveQuests and GetNumActiveQuests() or 0
    for i = 1, nAct do
      local title, isComp = GetActiveTitle(i)
      local idxCopy = i
      rows[#rows + 1] = {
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
        icon = "Interface\\GossipFrame\\AvailableQuestIcon",
        text = "[可接] " .. tostring(title or ""),
        onClick = function() pcall(SelectAvailableQuest, idxCopy) end,
      }
    end
    renderGossipView(UnitName("npc") or "任务", GetGreetingText and GetGreetingText() or "", rows)
  end

  local qevt = CreateFrame("Frame")
  qevt:RegisterEvent("GOSSIP_SHOW")
  qevt:RegisterEvent("GOSSIP_CLOSED")
  qevt:RegisterEvent("QUEST_GREETING")
  qevt:RegisterEvent("QUEST_DETAIL")
  qevt:RegisterEvent("QUEST_PROGRESS")
  qevt:RegisterEvent("QUEST_COMPLETE")
  qevt:RegisterEvent("QUEST_FINISHED")
  qevt:RegisterEvent("QUEST_ITEM_UPDATE")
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
      qState.mode = "DETAIL"; qState.selChoice = nil; qState.retryLeft = 6; qState.retryAccum = 0
      local f = ensureQuestFrame()
      f:Show()
      if f.scroll then f.scroll:SetVerticalScroll(0) end
      refreshQuestDialog()
    elseif event == "QUEST_PROGRESS" then
      hideStockQuest()
      if gf then gf:Hide() end
      qState.mode = "PROGRESS"; qState.selChoice = nil; qState.retryLeft = 4; qState.retryAccum = 0
      local f = ensureQuestFrame()
      f:Show()
      if f.scroll then f.scroll:SetVerticalScroll(0) end
      refreshQuestDialog()
    elseif event == "QUEST_COMPLETE" then
      hideStockQuest()
      if gf then gf:Hide() end
      qState.mode = "COMPLETE"; qState.selChoice = nil; qState.retryLeft = 6; qState.retryAccum = 0
      local f = ensureQuestFrame()
      f:Show()
      if f.scroll then f.scroll:SetVerticalScroll(0) end
      refreshQuestDialog()
    elseif event == "QUEST_ITEM_UPDATE" then
      if qf and qf:IsShown() then
        refreshQuestDialog()
      end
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
local qlSelRewardKey = nil
local qlRetryLeft = 0
local qlRetryAccum = 0

local function clearQuestLogSearchFocus()
  if qlf and qlf.searchBox and qlf.searchBox.ClearFocus then
    if not qlf.searchBox.HasFocus or qlf.searchBox:HasFocus() then
      qlf.searchBox:ClearFocus()
    end
  end
end

-- 创建清晰的 22×22 金属描边追踪复选框（暴雪原版 UI-CheckBox-Check 对钩，彻底消除字体缺字方框）
local function createWatchCheckbox(parent)
  local hit = CreateFrame("Button", nil, parent)
  hit:SetSize(44, 44)
  local box = CreateFrame("Frame", nil, hit)
  box:SetSize(22, 22)
  box:SetPoint("CENTER", hit, "CENTER", 0, 0)
  local bg = box:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(box)
  bg:SetTexture("Interface\\Buttons\\WHITE8X8")
  bg:SetVertexColor(0.05, 0.045, 0.04, 0.96)
  local function makeEdge()
    local e = box:CreateTexture(nil, "BORDER")
    e:SetTexture("Interface\\Buttons\\WHITE8X8")
    return e
  end
  local eT, eB, eL, eR = makeEdge(), makeEdge(), makeEdge(), makeEdge()
  eT:SetPoint("TOPLEFT", box, "TOPLEFT", 0, 0); eT:SetPoint("TOPRIGHT", box, "TOPRIGHT", 0, 0); eT:SetHeight(2)
  eB:SetPoint("BOTTOMLEFT", box, "BOTTOMLEFT", 0, 0); eB:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", 0, 0); eB:SetHeight(2)
  eL:SetPoint("TOPLEFT", box, "TOPLEFT", 0, 0); eL:SetPoint("BOTTOMLEFT", box, "BOTTOMLEFT", 0, 0); eL:SetWidth(2)
  eR:SetPoint("TOPRIGHT", box, "TOPRIGHT", 0, 0); eR:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", 0, 0); eR:SetWidth(2)
  local edges = { eT, eB, eL, eR }
  local mark = box:CreateTexture(nil, "OVERLAY")
  mark:SetSize(26, 26)
  mark:SetPoint("CENTER", box, "CENTER", 1, 1)
  mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
  mark:Hide()
  function hit:SetCheckedState(checked)
    if checked then
      mark:Show()
      for _, e in ipairs(edges) do e:SetVertexColor(0.95, 0.80, 0.28, 1) end
    else
      mark:Hide()
      for _, e in ipairs(edges) do e:SetVertexColor(0.56, 0.50, 0.44, 0.95) end
    end
  end
  hit:SetCheckedState(false)
  return hit
end

local function refreshQuestLog()
  if not qlf or not qlf:IsShown() then return end
  local numEntries, numQuests = 0, 0
  if GetNumQuestLogEntries then numEntries, numQuests = GetNumQuestLogEntries() end
  qlf.titleText:SetText("任务日志 (" .. tostring(numQuests or 0) .. " / 25)")

  local selIdx = GetQuestLogSelection and GetQuestLogSelection() or 0
  local firstQuest = nil
  local rows = {}
  local hasCollapsedHeader = false
  local hasAnyHeader = false
  local qlow = string.lower(qlQuery or "")
  for i = 1, numEntries do
    local title, level, qTag, _, isHdr, isCol, isComp = GetQuestLogTitle(i)
    if title then
      if isHdr then
        hasAnyHeader = true
        if isCol then hasCollapsedHeader = true end
      else
        if not firstQuest then firstQuest = i end
      end
      if isHdr or qlow == "" or string.find(string.lower(title), qlow, 1, true) then
        rows[#rows + 1] = { idx = i, title = title, level = level, tag = qTag, isHdr = isHdr, isCol = isCol, isComp = isComp }
      end
    end
  end

  if qlf.btnToggleAll then
    qlf._hasCollapsedHeader = hasCollapsedHeader
    if hasAnyHeader then
      qlf.btnToggleAll:Enable()
      qlf.btnToggleAll:SetText(hasCollapsedHeader and "全部展开" or "全部收起")
    else
      qlf.btnToggleAll:Disable()
      qlf.btnToggleAll:SetText("全部展开")
    end
  end

  if (selIdx == 0 or selIdx > numEntries) and firstQuest and SelectQuestLogEntry then
    SelectQuestLogEntry(firstQuest)
    selIdx = firstQuest
  end

  local sc = qlf.listScroll.content
  local rw = math.max(260, (qlf.listScroll:GetWidth() or 388) - 12)
  local y = -4
  for i, r in ipairs(rows) do
    local btn = qlf.listPool[i]
    if not btn then
      btn = CreateFrame("Button", nil, sc)
      btn:SetBackdrop(UI.BACKDROP_INSET)
      local nm = btn:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 14, "")
      nm:SetPoint("LEFT", btn, "LEFT", 10, 0)
      nm:SetJustifyH("LEFT")
      btn.nameText = nm
      local wBtn = createWatchCheckbox(btn)
      wBtn:SetPoint("RIGHT", btn, "RIGHT", -4, 0)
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
        clearQuestLogSearchFocus()
        UI.HideCompare()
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
      btn.nameText:SetWidth(rw - 62)
      local doneTag = (r.isComp == 1) and " |cff33ff33[完成]|r" or (r.tag and (" |cffaaa090(" .. r.tag .. ")|r") or "")
      btn.nameText:SetText("[" .. tostring(r.level or "") .. "] " .. r.title .. doneTag)
      local watched = (IsQuestWatched and IsQuestWatched(r.idx)) and true or false
      btn.watchBtn:Show()
      btn.watchBtn:SetCheckedState(watched)
      btn.watchBtn:SetScript("OnClick", function()
        clearQuestLogSearchFocus()
        if IsQuestWatched and IsQuestWatched(r.idx) then
          if RemoveQuestWatch then pcall(RemoveQuestWatch, r.idx) end
        else
          if AddQuestWatch then pcall(AddQuestWatch, r.idx) end
        end
        if WatchFrame_Update then pcall(WatchFrame_Update) end
        refreshQuestLog()
      end)
      btn:SetScript("OnClick", function()
        clearQuestLogSearchFocus()
        UI.HideCompare()
        qlSelRewardKey = nil
        qlRetryLeft = 6
        qlRetryAccum = 0
        if SelectQuestLogEntry then SelectQuestLogEntry(r.idx) end
        refreshQuestLog()
      end)
    end
    btn:Show()
  end
  for i = #rows + 1, #qlf.listPool do qlf.listPool[i]:Hide() end
  qlf.listScroll:SetContentHeight(-y + 10)

  -- 右侧做旧羊皮纸详情 + 装备奖励大卡片（点击自动弹出装备对比浮卡）
  for _, rc in ipairs(qlf.rewardPool) do rc:Hide() end
  if selIdx > 0 then
    local qTitle, qLevel, qTag = GetQuestLogTitle(selIdx)
    local desc, objs = "", ""
    if GetQuestLogQuestText then desc, objs = GetQuestLogQuestText() end
    local lines = {}
    local nlb = GetNumQuestLeaderBoards and GetNumQuestLeaderBoards(selIdx) or 0
    for j = 1, nlb do
      local txt, _, finished = GetQuestLogLeaderBoard(j, selIdx)
      if txt then
        lines[#lines + 1] = (finished and "|cff146614[完成]|r " or "• ") .. txt
      end
    end
    local objBlock = (#lines > 0) and table.concat(lines, "\n") or (objs or "")
    local detW = math.max(320, (qlf.detScroll:GetWidth() or 640) - 30)
    qlf.detTitle:SetWidth(detW)
    qlf.detBody:SetWidth(detW)
    qlf.detTitle:SetText("[" .. tostring(qLevel or "") .. (qTag and (" " .. qTag) or "") .. "] " .. tostring(qTitle or ""))
    local bodyStr = "【任务目标】\n" .. objBlock .. "\n\n【任务描述】\n" .. (desc or "")
    qlf.detBody:SetText(bodyStr)

    local bh = (qlf.detBody.GetStringHeight and qlf.detBody:GetStringHeight()) or 0
    if bh < 36 then bh = math.max(60, math.ceil((#bodyStr / 36)) * 20) end
    local dy = -(46 + bh + 18)

    -- 收集该任务的可选与固定装备/物品奖励
    local numChoices = GetNumQuestLogChoices and GetNumQuestLogChoices() or 0
    local numFixed = GetNumQuestLogRewards and GetNumQuestLogRewards() or 0
    local rewCards = {}
    local anyPending = false
    for i = 1, numChoices do
      local rname, rtex, rcnt, rq = GetQuestLogChoiceInfo(i)
      local rlink = GetQuestLogItemLink and GetQuestLogItemLink("choice", i) or nil
      if (not rname or rname == "") or (not rtex or rtex == "") then anyPending = true end
      rewCards[#rewCards + 1] = {
        rtype = "choice", idx = i,
        name = (rname and rname ~= "") and rname or "读取奖励中...",
        tex = (rtex and rtex ~= "") and rtex or "Interface\\Icons\\INV_Misc_QuestionMark",
        cnt = rcnt or 1, q = rq or 1, link = rlink,
      }
    end
    for i = 1, numFixed do
      local rname, rtex, rcnt, rq = GetQuestLogRewardInfo(i)
      local rlink = GetQuestLogItemLink and GetQuestLogItemLink("reward", i) or nil
      if (not rname or rname == "") or (not rtex or rtex == "") then anyPending = true end
      rewCards[#rewCards + 1] = {
        rtype = "reward", idx = i,
        name = (rname and rname ~= "") and rname or "读取奖励中...",
        tex = (rtex and rtex ~= "") and rtex or "Interface\\Icons\\INV_Misc_QuestionMark",
        cnt = rcnt or 1, q = rq or 1, link = rlink,
      }
    end

    if anyPending and qlRetryLeft > 0 then
      qlRetryAccum = 0
      if qlf.retryTicker then qlf.retryTicker:Show() end
    else
      if qlf.retryTicker then qlf.retryTicker:Hide() end
    end

    if #rewCards > 0 then
      qlf.detRewardHdr:ClearAllPoints()
      qlf.detRewardHdr:SetPoint("TOPLEFT", qlf.detScroll.content, "TOPLEFT", 12, dy)
      qlf.detRewardHdr:SetText(numChoices > 1 and "【任务奖励】（可选一件 · 轻点自动对比当前装备）" or "【任务奖励】（轻点自动对比当前装备）")
      qlf.detRewardHdr:Show()
      dy = dy - 26

      local cardW = math.floor((detW - 12) / 2)
      for i, c in ipairs(rewCards) do
        local rc = qlf.rewardPool[i]
        if not rc then
          rc = CreateFrame("Button", nil, qlf.detScroll.content)
          rc:SetBackdrop(UI.BACKDROP_INSET)
          local sl = UI.CreateItemSlot(rc, 48)
          sl:SetPoint("LEFT", rc, "LEFT", 8, 0); sl:EnableMouse(false)
          rc.slot = sl
          local nm = rc:CreateFontString(nil, "OVERLAY")
          UI.SetFont(nm, 14, "OUTLINE")
          nm:SetPoint("TOPLEFT", sl, "TOPRIGHT", 10, -4)
          nm:SetPoint("TOPRIGHT", rc, "TOPRIGHT", -8, -4)
          nm:SetJustifyH("LEFT")
          rc.nameText = nm
          local sub = rc:CreateFontString(nil, "OVERLAY")
          UI.SetFont(sub, 12, "")
          sub:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 10, 4)
          sub:SetPoint("BOTTOMRIGHT", rc, "BOTTOMRIGHT", -8, 4)
          sub:SetJustifyH("LEFT")
          rc.subText = sub
          rc:SetScript("OnClick", function(self)
            clearQuestLogSearchFocus()
            qlSelRewardKey = self._rtype .. ":" .. self._idx
            refreshQuestLog()
            local itemLink = (GetQuestLogItemLink and GetQuestLogItemLink(self._rtype, self._idx)) or self._link
            UI.ShowCompare(qlf.rightBox, function(tt)
              tt:SetQuestLogItem(self._rtype, self._idx)
            end, "LEFT", { link = itemLink, compareOnly = false })
          end)
          qlf.rewardPool[i] = rc
        end
        local col = (i - 1) % 2
        local row = math.floor((i - 1) / 2)
        rc:ClearAllPoints()
        rc:SetSize(cardW, 64)
        rc:SetPoint("TOPLEFT", qlf.detScroll.content, "TOPLEFT", 12 + col * (cardW + 12), dy - row * 72)
        rc._rtype, rc._idx, rc._link = c.rtype, c.idx, c.link
        rc.slot.icon:SetTexture(c.tex); rc.slot.icon:Show()
        rc.slot.countText:SetText(c.cnt > 1 and tostring(c.cnt) or "")
        local qr, qg, qb = UI.QualityColor(c.q)
        rc.slot:SetBorderColor(c.q >= 2 and qr or 0.55, c.q >= 2 and qg or 0.52, c.q >= 2 and qb or 0.47, 1, 2)
        rc.nameText:SetText(c.name)
        rc.nameText:SetTextColor(c.q >= 2 and qr or INK_R, c.q >= 2 and qg or INK_G, c.q >= 2 and qb or INK_B)
        rc.subText:SetText(buildRewardSubLabel(c.link, c.rtype == "choice" and "可选奖励 · 轻点对比" or "固定奖励 · 轻点对比"))
        rc.subText:SetTextColor(0.28, 0.17, 0.08)
        local rKey = c.rtype .. ":" .. c.idx
        if qlSelRewardKey == rKey then
          rc:SetBackdropColor(0.99, 0.92, 0.66, 0.92)
          rc:SetBackdropBorderColor(0.91, 0.68, 0.10, 1)
        else
          rc:SetBackdropColor(0.96, 0.87, 0.67, 0.74)
          rc:SetBackdropBorderColor(0.58, 0.43, 0.22, 0.95)
        end
        rc:Show()
      end
      dy = dy - math.ceil(#rewCards / 2) * 72 - 10
    else
      qlf.detRewardHdr:Hide()
    end

    local xp = GetQuestLogRewardXP and GetQuestLogRewardXP() or 0
    local money = GetQuestLogRewardMoney and GetQuestLogRewardMoney() or 0
    local sumParts = {}
    if xp > 0 then sumParts[#sumParts + 1] = "经验 " .. xp end
    if money > 0 then sumParts[#sumParts + 1] = UI.FormatMoney(money) end
    if #sumParts > 0 then
      qlf.detMoney:ClearAllPoints()
      qlf.detMoney:SetPoint("TOPLEFT", qlf.detScroll.content, "TOPLEFT", 12, dy)
      qlf.detMoney:SetText("任务报酬：" .. table.concat(sumParts, "  ·  "))
      qlf.detMoney:Show()
      dy = dy - 30
    else
      qlf.detMoney:Hide()
    end

    qlf.detScroll:SetContentHeight(-dy + 22)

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
    qlf.detRewardHdr:Hide()
    qlf.detMoney:Hide()
    qlf.detScroll:SetContentHeight(120)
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

  -- 顶栏：全部展开/收起按钮 + 带放大镜/占位提示/清除光标×的搜索框
  local btnToggleAll = UI.CreateButton(f.header, "全部收起", 118, 36, function()
    clearQuestLogSearchFocus()
    UI.HideCompare()
    if f._hasCollapsedHeader then
      if ExpandQuestHeader then pcall(ExpandQuestHeader, 0) end
    else
      if CollapseQuestHeader then pcall(CollapseQuestHeader, 0) end
    end
    refreshQuestLog()
  end, { fontSize = 14 })
  btnToggleAll:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)
  f.btnToggleAll = btnToggleAll

  local search = CreateFrame("EditBox", "AnillaQuestLogSearchBox", f.header)
  search:SetSize(236, 34)
  search:SetPoint("RIGHT", btnToggleAll, "LEFT", -10, 0)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.95)
  search:SetBackdropBorderColor(0.45, 0.41, 0.36, 1)
  search:SetTextInsets(28, 30, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetTextColor(1, 1, 1)

  f.titleText:SetPoint("RIGHT", search, "LEFT", -12, 0)
  f.titleText:SetJustifyH("LEFT")
  f.titleText:SetWordWrap(false)

  local mag = search:CreateTexture(nil, "ARTWORK")
  mag:SetSize(18, 18)
  mag:SetPoint("LEFT", search, "LEFT", 7, 0)
  mag:SetTexture("Interface\\Minimap\\Tracking\\None")
  mag:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  mag:SetVertexColor(0.86, 0.80, 0.68, 0.92)

  local ph = search:CreateFontString(nil, "ARTWORK")
  UI.SetFont(ph, 13, "")
  ph:SetPoint("LEFT", search, "LEFT", 28, 0)
  ph:SetPoint("RIGHT", search, "RIGHT", -30, 0)
  ph:SetJustifyH("LEFT")
  ph:SetWordWrap(false)
  ph:SetText("搜索任务名称...")
  ph:SetTextColor(0.55, 0.52, 0.47)

  search:SetScript("OnTextChanged", function(self)
    local txt = self:GetText() or ""
    qlQuery = txt
    if txt == "" then ph:Show() else ph:Hide() end
    refreshQuestLog()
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
    qlQuery = ""
    ph:Show()
    search:ClearFocus()
    refreshQuestLog()
  end)
  f.searchBox = search
  f.searchPlaceholder = ph

  f:HookScript("OnMouseDown", clearQuestLogSearchFocus)
  if f.header then f.header:HookScript("OnMouseDown", clearQuestLogSearchFocus) end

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
  f.rightBox = rightBox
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

  f.detRewardHdr = dsc:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detRewardHdr, 15, "")
  f.detRewardHdr:SetTextColor(0.28, 0.14, 0.04)
  f.detRewardHdr:Hide()

  f.detMoney = dsc:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detMoney, 15, "")
  f.detMoney:SetTextColor(0.24, 0.14, 0.05)
  f.detMoney:Hide()

  f.rewardPool = {}

  local qlrt = CreateFrame("Frame", nil, f)
  qlrt:Hide()
  qlrt:SetScript("OnUpdate", function(self, dt)
    if not f:IsShown() or qlRetryLeft <= 0 then
      self:Hide()
      return
    end
    qlRetryAccum = qlRetryAccum + dt
    if qlRetryAccum >= 0.15 then
      qlRetryAccum = 0
      qlRetryLeft = qlRetryLeft - 1
      refreshQuestLog()
    end
  end)
  f.retryTicker = qlrt

  -- 右下 4 颗经典暗红大按钮
  f.btnWatch = UI.CreateButton(f, "追踪任务", 126, 42, function()
    clearQuestLogSearchFocus()
    local s = GetQuestLogSelection and GetQuestLogSelection() or 0
    if s > 0 then
      if IsQuestWatched and IsQuestWatched(s) then pcall(RemoveQuestWatch, s) else pcall(AddQuestWatch, s) end
      if WatchFrame_Update then pcall(WatchFrame_Update) end
      refreshQuestLog()
    end
  end, { fontSize = 14 })
  f.btnWatch:SetPoint("BOTTOMLEFT", leftBox, "BOTTOMRIGHT", 12, 2)

  f.btnShare = UI.CreateButton(f, "分享任务", 126, 42, function()
    clearQuestLogSearchFocus()
    if QuestLogPushQuest then pcall(QuestLogPushQuest); UI.Toast("已向队友分享该任务", 0.35, 1.0, 0.35) end
  end, { fontSize = 14 })
  f.btnShare:SetPoint("LEFT", f.btnWatch, "RIGHT", 10, 0)

  f.btnMap = UI.CreateButton(f, "地图查看", 126, 42, function()
    clearQuestLogSearchFocus()
    f:Hide()
    if ToggleWorldMap then pcall(ToggleWorldMap) end
  end, { fontSize = 14 })
  f.btnMap:SetPoint("LEFT", f.btnShare, "RIGHT", 10, 0)

  f.btnAbandon = UI.CreateButton(f, "放弃任务", 126, 42, function()
    clearQuestLogSearchFocus()
    if SetAbandonQuest then pcall(SetAbandonQuest) end
    if StaticPopup_Show and GetAbandonQuestName then
      StaticPopup_Show("ABANDON_QUEST", GetAbandonQuestName())
    end
  end, { fontSize = 14, danger = true })
  f.btnAbandon:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 16)

  f:SetScript("OnShow", function()
    if QuestLogFrame and QuestLogFrame:IsShown() then QuestLogFrame:Hide() end
    qlSelRewardKey = nil
    qlRetryLeft = 6
    qlRetryAccum = 0
    refreshQuestLog()
  end)
  f:SetScript("OnHide", function()
    clearQuestLogSearchFocus()
    qlRetryLeft = 0
    if f.retryTicker then f.retryTicker:Hide() end
  end)
  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  qlf = f
  return f
end

-- 任务日志策略 A 仲裁：启用巨龙 UI（worldmap 现代任务日志侧栏）时，圆形菜单/快捷键/追踪栏统一弹出巨龙任务面板；
-- 未启用巨龙 UI 时，所有入口统一弹出原生手游任务面板 AnillaQuestLogFrame。
local function isDragonQuestPanelActive()
  local dui = _G.DragonUI
  if not dui then return false end
  if dui.WorldMap and type(dui.WorldMap.IsApplied) == "function" then
    local ok, applied = pcall(dui.WorldMap.IsApplied)
    if ok and applied then return true end
  end
  return UI.YieldIfDuiActive("worldmap", "DragonUIWorldMapBorder")
end

local function openDragonQuestPanel(logIndex)
  local dui = _G.DragonUI
  local wm = dui and dui.WorldMap
  if InCombatLockdown and InCombatLockdown() and WorldMapFrame and not WorldMapFrame:IsShown() then
    UI.Toast("战斗中无法打开巨龙任务地图面板", 1.0, 0.36, 0.30)
    return
  end
  if wm and type(wm.SetPanelShown) == "function" then
    pcall(wm.SetPanelShown, true)
  end
  local questID = nil
  if logIndex and logIndex > 0 and GetQuestLogTitle then
    questID = select(9, GetQuestLogTitle(logIndex))
  end
  if questID and questID > 0 and wm and type(wm.OpenToQuest) == "function" then
    pcall(wm.OpenToQuest, questID)
    if wm.ShowQuestDetail then
      pcall(wm.ShowQuestDetail, logIndex)
    end
    return
  end
  if WorldMapFrame then
    if ShowUIPanel then
      pcall(ShowUIPanel, WorldMapFrame)
    else
      WorldMapFrame:Show()
    end
  end
  if logIndex and logIndex > 0 and wm and type(wm.ShowQuestDetail) == "function" then
    pcall(wm.ShowQuestDetail, logIndex)
  end
end

function UI.ToggleQuestLog()
  if isDragonQuestPanelActive() then
    if qlf and qlf:IsShown() then qlf:Hide() end
    local dui = _G.DragonUI
    local wm = dui and dui.WorldMap
    local panelShown = wm and type(wm.PanelShown) == "function" and wm.PanelShown()
    if WorldMapFrame and WorldMapFrame:IsShown() and panelShown then
      if HideUIPanel then pcall(HideUIPanel, WorldMapFrame) else WorldMapFrame:Hide() end
      return
    end
    openDragonQuestPanel(nil)
    return
  end
  local f = ensureQuestLogFrame()
  if f:IsShown() then f:Hide() else f:Show() end
end

_G.ToggleQuestLog = function() UI.ToggleQuestLog() end

-- 统一收口任务追踪栏标题点击（DragonUI objectivetracker 与原版 WatchFrame 均会 ShowUIPanel(QuestLogFrame)）：
-- · 启用巨龙 UI 时：静默拦截原版旧任务窗，统一跳转至巨龙任务面板并自动展开该任务详情；
-- · 未启用巨龙 UI 时：静默拦截原版旧任务窗，统一弹出原生手游任务面板 AnillaQuestLogFrame。
if QuestLogFrame and QuestLogFrame.HookScript and not QuestLogFrame.__anillaQuestRouteHook then
  QuestLogFrame.__anillaQuestRouteHook = true
  QuestLogFrame:HookScript("OnShow", function(self)
    local sel = GetQuestLogSelection and GetQuestLogSelection() or 0
    if InCombatLockdown and InCombatLockdown() then
      self:SetAlpha(0)
    else
      if HideUIPanel then pcall(HideUIPanel, self) else self:Hide() end
    end
    if isDragonQuestPanelActive() then
      openDragonQuestPanel(sel > 0 and sel or nil)
    else
      local f = ensureQuestLogFrame()
      if not f:IsShown() then
        f:Show()
      else
        refreshQuestLog()
      end
    end
  end)
end

local qlevt = CreateFrame("Frame")
qlevt:RegisterEvent("QUEST_LOG_UPDATE")
qlevt:RegisterEvent("QUEST_WATCH_UPDATE")
qlevt:RegisterEvent("QUEST_ITEM_UPDATE")
qlevt:SetScript("OnEvent", function()
  if qlf and qlf:IsShown() then refreshQuestLog() end
end)

--------------------------------------------------------------------------------
-- C. 任务追踪栏（WatchFrame）触控增强（双轨兼容 DragonUI questtracker，彻底消除双追踪重影）
--------------------------------------------------------------------------------
local function isDuiQuestTrackerActive()
  if DragonUIObjectiveTracker and DragonUIObjectiveTracker:IsShown() then
    return true
  end
  return UI.IsDuiActive("questtracker", "DragonUIObjectiveTracker")
end

local function syncWatchFrameAfterUpdate()
  if isDuiQuestTrackerActive() then
    -- 3.3.5a 中在 alpha=0 的父帧下后创建的 WatchFrameLineN 初始 effective_alpha=1.0；
    -- 每次 WatchFrame_Update 后重刷 alpha=0 并将原版 WatchFrame 移到屏外，彻底消除双追踪栏重影。
    if WatchFrame then
      if WatchFrame.SetAlpha then WatchFrame:SetAlpha(0) end
      if WatchFrame.EnableMouse then WatchFrame:EnableMouse(false) end
      if not (InCombatLockdown and InCombatLockdown()) then
        WatchFrame:ClearAllPoints()
        WatchFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2600, 2600)
      end
    end
    if WatchFrameLines and WatchFrameLines.SetAlpha then
      WatchFrameLines:SetAlpha(0)
    end
    return
  end
  if InCombatLockdown and InCombatLockdown() then return end
  for i = 1, 12 do
    local item = _G["WatchFrameItem" .. i]
    if item and item:IsShown() and item.SetSize then
      item:SetSize(40, 40)
    end
  end
end

if WatchFrame then
  if WatchFrameCollapseExpandButton and not isDuiQuestTrackerActive() then
    WatchFrameCollapseExpandButton:SetSize(34, 34)
  end
  if hooksecurefunc and WatchFrame_Update then
    pcall(hooksecurefunc, "WatchFrame_Update", syncWatchFrameAfterUpdate)
  end
  syncWatchFrameAfterUpdate()
end
