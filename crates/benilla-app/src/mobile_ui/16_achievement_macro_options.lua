-- DRWOW Mobile UI P3 · 16 成就与统计、宏编辑器（防软键盘遮挡 + 放入技能栏）及系统设置热区放大
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红与暖羊皮纸风格。
-- 共存规则（策略 C）：DragonUI 无成就/宏/系统设置改造模块，双环境常驻启用；兼容 DragonUI objectivetracker 成就跳转。

if ANILLA_P3_ACH_MACRO_OPT_BOOTED then return end
ANILLA_P3_ACH_MACRO_OPT_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local INK_R, INK_G, INK_B = 0.17, 0.11, 0.05

--------------------------------------------------------------------------------
-- PART A: 成就与角色统计双栏羊皮纸宽窗（AnillaAchievementFrame）
--------------------------------------------------------------------------------
local achf = nil
local achState = {
  tab = 1,          -- 1=成就, 2=角色统计
  catId = 0,        -- 0=总览/最近完成, >0=分类 ID
  query = "",
  filter = 0,       -- 0=全部, 1=已完成, 2=未完成
  expandedId = nil, -- 当前展开查看子条件的成就 ID
}

local ACH_FILTER_LABELS = { [0] = "全部成就 ▼", [1] = "已完成 ▼", [2] = "未完成 ▼" }

