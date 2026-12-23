-- DRWOW Mobile UI P2 · 12 地下城查找器（LFD/LFR）、就绪弹窗防误触与 PvP 战场/计分板
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红风格。
-- 共存规则（策略 C）：DragonUI 无 LFD/PvP/战绩模块，双环境常驻启用。

if ANILLA_P2_LFG_PVP_BOOTED then return end
ANILLA_P2_LFG_PVP_BOOTED = true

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

local function formatWaitSec(sec)
  sec = math.floor(tonumber(sec) or 0)
  if sec <= 0 then return "--:--" end
  local m = math.floor(sec / 60)
  local s = sec % 60
  return string.format("%02d:%02d", m, s)
end

--------------------------------------------------------------------------------
-- PART A: 地下城查找器与团队查找器（AnillaLfdFrame）+ 就绪弹窗原位放大防误触
--------------------------------------------------------------------------------
local lfdf = nil
local lfdState = {
  page = 1,          -- 1=地下城查找器, 2=团队查找器
  mode = "random",   -- "random" | "specific"
  randomId = nil,    -- 选中的随机地下城 ID
  randomList = {},   -- { { id, name, difficulty, minLvl, maxLvl } }
  specificList = {}, -- { { id, name, minLvl, maxLvl, difficulty, enabled } }
}

