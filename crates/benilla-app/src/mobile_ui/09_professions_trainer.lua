-- DRWOW Mobile UI P1 · 09 商业技能制作（含右侧其他技能快捷切换栏）与职业训练师（一键全学）
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红风格。
-- 共存规则：
--   · 商业技能（TradeSkillFrame）：策略 A —— 检测到启用 DragonUI professions 时严格退让显示巨龙界面；无巨龙 UI 时启用本界面。
--   · 职业训练师（ClassTrainerFrame）：策略 C —— DragonUI 无训练师模块，双环境直接启用。

if ANILLA_P1_PROF_TRAINER_BOOTED then return end
ANILLA_P1_PROF_TRAINER_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

-- 通用原生窗口视觉抑制器（保留底层会话不发关闭包；策略 A 退让时可无损恢复显示）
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

--------------------------------------------------------------------------------
-- PART A: 商业技能制作窗口 + 右侧外挂「其他技能」快捷切换栏（策略 A）
--------------------------------------------------------------------------------
local tsf = nil
local tsState = {
  query = "",
  onlyMakeable = false,
  selIdx = nil,
  craftQty = 1,
  maxAvail = 0,
  compareShown = false,
  repeating = false,
  enchantMode = false,
}

-- 3.3.5a 经典难度配色
local DIFF_COLORS = {
  optimal = { 1.00, 0.50, 0.25 },
  medium  = { 1.00, 0.82, 0.00 },
  easy    = { 0.25, 0.78, 0.25 },
  trivial = { 0.56, 0.56, 0.56 },
  header  = { 1.00, 0.84, 0.20 },
}

-- 右侧外挂「其他技能」快捷栏识别字典（兼容 zhCN / zhTW / enUS）
local KNOWN_PROF_MAP = {
  ["炼金术"] = { short = "炼金", order = 1 }, ["鍊金術"] = { short = "炼金", order = 1 }, ["Alchemy"] = { short = "炼金", order = 1 },
  ["锻造"] = { short = "锻造", order = 2 }, ["鍛造"] = { short = "锻造", order = 2 }, ["Blacksmithing"] = { short = "锻造", order = 2 },
  ["裁缝"] = { short = "裁缝", order = 3 }, ["裁縫"] = { short = "裁缝", order = 3 }, ["Tailoring"] = { short = "裁缝", order = 3 },
  ["附魔"] = { short = "附魔", order = 4 }, ["Enchanting"] = { short = "附魔", order = 4 },
  ["工程学"] = { short = "工程", order = 5 }, ["工程學"] = { short = "工程", order = 5 }, ["Engineering"] = { short = "工程", order = 5 },
  ["珠宝加工"] = { short = "珠宝", order = 6 }, ["珠寶設計"] = { short = "珠宝", order = 6 }, ["Jewelcrafting"] = { short = "珠宝", order = 6 },
  ["制皮"] = { short = "制皮", order = 7 }, ["製皮"] = { short = "制皮", order = 7 }, ["Leatherworking"] = { short = "制皮", order = 7 },
  ["铭文"] = { short = "铭文", order = 8 }, ["銘文學"] = { short = "铭文", order = 8 }, ["Inscription"] = { short = "铭文", order = 8 },
  ["熔炼"] = { short = "熔炼", order = 9 }, ["熔煉"] = { short = "熔炼", order = 9 }, ["Smelting"] = { short = "熔炼", order = 9 },
  ["符文熔铸"] = { short = "符文", order = 10 }, ["符文鑄造"] = { short = "符文", order = 10 }, ["Runeforging"] = { short = "符文", order = 10 },
  ["烹饪"] = { short = "烹饪", order = 11 }, ["烹飪"] = { short = "烹饪", order = 11 }, ["Cooking"] = { short = "烹饪", order = 11 },
  ["急救"] = { short = "急救", order = 12 }, ["First Aid"] = { short = "急救", order = 12 },
  ["分解"] = { short = "分解", order = 13, util = true }, ["Disenchant"] = { short = "分解", order = 13, util = true },
  ["选矿"] = { short = "选矿", order = 14, util = true }, ["勘探"] = { short = "选矿", order = 14, util = true }, ["Prospecting"] = { short = "选矿", order = 14, util = true },
  ["研磨"] = { short = "研磨", order = 15, util = true }, ["Milling"] = { short = "研磨", order = 15, util = true },
  ["基础营火"] = { short = "营火", order = 16, util = true }, ["基礎營火"] = { short = "营火", order = 16, util = true }, ["Basic Campfire"] = { short = "营火", order = 16, util = true },
}

local function shouldUseAnillaTradeSkill()
  return not UI.YieldIfDuiActive("professions", "DragonUI_ProfessionsFrame")
end

local function formatCooldownSec(sec)
  sec = math.floor(tonumber(sec) or 0)
  if sec <= 0 then return nil end
  local d = math.floor(sec / 86400)
  local h = math.floor((sec % 86400) / 3600)
  local m = math.floor((sec % 3600) / 60)
  if d > 0 then return string.format("%d天%d小时", d, h) end
  if h > 0 then return string.format("%d小时%d分", h, m) end
  if m > 0 then return string.format("%d分%d秒", m, sec % 60) end
  return sec .. "秒"
end

-- 扫描角色法术书综合页中已学会的商业与辅助技能
local function scanKnownProfessions()
  local found, seen = {}, {}
  local startIdx, endIdx = 1, 80
  if GetSpellTabInfo then
    local _, _, offset, numSpells = GetSpellTabInfo(1)
    if numSpells and numSpells > 0 then
      startIdx = (offset or 0) + 1
      endIdx = (offset or 0) + numSpells
    end
  end
  for slot = startIdx, endIdx do
    local name = GetSpellName and GetSpellName(slot, BOOKTYPE_SPELL or "spell")
    if not name then break end
    local meta = KNOWN_PROF_MAP[name]
    if meta and not seen[meta.short] then
      seen[meta.short] = true
      local tex = GetSpellTexture and GetSpellTexture(slot, BOOKTYPE_SPELL or "spell")
      found[#found + 1] = {
        name = name,
        short = meta.short,
        order = meta.order,
        util = meta.util and true or false,
        tex = tex or "Interface\\Icons\\INV_Misc_Gear_01",
      }
    end
  end
  table.sort(found, function(a, b) return a.order < b.order end)
  return found
end