local function collectAchievementsForView()
  local list = {}
  local qlow = string.lower(achState.query or "")
  local function pushId(id)
    if not id or not GetAchievementInfo then return end
    local aid, name, points, completed, month, day, year, desc, _, icon, rewardText = GetAchievementInfo(id)
    if not aid or not name then return end
    if achState.filter == 1 and not completed then return end
    if achState.filter == 2 and completed then return end
    if qlow ~= "" then
      local hay = string.lower(name .. " " .. (desc or ""))
      if not string.find(hay, qlow, 1, true) then return end
    end
    list[#list + 1] = {
      id = aid, name = name, points = points or 0, completed = completed and true or false,
      dateStr = completed and string.format("%02d/%02d/%02d", year or 0, month or 0, day or 0) or nil,
      desc = desc or "", icon = icon or "Interface\\Icons\\Achievement_General", reward = rewardText or "",
    }
  end

  if achState.tab == 2 then
    -- 角色统计
    local cat = achState.catId
    local n = (cat and cat > 0 and GetCategoryNumAchievements and GetCategoryNumAchievements(cat)) or 0
    for i = 1, n do
      local id, name = GetAchievementInfo(cat, i)
      if id and name then
        if qlow == "" or string.find(string.lower(name), qlow, 1, true) then
          local val = (GetStatistic and GetStatistic(id)) or "--"
          list[#list + 1] = { id = id, name = name, statVal = tostring(val) }
        end
      end
    end
    return list
  end

  if qlow ~= "" then
    -- 全分类模糊搜索（上限 80 条防卡顿）
    local cats = GetCategoryList and GetCategoryList() or {}
    for _, cid in ipairs(cats) do
      local n = GetCategoryNumAchievements and GetCategoryNumAchievements(cid) or 0
      for i = 1, n do
        local id = GetAchievementInfo(cid, i)
        pushId(id)
        if #list >= 80 then return list end
      end
    end
    return list
  end

  if achState.catId == 0 then
    if GetLatestCompletedAchievements then
      local ids = { GetLatestCompletedAchievements() }
      for _, id in ipairs(ids) do pushId(id) end
    end
    if #list == 0 and GetCategoryList then
      local cats = GetCategoryList()
      if cats and cats[1] then
        local n = GetCategoryNumAchievements and GetCategoryNumAchievements(cats[1]) or 0
        for i = 1, math.min(40, n) do
          local id = GetAchievementInfo(cats[1], i)
          pushId(id)
        end
      end
    end
    return list
  end

  local n = GetCategoryNumAchievements and GetCategoryNumAchievements(achState.catId) or 0
  for i = 1, n do
    local id = GetAchievementInfo(achState.catId, i)
    pushId(id)
  end
  return list
end

local function refreshAchievements()
  if not achf or not achf:IsShown() then return end
  local pts = GetTotalAchievementPoints and GetTotalAchievementPoints() or 0
  achf.titleText:SetText("成就 · 总点数 " .. tostring(pts))
  achf.btnFilter:SetText(ACH_FILTER_LABELS[achState.filter] or "全部成就 ▼")
  achf.tabs[1]:SetActive(achState.tab == 1)
  achf.tabs[2]:SetActive(achState.tab == 2)

  -- 左侧分类列表
  local cats = {}
  if achState.tab == 1 then
    cats[1] = { id = 0, name = "总览 / 最近完成", parent = -1 }
    local raw = GetCategoryList and GetCategoryList() or {}
    for _, cid in ipairs(raw) do
      local cname, parentId = GetCategoryInfo and GetCategoryInfo(cid)
      if cname then
        cats[#cats + 1] = { id = cid, name = (parentId and parentId ~= -1 and ("  · " .. cname) or cname), parent = parentId or -1 }
      end
    end
  else
    local raw = GetStatisticsCategoryList and GetStatisticsCategoryList() or {}
    for _, cid in ipairs(raw) do
      local cname, parentId = GetCategoryInfo and GetCategoryInfo(cid)
      if cname then
        cats[#cats + 1] = { id = cid, name = (parentId and parentId ~= -1 and ("  · " .. cname) or cname), parent = parentId or -1 }
      end
    end
    if achState.catId == 0 and cats[1] then achState.catId = cats[1].id end
  end

  local cc = achf.catScroll.content
  local cw = (achf.catScroll:GetWidth() or 210) - 12
  for k, c in ipairs(cats) do
    local btn = achf.catPool[k]
    if not btn then
      btn = CreateFrame("Button", nil, cc)
      btn:SetBackdrop(UI.BACKDROP_INSET)
      local fs = btn:CreateFontString(nil, "OVERLAY")
      UI.SetFont(fs, 13, ""); fs:SetJustifyH("LEFT")
      fs:SetPoint("LEFT", btn, "LEFT", 8, 0); fs:SetPoint("RIGHT", btn, "RIGHT", -6, 0)
      btn.lbl = fs
      achf.catPool[k] = btn
    end
    btn:SetSize(cw, 36)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", cc, "TOPLEFT", 0, -((k - 1) * 40))
    local act = (achState.catId == c.id)
    btn:SetBackdropColor(act and 0.25 or 0.10, act and 0.19 or 0.09, act and 0.12 or 0.08, 0.96)
    btn:SetBackdropBorderColor(act and 1.0 or 0.36, act and 0.84 or 0.32, act and 0.15 or 0.28, 1)
    btn.lbl:SetText(c.name)
    btn.lbl:SetTextColor(act and 1.0 or 0.88, act and 0.88 or 0.82, act and 0.18 or 0.68)
    btn:SetScript("OnClick", function()
      achState.catId = c.id
      achState.expandedId = nil
      refreshAchievements()
    end)
    btn:Show()
  end
  for k = #cats + 1, #achf.catPool do achf.catPool[k]:Hide() end
  achf.catScroll:SetContentHeight(#cats * 40 + 8)

  -- 右侧成就大卡片 / 统计行
  local items = collectAchievementsForView()
  local rc = achf.listScroll.content
  local rw = (achf.listScroll:GetWidth() or 860) - 14
  local y = 0

  for k, a in ipairs(items) do
    local card = achf.cardPool[k]
    if not card then
      card = CreateFrame("Button", nil, rc)
      card:SetBackdrop(UI.BACKDROP_INSET)
      local sl = UI.CreateItemSlot(card, 50); sl:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -10); sl:EnableMouse(false)
      card.slot = sl
      local tf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(tf, 16, "OUTLINE"); tf:SetJustifyH("LEFT")
      tf:SetPoint("TOPLEFT", sl, "TOPRIGHT", 12, -2); tf:SetPoint("RIGHT", card, "RIGHT", -90, 0)
      card.titleText = tf
      local df = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(df, 13, ""); df:SetJustifyH("LEFT"); df:SetWordWrap(true)
      df:SetPoint("TOPLEFT", tf, "BOTTOMLEFT", 0, -4); df:SetPoint("RIGHT", card, "RIGHT", -90, 0)
      card.descText = df
      local pf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(pf, 18, "OUTLINE"); pf:SetJustifyH("RIGHT")
      pf:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, -14)
      card.ptsText = pf
      local mf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(mf, 12, ""); mf:SetJustifyH("LEFT")
      mf:SetPoint("TOPLEFT", df, "BOTTOMLEFT", 0, -6); mf:SetPoint("RIGHT", card, "RIGHT", -220, 0)
      card.metaText = mf
      local cf = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cf, 13, ""); cf:SetJustifyH("LEFT"); cf:SetWordWrap(true)
      cf:SetPoint("TOPLEFT", card, "TOPLEFT", 72, -88); cf:SetPoint("RIGHT", card, "RIGHT", -16, 0)
      card.critText = cf
      local bTrack = UI.CreateButton(card, "追踪", 78, 30, nil, { fontSize = 12 })
      bTrack:SetPoint("TOPRIGHT", card, "TOPRIGHT", -104, -52)
      card.btnTrack = bTrack
      local bChat = UI.CreateButton(card, "发聊天", 78, 30, nil, { fontSize = 12 })
      bChat:SetPoint("TOPRIGHT", card, "TOPRIGHT", -16, -52)
      card.btnChat = bChat
      achf.cardPool[k] = card
    end

    if achState.tab == 2 then
      local h = 42
      card:SetSize(rw, h)
      card:ClearAllPoints()
      card:SetPoint("TOPLEFT", rc, "TOPLEFT", 0, -y)
      card:SetBackdropColor(0.95, 0.89, 0.72, 0.96)
      card:SetBackdropBorderColor(0.55, 0.42, 0.24, 1)
      card.slot:Hide()
      card.titleText:ClearAllPoints()
      card.titleText:SetPoint("LEFT", card, "LEFT", 14, 0)
      card.titleText:SetText(a.name); card.titleText:SetTextColor(INK_R, INK_G, INK_B)
      card.descText:SetText("")
      card.metaText:SetText("")
      card.critText:SetText("")
      card.ptsText:SetText(a.statVal); card.ptsText:SetTextColor(0.18, 0.10, 0.04)
      card.btnTrack:Hide(); card.btnChat:Hide()
      card:SetScript("OnClick", nil)
      card:Show()
      y = y + h + 4
    else
      card.slot:Show()
      card.slot.icon:SetTexture(a.icon); card.slot.icon:Show()
      card.titleText:ClearAllPoints()
      card.titleText:SetPoint("TOPLEFT", card.slot, "TOPRIGHT", 12, -2)
      card.titleText:SetPoint("RIGHT", card, "RIGHT", -90, 0)
      card.titleText:SetText(a.name)
      card.descText:SetText(a.desc)
      card.ptsText:SetText(a.points .. "点")

      local tracked = IsTrackedAchievement and IsTrackedAchievement(a.id)
      card.btnTrack:SetText(tracked and "取消追踪" or "追踪")
      card.btnTrack:Show()
      card.btnChat:Show()
      card.btnTrack:SetScript("OnClick", function()
        if tracked then
          if RemoveTrackedAchievement then pcall(RemoveTrackedAchievement, a.id) end
        else
          if AddTrackedAchievement then pcall(AddTrackedAchievement, a.id) end
        end
        refreshAchievements()
      end)
      card.btnChat:SetScript("OnClick", function()
        if GetAchievementLink and ChatEdit_InsertLink then
          local lk = GetAchievementLink(a.id)
          if lk then
            if ANILLA_FOCUS_CHAT then ANILLA_FOCUS_CHAT() end
            ChatEdit_InsertLink(lk)
          end
        end
      end)

      if a.completed then
        card:SetBackdropColor(0.96, 0.89, 0.68, 0.98)
        card:SetBackdropBorderColor(0.86, 0.66, 0.16, 1)
        card.titleText:SetTextColor(0.32, 0.16, 0.02)
        card.descText:SetTextColor(INK_R, INK_G, INK_B)
        card.ptsText:SetTextColor(0.75, 0.45, 0.02)
        card.metaText:SetText("完成于 " .. (a.dateStr or "") .. (a.reward ~= "" and ("  ·  " .. a.reward) or ""))
        card.metaText:SetTextColor(0.16, 0.48, 0.14)
      else
        card:SetBackdropColor(0.88, 0.82, 0.66, 0.96)
        card:SetBackdropBorderColor(0.50, 0.40, 0.26, 1)
        card.titleText:SetTextColor(0.24, 0.15, 0.08)
        card.descText:SetTextColor(0.28, 0.19, 0.10)
        card.ptsText:SetTextColor(0.45, 0.36, 0.24)
        card.metaText:SetText("未完成（轻点卡片展开子条件）" .. (a.reward ~= "" and ("  ·  " .. a.reward) or ""))
        card.metaText:SetTextColor(0.45, 0.30, 0.16)
      end

      -- 展开子条件列表
      local extraH = 0
      if achState.expandedId == a.id and GetAchievementNumCriteria then
        local nc = GetAchievementNumCriteria(a.id) or 0
        if nc > 0 then
          local clines = {}
          for ci = 1, math.min(24, nc) do
            local cDesc, _, cDone, qty, req, _, _, _, qtyStr = GetAchievementCriteriaInfo(a.id, ci)
            if cDesc and cDesc ~= "" then
              local mark = cDone and "|cff147a14✓ |r" or "|cff665544○ |r"
              local prog = (qtyStr and qtyStr ~= "" and (" (" .. qtyStr .. ")"))
                or (req and req > 1 and string.format(" (%d/%d)", qty or 0, req)) or ""
              clines[#clines + 1] = mark .. cDesc .. prog
            end
          end
          card.critText:SetText(table.concat(clines, "\n"))
          card.critText:SetTextColor(INK_R, INK_G, INK_B)
          card.critText:Show()
          extraH = math.max(24, #clines * 18 + 12)
        else
          card.critText:Hide()
        end
      else
        card.critText:Hide()
      end

      local h = 92 + extraH
      card:SetSize(rw, h)
      card:ClearAllPoints()
      card:SetPoint("TOPLEFT", rc, "TOPLEFT", 0, -y)
      card:SetScript("OnClick", function()
        achState.expandedId = (achState.expandedId == a.id) and nil or a.id
        refreshAchievements()
      end)
      card:Show()
      y = y + h + 6
    end
  end
  for k = #items + 1, #achf.cardPool do achf.cardPool[k]:Hide() end
  achf.listScroll:SetContentHeight(math.max(40, y + 10))
  if #items == 0 then achf.emptyText:Show() else achf.emptyText:Hide() end
end

local function ensureAchievementFrame()
  if achf then return achf end
  local W, H = UI.SafeSize(1200, 672)
  local f = CreateFrame("Frame", "AnillaAchievementFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 12)
  UI.ApplyWindowStyle(f, {
    title = "成就",
    portraitTex = "Interface\\Icons\\Achievement_General",
    onClose = function(self) self:Hide() end,
  })

  local sb = CreateFrame("EditBox", "AnillaAchSearchBox", f.header)
  sb:SetSize(230, 34)
  sb:SetPoint("RIGHT", f.closeBtn, "LEFT", -144, 0)
  sb:SetAutoFocus(false)
  sb:SetBackdrop(UI.BACKDROP_INSET)
  sb:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  sb:SetTextInsets(8, 8, 0, 0)
  UI.SetFont(sb, 14, ""); sb:SetTextColor(1, 1, 1)
  sb:SetScript("OnTextChanged", function(self) achState.query = self:GetText() or ""; refreshAchievements() end)
  sb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  f.btnFilter = UI.CreateButton(f.header, "全部成就 ▼", 122, 34, function()
    achState.filter = (achState.filter + 1) % 3
    refreshAchievements()
  end, { fontSize = 13 })
  f.btnFilter:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  local catW = 236
  local cBox = UI.CreateInsetBox(f, false)
  cBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  cBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  cBox:SetWidth(catW)
  f.catScroll = UI.CreateScrollBox(cBox, catW - 14, H - 96)
  f.catScroll:SetPoint("TOPLEFT", cBox, "TOPLEFT", 7, -7)
  f.catScroll:SetPoint("BOTTOMRIGHT", cBox, "BOTTOMRIGHT", -7, 7)
  f.catPool = {}

  local listW = W - 34 - catW
  local rBox = UI.CreateInsetBox(f, true)
  rBox:SetPoint("TOPLEFT", cBox, "TOPRIGHT", 10, 0)
  rBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  f.listScroll = UI.CreateScrollBox(rBox, listW - 14, H - 96)
  f.listScroll:SetPoint("TOPLEFT", rBox, "TOPLEFT", 7, -7)
  f.listScroll:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -7, 7)
  f.cardPool = {}

  local em = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(em, 15, ""); em:SetTextColor(INK_R, INK_G, INK_B)
  em:SetPoint("CENTER", rBox, "CENTER", 0, 0)
  em:SetText("未找到匹配的成就")
  f.emptyText = em

  f.tabs = {}
  local t1 = UI.CreateTab(f, "成 就", 136, 36, function() achState.tab = 1; achState.catId = 0; refreshAchievements() end)
  t1:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18, 4)
  local t2 = UI.CreateTab(f, "角色统计", 136, 36, function() achState.tab = 2; achState.catId = 0; refreshAchievements() end)
  t2:SetPoint("LEFT", t1, "RIGHT", 8, 0)
  f.tabs = { t1, t2 }

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  achf = f
  return f
end

function UI.ToggleAchievements(jumpId)
  local f = ensureAchievementFrame()
  if not jumpId and f:IsShown() then
    f:Hide()
    return
  end
  if AchievementFrame and AchievementFrame:IsShown() then AchievementFrame:Hide() end
  if jumpId then
    achState.tab = 1
    if GetAchievementCategory then
      local cid = GetAchievementCategory(jumpId)
      if cid then achState.catId = cid end
    end
    achState.expandedId = jumpId
  end
  f:Show()
  refreshAchievements()
end

_G.ToggleAchievementFrame = function() UI.ToggleAchievements() end
_G.AchievementFrame_ToggleAchievementFrame = function() UI.ToggleAchievements() end
_G.AchievementFrame_SelectAchievement = function(id) UI.ToggleAchievements(id) end

--------------------------------------------------------------------------------
-- PART B: 宏命令编辑器（AnillaMacroFrame，编辑区置顶防软键盘遮挡 + 放入技能栏）
--------------------------------------------------------------------------------
local macf = nil
local iconPicker = nil
local macState = {
  perChar = false, -- false=通用宏 (1..36), true=角色专用宏 (37..54)
  selIdx = nil,
  selIconIdx = 1,
}

if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_DEL_MACRO"] = {
    text = "确定永久删除宏 [%s] 吗？",
    button1 = "确认删除",
    button2 = "取消",
    OnAccept = function(self, idx)
      if idx and DeleteMacro and not (InCombatLockdown and InCombatLockdown()) then
        pcall(DeleteMacro, idx)
        macState.selIdx = nil
      end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true,
  }
end

local function refreshMacro()
  if not macf or not macf:IsShown() then return end
  local nGlobal, nPerChar = 0, 0
  if GetNumMacros then nGlobal, nPerChar = GetNumMacros() end
  nGlobal = nGlobal or 0; nPerChar = nPerChar or 0

  macf.tabGlobal.label:SetText("通用宏 (" .. nGlobal .. "/36)")
  macf.tabChar.label:SetText("角色宏 (" .. nPerChar .. "/18)")
  macf.tabGlobal:SetActive(not macState.perChar)
  macf.tabChar:SetActive(macState.perChar)

  local base = macState.perChar and 36 or 0
  local count = macState.perChar and nPerChar or nGlobal
  local firstIdx = (count > 0) and (base + 1) or nil
  if not macState.selIdx or macState.selIdx <= base or macState.selIdx > (base + count) then
    macState.selIdx = firstIdx
  end

  local sc = macf.gridScroll.content
  local aw = (macf.gridScroll:GetWidth() or 420) - 12
  local cell, gap = 66, 8
  local cols = math.max(5, math.floor((aw + gap) / (cell + gap)))
  for k = 1, count do
    local idx = base + k
    local name, tex = GetMacroInfo(idx)
    local btn = macf.gridPool[k]
    if not btn then
      btn = UI.CreateItemSlot(sc, cell)
      local nm = btn:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nm, 12, "OUTLINE"); nm:SetTextColor(1, 0.98, 0.90)
      nm:SetPoint("BOTTOM", btn, "BOTTOM", 0, 3); nm:SetWidth(cell - 4)
      btn.nameLbl = nm
      macf.gridPool[k] = btn
    end
    local c = (k - 1) % cols
    local r = math.floor((k - 1) / cols)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", sc, "TOPLEFT", c * (cell + gap), -(r * (cell + gap)))
    btn.icon:SetTexture(tex or "Interface\\Icons\\INV_Misc_QuestionMark")
    btn.icon:Show()
    btn.nameLbl:SetText(name or "")
    if macState.selIdx == idx then
      btn.selGlow:Show()
      btn:SetBorderColor(1.0, 0.85, 0.15, 1, 3)
    else
      btn.selGlow:Hide()
      btn:SetBorderColor(0.45, 0.40, 0.34, 1, 2)
    end
    btn:SetScript("OnClick", function() macState.selIdx = idx; refreshMacro() end)
    btn:SetScript("OnDragStart", function()
      if InCombatLockdown and InCombatLockdown() then UI.Toast("战斗中无法修改动作条", 1, 0.35, 0.25); return end
      if PickupMacro then
        macState.selIdx = idx
        pcall(PickupMacro, idx)
        if UI.BeginSpellDragHide then
          pcall(UI.BeginSpellDragHide, name or ("宏 #" .. idx))
        else
          macf:Hide()
        end
      end
    end)
    btn:Show()
  end
  for k = count + 1, #macf.gridPool do macf.gridPool[k]:Hide() end
  macf.gridScroll:SetContentHeight(math.max(1, math.ceil(count / cols)) * (cell + gap) + 10)

  local inCombat = InCombatLockdown and InCombatLockdown()
  if macState.selIdx then
    local name, tex, body = GetMacroInfo(macState.selIdx)
    macf.iconBtn.icon:SetTexture(tex or "Interface\\Icons\\INV_Misc_QuestionMark")
    macf.iconBtn.icon:Show()
    macf.nameBox:SetText(name or "")
    macf.bodyBox:SetText(body or "")
    macf.lenText:SetText(tostring(#(body or "")) .. " / 255")
    if inCombat then
      macf.btnSave:Disable(); macf.btnDel:Disable(); macf.btnPutBar:Disable()
    else
      macf.btnSave:Enable(); macf.btnDel:Enable(); macf.btnPutBar:Enable()
    end
  else
    macf.iconBtn.icon:Hide()
    macf.nameBox:SetText("")
    macf.bodyBox:SetText("")
    macf.lenText:SetText("0 / 255")
    macf.btnSave:Disable(); macf.btnDel:Disable(); macf.btnPutBar:Disable()
  end
end

local function openMacroIconPicker()
  if not iconPicker then
    local p = CreateFrame("Frame", "AnillaMacroIconPicker", UIParent)
    p:SetSize(640, 480)
    p:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
    UI.ApplyWindowStyle(p, {
      title = "选择宏图标",
      portrait = false,
      strata = "DIALOG",
      onClose = function(self) self:Hide() end,
    })
    p:SetFrameLevel(90)
    p.scroll = UI.CreateScrollBox(p, 616, 404)
    p.scroll:SetPoint("TOPLEFT", p, "TOPLEFT", 12, -64)
    p.scroll:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -12, 12)
    p.pool = {}
    p:Hide()
    iconPicker = p
  end
  local n = math.min(240, GetNumMacroIcons and GetNumMacroIcons() or 0)
  local sc = iconPicker.scroll.content
  local cell, gap, cols = 52, 6, 10
  for i = 1, n do
    local tex = GetMacroIconInfo and GetMacroIconInfo(i)
    local b = iconPicker.pool[i]
    if not b then
      b = UI.CreateItemSlot(sc, cell)
      iconPicker.pool[i] = b
    end
    local c = (i - 1) % cols
    local r = math.floor((i - 1) / cols)
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", sc, "TOPLEFT", c * (cell + gap), -(r * (cell + gap)))
    if tex then b.icon:SetTexture(tex); b.icon:Show() end
    b:SetScript("OnClick", function()
      macState.selIconIdx = i
      if macState.selIdx and EditMacro and not (InCombatLockdown and InCombatLockdown()) then
        pcall(EditMacro, macState.selIdx, macf.nameBox:GetText(), i, macf.bodyBox:GetText())
      end
      iconPicker:Hide()
      refreshMacro()
    end)
    b:Show()
  end
  for i = n + 1, #iconPicker.pool do iconPicker.pool[i]:Hide() end
  iconPicker.scroll:SetContentHeight(math.max(1, math.ceil(n / cols)) * (cell + gap) + 10)
  iconPicker:Show()
end

local function ensureMacroFrame()
  if macf then return macf end
  local W, H = UI.SafeSize(1260, 700)
  local f = CreateFrame("Frame", "AnillaMacroFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 4)
  UI.ApplyWindowStyle(f, {
    title = "宏命令编辑器",
    portraitTex = "Interface\\Icons\\INV_Misc_Book_06",
    onClose = function(self) self:Hide() end,
  })

  local bNew = UI.CreateButton(f.header, "新 建 宏", 124, 38, function()
    if InCombatLockdown and InCombatLockdown() then UI.Toast("战斗中无法新建宏", 1, 0.35, 0.25); return end
    if CreateMacro then
      local ok, idx = pcall(CreateMacro, "新宏", 1, "#showtooltip\n/cast ", macState.perChar and 1 or nil)
      if ok and idx then
        macState.selIdx = idx
        UI.Toast("已新建宏，请在右侧编辑命令", 0.35, 1.0, 0.35)
        refreshMacro()
      else
        UI.Toast("宏数量已达上限或创建失败", 1.0, 0.45, 0.30)
      end
    end
  end, { fontSize = 16 })
  bNew:SetPoint("RIGHT", f.closeBtn, "LEFT", -12, 0)

  local leftW = math.floor((W - 36) * 0.38)
  local rightW = W - 36 - leftW

  f.tabGlobal = UI.CreateTab(f, "通用宏", math.floor((leftW - 6) / 2), 40, function() macState.perChar = false; refreshMacro() end)
  f.tabGlobal:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
  UI.SetFont(f.tabGlobal.label, 15, "OUTLINE")
  f.tabChar = UI.CreateTab(f, "角色宏", math.floor((leftW - 6) / 2), 40, function() macState.perChar = true; refreshMacro() end)
  f.tabChar:SetPoint("LEFT", f.tabGlobal, "RIGHT", 6, 0)
  UI.SetFont(f.tabChar.label, 15, "OUTLINE")

  local lBox = UI.CreateInsetBox(f, false)
  lBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -108)
  lBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 14)
  lBox:SetWidth(leftW)
  f.gridScroll = UI.CreateScrollBox(lBox, leftW - 14, H - 136)
  f.gridScroll:SetPoint("TOPLEFT", lBox, "TOPLEFT", 7, -7)
  f.gridScroll:SetPoint("BOTTOMRIGHT", lBox, "BOTTOMRIGHT", -7, 7)
  f.gridPool = {}

  -- 右栏：大幅放大所有输入框、图标与按钮，编辑区置于上半屏防软键盘遮挡！
  local rBox = UI.CreateInsetBox(f, false)
  rBox:SetPoint("TOPLEFT", lBox, "TOPRIGHT", 12, 42)
  rBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)

  f.iconBtn = UI.CreateItemSlot(rBox, 64)
  f.iconBtn:SetPoint("TOPLEFT", rBox, "TOPLEFT", 14, -14)
  f.iconBtn:SetScript("OnClick", openMacroIconPicker)

  local nb = CreateFrame("EditBox", "AnillaMacroNameBox", rBox)
  nb:SetSize(math.max(200, rightW - 324), 44)
  nb:SetPoint("LEFT", f.iconBtn, "RIGHT", 12, 0)
  nb:SetAutoFocus(false); nb:SetMaxLetters(16)
  nb:SetBackdrop(UI.BACKDROP_INSET)
  nb:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  nb:SetTextInsets(10, 10, 0, 0)
  UI.SetFont(nb, 17, ""); nb:SetTextColor(1, 1, 1)
  nb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  f.nameBox = nb

  f.btnSave = UI.CreateButton(rBox, "保 存", 104, 44, function()
    if not macState.selIdx or (InCombatLockdown and InCombatLockdown()) then return end
    nb:ClearFocus(); f.bodyBox:ClearFocus()
    if EditMacro then
      pcall(EditMacro, macState.selIdx, nb:GetText() or "宏", nil, f.bodyBox:GetText() or "")
      UI.Toast("宏已保存！", 0.35, 1.0, 0.35)
      refreshMacro()
    end
  end, { fontSize = 16 })
  f.btnSave:SetPoint("LEFT", nb, "RIGHT", 10, 0)

  f.btnDel = UI.CreateButton(rBox, "删 除", 96, 44, function()
    if not macState.selIdx then return end
    local mName = GetMacroInfo and GetMacroInfo(macState.selIdx) or "宏"
    if StaticPopup_Show then StaticPopup_Show("ANILLA_CONFIRM_DEL_MACRO", mName, nil, macState.selIdx) end
  end, { fontSize = 16, danger = true })
  f.btnDel:SetPoint("LEFT", f.btnSave, "RIGHT", 8, 0)

  -- 多行宏正文输入框（置顶上半区，大字体清晰可读）
  local bFrame = UI.CreateInsetBox(rBox, false)
  bFrame:SetPoint("TOPLEFT", rBox, "TOPLEFT", 14, -88)
  bFrame:SetPoint("TOPRIGHT", rBox, "TOPRIGHT", -14, -88)
  bFrame:SetHeight(236)

  local bodyEb = CreateFrame("EditBox", "AnillaMacroBodyBox", bFrame)
  bodyEb:SetMultiLine(true); bodyEb:SetAutoFocus(false); bodyEb:SetMaxLetters(255)
  bodyEb:SetPoint("TOPLEFT", bFrame, "TOPLEFT", 12, -10)
  bodyEb:SetPoint("BOTTOMRIGHT", bFrame, "BOTTOMRIGHT", -12, 28)
  UI.SetFont(bodyEb, 17, ""); bodyEb:SetTextColor(1, 0.96, 0.86)
  bodyEb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  bodyEb:SetScript("OnTextChanged", function(self)
    f.lenText:SetText(tostring(#(self:GetText() or "")) .. " / 255")
  end)
  f.bodyBox = bodyEb

  f.lenText = bFrame:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.lenText, 14, ""); f.lenText:SetTextColor(0.76, 0.72, 0.64)
  f.lenText:SetPoint("BOTTOMRIGHT", bFrame, "BOTTOMRIGHT", -12, 6)

  -- 常用宏语句一键插入（2行×3列大按钮 + 16pt 清晰中英标注，彻底消除小号英文糊字）
  local snips = {
    { "显示图标 #showtooltip", "#showtooltip\n" },
    { "施放技能 /cast",        "/cast " },
    { "使用物品 /use",         "/use " },
    { "切换目标 /target",      "/target " },
    { "焦点目标 [@focus]",     "[@focus] " },
    { "停止施法 /stopcasting", "/stopcasting\n" },
  }
  local gapX, gapY = 10, 10
  local sw = math.floor((rightW - 28 - gapX * 2) / 3)
  for i, sn in ipairs(snips) do
    local col = (i - 1) % 3
    local row = math.floor((i - 1) / 3)
    local sb = UI.CreateButton(rBox, sn[1], sw, 44, function()
      bodyEb:Insert(sn[2])
    end, { fontSize = 16 })
    sb:SetPoint("TOPLEFT", bFrame, "BOTTOMLEFT", col * (sw + gapX), -14 - row * (44 + gapY))
  end

  local hint = rBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(hint, 14, ""); hint:SetTextColor(0.80, 0.76, 0.66)
  hint:SetPoint("BOTTOM", rBox, "BOTTOM", 0, 82)
  hint:SetText("提示：点左上图标可换图；点下方「放入技能栏」会自动收起面板，落槽后自动恢复")

  f.btnPutBar = UI.CreateButton(rBox, "放 入 技 能 栏", math.min(400, rightW - 40), 52, function()
    if not macState.selIdx then return end
    if InCombatLockdown and InCombatLockdown() then UI.Toast("战斗中无法修改动作条", 1, 0.35, 0.25); return end
    nb:ClearFocus(); bodyEb:ClearFocus()
    local mName = (GetMacroInfo and GetMacroInfo(macState.selIdx)) or ("宏 #" .. tostring(macState.selIdx))
    if PickupMacro then
      local ok = pcall(PickupMacro, macState.selIdx)
      if ok then
        -- 立即主动触发拖放收起（不再被动依赖引擎是否发射 CURSOR_UPDATE），放好或取消后自动恢复宏面板
        if UI.BeginSpellDragHide then
          pcall(UI.BeginSpellDragHide, mName)
        else
          f:Hide()
        end
      end
    end
  end, { fontSize = 18 })
  f.btnPutBar:SetPoint("BOTTOM", rBox, "BOTTOM", 0, 18)

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  macf = f
  return f
end

function UI.ToggleMacros()
  local f = ensureMacroFrame()
  if f:IsShown() then
    f:Hide()
  else
    if MacroFrame and MacroFrame:IsShown() then MacroFrame:Hide() end
    f:Show()
    refreshMacro()
  end
end

local function installMacroOverrides()
  _G.ShowMacroFrame = function() UI.ToggleMacros() end
  if MacroFrame and MacroFrame.HookScript and not MacroFrame.__anillaMacroRedirect then
    MacroFrame.__anillaMacroRedirect = true
    MacroFrame:HookScript("OnShow", function(self)
      self:Hide()
      UI.ToggleMacros()
    end)
  end
end
installMacroOverrides()

--------------------------------------------------------------------------------
-- PART B2: 手游化 ESC 系统菜单（AnillaGameMenuFrame，双栏大触控网格取代原版窄长菜单）
--------------------------------------------------------------------------------
local gmFrame = nil

local function refreshGameMenuState()
  if not gmFrame then return end
  if gmFrame.btnPerf then
    gmFrame.btnPerf:SetText(ANILLA_PERF_ENABLED and "性能监控：开" or "性能监控：关")
  end
  if gmFrame.btnDui then
    if _G.DragonUI and _G.DragonUI.ToggleOptionsUI then
      gmFrame.btnDui:Show()
    else
      gmFrame.btnDui:Hide()
    end
  end
end
UI.RefreshGameMenu = refreshGameMenuState

local function ensureGameMenuFrame()
  if gmFrame then
    refreshGameMenuState()
    return gmFrame
  end
  local W, H = UI.SafeSize(840, 560)
  local f = CreateFrame("Frame", "AnillaGameMenuFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 8)
  UI.ApplyWindowStyle(f, {
    title = "系统菜单",
    portraitTex = "Interface\\Icons\\Trade_Engineering",
    headerH = 54,
    strata = "DIALOG",
    onClose = function(self) self:Hide() end,
  })
  f:SetFrameLevel(70)

  local function closeSelf()
    f:Hide()
  end

  local colW = math.floor((W - 44) / 2)
  local btnH = 50
  local gapY = 10
  local startY = -74

  local leftItems = {
    { "画 面 选 项", function()
      closeSelf()
      if VideoOptionsFrame then VideoOptionsFrame:Show()
      elseif GameMenuButtonOptions and GameMenuButtonOptions.Click then pcall(GameMenuButtonOptions.Click, GameMenuButtonOptions) end
    end },
    { "声 音 设 置", function()
      closeSelf()
      if AudioOptionsFrame then AudioOptionsFrame:Show()
      elseif GameMenuButtonSoundOptions and GameMenuButtonSoundOptions.Click then pcall(GameMenuButtonSoundOptions.Click, GameMenuButtonSoundOptions) end
    end },
    { "界 面 设 置", function()
      closeSelf()
      if InterfaceOptionsFrame_Show then pcall(InterfaceOptionsFrame_Show)
      elseif InterfaceOptionsFrame then InterfaceOptionsFrame:Show()
      elseif GameMenuButtonUIOptions and GameMenuButtonUIOptions.Click then pcall(GameMenuButtonUIOptions.Click, GameMenuButtonUIOptions) end
    end },
    { "宏 命 令 设 置", function()
      closeSelf()
      UI.ToggleMacros()
    end },
    { "按 键 设 置", function()
      closeSelf()
      if KeyBindingFrame_LoadUI then pcall(KeyBindingFrame_LoadUI) end
      if KeyBindingFrame then KeyBindingFrame:Show()
      elseif GameMenuButtonKeybindings and GameMenuButtonKeybindings.Click then pcall(GameMenuButtonKeybindings.Click, GameMenuButtonKeybindings) end
    end },
    { "帮 助 与 客 服", function()
      closeSelf()
      if ToggleHelpFrame then pcall(ToggleHelpFrame)
      elseif HelpFrame then HelpFrame:Show() end
    end },
  }

  local rightItems = {
    { "编 辑 HUD 布 局", function()
      closeSelf()
      ANILLA_EDIT_HUD_REQUESTED = true
    end },
    { "视 角 与 显 示 设 置", function()
      closeSelf()
      if ANILLA_OPEN_CAMERA_SETTINGS then pcall(ANILLA_OPEN_CAMERA_SETTINGS) end
    end },
    { "画 质 与 性 能 设 置", function()
      closeSelf()
      if ANILLA_OPEN_GRAPHICS_SETTINGS then pcall(ANILLA_OPEN_GRAPHICS_SETTINGS) end
    end },
    { "性能监控：关", function()
      if ANILLA_TOGGLE_PERF_MONITOR then
        pcall(ANILLA_TOGGLE_PERF_MONITOR)
      else
        ANILLA_PERF_ENABLED = not ANILLA_PERF_ENABLED
      end
      refreshGameMenuState()
    end, "btnPerf" },
    { "重 载 界 面 (/reload)", function()
      closeSelf()
      if ReloadUI then pcall(ReloadUI) end
    end },
    { "DragonUI 设 置", function()
      closeSelf()
      if _G.DragonUI and _G.DragonUI.ToggleOptionsUI then
        pcall(_G.DragonUI.ToggleOptionsUI, _G.DragonUI)
      end
    end, "btnDui" },
  }

  for i, it in ipairs(leftItems) do
    local b = UI.CreateButton(f, it[1], colW, btnH, it[2], { fontSize = 17 })
    b:SetPoint("TOPLEFT", f, "TOPLEFT", 16, startY - (i - 1) * (btnH + gapY))
  end

  for i, it in ipairs(rightItems) do
    local b = UI.CreateButton(f, it[1], colW, btnH, it[2], { fontSize = 17 })
    b:SetPoint("TOPRIGHT", f, "TOPRIGHT", -16, startY - (i - 1) * (btnH + gapY))
    if it[3] then f[it[3]] = b end
  end

  -- 底部分割线 + 三颗大操作按钮（返回人物选择 / 退出游戏 / 返回游戏）
  local sep = f:CreateTexture(nil, "BORDER")
  sep:SetTexture("Interface\\Buttons\\WHITE8X8")
  sep:SetVertexColor(0.45, 0.40, 0.34, 0.9)
  sep:SetHeight(2)
  sep:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 80)
  sep:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -16, 80)

  local botGap = 14
  local innerW = W - 32
  local wLogout = math.floor(innerW * 0.31)
  local wQuit = math.floor(innerW * 0.29)
  local wReturn = innerW - wLogout - wQuit - botGap * 2

  local bLogout = UI.CreateButton(f, "返回人物选择", wLogout, 52, function()
    closeSelf()
    if Logout then pcall(Logout) end
  end, { fontSize = 17 })
  bLogout:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 16)

  local bQuit = UI.CreateButton(f, "退 出 游 戏", wQuit, 52, function()
    closeSelf()
    if Quit then pcall(Quit) end
  end, { fontSize = 17, danger = true })
  bQuit:SetPoint("LEFT", bLogout, "RIGHT", botGap, 0)

  local bReturn = UI.CreateButton(f, "返 回 游 戏", wReturn, 52, closeSelf, { fontSize = 18 })
  bReturn:SetPoint("LEFT", bQuit, "RIGHT", botGap, 0)

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = false })
  gmFrame = f
  refreshGameMenuState()
  return f