local function collectRandomDungeons()
  local out = {}
  local n = GetNumRandomDungeons and GetNumRandomDungeons() or 0
  local lvl = UnitLevel and UnitLevel("player") or 80
  for i = 1, n do
    local id, name, _, minLvl, maxLvl, _, _, _, _, _, _, diff = GetLFGRandomDungeonInfo(i)
    if id and name and (not minLvl or lvl >= minLvl) and (not maxLvl or maxLvl == 0 or lvl <= maxLvl) then
      out[#out + 1] = { id = id, name = name, diff = diff or 0, minLvl = minLvl or 15, maxLvl = maxLvl or 80 }
    end
  end
  return out
end

local function collectSpecificDungeons()
  local out = {}
  local order = GetLFDChoiceOrder and GetLFDChoiceOrder() or nil
  local enabledMap = GetLFDChoiceEnabledState and GetLFDChoiceEnabledState() or {}
  local lockedMap = GetLFDChoiceLockedState and GetLFDChoiceLockedState() or {}
  if type(order) == "table" and GetLFGDungeonInfo then
    for _, id in ipairs(order) do
      if type(id) == "number" and id > 0 and not lockedMap[id] then
        local name, _, minLvl, maxLvl, _, _, _, _, _, _, diff = GetLFGDungeonInfo(id)
        if name then
          out[#out + 1] = {
            id = id,
            name = name,
            minLvl = minLvl or 15,
            maxLvl = maxLvl or 80,
            diff = diff or 0,
            enabled = enabledMap[id] and true or false,
          }
        end
      end
    end
  end
  return out
end

local function refreshLfdQueueStatus()
  if not lfdf or not lfdf:IsShown() then return end
  local mode = GetLFGMode and GetLFGMode() or nil
  local isQueued = (mode == "queued" or mode == "rolecheck" or mode == "proposal")

  if isQueued then
    local hasData, _, tankNeeds, healerNeeds, dpsNeeds, _, avgWait, _, _, _, myWait, queuedTime = nil, 0, 1, 1, 3, 0, 0, 0, 0, 0, 0, 0
    if GetLFGQueueStats then
      hasData, _, tankNeeds, healerNeeds, dpsNeeds, _, avgWait, _, _, _, myWait, queuedTime = GetLFGQueueStats()
    end
    local elapsed = 0
    if queuedTime and queuedTime > 0 and GetTime then
      elapsed = math.max(0, GetTime() - queuedTime)
    end
    local est = (myWait and myWait > 0) and myWait or (avgWait or 0)
    lfdf.queueStatusText:SetText(string.format(
      "队列状态：寻找队伍中 · 已等 %s（预计 %s）",
      formatWaitSec(elapsed), formatWaitSec(est)
    ))
    lfdf.queueStatusText:SetTextColor(0.35, 1.0, 0.42)
    if hasData then
      local tGot = math.max(0, 1 - (tonumber(tankNeeds) or 1))
      local hGot = math.max(0, 1 - (tonumber(healerNeeds) or 1))
      local dGot = math.max(0, 3 - (tonumber(dpsNeeds) or 3))
      lfdf.queueRoleText:SetText(string.format("已匹配： [坦克 %d/1]   [治疗 %d/1]   [输出 %d/3]", tGot, hGot, dGot))
    else
      lfdf.queueRoleText:SetText("正在同步跨服地下城队列状态...")
    end
    lfdf.btnJoin:SetText("离开队列")
  elseif mode == "lfgparty" then
    lfdf.queueStatusText:SetText("队列状态：已在随机地下城队伍中")
    lfdf.queueStatusText:SetTextColor(0.50, 0.90, 1.0)
    lfdf.queueRoleText:SetText("若需中途补人可由队长重新加入查找器")
    lfdf.btnJoin:SetText("寻找队伍")
  else
    lfdf.queueStatusText:SetText("队列状态：未在排队")
    lfdf.queueStatusText:SetTextColor(0.84, 0.80, 0.72)
    lfdf.queueRoleText:SetText("请选择职责与地下城后点击下方按钮开始匹配")
    lfdf.btnJoin:SetText("寻 找 队 伍")
  end
end

local function refreshLfd()
  if not lfdf or not lfdf:IsShown() then return end

  -- 1. 更新三职责大圆标
  local canT, canH, canD = true, true, true
  if GetAvailableRoles then canT, canH, canD = GetAvailableRoles() end
  local _, isT, isH, isD = false, false, false, true
  if GetLFGRoles then _, isT, isH, isD = GetLFGRoles() end

  local roleInfo = {
    { btn = lfdf.roleBtns[1], can = canT, sel = isT, label = "坦克" },
    { btn = lfdf.roleBtns[2], can = canH, sel = isH, label = "治疗" },
    { btn = lfdf.roleBtns[3], can = canD, sel = isD, label = "输出" },
  }
  for _, ri in ipairs(roleInfo) do
    local b = ri.btn
    if not ri.can then
      b:Disable()
      b:SetBackdropColor(0.08, 0.08, 0.08, 0.65)
      b:SetBackdropBorderColor(0.28, 0.26, 0.24, 0.7)
      b.lbl:SetText(ri.label .. " (不可)")
      b.lbl:SetTextColor(0.45, 0.45, 0.45)
      b.chk:Hide()
      if b.icon.SetDesaturated then b.icon:SetDesaturated(true) end
    else
      b:Enable()
      if b.icon.SetDesaturated then b.icon:SetDesaturated(false) end
      if ri.sel then
        b:SetBackdropColor(0.26, 0.20, 0.10, 0.98)
        b:SetBackdropBorderColor(1.0, 0.86, 0.15, 1)
        b.lbl:SetText(ri.label .. " ✓")
        b.lbl:SetTextColor(1.0, 0.88, 0.18)
        b.chk:Show()
      else
        b:SetBackdropColor(0.11, 0.10, 0.09, 0.95)
        b:SetBackdropBorderColor(0.42, 0.38, 0.34, 1)
        b.lbl:SetText(ri.label)
        b.lbl:SetTextColor(0.86, 0.82, 0.72)
        b.chk:Hide()
      end
    end
  end

  -- 2. 随机本 vs 指定本页签
  lfdf.modeTabs[1]:SetActive(lfdState.mode == "random")
  lfdf.modeTabs[2]:SetActive(lfdState.mode == "specific")
  lfdf.bottomTabs[1]:SetActive(lfdState.page == 1)
  lfdf.bottomTabs[2]:SetActive(lfdState.page == 2)

  -- 3. 渲染左侧列表（随机本卡片列表 或 指定本多选列表）
  local content = lfdf.listScroll.content
  local cw = (lfdf.listScroll:GetWidth() or 490) - 14
  local rowH = 46

  if lfdState.mode == "random" then
    lfdState.randomList = collectRandomDungeons()
    local valid = false
    for _, d in ipairs(lfdState.randomList) do
      if d.id == lfdState.randomId then valid = true; break end
    end
    if not valid and lfdState.randomList[1] then
      lfdState.randomId = lfdState.randomList[1].id
    end
    for k, d in ipairs(lfdState.randomList) do
      local row = lfdf.rowPool[k]
      if not row then
        row = CreateFrame("Button", nil, content)
        row:SetBackdrop(UI.BACKDROP_INSET)
        local c = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(c, 16, "OUTLINE"); c:SetPoint("LEFT", row, "LEFT", 12, 0)
        row.mark = c
        local nf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 14, "OUTLINE"); nf:SetJustifyH("LEFT")
        nf:SetPoint("LEFT", row, "LEFT", 38, 0)
        nf:SetPoint("RIGHT", row, "RIGHT", -78, 0)
        row.nameText = nf
        local lf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(lf, 13, ""); lf:SetJustifyH("RIGHT")
        lf:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        row.lvlText = lf
        lfdf.rowPool[k] = row
      end
      row:SetSize(cw, rowH)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))
      local sel = (d.id == lfdState.randomId)
      row:SetBackdropColor(sel and 0.25 or 0.10, sel and 0.19 or 0.09, sel and 0.12 or 0.08, 0.96)
      row:SetBackdropBorderColor(sel and 1.0 or 0.38, sel and 0.84 or 0.34, sel and 0.15 or 0.30, 1)
      row.mark:SetText(sel and "●" or "○")
      row.mark:SetTextColor(sel and 1.0 or 0.55, sel and 0.85 or 0.52, sel and 0.15 or 0.48)
      row.nameText:SetText(d.name)
      row.nameText:SetTextColor(sel and 1.0 or 0.92, sel and 0.88 or 0.88, sel and 0.20 or 0.80)
      row.lvlText:SetText(d.diff == 1 and "|cffff9933英雄|r" or (d.minLvl .. "-" .. d.maxLvl .. "级"))
      row.lvlText:SetTextColor(0.80, 0.76, 0.68)
      row:SetScript("OnClick", function()
        lfdState.randomId = d.id
        if LFDQueueFrame_SetType then pcall(LFDQueueFrame_SetType, d.id) end
        refreshLfd()
      end)
      row:Show()
    end
    for k = #lfdState.randomList + 1, #lfdf.rowPool do lfdf.rowPool[k]:Hide() end
    lfdf.listScroll:SetContentHeight(#lfdState.randomList * (rowH + 4) + 10)
  else
    lfdState.specificList = collectSpecificDungeons()
    for k, d in ipairs(lfdState.specificList) do
      local row = lfdf.rowPool[k]
      if not row then
        row = CreateFrame("Button", nil, content)
        row:SetBackdrop(UI.BACKDROP_INSET)
        local c = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(c, 16, "OUTLINE"); c:SetPoint("LEFT", row, "LEFT", 12, 0)
        row.mark = c
        local nf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 14, ""); nf:SetJustifyH("LEFT")
        nf:SetPoint("LEFT", row, "LEFT", 38, 0)
        nf:SetPoint("RIGHT", row, "RIGHT", -78, 0)
        row.nameText = nf
        local lf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(lf, 13, ""); lf:SetJustifyH("RIGHT")
        lf:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        row.lvlText = lf
        lfdf.rowPool[k] = row
      end
      row:SetSize(cw, rowH)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))
      local on = d.enabled
      row:SetBackdropColor(on and 0.22 or 0.10, on and 0.18 or 0.09, on and 0.12 or 0.08, 0.96)
      row:SetBackdropBorderColor(on and 0.95 or 0.36, on and 0.80 or 0.33, on and 0.18 or 0.29, 1)
      row.mark:SetText(on and "☑" or "☐")
      row.mark:SetTextColor(on and 0.35 or 0.65, on and 1.0 or 0.62, on and 0.38 or 0.56)
      row.nameText:SetText(d.name .. (d.diff == 1 and " |cffff9933(英雄)|r" or ""))
      row.nameText:SetTextColor(0.95, 0.92, 0.85)
      row.lvlText:SetText(d.maxLvl .. "级")
      row.lvlText:SetTextColor(0.76, 0.72, 0.64)
      row:SetScript("OnClick", function()
        if SetLFGDungeonEnabled then pcall(SetLFGDungeonEnabled, d.id, not on) end
        refreshLfd()
      end)
      row:Show()
    end
    for k = #lfdState.specificList + 1, #lfdf.rowPool do lfdf.rowPool[k]:Hide() end
    lfdf.listScroll:SetContentHeight(#lfdState.specificList * (rowH + 4) + 10)
  end

  -- 4. 右侧奖励预览卡
  if lfdState.mode == "random" and lfdState.randomId then
    local titleStr = "随机地下城"
    for _, d in ipairs(lfdState.randomList) do
      if d.id == lfdState.randomId then titleStr = d.name; break end
    end
    lfdf.rewardTitle:SetText(titleStr)
    local doneToday, moneyBase, _, xpBase, _, numRew = false, 0, 0, 0, 0, 0
    if GetLFGDungeonRewards then
      doneToday, moneyBase, _, xpBase, _, numRew = GetLFGDungeonRewards(lfdState.randomId)
    end
    local lines = {}
    lines[#lines + 1] = doneToday and "|cff99ee99今日首次随机奖励已领取（后续仍可获常规纹章）|r" or "|cffffd100每日首次完成随机本额外奖励：|r"
    if (moneyBase or 0) > 0 then
      lines[#lines + 1] = "  · 金币奖励：" .. UI.FormatMoney(moneyBase)
    end
    if (xpBase or 0) > 0 then
      lines[#lines + 1] = "  · 经验奖励：" .. tostring(xpBase) .. " XP"
    end
    for r = 1, math.min(4, numRew or 0) do
      local rName, rTex, rCnt = nil, nil, nil
      if GetLFGDungeonRewardInfo then
        rName, rTex, rCnt = GetLFGDungeonRewardInfo(lfdState.randomId, r)
      end
      local slot = lfdf.rewardSlots[r]
      if rName and slot then
        slot.icon:SetTexture(rTex or "Interface\\Icons\\INV_Misc_Token_ArgentDawn")
        slot.icon:Show()
        slot.countText:SetText((rCnt or 1) > 1 and tostring(rCnt) or "")
        slot.lbl:SetText(rName)
        slot:Show()
      elseif slot then
        slot:Hide()
      end
    end
    for r = (numRew or 0) + 1, 4 do
      if lfdf.rewardSlots[r] then lfdf.rewardSlots[r]:Hide() end
    end
    lfdf.rewardDesc:SetText(table.concat(lines, "\n"))
  else
    local selCnt = 0
    for _, d in ipairs(lfdState.specificList) do if d.enabled then selCnt = selCnt + 1 end end
    lfdf.rewardTitle:SetText("指定地下城匹配")
    lfdf.rewardDesc:SetText("已在左侧勾选 " .. selCnt .. " 个地下城。\n指定地下城不享随机本额外每日纹章，但可精准刷目标装备与任务。")
    for r = 1, 4 do if lfdf.rewardSlots[r] then lfdf.rewardSlots[r]:Hide() end end
  end

  refreshLfdQueueStatus()
end

local function ensureLfdFrame()
  if lfdf then return lfdf end
  local W, H = UI.SafeSize(1140, 668)
  local f = CreateFrame("Frame", "AnillaLfdFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 12)
  UI.ApplyWindowStyle(f, {
    title = "地下城查找器",
    portraitTex = "Interface\\Icons\\INV_Misc_Eye_01",
    onClose = function(self) self:Hide() end,
  })

  local leftW = math.floor((W - 34) * 0.51)
  local rightW = W - 34 - leftW

  -- 左上：三职责大圆标选择框
  local roleBox = UI.CreateInsetBox(f, false)
  roleBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  roleBox:SetSize(leftW, 124)

  local rTitle = roleBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(rTitle, 15, "OUTLINE"); rTitle:SetTextColor(1, 0.84, 0.15)
  rTitle:SetPoint("TOP", roleBox, "TOP", 0, -8)
  rTitle:SetText("1. 选择你的职责")

  f.roleBtns = {}
  local rDefs = {
    { key = "tank",   label = "坦克", icon = "Interface\\Icons\\Ability_Defend" },
    { key = "healer", label = "治疗", icon = "Interface\\Icons\\Spell_Holy_FlashHeal" },
    { key = "dps",    label = "输出", icon = "Interface\\Icons\\INV_Sword_27" },
  }
  local rw = math.floor((leftW - 40) / 3)
  for i, rd in ipairs(rDefs) do
    local rb = CreateFrame("Button", nil, roleBox)
    rb:SetSize(rw, 82)
    rb:SetPoint("TOPLEFT", roleBox, "TOPLEFT", 12 + (i - 1) * (rw + 8), -32)
    rb:SetBackdrop(UI.BACKDROP_INSET)
    local ic = rb:CreateTexture(nil, "ARTWORK")
    ic:SetSize(44, 44); ic:SetPoint("TOP", rb, "TOP", 0, -8)
    ic:SetTexture(rd.icon); ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    rb.icon = ic
    local chk = rb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(chk, 18, "OUTLINE"); chk:SetTextColor(0.35, 1.0, 0.35)
    chk:SetPoint("TOPRIGHT", rb, "TOPRIGHT", -6, -4); chk:SetText("✓"); chk:Hide()
    rb.chk = chk
    local lb = rb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(lb, 14, "OUTLINE")
    lb:SetPoint("BOTTOM", rb, "BOTTOM", 0, 6); lb:SetText(rd.label)
    rb.lbl = lb
    rb:SetScript("OnClick", function()
      local lead, t, h, d = false, false, false, false
      if GetLFGRoles then lead, t, h, d = GetLFGRoles() end
      if rd.key == "tank" then t = not t
      elseif rd.key == "healer" then h = not h
      else d = not d end
      if SetLFGRoles then pcall(SetLFGRoles, lead, t, h, d) end
      refreshLfd()
    end)
    f.roleBtns[i] = rb
  end

  -- 左中：随机地下城 / 指定地下城 切换
  f.modeTabs = {}
  local m1 = UI.CreateTab(f, "随机地下城", math.floor((leftW - 8) / 2), 36, function()
    lfdState.mode = "random"
    if lfdState.randomId and LFDQueueFrame_SetType then pcall(LFDQueueFrame_SetType, lfdState.randomId) end
    refreshLfd()
  end)
  m1:SetPoint("TOPLEFT", roleBox, "BOTTOMLEFT", 0, -8)
  local m2 = UI.CreateTab(f, "指定地下城", math.floor((leftW - 8) / 2), 36, function()
    lfdState.mode = "specific"
    if LFDQueueFrame_SetType then pcall(LFDQueueFrame_SetType, "specific") end
    refreshLfd()
  end)
  m2:SetPoint("LEFT", m1, "RIGHT", 8, 0)
  f.modeTabs = { m1, m2 }

  local listBox = UI.CreateInsetBox(f, false)
  listBox:SetPoint("TOPLEFT", m1, "BOTTOMLEFT", 0, -6)
  listBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  listBox:SetWidth(leftW)
  f.listScroll = UI.CreateScrollBox(listBox, leftW - 14, H - 270)
  f.listScroll:SetPoint("TOPLEFT", listBox, "TOPLEFT", 7, -7)
  f.listScroll:SetPoint("BOTTOMRIGHT", listBox, "BOTTOMRIGHT", -7, 7)
  f.rowPool = {}

  -- 右侧：奖励预览卡 + 队列实时状态 + 寻找队伍大按钮
  local rewBox = UI.CreateInsetBox(f, false)
  rewBox:SetPoint("TOPLEFT", roleBox, "TOPRIGHT", 10, 0)
  rewBox:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -68)
  rewBox:SetHeight(270)

  f.rewardTitle = rewBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.rewardTitle, 18, "OUTLINE"); f.rewardTitle:SetTextColor(1, 0.86, 0.15)
  f.rewardTitle:SetPoint("TOP", rewBox, "TOP", 0, -14)

  f.rewardDesc = rewBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.rewardDesc, 14, ""); f.rewardDesc:SetTextColor(0.92, 0.88, 0.78)
  f.rewardDesc:SetJustifyH("LEFT"); f.rewardDesc:SetWordWrap(true)
  f.rewardDesc:SetPoint("TOPLEFT", rewBox, "TOPLEFT", 16, -46)
  f.rewardDesc:SetPoint("RIGHT", rewBox, "RIGHT", -16, 0)

  f.rewardSlots = {}
  for r = 1, 4 do
    local sl = UI.CreateItemSlot(rewBox, 50)
    sl:SetPoint("BOTTOMLEFT", rewBox, "BOTTOMLEFT", 18 + (r - 1) * 124, 34)
    sl:EnableMouse(false)
    local lb = rewBox:CreateFontString(nil, "OVERLAY")
    UI.SetFont(lb, 12, ""); lb:SetTextColor(0.92, 0.88, 0.76)
    lb:SetPoint("TOP", sl, "BOTTOM", 0, -4)
    lb:SetWidth(116)
    sl.lbl = lb
    sl:Hide()
    f.rewardSlots[r] = sl
  end

  local qBox = UI.CreateInsetBox(f, false)
  qBox:SetPoint("TOPLEFT", rewBox, "BOTTOMLEFT", 0, -10)
  qBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  f.queueStatusText = qBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.queueStatusText, 16, "OUTLINE")
  f.queueStatusText:SetPoint("TOP", qBox, "TOP", 0, -28)

  f.queueRoleText = qBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.queueRoleText, 14, ""); f.queueRoleText:SetTextColor(0.90, 0.86, 0.76)
  f.queueRoleText:SetPoint("TOP", f.queueStatusText, "BOTTOM", 0, -14)

  local hintT = qBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(hintT, 13, ""); hintT:SetTextColor(0.70, 0.66, 0.58)
  hintT:SetPoint("TOP", f.queueRoleText, "BOTTOM", 0, -18)
  hintT:SetText("提示：排队中关闭此窗口不会取消队列，可随时重开查看进度")

  f.btnJoin = UI.CreateButton(qBox, "寻 找 队 伍", math.min(360, rightW - 40), 52, function()
    local mode = GetLFGMode and GetLFGMode() or nil
    if mode == "queued" or mode == "rolecheck" then
      if LeaveLFG then pcall(LeaveLFG) end
      UI.Toast("已离开地下城队列", 1.0, 0.78, 0.25)
      refreshLfd()
      return
    end
    local _, t, h, d = GetLFGRoles and GetLFGRoles()
    if not (t or h or d) then
      UI.Toast("请至少勾选一项职责（坦克 / 治疗 / 输出）", 1.0, 0.45, 0.30)
      return
    end
    if lfdState.mode == "random" and lfdState.randomId then
      if LFDQueueFrame_SetType then pcall(LFDQueueFrame_SetType, lfdState.randomId) end
      if ClearAllLFGDungeons then pcall(ClearAllLFGDungeons) end
      if SetLFGDungeon then pcall(SetLFGDungeon, lfdState.randomId) end
    end
    if LFDQueueFrame_Join then
      pcall(LFDQueueFrame_Join)
    elseif JoinLFG then
      pcall(JoinLFG, LE_LFG_CATEGORY_LFD or 1)
    end
    refreshLfd()
  end, { fontSize = 17 })
  f.btnJoin:SetPoint("BOTTOM", qBox, "BOTTOM", 0, 26)

  -- 底部梯形页签（含一键跳转 PvP 战场）
  f.bottomTabs = {}
  local bt1 = UI.CreateTab(f, "地下城查找器", 156, 36, function() lfdState.page = 1; refreshLfd() end)
  bt1:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18, 4)
  local bt2 = UI.CreateTab(f, "PvP 战场", 142, 36, function()
    f:Hide()
    if UI.TogglePvp then UI.TogglePvp() end
  end)
  bt2:SetPoint("LEFT", bt1, "RIGHT", 8, 0)
  f.bottomTabs = { bt1, bt2 }

  f._timer = 0
  f:SetScript("OnUpdate", function(self, dt)
    if not self:IsShown() then return end
    self._timer = self._timer + dt
    if self._timer >= 1.0 then
      self._timer = 0
      refreshLfdQueueStatus()
    end
  end)

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  lfdf = f
  return f