local function refreshTradeSkillRail(activeSkillName)
  if not tsf or not tsf.railBtns then return end
  local skills = scanKnownProfessions()
  local inCombat = InCombatLockdown and InCombatLockdown()
  local shownCount = math.min(#skills, #tsf.railBtns)
  for i = 1, #tsf.railBtns do
    local btn = tsf.railBtns[i]
    local sk = skills[i]
    if sk and i <= shownCount then
      btn._skillInfo = sk
      btn.icon:SetTexture(sk.tex)
      btn.icon:Show()
      btn.shortLbl:SetText(sk.short)
      if not inCombat then
        btn:SetAttribute("type", "spell")
        btn:SetAttribute("spell", sk.name)
      end
      local isCur = (activeSkillName and activeSkillName ~= "" and (sk.name == activeSkillName or string.find(activeSkillName, sk.short, 1, true)))
      if isCur then
        btn.selGlow:Show()
        btn:SetBorderColor(1.0, 0.84, 0.12, 1, 3)
        btn.shortLbl:SetTextColor(1.0, 0.88, 0.15)
      else
        btn.selGlow:Hide()
        btn:SetBorderColor(0.45, 0.40, 0.34, 1, 2)
        btn.shortLbl:SetTextColor(0.86, 0.80, 0.68)
      end
      btn:Show()
    else
      btn._skillInfo = nil
      btn:Hide()
    end
  end
  if tsf.rail then
    if shownCount > 0 then
      local railH = math.min(tsf:GetHeight() - 16, 36 + shownCount * 66 + 10)
      tsf.rail:SetHeight(math.max(108, railH))
      tsf.rail:Show()
    else
      tsf.rail:Hide()
    end
  end
end

local function setCraftQty(q)
  local maxA = math.max(1, tsState.maxAvail or 1)
  q = math.floor(tonumber(q) or 1)
  if q < 1 then q = 1 end
  if q > maxA then q = maxA end
  tsState.craftQty = q
  if tsf and tsf.qtyText then
    tsf.qtyText:SetText(tostring(q))
  end
  if tsf and tsf.btnCraft then
    if tsState.enchantMode then
      tsf.btnCraft:SetText(tsState.altVerb or "施放附魔")
    else
      tsf.btnCraft:SetText("制 造 (×" .. q .. ")")
    end
  end
end

local function refreshTradeSkillDetail()
  if not tsf then return end
  local idx = tsState.selIdx
  local nSkills = GetNumTradeSkills and GetNumTradeSkills() or 0
  if not idx or idx < 1 or idx > nSkills then
    tsf.prodSlot.icon:Hide()
    tsf.prodName:SetText("请在左侧选择要制作的配方")
    tsf.prodName:SetTextColor(0.75, 0.72, 0.65)
    tsf.prodMeta:SetText("")
    tsf.prodWarn:SetText("")
    tsf.prodDesc:SetText("")
    for _, rc in ipairs(tsf.reagentPool) do rc:Hide() end
    tsf.reagentScroll:SetContentHeight(10)
    tsState.maxAvail = 0
    tsf.btnCraft:Disable()
    tsf.btnCraftAll:Disable()
    return
  end

  local name, skillType, numAvail, _, altVerb = GetTradeSkillInfo(idx)
  if not name or skillType == "header" then
    tsState.selIdx = nil
    refreshTradeSkillDetail()
    return
  end

  local icon = GetTradeSkillIcon and GetTradeSkillIcon(idx)
  if icon then
    tsf.prodSlot.icon:SetTexture(icon)
    tsf.prodSlot.icon:Show()
  else
    tsf.prodSlot.icon:Hide()
  end

  local link = GetTradeSkillItemLink and GetTradeSkillItemLink(idx)
  local q = link and select(3, GetItemInfo(link)) or nil
  if q then
    local qr, qg, qb = UI.QualityColor(q)
    tsf.prodSlot:SetBorderColor(qr, qg, qb, 1, 2)
    tsf.prodName:SetTextColor(qr, qg, qb)
  else
    local dc = DIFF_COLORS[skillType] or DIFF_COLORS.medium
    tsf.prodSlot:SetBorderColor(0.45, 0.40, 0.34, 1, 2)
    tsf.prodName:SetTextColor(dc[1], dc[2], dc[3])
  end
  tsf.prodName:SetText(name)

  local minMade, maxMade = 1, 1
  if GetTradeSkillNumMade then
    minMade, maxMade = GetTradeSkillNumMade(idx)
  end
  local madeStr = (maxMade and maxMade > (minMade or 1))
    and string.format("每次制造: %d~%d", minMade or 1, maxMade)
    or ("每次制造: " .. (minMade or 1))
  local cdSec = GetTradeSkillCooldown and GetTradeSkillCooldown(idx)
  local cdStr = formatCooldownSec(cdSec)
  tsf.prodMeta:SetText(madeStr .. "  ·  " .. (cdStr and ("|cffff5555冷却剩余: " .. cdStr .. "|r") or "冷却: 无"))

  -- 需求工具（如铁匠锤 / 锻炉 / 符文棒）
  local toolLine = ""
  if GetTradeSkillTools then
    local tools = { GetTradeSkillTools(idx) }
    if #tools > 0 then
      local parts = {}
      if BuildColoredListString then
        local ok, s = pcall(BuildColoredListString, unpack(tools))
        if ok and s then toolLine = "需要：" .. s end
      end
      if toolLine == "" then
        for i = 1, #tools, 2 do
          local tn, has = tools[i], tools[i + 1]
          if tn then
            parts[#parts + 1] = has and ("|cff55ff55" .. tn .. "|r") or ("|cffff4444" .. tn .. "|r")
          end
        end
        if #parts > 0 then toolLine = "需要：" .. table.concat(parts, "、") end
      end
    end
  end
  tsf.prodWarn:SetText(toolLine)

  local desc = (GetTradeSkillDescription and GetTradeSkillDescription(idx)) or ""
  tsf.prodDesc:SetText(desc)

  -- 材料 2 列大卡片
  local numReagents = GetTradeSkillNumReagents and GetTradeSkillNumReagents(idx) or 0
  local content = tsf.reagentScroll.content
  local availW = (tsf.reagentScroll:GetWidth() or 540) - 16
  local cols = 2
  local gap = 8
  local cardW = math.floor((availW - gap) / cols)
  local cardH = 56

  for r = 1, numReagents do
    local rName, rTex, rReq, rHave = GetTradeSkillReagentInfo(idx, r)
    local card = tsf.reagentPool[r]
    if not card then
      card = CreateFrame("Button", nil, content)
      card:SetBackdrop(UI.BACKDROP_INSET)
      card:SetBackdropColor(0.11, 0.10, 0.09, 0.95)
      card:SetBackdropBorderColor(0.42, 0.38, 0.34, 1)
      local slot = UI.CreateItemSlot(card, 44)
      slot:SetPoint("LEFT", card, "LEFT", 6, 0)
      slot:EnableMouse(false)
      card.slot = slot
      local nf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 14, "")
      nf:SetJustifyH("LEFT")
      nf:SetPoint("TOPLEFT", slot, "TOPRIGHT", 8, -4)
      nf:SetPoint("RIGHT", card, "RIGHT", -8, 0)
      card.nameText = nf
      local cf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cf, 14, "OUTLINE")
      cf:SetJustifyH("LEFT")
      cf:SetPoint("BOTTOMLEFT", slot, "BOTTOMRIGHT", 8, 4)
      card.countText = cf
      card:SetScript("OnClick", function(self)
        if not tsState.selIdx or not self._rIdx then return end
        UI.ShowCompare(self, function(tt)
          tt:SetTradeSkillItem(tsState.selIdx, self._rIdx)
        end, "LEFT")
      end)
      tsf.reagentPool[r] = card
    end
    card._rIdx = r
    local col = (r - 1) % cols
    local row = math.floor((r - 1) / cols)
    card:SetSize(cardW, cardH)
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", content, "TOPLEFT", col * (cardW + gap), -(row * (cardH + gap)))
    if rTex then
      card.slot.icon:SetTexture(rTex); card.slot.icon:Show()
    else
      card.slot.icon:Hide()
    end
    card.nameText:SetText(rName or ("材料 #" .. r))
    local enough = (rHave or 0) >= (rReq or 1)
    if enough then
      card.nameText:SetTextColor(0.95, 0.93, 0.88)
      card.countText:SetText(string.format("%d / %d  ✓", rHave or 0, rReq or 1))
      card.countText:SetTextColor(0.32, 0.96, 0.36)
      card:SetBackdropBorderColor(0.34, 0.56, 0.34, 1)
    else
      card.nameText:SetTextColor(0.95, 0.72, 0.72)
      card.countText:SetText(string.format("%d / %d  缺%d", rHave or 0, rReq or 1, (rReq or 1) - (rHave or 0)))
      card.countText:SetTextColor(1.0, 0.35, 0.32)
      card:SetBackdropBorderColor(0.68, 0.24, 0.24, 1)
    end
    card:Show()
  end
  for r = numReagents + 1, #tsf.reagentPool do
    tsf.reagentPool[r]:Hide()
  end
  local rows = math.max(1, math.ceil(numReagents / cols))
  tsf.reagentScroll:SetContentHeight(rows * (cardH + gap) + 6)

  -- 附魔/批量按钮状态
  tsState.maxAvail = numAvail or 0
  tsState.altVerb = altVerb
  tsState.enchantMode = (altVerb ~= nil and altVerb ~= "")
  local rep = (GetTradeskillRepeatCount and GetTradeskillRepeatCount()) or 0
  tsState.repeating = rep > 0

  if tsState.craftQty > math.max(1, tsState.maxAvail) then
    tsState.craftQty = math.max(1, tsState.maxAvail)
  end
  setCraftQty(tsState.craftQty)
  tsf.btnMax:SetText("最大(" .. tsState.maxAvail .. ")")

  if tsState.maxAvail > 0 and not cdStr then
    tsf.btnCraft:Enable()
  else
    tsf.btnCraft:Disable()
  end

  if tsState.repeating then
    tsf.btnCraftAll:SetText("停止制造 (" .. rep .. ")")
    tsf.btnCraftAll:Enable()
  elseif tsState.enchantMode then
    tsf.btnCraftAll:SetText("提示: 点装备/羊皮纸")
    tsf.btnCraftAll:Disable()
  else
    tsf.btnCraftAll:SetText("全部制造 (" .. tsState.maxAvail .. ")")
    if tsState.maxAvail > 0 and not cdStr then
      tsf.btnCraftAll:Enable()
    else
      tsf.btnCraftAll:Disable()
    end
  end