end

function UI.ToggleGameMenu()
  local f = ensureGameMenuFrame()
  if GameMenuFrame and GameMenuFrame:IsShown() then
    GameMenuFrame:Hide()
  end
  if f:IsShown() then
    f:Hide()
  else
    refreshGameMenuState()
    f:Show()
  end
end

if GameMenuFrame and GameMenuFrame.HookScript and not GameMenuFrame.__anillaMobileMenuHook then
  GameMenuFrame.__anillaMobileMenuHook = true
  GameMenuFrame:HookScript("OnShow", function(self)
    self:Hide()
    local f = ensureGameMenuFrame()
    refreshGameMenuState()
    f:Show()
  end)
end

if ToggleGameMenu and not ANILLA_TOGGLE_GAMEMENU_HOOKED then
  ANILLA_TOGGLE_GAMEMENU_HOOKED = true
  local origToggleMenu = ToggleGameMenu
  _G.ToggleGameMenu = function(...)
    -- 若已有打开的移动端大窗，先执行原版 ESC 关闭逻辑；若准备打开主菜单则改开手游大系统菜单
    if gmFrame and gmFrame:IsShown() then
      gmFrame:Hide()
      return
    end
    local hadModal = (ANILLA_HAS_MODAL_PANEL and ANILLA_HAS_MODAL_PANEL())
    if hadModal then
      return origToggleMenu(...)
    end
    UI.ToggleGameMenu()
  end