end

-- 原生排本就绪弹窗 LFGDungeonReadyDialog 原位放大与拉开按钮间距，防手滑误点离开队列！
local function enhanceLfgReadyDialog()
  local dlg = _G.LFGDungeonReadyDialog
  if not dlg or dlg.__anillaEnhanced then return end
  dlg.__anillaEnhanced = true
  dlg:HookScript("OnShow", function(self)
    pcall(function()
      self:SetClampedToScreen(true)
      self:ClearAllPoints()
      self:SetPoint("CENTER", UIParent, "CENTER", 0, 56)
      local bEnter = _G.LFGDungeonReadyDialogEnterDungeonButton
      local bLeave = _G.LFGDungeonReadyDialogLeaveQueueButton
      if bEnter and bLeave then
        bEnter:SetSize(156, 46)
        bLeave:SetSize(140, 46)
        bEnter:ClearAllPoints()
        bLeave:ClearAllPoints()
        bEnter:SetPoint("BOTTOMRIGHT", self, "BOTTOM", -22, 18)
        bLeave:SetPoint("BOTTOMLEFT", self, "BOTTOM", 22, 18)
      end
    end)
  end)
end
enhanceLfgReadyDialog()

--------------------------------------------------------------------------------
-- PART B: PvP 战场排队、荣誉与竞技场战绩 + 战场计分板宽表（AnillaPvpFrame）
--------------------------------------------------------------------------------
local pvpf = nil
local pvpState = {
  tab = 1,          -- 1=战场排队, 2=荣誉与竞技场, 3=当前战场计分板
  selBg = 1,
  scoreFaction = nil, -- nil=全部, 0=部落, 1=联盟
}