end

local function refreshTradeSkill()
  if not tsf or not tsf:IsShown() then return end
  local skillName, rank, maxRank = "", 0, 0
  if GetTradeSkillLine then
    skillName, rank, maxRank = GetTradeSkillLine()
  end
  skillName = skillName or "商业技能"
  rank = tonumber(rank) or 0
  maxRank = math.max(1, tonumber(maxRank) or 1)

  tsf.titleText:SetText(skillName)
  if tsf.portraitBadge and tsf.portraitBadge.icon then
    local pTex = (GetSpellTexture and GetSpellTexture(skillName)) or "Interface\\Icons\\Trade_Alchemy"
    if SetPortraitToTexture then
      pcall(SetPortraitToTexture, tsf.portraitBadge.icon, pTex)
    else
      tsf.portraitBadge.icon:SetTexture(pTex)
    end
  end
  tsf.skillBar:SetMinMaxValues(0, maxRank)
  tsf.skillBar:SetValue(rank)
  tsf.skillBarText:SetText(rank .. " / " .. maxRank)

  refreshTradeSkillRail(skillName)

  -- 构建可见配方列表
  local num = GetNumTradeSkills and GetNumTradeSkills() or 0
  local curSel = GetTradeSkillSelectionIndex and GetTradeSkillSelectionIndex() or tsState.selIdx
  if curSel and curSel >= 1 and curSel <= num then
    local _, st = GetTradeSkillInfo(curSel)
    if st and st ~= "header" then tsState.selIdx = curSel end
  end

  local qlow = string.lower(tsState.query or "")
  local entries = {}
  local pendingHeader = nil
  local firstValid = nil
  for i = 1, num do
    local sname, stype, numAvail, isExp = GetTradeSkillInfo(i)
    if sname then
      if stype == "header" then
        if qlow == "" and not tsState.onlyMakeable then
          entries[#entries + 1] = { idx = i, name = sname, stype = "header", expanded = isExp }
          pendingHeader = nil
        else
          pendingHeader = { idx = i, name = sname, stype = "header", expanded = isExp }
        end
      else
        local ok = true
        if tsState.onlyMakeable and (numAvail or 0) <= 0 then ok = false end
        if ok and qlow ~= "" and not string.find(string.lower(sname), qlow, 1, true) then ok = false end
        if ok then
          if pendingHeader then
            entries[#entries + 1] = pendingHeader
            pendingHeader = nil
          end
          entries[#entries + 1] = { idx = i, name = sname, stype = stype, avail = numAvail or 0 }
          if not firstValid then firstValid = i end
        end
      end
    end
  end

  if (not tsState.selIdx or tsState.selIdx > num) and firstValid then
    tsState.selIdx = firstValid
    if SelectTradeSkill then pcall(SelectTradeSkill, firstValid) end
  end

  local content = tsf.listScroll.content
  local cw = (tsf.listScroll:GetWidth() or 420) - 14
  local rowH = 44
  for k, e in ipairs(entries) do
    local row = tsf.rowPool[k]
    if not row then
      row = CreateFrame("Button", nil, content)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local bar = row:CreateTexture(nil, "ARTWORK")
      bar:SetWidth(5)
      bar:SetPoint("TOPLEFT", row, "TOPLEFT", 3, -4)
      bar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 3, 4)
      bar:SetTexture("Interface\\Buttons\\WHITE8X8")
      row.diffBar = bar
      local nf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 14, "")
      nf:SetJustifyH("LEFT")
      nf:SetPoint("LEFT", row, "LEFT", 14, 0)
      nf:SetPoint("RIGHT", row, "RIGHT", -84, 0)
      row.nameText = nf
      local af = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(af, 13, "OUTLINE")
      af:SetJustifyH("RIGHT")
      af:SetPoint("RIGHT", row, "RIGHT", -10, 0)
      row.availText = af
      row:SetScript("OnClick", function(self)
        local d = self._entry
        if not d then return end
        if d.stype == "header" then
          if d.expanded then
            if CollapseTradeSkillSubClass then pcall(CollapseTradeSkillSubClass, d.idx) end
          else
            if ExpandTradeSkillSubClass then pcall(ExpandTradeSkillSubClass, d.idx) end
          end
          refreshTradeSkill()
        else
          tsState.selIdx = d.idx
          tsState.craftQty = 1
          if SelectTradeSkill then pcall(SelectTradeSkill, d.idx) end
          refreshTradeSkill()
        end
      end)
      tsf.rowPool[k] = row
    end
    row._entry = e
    row:SetSize(cw, e.stype == "header" and 34 or rowH)
    row:ClearAllPoints()
    -- 累进 y 偏移：统一按紧凑排布
    if k == 1 then
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    else
      row:SetPoint("TOPLEFT", tsf.rowPool[k - 1], "BOTTOMLEFT", 0, -4)
    end
    if e.stype == "header" then
      row:SetBackdropColor(0.20, 0.16, 0.11, 0.96)
      row:SetBackdropBorderColor(0.56, 0.48, 0.34, 1)
      row.diffBar:Hide()
      row.nameText:SetText((e.expanded and "▼ " or "▶ ") .. e.name)
      row.nameText:SetTextColor(1.0, 0.85, 0.20)
      row.availText:SetText("")
    else
      local dc = DIFF_COLORS[e.stype] or DIFF_COLORS.trivial
      local isSel = (tsState.selIdx == e.idx)
      row:SetBackdropColor(isSel and 0.24 or 0.10, isSel and 0.19 or 0.09, isSel and 0.13 or 0.08, 0.96)
      row:SetBackdropBorderColor(isSel and 1.0 or 0.36, isSel and 0.84 or 0.33, isSel and 0.15 or 0.29, 1)
      row.diffBar:SetVertexColor(dc[1], dc[2], dc[3], 1)
      row.diffBar:Show()
      row.nameText:SetText(e.name)
      row.nameText:SetTextColor(dc[1], dc[2], dc[3])
      if e.avail > 0 then
        row.availText:SetText("[可做 " .. e.avail .. "]")
        row.availText:SetTextColor(0.35, 0.96, 0.38)
      else
        row.availText:SetText("[缺料]")
        row.availText:SetTextColor(0.66, 0.45, 0.45)
      end
    end
    row:Show()
  end
  for k = #entries + 1, #tsf.rowPool do
    tsf.rowPool[k]:Hide()
  end

  local totalH = 10
  for _, e in ipairs(entries) do
    totalH = totalH + (e.stype == "header" and 38 or (rowH + 4))
  end
  tsf.listScroll:SetContentHeight(totalH)
  refreshTradeSkillDetail()
end

local function ensureTradeSkillFrame()
  if tsf then return tsf end
  -- 预留右侧 76px 给外挂「其他技能」快捷切换栏
  local W, H = UI.SafeSize(1080, 664)
  local f = CreateFrame("Frame", "AnillaTradeSkillFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", -34, 4)
  UI.ApplyWindowStyle(f, {
    title = "商业技能",
    portraitTex = "Interface\\Icons\\Trade_Alchemy",
    onClose = function(self)
      self:Hide()
      if CloseTradeSkill then pcall(CloseTradeSkill) end
    end,
  })

  -- 顶栏经典蓝色熟练度条 + 发专业链接
  local sb = CreateFrame("StatusBar", nil, f.header)
  sb:SetSize(270, 22)
  sb:SetPoint("LEFT", f.header, "LEFT", 210, 0)
  sb:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  sb:SetStatusBarColor(0.14, 0.40, 0.86, 1)
  local sbbg = sb:CreateTexture(nil, "BACKGROUND")
  sbbg:SetAllPoints(sb); sbbg:SetTexture("Interface\\Buttons\\WHITE8X8")
  sbbg:SetVertexColor(0.05, 0.05, 0.07, 0.92)
  local sbt = sb:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sbt, 13, "OUTLINE"); sbt:SetTextColor(1, 1, 1)
  sbt:SetPoint("CENTER", sb, "CENTER", 0, 0)
  f.skillBar = sb
  f.skillBarText = sbt

  local btnLink = UI.CreateButton(f.header, "发专业链接", 118, 34, function()
    local link = GetTradeSkillListLink and GetTradeSkillListLink()
    if link and ChatEdit_InsertLink then
      if ANILLA_FOCUS_CHAT then ANILLA_FOCUS_CHAT() end
      ChatEdit_InsertLink(link)
      UI.Toast("已将专业技能链接插入聊天栏", 0.35, 1.0, 0.35)
    else
      UI.Toast("当前专业暂不支持生成链接", 1.0, 0.65, 0.25)
    end
  end, { fontSize = 13 })
  btnLink:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  local leftW = math.floor((W - 34) * 0.43)
  local rightW = W - 34 - leftW

  -- 左侧：搜索 + 仅看可制作 + 配方滑屏列表
  local leftBox = UI.CreateInsetBox(f, false)
  leftBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  leftBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  leftBox:SetWidth(leftW)

  local search = CreateFrame("EditBox", "AnillaTradeSkillSearch", leftBox)
  search:SetSize(leftW - 142, 34)
  search:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 8, -8)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  search:SetTextInsets(8, 8, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetScript("OnTextChanged", function(self)
    tsState.query = self:GetText() or ""
    refreshTradeSkill()
  end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  local btnMakeable = UI.CreateButton(leftBox, "仅可做: 关", 120, 34, function(self)
    tsState.onlyMakeable = not tsState.onlyMakeable
    self:SetText(tsState.onlyMakeable and "仅可做: 开" or "仅可做: 关")
    refreshTradeSkill()
  end, { fontSize = 13 })
  btnMakeable:SetPoint("LEFT", search, "RIGHT", 6, 0)

  f.listScroll = UI.CreateScrollBox(leftBox, leftW - 14, H - 134)
  f.listScroll:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 7, -48)
  f.listScroll:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -7, 7)
  f.rowPool = {}

  -- 右侧：选中配方详情 + 材料 2 列大卡片 + 批量制造控制
  local rightBox = UI.CreateInsetBox(f, false)
  rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
  rightBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  local pSlot = UI.CreateItemSlot(rightBox, 56)
  pSlot:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 14, -14)
  pSlot:SetScript("OnClick", function(self)
    if not tsState.selIdx then return end
    UI.ShowCompare(self, function(tt) tt:SetTradeSkillItem(tsState.selIdx) end, "LEFT")
  end)
  f.prodSlot = pSlot

  local pName = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(pName, 18, "OUTLINE")
  pName:SetJustifyH("LEFT")
  pName:SetPoint("TOPLEFT", pSlot, "TOPRIGHT", 12, -2)
  pName:SetPoint("RIGHT", rightBox, "RIGHT", -136, 0)
  f.prodName = pName

  local btnInspect = UI.CreateButton(rightBox, "查看成品属性", 118, 34, function()
    if not tsState.selIdx then return end
    tsState.compareShown = not tsState.compareShown
    if tsState.compareShown then
      UI.ShowCompare(pSlot, function(tt) tt:SetTradeSkillItem(tsState.selIdx) end, "LEFT")
    else
      UI.HideCompare()
    end
  end, { fontSize = 13 })
  btnInspect:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -12, -14)

  local pMeta = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(pMeta, 14, "")
  pMeta:SetTextColor(0.84, 0.80, 0.72)
  pMeta:SetJustifyH("LEFT")
  pMeta:SetPoint("TOPLEFT", pName, "BOTTOMLEFT", 0, -6)
  pMeta:SetPoint("RIGHT", rightBox, "RIGHT", -14, 0)
  f.prodMeta = pMeta

  local pWarn = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(pWarn, 13, "")
  pWarn:SetJustifyH("LEFT")
  pWarn:SetPoint("TOPLEFT", pSlot, "BOTTOMLEFT", 0, -8)
  pWarn:SetPoint("RIGHT", rightBox, "RIGHT", -14, 0)
  f.prodWarn = pWarn

  local pDesc = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(pDesc, 13, "")
  pDesc:SetTextColor(0.88, 0.82, 0.68)
  pDesc:SetJustifyH("LEFT")
  pDesc:SetWordWrap(true)
  pDesc:SetPoint("TOPLEFT", pWarn, "BOTTOMLEFT", 0, -4)
  pDesc:SetPoint("RIGHT", rightBox, "RIGHT", -14, 0)
  f.prodDesc = pDesc

  local rHdr = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(rHdr, 14, "OUTLINE"); rHdr:SetTextColor(1, 0.82, 0)
  rHdr:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 14, -142)
  rHdr:SetText("— 所需材料（轻点材料查看详情）—")

  f.reagentScroll = UI.CreateScrollBox(rightBox, rightW - 24, H - 356)
  f.reagentScroll:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 12, -166)
  f.reagentScroll:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -12, 126)
  f.reagentPool = {}

  -- 底部批量制造控制栏（高 112px）
  local ctrl = UI.CreateInsetBox(rightBox, false)
  ctrl:SetHeight(110)
  ctrl:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 10)
  ctrl:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 10)

  local bM10 = UI.CreateButton(ctrl, "-10", 60, 38, function() setCraftQty(tsState.craftQty - 10) end, { fontSize = 14 })
  bM10:SetPoint("TOPLEFT", ctrl, "TOPLEFT", 12, -10)
  local bM1 = UI.CreateButton(ctrl, "-1", 54, 38, function() setCraftQty(tsState.craftQty - 1) end, { fontSize = 14 })
  bM1:SetPoint("LEFT", bM10, "RIGHT", 6, 0)

  local qBox = UI.CreateInsetBox(ctrl, false)
  qBox:SetSize(74, 38)
  qBox:SetPoint("LEFT", bM1, "RIGHT", 8, 0)
  local qText = qBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(qText, 18, "OUTLINE"); qText:SetTextColor(1, 1, 1)
  qText:SetPoint("CENTER", qBox, "CENTER", 0, 0)
  qText:SetText("1")
  f.qtyText = qText

  local bP1 = UI.CreateButton(ctrl, "+1", 54, 38, function() setCraftQty(tsState.craftQty + 1) end, { fontSize = 14 })
  bP1:SetPoint("LEFT", qBox, "RIGHT", 8, 0)
  local bP10 = UI.CreateButton(ctrl, "+10", 60, 38, function() setCraftQty(tsState.craftQty + 10) end, { fontSize = 14 })
  bP10:SetPoint("LEFT", bP1, "RIGHT", 6, 0)

  local bMax = UI.CreateButton(ctrl, "最大(0)", 118, 38, function() setCraftQty(tsState.maxAvail) end, { fontSize = 14 })
  bMax:SetPoint("TOPRIGHT", ctrl, "TOPRIGHT", -12, -10)
  f.btnMax = bMax

  local halfW = math.floor((rightW - 56) / 2)
  local btnCraft = UI.CreateButton(ctrl, "制 造 (×1)", halfW, 46, function()
    if not tsState.selIdx or tsState.maxAvail <= 0 then return end
    if tsState.enchantMode then
      if DoTradeSkill then pcall(DoTradeSkill, tsState.selIdx, 1) end
      UI.Toast("请点击人物装备或背包中的附魔羊皮纸", 1.0, 0.85, 0.18)
    else
      if DoTradeSkill then pcall(DoTradeSkill, tsState.selIdx, tsState.craftQty) end
    end
  end, { fontSize = 16 })
  btnCraft:SetPoint("BOTTOMLEFT", ctrl, "BOTTOMLEFT", 12, 10)
  f.btnCraft = btnCraft

  local btnCraftAll = UI.CreateButton(ctrl, "全部制造", halfW, 46, function()
    if tsState.repeating then
      if StopTradeSkillRepeat then pcall(StopTradeSkillRepeat) end
      UI.Toast("已停止批量制造", 1.0, 0.72, 0.25)
      refreshTradeSkillDetail()
      return
    end
    if not tsState.selIdx or tsState.maxAvail <= 0 then return end
    setCraftQty(tsState.maxAvail)
    if DoTradeSkill then pcall(DoTradeSkill, tsState.selIdx, tsState.maxAvail) end
  end, { fontSize = 16 })
  btnCraftAll:SetPoint("BOTTOMRIGHT", ctrl, "BOTTOMRIGHT", -12, 10)
  f.btnCraftAll = btnCraftAll

  -- 右侧外挂「其他技能」快捷切换栏（宽 72px，最多 9 个 52×52 SecureActionButton）
  local rail = CreateFrame("Frame", "AnillaTradeSkillRail", f)
  rail:SetWidth(72)
  rail:SetHeight(560)
  rail:SetPoint("TOPLEFT", f, "TOPRIGHT", 4, -8)
  rail:SetBackdrop(UI.BACKDROP_WINDOW)
  rail:SetBackdropColor(0.09, 0.08, 0.075, 0.96)
  rail:SetBackdropBorderColor(0.76, 0.72, 0.66, 1)
  local rTitle = rail:CreateFontString(nil, "OVERLAY")
  UI.SetFont(rTitle, 12, "OUTLINE"); rTitle:SetTextColor(1.0, 0.84, 0.15)
  rTitle:SetPoint("TOP", rail, "TOP", 0, -10)
  rTitle:SetText("其他技能")
  f.rail = rail

  f.railBtns = {}
  for i = 1, 9 do
    local rb = CreateFrame("Button", "AnillaTradeSkillRailBtn" .. i, rail, "SecureActionButtonTemplate")
    rb:SetSize(52, 52)
    rb:SetPoint("TOP", rail, "TOP", 0, -(30 + (i - 1) * 66))
    rb:RegisterForClicks("AnyUp")

    local bg = rb:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(rb); bg:SetTexture("Interface\\Buttons\\UI-EmptySlot")
    bg:SetTexCoord(0.16, 0.84, 0.16, 0.84)

    local ic = rb:CreateTexture(nil, "ARTWORK")
    ic:SetPoint("TOPLEFT", rb, "TOPLEFT", 3, -3)
    ic:SetPoint("BOTTOMRIGHT", rb, "BOTTOMRIGHT", -3, 3)
    ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    rb.icon = ic

    local bTop = rb:CreateTexture(nil, "OVERLAY"); bTop:SetTexture("Interface\\Buttons\\WHITE8X8")
    local bBot = rb:CreateTexture(nil, "OVERLAY"); bBot:SetTexture("Interface\\Buttons\\WHITE8X8")
    local bLeft = rb:CreateTexture(nil, "OVERLAY"); bLeft:SetTexture("Interface\\Buttons\\WHITE8X8")
    local bRight = rb:CreateTexture(nil, "OVERLAY"); bRight:SetTexture("Interface\\Buttons\\WHITE8X8")
    bTop:SetPoint("TOPLEFT", rb, "TOPLEFT", 0, 0); bTop:SetPoint("TOPRIGHT", rb, "TOPRIGHT", 0, 0)
    bBot:SetPoint("BOTTOMLEFT", rb, "BOTTOMLEFT", 0, 0); bBot:SetPoint("BOTTOMRIGHT", rb, "BOTTOMRIGHT", 0, 0)
    bLeft:SetPoint("TOPLEFT", rb, "TOPLEFT", 0, 0); bLeft:SetPoint("BOTTOMLEFT", rb, "BOTTOMLEFT", 0, 0)
    bRight:SetPoint("TOPRIGHT", rb, "TOPRIGHT", 0, 0); bRight:SetPoint("BOTTOMRIGHT", rb, "BOTTOMRIGHT", 0, 0)
    rb._borders = { bTop, bBot, bLeft, bRight }
    function rb:SetBorderColor(r, g, b, a, thick)
      thick = thick or 2
      bTop:SetHeight(thick); bBot:SetHeight(thick); bLeft:SetWidth(thick); bRight:SetWidth(thick)
      for _, t in ipairs(self._borders) do t:SetVertexColor(r, g, b, a or 1) end
    end

    local sel = rb:CreateTexture(nil, "OVERLAY")
    sel:SetAllPoints(rb); sel:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    sel:SetBlendMode("ADD"); sel:SetVertexColor(1.0, 0.85, 0.15, 0.95); sel:Hide()
    rb.selGlow = sel

    local sl = rb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(sl, 11, "OUTLINE")
    sl:SetPoint("TOP", rb, "BOTTOM", 0, -1)
    rb.shortLbl = sl

    rb:SetScript("PostClick", function(self)
      local info = self._skillInfo
      if info and info.util then
        UI.Toast("已激活 [" .. info.name .. "]，可直接点击背包物品或原地施放", 1.0, 0.85, 0.18)
      end
    end)
    rb:Hide()
    f.railBtns[i] = rb
  end

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseTradeSkill then pcall(CloseTradeSkill) end
    end,
  })
  tsf = f
  return f