end

--------------------------------------------------------------------------------
-- PART C: 系统设置面板（Interface / Video / Audio）零侵入原位触控放大
--------------------------------------------------------------------------------
local function enhanceOptionsFrame(frameName, btnPrefix, maxCats)
  local fr = _G[frameName]
  if not fr or fr.__anillaOptEnhanced then return end
  fr.__anillaOptEnhanced = true
  fr:HookScript("OnShow", function(self)
    pcall(function()
      self:SetClampedToScreen(true)
      for i = 1, (maxCats or 20) do
        local b = _G[btnPrefix .. i]
        if b then
          if b.GetHeight and (b:GetHeight() or 0) < 28 then b:SetHeight(28) end
          local fs = b.GetFontString and b:GetFontString()
          if fs then UI.SetFont(fs, 14, "") end
        end
      end
      for _, suf in ipairs({ "Okay", "Cancel", "Defaults", "Apply" }) do
        local btn = _G[frameName .. suf]
        if btn and btn.SetSize then
          btn:SetSize(116, 36)
          local fs = btn.GetFontString and btn:GetFontString()
          if fs then UI.SetFont(fs, 14, "OUTLINE") end
        end
      end
    end)
  end)
end

local function applyAllOptionsEnhancements()
  enhanceOptionsFrame("InterfaceOptionsFrame", "InterfaceOptionsFrameCategoriesButton", 20)
  enhanceOptionsFrame("VideoOptionsFrame", "VideoOptionsFrameCategoryFrameButton", 12)
  enhanceOptionsFrame("AudioOptionsFrame", "AudioOptionsFrameCategoryFrameButton", 12)
end
applyAllOptionsEnhancements()

local p3evt = CreateFrame("Frame")
p3evt:RegisterEvent("ACHIEVEMENT_EARNED")
p3evt:RegisterEvent("CRITERIA_UPDATE")
p3evt:RegisterEvent("TRACKED_ACHIEVEMENT_UPDATE")
p3evt:RegisterEvent("UPDATE_MACROS")
p3evt:RegisterEvent("ADDON_LOADED")
p3evt:RegisterEvent("PLAYER_ENTERING_WORLD")
p3evt:SetScript("OnEvent", function(_, event, arg1)
  if event == "PLAYER_ENTERING_WORLD" then
    applyAllOptionsEnhancements()
    installMacroOverrides()
  elseif event == "ADDON_LOADED" and arg1 == "Blizzard_MacroUI" then
    installMacroOverrides()
  end
  if achf and achf:IsShown() then refreshAchievements() end
  if macf and macf:IsShown() then refreshMacro() end
end)