local function refreshPvpScoreTab()
  if not pvpf then return end
  local n = GetNumBattlefieldScores and GetNumBattlefieldScores() or 0
  local content = pvpf.scoreScroll.content
  local cw = (pvpf.scoreScroll:GetWidth() or 1060) - 14
  local rowH = 42
  local shown = 0
  for i = 1, n do
    local name, kb, hk, deaths, honor, faction, _, race, class, classToken, dmg, heal = GetBattlefieldScore(i)
    if name and (pvpState.scoreFaction == nil or faction == pvpState.scoreFaction) then
      shown = shown + 1
      local row = pvpf.scorePool[shown]
      if not row then
        row = CreateFrame("Frame", nil, content)
        row:SetBackdrop(UI.BACKDROP_INSET)
        local nf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 14, "OUTLINE"); nf:SetJustifyH("LEFT")
        nf:SetPoint("LEFT", row, "LEFT", 12, 0); nf:SetWidth(240)
        row.nameText = nf
        local sf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(sf, 13, ""); sf:SetJustifyH("RIGHT")
        sf:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        row.statsText = sf
        pvpf.scorePool[shown] = row
      end
      row:SetSize(cw, rowH)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((shown - 1) * (rowH + 3)))
      if faction == 0 then
        row:SetBackdropColor(0.20, 0.08, 0.08, 0.94)
        row:SetBackdropBorderColor(0.55, 0.24, 0.24, 1)
      else
        row:SetBackdropColor(0.08, 0.13, 0.22, 0.94)
        row:SetBackdropBorderColor(0.26, 0.42, 0.65, 1)
      end
      local cc = (RAID_CLASS_COLORS and classToken and RAID_CLASS_COLORS[classToken]) or nil
      row.nameText:SetText(name .. " (" .. (class or "") .. ")")
      if cc then row.nameText:SetTextColor(cc.r, cc.g, cc.b) else row.nameText:SetTextColor(1, 1, 1) end
      row.statsText:SetText(string.format(
        "击杀:%d   荣誉击杀:%d   死亡:%d   伤害:%d   治疗:%d   荣誉:+%d",
        kb or 0, hk or 0, deaths or 0, dmg or 0, heal or 0, honor or 0
      ))
      row.statsText:SetTextColor(0.95, 0.92, 0.82)
      row:Show()
    end
  end
  for k = shown + 1, #pvpf.scorePool do pvpf.scorePool[k]:Hide() end
  pvpf.scoreScroll:SetContentHeight(shown * (rowH + 3) + 10)
  if shown == 0 then pvpf.scoreEmpty:Show() else pvpf.scoreEmpty:Hide() end