end

local tsevt = CreateFrame("Frame")
tsevt:RegisterEvent("TRADE_SKILL_SHOW")
tsevt:RegisterEvent("TRADE_SKILL_UPDATE")
tsevt:RegisterEvent("TRADE_SKILL_CLOSE")
tsevt:RegisterEvent("BAG_UPDATE")
tsevt:RegisterEvent("UNIT_SPELLCAST_START")
tsevt:RegisterEvent("UNIT_SPELLCAST_STOP")
tsevt:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
tsevt:RegisterEvent("SPELLS_CHANGED")
tsevt:SetScript("OnEvent", function(_, event, unit)
  if event == "TRADE_SKILL_SHOW" then
    local useNative = shouldUseAnillaTradeSkill()
    syncStockSuppress(_G.TradeSkillFrame, shouldUseAnillaTradeSkill)
    if not useNative then
      if tsf and tsf:IsShown() then tsf:Hide() end
      return
    end
    tsState.selIdx = nil
    tsState.craftQty = 1
    tsState.compareShown = false
    ensureTradeSkillFrame():Show()
    refreshTradeSkill()
  elseif event == "TRADE_SKILL_CLOSE" then
    if tsf and tsf:IsShown() then tsf:Hide() end
  elseif tsf and tsf:IsShown() then
    if (event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_INTERRUPTED") and unit ~= "player" then
      return
    end
    refreshTradeSkill()
  end
end)

--------------------------------------------------------------------------------
-- PART B: 职业 / 专业训练师双栏窗口 + 安全节流「一键全学」（策略 C：双环境直接启用）
--------------------------------------------------------------------------------
local trf = nil
local trState = {
  filter = "available", -- "available" | "unavailable" | "used"
  selIdx = nil,
  learningAll = false,
  learnTimer = 0,
  learnedCount = 0,
  lastTriedKey = nil,
  stuckCount = 0,
}

local function alwaysSuppressTrainer()
  return true
end

local function computeLearnableSummary()
  local n = GetNumTrainerServices and GetNumTrainerServices() or 0
  local cnt, totalCost, affordableCnt, affordableCost = 0, 0, 0, 0
  local money = GetMoney and GetMoney() or 0
  local running = 0
  for i = 1, n do
    local name, _, cat = GetTrainerServiceInfo(i)
    if name and cat == "available" then
      local cost = (GetTrainerServiceCost and GetTrainerServiceCost(i)) or 0
      cnt = cnt + 1
      totalCost = totalCost + cost
      if running + cost <= money then
        running = running + cost
        affordableCnt = affordableCnt + 1
        affordableCost = running
      end
    end
  end
  return cnt, totalCost, affordableCnt, affordableCost
end

if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_TRAIN_ALL"] = {
    text = "确认一键学习全部可学技能吗？\n预计学习 %d 项，共花费 %s",
    button1 = "确认全学",
    button2 = "取消",
    OnAccept = function()
      trState.learningAll = true
      trState.learnTimer = 0
      trState.learnedCount = 0
      trState.lastTriedKey = nil
      trState.stuckCount = 0
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
end

local function refreshTrainerDetail()
  if not trf then return end
  local money = GetMoney and GetMoney() or 0
  trf.moneyText:SetText("当前余额: " .. UI.FormatMoney(money))

  local cnt, totalCost, affCnt, affCost = computeLearnableSummary()
  if trState.learningAll then
    trf.btnLearnAll:SetText("正在学习中... (已学 " .. trState.learnedCount .. ")")
    trf.btnLearnAll:Disable()
    trf.hdrLearnAll:Disable()
  elseif affCnt > 0 then
    trf.btnLearnAll:SetText(string.format("一键全学 (%d项 · %s)", affCnt, UI.FormatMoney(affCost)))
    trf.btnLearnAll:Enable()
    trf.hdrLearnAll:SetText("一键全学 (" .. affCnt .. ")")
    trf.hdrLearnAll:Enable()
  elseif cnt > 0 then
    trf.btnLearnAll:SetText("金币不足 (" .. cnt .. "项可学)")
    trf.btnLearnAll:Disable()
    trf.hdrLearnAll:SetText("金币不足")
    trf.hdrLearnAll:Disable()
  else
    trf.btnLearnAll:SetText("暂无可学习技能")
    trf.btnLearnAll:Disable()
    trf.hdrLearnAll:SetText("无可学")
    trf.hdrLearnAll:Disable()
  end

  local idx = trState.selIdx
  local n = GetNumTrainerServices and GetNumTrainerServices() or 0
  if not idx or idx < 1 or idx > n then
    trf.detailViewer:Clear("请在左侧选择技能查看详情")
    trf.btnLearnOne:Disable()
    return
  end
  local name, subText, cat = GetTrainerServiceInfo(idx)
  if not name or cat == "header" then
    trf.detailViewer:Clear("请在左侧选择技能查看详情")
    trf.btnLearnOne:Disable()
    return
  end

  local lines = UI.ScanTooltip(function(tt) tt:SetTrainerService(idx) end)
  local cost = (GetTrainerServiceCost and GetTrainerServiceCost(idx)) or 0
  if #lines == 0 then
    lines[1] = { left = name .. (subText and subText ~= "" and (" (" .. subText .. ")") or ""), lr = 1, lg = 0.85, lb = 0.15, right = "" }
    local desc = GetTrainerServiceDescription and GetTrainerServiceDescription(idx)
    if desc and desc ~= "" then
      lines[#lines + 1] = { left = desc, lr = 0.92, lg = 0.88, lb = 0.78, right = "" }
    end
  end
  lines[#lines + 1] = { left = "学习费用：", lr = 0.85, lg = 0.82, lb = 0.72, right = UI.FormatMoney(cost), rr = 1, rg = 1, rb = 1 }
  trf.detailViewer:SetLines(lines)

  if cat == "available" and cost <= money and not trState.learningAll then
    trf.btnLearnOne:SetText("学习此技能 (" .. UI.FormatMoney(cost) .. ")")
    trf.btnLearnOne:Enable()
  elseif cat == "used" then
    trf.btnLearnOne:SetText("已学会")
    trf.btnLearnOne:Disable()
  elseif cat == "available" then
    trf.btnLearnOne:SetText("金币不足")
    trf.btnLearnOne:Disable()
  else
    trf.btnLearnOne:SetText("暂不可学习")
    trf.btnLearnOne:Disable()
  end
end

local function refreshTrainer()
  if not trf or not trf:IsShown() then return end
  local npc = (UnitName and UnitName("npc")) or "职业训练师"
  trf.titleText:SetText(npc)

  local n = GetNumTrainerServices and GetNumTrainerServices() or 0
  local cAvail, cUnavail, cUsed = 0, 0, 0
  local list = {}
  local firstInFilter = nil
  for i = 1, n do
    local name, subText, cat = GetTrainerServiceInfo(i)
    if name and cat ~= "header" then
      if cat == "available" then cAvail = cAvail + 1
      elseif cat == "unavailable" then cUnavail = cUnavail + 1
      elseif cat == "used" then cUsed = cUsed + 1 end
      if cat == trState.filter then
        local icon = (GetTrainerServiceIcon and GetTrainerServiceIcon(i)) or "Interface\\Icons\\INV_Misc_Book_09"
        local cost = (GetTrainerServiceCost and GetTrainerServiceCost(i)) or 0
        list[#list + 1] = { idx = i, name = name, sub = subText or "", cat = cat, icon = icon, cost = cost }
        if not firstInFilter then firstInFilter = i end
      end
    end
  end

  trf.tabAvail.label:SetText("可学习 (" .. cAvail .. ")")
  trf.tabUnavail.label:SetText("尚不可学 (" .. cUnavail .. ")")
  trf.tabUsed.label:SetText("已学会 (" .. cUsed .. ")")
  trf.tabAvail:SetActive(trState.filter == "available")
  trf.tabUnavail:SetActive(trState.filter == "unavailable")
  trf.tabUsed:SetActive(trState.filter == "used")

  -- 校验当前选中项仍在过滤结果内
  local selValid = false
  for _, e in ipairs(list) do
    if e.idx == trState.selIdx then selValid = true; break end
  end
  if not selValid then
    trState.selIdx = firstInFilter
    if firstInFilter and SelectTrainerService then pcall(SelectTrainerService, firstInFilter) end
  end

  local money = GetMoney and GetMoney() or 0
  local content = trf.listScroll.content
  local cw = (trf.listScroll:GetWidth() or 480) - 14
  local rowH = 50
  for k, e in ipairs(list) do
    local row = trf.rowPool[k]
    if not row then
      row = CreateFrame("Button", nil, content)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local slot = UI.CreateItemSlot(row, 40)
      slot:SetPoint("LEFT", row, "LEFT", 6, 0)
      slot:EnableMouse(false)
      row.slot = slot
      local nf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 14, "OUTLINE"); nf:SetJustifyH("LEFT")
      nf:SetPoint("TOPLEFT", slot, "TOPRIGHT", 8, -3)
      nf:SetPoint("RIGHT", row, "RIGHT", -112, 0)
      row.nameText = nf
      local sf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(sf, 12, ""); sf:SetJustifyH("LEFT")
      sf:SetTextColor(0.76, 0.72, 0.62)
      sf:SetPoint("BOTTOMLEFT", slot, "BOTTOMRIGHT", 8, 3)
      row.subText = sf
      local cf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cf, 13, "OUTLINE"); cf:SetJustifyH("RIGHT")
      cf:SetPoint("RIGHT", row, "RIGHT", -10, 0)
      row.costText = cf
      row:SetScript("OnClick", function(self)
        if not self._idx then return end
        trState.selIdx = self._idx
        if SelectTrainerService then pcall(SelectTrainerService, self._idx) end
        refreshTrainer()
      end)
      trf.rowPool[k] = row
    end
    row._idx = e.idx
    row:SetSize(cw, rowH)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))
    row.slot.icon:SetTexture(e.icon); row.slot.icon:Show()
    row.nameText:SetText(e.name)
    row.subText:SetText(e.sub ~= "" and e.sub or (e.cat == "used" and "已学会" or ""))
    local isSel = (trState.selIdx == e.idx)
    row:SetBackdropColor(isSel and 0.24 or 0.10, isSel and 0.19 or 0.09, isSel and 0.13 or 0.08, 0.96)
    row:SetBackdropBorderColor(isSel and 1.0 or 0.38, isSel and 0.84 or 0.34, isSel and 0.15 or 0.30, 1)
    if e.cat == "available" then
      row.nameText:SetTextColor(0.32, 0.96, 0.38)
      row.costText:SetText(UI.FormatMoney(e.cost))
      if e.cost > money then
        row.costText:SetTextColor(1.0, 0.32, 0.32)
      else
        row.costText:SetTextColor(1.0, 0.94, 0.78)
      end
    elseif e.cat == "unavailable" then
      row.nameText:SetTextColor(0.96, 0.42, 0.38)
      row.costText:SetText(UI.FormatMoney(e.cost))
      row.costText:SetTextColor(0.72, 0.56, 0.52)
    else
      row.nameText:SetTextColor(0.60, 0.58, 0.54)
      row.costText:SetText("已学会")
      row.costText:SetTextColor(0.55, 0.55, 0.55)
    end
    row:Show()
  end
  for k = #list + 1, #trf.rowPool do trf.rowPool[k]:Hide() end
  trf.listScroll:SetContentHeight(#list * (rowH + 4) + 10)
  if #list == 0 then trf.emptyText:Show() else trf.emptyText:Hide() end
  refreshTrainerDetail()
end

local function triggerLearnAllConfirm()
  local cnt, _, affCnt, affCost = computeLearnableSummary()
  if affCnt <= 0 then
    UI.Toast(cnt > 0 and "金币不足，无法一键全学" or "当前没有可学习的技能", 1.0, 0.55, 0.25)
    return
  end
  if StaticPopup_Show then
    StaticPopup_Show("ANILLA_CONFIRM_TRAIN_ALL", affCnt, UI.FormatMoney(affCost))
  end
end

local function ensureTrainerFrame()
  if trf then return trf end
  local W, H = UI.SafeSize(1060, 650)
  local f = CreateFrame("Frame", "AnillaTrainerFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 4)
  UI.ApplyWindowStyle(f, {
    title = "职业训练师",
    portraitTex = "Interface\\Icons\\INV_Misc_Book_09",
    onClose = function(self)
      trState.learningAll = false
      self:Hide()
      if CloseTrainer then pcall(CloseTrainer) end
    end,
  })

  local hdrAll = UI.CreateButton(f.header, "一键全学", 136, 36, triggerLearnAllConfirm, { fontSize = 14 })
  hdrAll:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)
  f.hdrLearnAll = hdrAll

  local leftW = math.floor((W - 34) * 0.52)
  local rightW = W - 34 - leftW

  -- 左侧筛选页签 + 列表
  f.tabAvail = UI.CreateTab(f, "可学习 (0)", 148, 34, function() trState.filter = "available"; refreshTrainer() end)
  f.tabAvail:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -66)
  f.tabUnavail = UI.CreateTab(f, "尚不可学 (0)", 148, 34, function() trState.filter = "unavailable"; refreshTrainer() end)
  f.tabUnavail:SetPoint("LEFT", f.tabAvail, "RIGHT", 6, 0)
  f.tabUsed = UI.CreateTab(f, "已学会 (0)", 132, 34, function() trState.filter = "used"; refreshTrainer() end)
  f.tabUsed:SetPoint("LEFT", f.tabUnavail, "RIGHT", 6, 0)

  local leftBox = UI.CreateInsetBox(f, false)
  leftBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -100)
  leftBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  leftBox:SetWidth(leftW)

  f.listScroll = UI.CreateScrollBox(leftBox, leftW - 14, H - 128)
  f.listScroll:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 7, -7)
  f.listScroll:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -7, 7)
  f.rowPool = {}

  local emptyT = leftBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(emptyT, 15, ""); emptyT:SetTextColor(0.72, 0.68, 0.60)
  emptyT:SetPoint("CENTER", leftBox, "CENTER", 0, 0)
  emptyT:SetText("当前分类下暂无技能")
  emptyT:Hide()
  f.emptyText = emptyT

  -- 右侧详情 + 金币 + 学习与一键全学
  local rightBox = UI.CreateInsetBox(f, false)
  rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
  rightBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  f.detailViewer = UI.CreateTooltipViewer(rightBox, rightW - 20, H - 252)
  f.detailViewer:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 10, -10)
  f.detailViewer:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -10, -10)
  f.detailViewer:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 128)

  local mText = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mText, 15, "OUTLINE"); mText:SetTextColor(1, 0.92, 0.72)
  mText:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 14, 102)
  f.moneyText = mText

  f.btnLearnOne = UI.CreateButton(rightBox, "学习此技能", rightW - 24, 44, function()
    if trState.selIdx and BuyTrainerService then
      pcall(BuyTrainerService, trState.selIdx)
    end
  end, { fontSize = 15 })
  f.btnLearnOne:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 12, 54)
  f.btnLearnOne:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -12, 54)

  f.btnLearnAll = UI.CreateButton(rightBox, "一键全学", rightW - 24, 44, triggerLearnAllConfirm, { fontSize = 15 })
  f.btnLearnAll:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 12, 8)
  f.btnLearnAll:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -12, 8)

  -- 0.08s 节流「一键全学」驱动器（每次动态重扫最新 available 索引，绝不错买！）
  f:SetScript("OnUpdate", function(self, dt)
    if not trState.learningAll then return end
    if not self:IsShown() or (InCombatLockdown and InCombatLockdown()) then
      trState.learningAll = false
      return
    end
    trState.learnTimer = trState.learnTimer + dt
    if trState.learnTimer < 0.08 then return end
    trState.learnTimer = 0

    local money = GetMoney and GetMoney() or 0
    local n = GetNumTrainerServices and GetNumTrainerServices() or 0
    local foundIdx, foundKey = nil, nil
    for i = 1, n do
      local name, sub, cat = GetTrainerServiceInfo(i)
      if name and cat == "available" then
        local cost = (GetTrainerServiceCost and GetTrainerServiceCost(i)) or 0
        if cost <= money then
          foundIdx = i
          foundKey = name .. "|" .. (sub or "")
          break
        end
      end
    end

    if not foundIdx then
      trState.learningAll = false
      UI.Toast("一键全学完成，共学习 " .. trState.learnedCount .. " 项技能", 0.35, 1.0, 0.35)
      refreshTrainer()
      return
    end

    if foundKey == trState.lastTriedKey then
      trState.stuckCount = trState.stuckCount + 1
      if trState.stuckCount >= 4 then
        trState.learningAll = false
        UI.Toast("已学习 " .. trState.learnedCount .. " 项（其余需满足前置条件）", 1.0, 0.80, 0.25)
        refreshTrainer()
        return
      end
    else
      trState.lastTriedKey = foundKey
      trState.stuckCount = 0
      trState.learnedCount = trState.learnedCount + 1
    end

    if BuyTrainerService then pcall(BuyTrainerService, foundIdx) end
    refreshTrainerDetail()
  end)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      trState.learningAll = false
      self:Hide()
      if CloseTrainer then pcall(CloseTrainer) end
    end,
  })
  trf = f
  return f
end

local trevt = CreateFrame("Frame")
trevt:RegisterEvent("TRAINER_SHOW")
trevt:RegisterEvent("TRAINER_UPDATE")
trevt:RegisterEvent("TRAINER_CLOSED")
trevt:RegisterEvent("PLAYER_MONEY")
trevt:SetScript("OnEvent", function(_, event)
  if event == "TRAINER_SHOW" then
    syncStockSuppress(_G.ClassTrainerFrame, alwaysSuppressTrainer)
    if SetTrainerServiceTypeFilter then
      pcall(SetTrainerServiceTypeFilter, "available", 1)
      pcall(SetTrainerServiceTypeFilter, "unavailable", 1)
      pcall(SetTrainerServiceTypeFilter, "used", 1)
    end
    trState.filter = "available"
    trState.selIdx = nil
    trState.learningAll = false
    ensureTrainerFrame():Show()
    refreshTrainer()
  elseif event == "TRAINER_CLOSED" then
    trState.learningAll = false
    if trf and trf:IsShown() then trf:Hide() end
  elseif trf and trf:IsShown() then
    refreshTrainer()
  end
end)