end

local function refreshPvp()
  if not pvpf or not pvpf:IsShown() then return end
  for i = 1, 3 do pvpf.tabs[i]:SetActive(pvpState.tab == i) end
  if pvpState.tab == 1 then pvpf.bgPane:Show() else pvpf.bgPane:Hide() end
  if pvpState.tab == 2 then pvpf.honorPane:Show() else pvpf.honorPane:Hide() end
  if pvpState.tab == 3 then pvpf.scorePane:Show() else pvpf.scorePane:Hide() end

  if pvpState.tab == 1 then
    local n = GetNumBattlegroundTypes and GetNumBattlegroundTypes() or 0
    local bgs = {}
    for i = 1, n do
      local name, canEnter, isHoliday, isRandom, bgId = GetBattlegroundInfo(i)
      if name then
        bgs[#bgs + 1] = { idx = i, name = name, canEnter = canEnter, holiday = isHoliday, random = isRandom, bgId = bgId }
      end
    end
    if pvpState.selBg > #bgs then pvpState.selBg = 1 end
    local content = pvpf.bgScroll.content
    local cw = (pvpf.bgScroll:GetWidth() or 480) - 14
    local rowH = 54
    for k, bg in ipairs(bgs) do
      local row = pvpf.bgPool[k]
      if not row then
        row = CreateFrame("Button", nil, content)
        row:SetBackdrop(UI.BACKDROP_INSET)
        local nf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 15, "OUTLINE"); nf:SetJustifyH("LEFT")
        nf:SetPoint("LEFT", row, "LEFT", 14, 0)
        row.nameText = nf
        local tf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(tf, 13, "OUTLINE"); tf:SetJustifyH("RIGHT")
        tf:SetPoint("RIGHT", row, "RIGHT", -12, 0)
        row.tagText = tf
        pvpf.bgPool[k] = row
      end
      row:SetSize(cw, rowH)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))
      local sel = (pvpState.selBg == k)
      row:SetBackdropColor(sel and 0.25 or 0.10, sel and 0.19 or 0.09, sel and 0.12 or 0.08, 0.96)
      row:SetBackdropBorderColor(sel and 1.0 or 0.38, sel and 0.84 or 0.34, sel and 0.15 or 0.30, 1)
      row.nameText:SetText(bg.name)
      row.nameText:SetTextColor(bg.canEnter and 1.0 or 0.55, bg.canEnter and 0.90 or 0.55, bg.canEnter and 0.35 or 0.55)
      if bg.holiday then
        row.tagText:SetText("|cff44ff44[节日双倍]|r")
      elseif bg.random then
        row.tagText:SetText("|cffffd100[随机奖励]|r")
      elseif not bg.canEnter then
        row.tagText:SetText("|cffff5555等级不足|r")
      else
        row.tagText:SetText("可排队")
        row.tagText:SetTextColor(0.80, 0.78, 0.70)
      end
      row:SetScript("OnClick", function()
        pvpState.selBg = k
        if RequestBattlegroundInstanceInfo then pcall(RequestBattlegroundInstanceInfo, bg.idx) end
        refreshPvp()
      end)
      row:Show()
    end
    for k = #bgs + 1, #pvpf.bgPool do pvpf.bgPool[k]:Hide() end
    pvpf.bgScroll:SetContentHeight(#bgs * (rowH + 4) + 10)

    local sel = bgs[pvpState.selBg]
    pvpf.bgDetailTitle:SetText(sel and sel.name or "请选择战场")
    -- 汇总当前所有战场排队状态（最多 3 个槽位）
    local qLines = {}
    for q = 1, (MAX_BATTLEFIELD_QUEUES or 3) do
      if GetBattlefieldStatus then
        local status, mapName = GetBattlefieldStatus(q)
        if status and status ~= "none" then
          local stLabel = (status == "queued" and "|cffffd100排队中|r")
            or (status == "confirm" and "|cff44ff44就绪可进入!|r")
            or (status == "active" and "|cff55ccff激战中|r") or status
          qLines[#qLines + 1] = string.format("队列 %d：%s — %s", q, mapName or "战场", stLabel)
        end
      end
    end
    if #qLines == 0 then qLines[1] = "当前未加入任何战场队列" end
    pvpf.bgQueueInfo:SetText(table.concat(qLines, "\n"))
    if sel and sel.canEnter then
      pvpf.btnJoinSolo:Enable()
      local isLead = (IsPartyLeader and IsPartyLeader()) or (IsRaidLeader and IsRaidLeader())
      if isLead then pvpf.btnJoinGroup:Enable() else pvpf.btnJoinGroup:Disable() end
    else
      pvpf.btnJoinSolo:Disable()
      pvpf.btnJoinGroup:Disable()
    end
  elseif pvpState.tab == 2 then
    local honor = GetHonorCurrency and GetHonorCurrency() or 0
    local arena = GetArenaCurrency and GetArenaCurrency() or 0
    local todayHK, todayHonor = 0, 0
    if GetPVPSessionStats then todayHK, todayHonor = GetPVPSessionStats() end
    local yHK, yHonor = 0, 0
    if GetPVPYesterdayStats then yHK, yHonor = GetPVPYesterdayStats() end
    local lifeHK = GetPVPLifetimeStats and select(1, GetPVPLifetimeStats()) or 0

    local txt = string.format(
      "|cffffd100当前荣誉点数：|r %d       |cff55ccff竞技场点数：|r %d\n\n"
        .. "今日荣誉击杀：%d    （估算荣誉：+%d）\n"
        .. "昨日荣誉击杀：%d    （获得荣誉：+%d）\n"
        .. "生涯总荣誉击杀：%d\n\n"
        .. "|cffffd100— 竞技场战队 —|r\n",
      honor, arena, todayHK or 0, todayHonor or 0, yHK or 0, yHonor or 0, lifeHK or 0
    )
    for ti = 1, 3 do
      local tName, tSize, tRating, tWeekPlayed, tWeekWins = nil, nil, nil, nil, nil
      if GetArenaTeam then tName, tSize, tRating, tWeekPlayed, tWeekWins = GetArenaTeam(ti) end
      if tName then
        txt = txt .. string.format("  · [%dv%d] %s — 等级: %d · 本周 %d 胜 / %d 场\n",
          tSize or 2, tSize or 2, tName, tRating or 0, tWeekWins or 0, tWeekPlayed or 0)
      else
        txt = txt .. string.format("  · [%dv%d] 未加入战队\n", ti == 1 and 2 or (ti == 2 and 3 or 5), ti == 1 and 2 or (ti == 2 and 3 or 5))
      end
    end
    pvpf.honorText:SetText(txt)
  else
    refreshPvpScoreTab()
  end
end

local function ensurePvpFrame()
  if pvpf then return pvpf end
  local W, H = UI.SafeSize(1140, 668)
  local f = CreateFrame("Frame", "AnillaPvpFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 12)
  UI.ApplyWindowStyle(f, {
    title = "PvP · 战场与荣誉",
    portraitTex = "Interface\\Icons\\INV_BannerPVP_02",
    onClose = function(self) self:Hide() end,
  })

  -- 1. 战场排队页
  local bp = CreateFrame("Frame", nil, f)
  bp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  bp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  f.bgPane = bp

  local leftW = math.floor((W - 34) * 0.46)
  local lBox = UI.CreateInsetBox(bp, false)
  lBox:SetPoint("TOPLEFT", bp, "TOPLEFT", 0, 0)
  lBox:SetPoint("BOTTOMLEFT", bp, "BOTTOMLEFT", 0, 0)
  lBox:SetWidth(leftW)
  f.bgScroll = UI.CreateScrollBox(lBox, leftW - 14, H - 96)
  f.bgScroll:SetPoint("TOPLEFT", lBox, "TOPLEFT", 7, -7)
  f.bgScroll:SetPoint("BOTTOMRIGHT", lBox, "BOTTOMRIGHT", -7, 7)
  f.bgPool = {}

  local rBox = UI.CreateInsetBox(bp, false)
  rBox:SetPoint("TOPLEFT", lBox, "TOPRIGHT", 10, 0)
  rBox:SetPoint("BOTTOMRIGHT", bp, "BOTTOMRIGHT", 0, 0)

  f.bgDetailTitle = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.bgDetailTitle, 20, "OUTLINE"); f.bgDetailTitle:SetTextColor(1, 0.86, 0.15)
  f.bgDetailTitle:SetPoint("TOP", rBox, "TOP", 0, -24)

  f.bgQueueInfo = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.bgQueueInfo, 15, ""); f.bgQueueInfo:SetTextColor(0.92, 0.88, 0.78)
  f.bgQueueInfo:SetJustifyH("LEFT"); f.bgQueueInfo:SetWordWrap(true)
  f.bgQueueInfo:SetPoint("TOPLEFT", rBox, "TOPLEFT", 24, -76)
  f.bgQueueInfo:SetPoint("RIGHT", rBox, "RIGHT", -24, 0)

  f.btnJoinSolo = UI.CreateButton(rBox, "单人加入战场", 220, 48, function()
    if JoinBattlefield then pcall(JoinBattlefield, 0) end
    UI.Toast("已申请单人加入战场队列", 0.35, 1.0, 0.35)
    refreshPvp()
  end, { fontSize = 16 })
  f.btnJoinSolo:SetPoint("BOTTOMLEFT", rBox, "BOTTOMLEFT", 24, 24)

  f.btnJoinGroup = UI.CreateButton(rBox, "小队加入", 170, 48, function()
    if JoinBattlefield then pcall(JoinBattlefield, 0, 1) end
    UI.Toast("已申请小队加入战场队列", 0.35, 1.0, 0.35)
    refreshPvp()
  end, { fontSize = 15 })
  f.btnJoinGroup:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -24, 24)

  -- 2. 荣誉与竞技场页
  local hp = UI.CreateInsetBox(f, false)
  hp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  hp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  hp:Hide()
  f.honorPane = hp

  f.honorText = hp:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.honorText, 16, ""); f.honorText:SetTextColor(0.95, 0.92, 0.82)
  f.honorText:SetJustifyH("LEFT"); f.honorText:SetWordWrap(true)
  f.honorText:SetPoint("TOPLEFT", hp, "TOPLEFT", 28, -28)
  f.honorText:SetPoint("RIGHT", hp, "RIGHT", -28, 0)

  -- 3. 战场计分板页
  local sp = UI.CreateInsetBox(f, false)
  sp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  sp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  sp:Hide()
  f.scorePane = sp

  local fAll = UI.CreateButton(sp, "全部阵营", 104, 34, function() pvpState.scoreFaction = nil; refreshPvpScoreTab() end, { fontSize = 13 })
  fAll:SetPoint("TOPLEFT", sp, "TOPLEFT", 12, -10)
  local fAli = UI.CreateButton(sp, "联盟", 88, 34, function() pvpState.scoreFaction = 1; refreshPvpScoreTab() end, { fontSize = 13 })
  fAli:SetPoint("LEFT", fAll, "RIGHT", 8, 0)
  local fHrd = UI.CreateButton(sp, "部落", 88, 34, function() pvpState.scoreFaction = 0; refreshPvpScoreTab() end, { fontSize = 13 })
  fHrd:SetPoint("LEFT", fAli, "RIGHT", 8, 0)

  local bLeaveBg = UI.CreateButton(sp, "离开战场", 120, 34, function()
    if LeaveBattlefield then pcall(LeaveBattlefield) end
  end, { fontSize = 13, danger = true })
  bLeaveBg:SetPoint("TOPRIGHT", sp, "TOPRIGHT", -12, -10)

  f.scoreScroll = UI.CreateScrollBox(sp, W - 38, H - 146)
  f.scoreScroll:SetPoint("TOPLEFT", sp, "TOPLEFT", 8, -52)
  f.scoreScroll:SetPoint("BOTTOMRIGHT", sp, "BOTTOMRIGHT", -8, 8)
  f.scorePool = {}

  local sEmpty = sp:CreateFontString(nil, "OVERLAY")
  UI.SetFont(sEmpty, 15, ""); sEmpty:SetTextColor(0.72, 0.68, 0.60)
  sEmpty:SetPoint("CENTER", f.scoreScroll, "CENTER", 0, 0)
  sEmpty:SetText("当前不在战场中，进入战场后可在此查看完整战绩")
  f.scoreEmpty = sEmpty

  -- 底部页签
  f.tabs = {}
  local tDefs = { "战场排队", "荣誉与竞技场", "战场计分板" }
  for i = 1, 3 do
    local tb = UI.CreateTab(f, tDefs[i], 150, 36, function() pvpState.tab = i; refreshPvp() end)
    tb:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18 + (i - 1) * 156, 4)
    f.tabs[i] = tb
  end
  local bToLfd = UI.CreateTab(f, "地下城查找器", 150, 36, function()
    f:Hide()
    if UI.ToggleLfd then UI.ToggleLfd() end
  end)
  bToLfd:SetPoint("LEFT", f.tabs[3], "RIGHT", 14, 0)

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  pvpf = f
  return f
end

--------------------------------------------------------------------------------
-- 入口接管（策略 C：双环境直接生效）
--------------------------------------------------------------------------------
function UI.ToggleLfd()
  local lvl = UnitLevel and UnitLevel("player") or 80
  local minLvl = SHOW_LFD_LEVEL or 15
  if lvl < minLvl then
    UI.Toast("需要达到 " .. minLvl .. " 级才能解锁地下城查找器", 1.0, 0.82, 0.1)
    return
  end
  local f = ensureLfdFrame()
  if f:IsShown() then
    f:Hide()
  else
    syncStockSuppress(_G.LFDParentFrame, alwaysTrue)
    f:Show()
    refreshLfd()
  end
end

function UI.TogglePvp(tabIdx)
  local lvl = UnitLevel and UnitLevel("player") or 80
  local minLvl = SHOW_PVP_LEVEL or 10
  if lvl < minLvl then
    UI.Toast("需要达到 " .. minLvl .. " 级才能解锁 PvP 面板", 1.0, 0.82, 0.1)
    return
  end
  local f = ensurePvpFrame()
  if f:IsShown() and (not tabIdx or pvpState.tab == tabIdx) then
    f:Hide()
  else
    syncStockSuppress(_G.PVPParentFrame, alwaysTrue)
    if tabIdx then pvpState.tab = tabIdx end
    if RequestBattlegroundInstanceInfo then pcall(RequestBattlegroundInstanceInfo, pvpState.selBg or 1) end
    f:Show()
    refreshPvp()
  end
end

_G.ToggleLFDParentFrame = function() UI.ToggleLfd() end
_G.TogglePVPFrame = function() UI.TogglePvp() end

local lpevt = CreateFrame("Frame")
lpevt:RegisterEvent("LFG_UPDATE")
lpevt:RegisterEvent("LFG_PROPOSAL_SHOW")
lpevt:RegisterEvent("LFG_PROPOSAL_UPDATE")
lpevt:RegisterEvent("LFG_QUEUE_STATUS_UPDATE")
lpevt:RegisterEvent("UPDATE_BATTLEFIELD_STATUS")
lpevt:RegisterEvent("UPDATE_BATTLEFIELD_SCORE")
lpevt:RegisterEvent("HONOR_CURRENCY_UPDATE")
lpevt:RegisterEvent("ARENA_TEAM_UPDATE")
lpevt:SetScript("OnEvent", function(_, event)
  if event == "LFG_PROPOSAL_SHOW" then
    enhanceLfgReadyDialog()
  end
  if lfdf and lfdf:IsShown() then refreshLfd() end
  if pvpf and pvpf:IsShown() then refreshPvp() end
end)
