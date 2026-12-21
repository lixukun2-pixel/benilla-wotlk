-- DRWOW Mobile UI P0 · 03 横屏三栏人物面板、观察他人与试衣间
-- 纯原生 3.3.5a API，经典魔兽石铁暗红风格；自动处理 DragonUI characterpanel/inspect/dressup 冲突。

if ANILLA_P0_CHAR_BOOTED then return end
ANILLA_P0_CHAR_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

-- 19 个标准 3.3.5a 装备槽位定义与对应的 equipLoc 匹配集（用于免 Alt 背包同部位替换）
local SLOT_DEFS = {
  { id = 1,  col = "L", row = 1, label = "头", locs = { INVTYPE_HEAD = true } },
  { id = 2,  col = "L", row = 2, label = "颈", locs = { INVTYPE_NECK = true } },
  { id = 3,  col = "L", row = 3, label = "肩", locs = { INVTYPE_SHOULDER = true } },
  { id = 15, col = "L", row = 4, label = "背", locs = { INVTYPE_CLOAK = true } },
  { id = 5,  col = "L", row = 5, label = "胸", locs = { INVTYPE_CHEST = true, INVTYPE_ROBE = true } },
  { id = 4,  col = "L", row = 6, label = "衬", locs = { INVTYPE_BODY = true } },
  { id = 19, col = "L", row = 7, label = "战", locs = { INVTYPE_TABARD = true } },
  { id = 9,  col = "L", row = 8, label = "腕", locs = { INVTYPE_WRIST = true } },

  { id = 10, col = "R", row = 1, label = "手", locs = { INVTYPE_HAND = true } },
  { id = 6,  col = "R", row = 2, label = "腰", locs = { INVTYPE_WAIST = true } },
  { id = 7,  col = "R", row = 3, label = "腿", locs = { INVTYPE_LEGS = true } },
  { id = 8,  col = "R", row = 4, label = "脚", locs = { INVTYPE_FEET = true } },
  { id = 11, col = "R", row = 5, label = "戒", locs = { INVTYPE_FINGER = true } },
  { id = 12, col = "R", row = 6, label = "戒", locs = { INVTYPE_FINGER = true } },
  { id = 13, col = "R", row = 7, label = "饰", locs = { INVTYPE_TRINKET = true } },
  { id = 14, col = "R", row = 8, label = "饰", locs = { INVTYPE_TRINKET = true } },

  { id = 16, col = "B", row = 1, label = "主手", locs = { INVTYPE_WEAPON = true, INVTYPE_2HWEAPON = true, INVTYPE_WEAPONMAINHAND = true } },
  { id = 17, col = "B", row = 2, label = "副手", locs = { INVTYPE_WEAPON = true, INVTYPE_2HWEAPON = true, INVTYPE_WEAPONOFFHAND = true, INVTYPE_SHIELD = true, INVTYPE_HOLDABLE = true } },
  { id = 18, col = "B", row = 3, label = "远程", locs = { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true, INVTYPE_RELIC = true } },
}
local SLOT_BY_ID = {}
for _, def in ipairs(SLOT_DEFS) do SLOT_BY_ID[def.id] = def end

local function attachDragRotate(model, defaultRot)
  local initRot = defaultRot or 0.61
  model:EnableMouse(true)
  model._rot = initRot
  model._dragging = false
  model._lastX = 0
  if model.SetRotation then
    pcall(model.SetRotation, model, initRot)
  elseif model.SetFacing then
    pcall(model.SetFacing, model, initRot)
  end
  model:SetScript("OnMouseDown", function(self)
    if UI and UI.HideCompare then UI.HideCompare() end
    self._dragging = true
    self._lastX = select(1, GetCursorPosition()) or 0
  end)
  model:SetScript("OnMouseUp", function(self)
    self._dragging = false
  end)
  model:SetScript("OnHide", function(self)
    self._dragging = false
  end)
  model:SetScript("OnUpdate", function(self)
    if not self._dragging then return end
    local cx = select(1, GetCursorPosition()) or self._lastX
    local dx = cx - self._lastX
    if dx ~= 0 then
      self._lastX = cx
      self._rot = (self._rot or initRot) + dx * 0.015
      if self.SetRotation then
        pcall(self.SetRotation, self, self._rot)
      elseif self.SetFacing then
        pcall(self.SetFacing, self, self._rot)
      end
    end
  end)
end

local function calcUnitAvgIlvlAndDur(unit)
  local ilvlSum, ilvlCount = 0, 0
  local durCur, durMax = 0, 0
  for _, def in ipairs(SLOT_DEFS) do
    if def.id ~= 4 and def.id ~= 19 then
      local link = GetInventoryItemLink and GetInventoryItemLink(unit, def.id)
      if link and GetItemInfo then
        local ilvl = select(4, GetItemInfo(link)) or 0
        if ilvl > 0 then
          ilvlSum = ilvlSum + ilvl
          ilvlCount = ilvlCount + 1
        end
      end
      if unit == "player" and GetInventoryItemDurability then
        local c, m = GetInventoryItemDurability(def.id)
        if c and m and m > 0 then
          durCur = durCur + c
          durMax = durMax + m
        end
      end
    end
  end
  local avgIlvl = ilvlCount > 0 and math.floor(ilvlSum / ilvlCount + 0.5) or 0
  local durPct = durMax > 0 and math.floor((durCur / durMax) * 100 + 0.5) or 100
  return avgIlvl, durPct
end

--------------------------------------------------------------------------------
-- A. 横屏三栏人物主面板（AnillaCharacterFrame）
--------------------------------------------------------------------------------
if UI.ShouldTakeOver("characterpanel") then
  local cf = nil
  local cState = {
    mainTab = 1, -- 1=角色 2=宠物 3=声望 4=技能 5=货币
    midTab = 1,  -- 1=属性 2=称号 3=套装
    selSlot = 5, -- 默认选中胸甲
    selSwap = nil, -- { bag, slot, link }
    selFaction = nil,
    selToken = nil,
    reopenAfterPlace = false,
    reopenSince = 0,
    placedAction = false,
  }

  -- 「放技能栏」抓取已装备物品后自动隐藏角色面板，落槽或取消抓取后自动重开
  local charPlaceWatch = CreateFrame("Frame")
  charPlaceWatch:Hide()
  charPlaceWatch:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
  charPlaceWatch:RegisterEvent("CURSOR_UPDATE")
  charPlaceWatch:RegisterEvent("PLAYER_REGEN_DISABLED")
  local charPlaceAccum = 0

  local function cancelCharPlaceWatch()
    cState.reopenAfterPlace = false
    cState.placedAction = false
    charPlaceWatch:Hide()
  end

  local function checkReopenCharAfterPlace()
    if not cState.reopenAfterPlace then
      charPlaceWatch:Hide()
      return
    end
    if InCombatLockdown and InCombatLockdown() then
      cancelCharPlaceWatch()
      return
    end
    local now = GetTime and GetTime() or 0
    if (now - cState.reopenSince) > 30 then
      cancelCharPlaceWatch()
      return
    end
    if (AnillaBagFrame and AnillaBagFrame:IsShown())
      or (AnillaBankFrame and AnillaBankFrame:IsShown())
      or (AnillaMerchantFrame and AnillaMerchantFrame:IsShown())
      or (AnillaGuildBankFrame and AnillaGuildBankFrame:IsShown())
    then
      cancelCharPlaceWatch()
      return
    end
    local carryingAny = (CursorHasItem and CursorHasItem())
      or (CursorHasSpell and CursorHasSpell())
      or (CursorHasMacro and CursorHasMacro())
    if not carryingAny and (now - cState.reopenSince) >= 0.12 then
      local wasPlaced = cState.placedAction
      cancelCharPlaceWatch()
      if cf and not cf:IsShown() then
        cf:Show()
      end
      if wasPlaced then
        UI.Toast("已放入技能栏", 0.35, 1.0, 0.4)
      end
    end
  end

  charPlaceWatch:SetScript("OnEvent", function(_, event)
    if not cState.reopenAfterPlace then return end
    if event == "PLAYER_REGEN_DISABLED" then
      cancelCharPlaceWatch()
      return
    end
    if event == "ACTIONBAR_SLOT_CHANGED" then
      cState.placedAction = true
    end
    checkReopenCharAfterPlace()
  end)

  charPlaceWatch:SetScript("OnUpdate", function(_, dt)
    if not cState.reopenAfterPlace then
      charPlaceWatch:Hide()
      return
    end
    charPlaceAccum = charPlaceAccum + dt
    if charPlaceAccum < 0.08 then return end
    charPlaceAccum = 0
    checkReopenCharAfterPlace()
  end)

  -- 底栏页签动态紧凑排布：当前不存在的页签（如无宠物）直接隐藏且不留空位
  local function layoutMainTabs()
    if not cf or not cf.mainTabs then return end
    local hasPet = (HasPetUI and HasPetUI()) and true or false
    local visible = {
      [1] = true,
      [2] = hasPet,
      [3] = true,
      [4] = true,
      [5] = true,
    }
    if not visible[cState.mainTab] then
      cState.mainTab = 1
    end
    local visIdx = 0
    for i = 1, #cf.mainTabs do
      local t = cf.mainTabs[i]
      if visible[i] then
        t:ClearAllPoints()
        t:SetPoint("TOPLEFT", cf, "BOTTOMLEFT", 20 + visIdx * 134, 4)
        t:SetActive(cState.mainTab == i)
        t:Show()
        visIdx = visIdx + 1
      else
        t:Hide()
      end
    end
  end

  local function refreshCharRight()
    if not cf then return end
    local sid = cState.selSlot or 5
    local def = SLOT_BY_ID[sid]
    local link = GetInventoryItemLink and GetInventoryItemLink("player", sid)
    if link then
      local lines = UI.ScanTooltip(function(tt) tt:SetInventoryItem("player", sid) end)
      if lines and #lines > 0 then
        cf.detailViewer:SetLines(lines)
      else
        local iname = GetItemInfo and GetItemInfo(link) or link
        cf.detailViewer:Clear(tostring(iname) .. "\n\n正在读取装备属性详情...")
      end
    else
      cf.detailViewer:Clear("当前部位 [" .. (def and def.label or "") .. "] 未装备物品\n\n可从下方「背包同部位替换」直接点击对比并穿戴。")
    end

    -- 扫描背包 0..4 同部位备选装：仅保留当前角色可穿戴的装备，按装等与品质降序排列
    local swaps = {}
    if def and def.locs then
      for b = 0, 4 do
        local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
        for s = 1, num do
          local tex, _, _, q, _, _, ilink = GetContainerItemInfo(b, s)
          if tex and ilink and GetItemInfo then
            local _, _, iq, ilvl, _, _, _, _, equipLoc = GetItemInfo(ilink)
            if equipLoc and def.locs[equipLoc] then
              local canEquip = true
              if AnillaCheckCanEquipItem then
                local ok, res = pcall(AnillaCheckCanEquipItem, ilink, false)
                if ok then
                  canEquip = res and true or false
                end
              end
              if canEquip then
                swaps[#swaps + 1] = {
                  bag = b,
                  slot = s,
                  tex = tex,
                  q = q or iq or 1,
                  ilvl = ilvl or 0,
                  link = ilink,
                }
              end
            end
          end
        end
      end
    end
    table.sort(swaps, function(a, b)
      if (a.ilvl or 0) ~= (b.ilvl or 0) then
        return (a.ilvl or 0) > (b.ilvl or 0)
      end
      if (a.q or 0) ~= (b.q or 0) then
        return (a.q or 0) > (b.q or 0)
      end
      if a.bag ~= b.bag then return a.bag < b.bag end
      return a.slot < b.slot
    end)

    -- 校验当前选中的备选装是否仍在有效列表中
    local selStillValid = false
    if cState.selSwap then
      for i = 1, math.min(#swaps, 5) do
        local sw = swaps[i]
        if sw.bag == cState.selSwap.bag and sw.slot == cState.selSwap.slot and sw.link == cState.selSwap.link then
          selStillValid = true
          break
        end
      end
      if not selStillValid then
        cState.selSwap = nil
      end
    end

    for i = 1, 5 do
      local sb = cf.swapBtns[i]
      local sw = swaps[i]
      if sw then
        sb._swap = sw
        sb.icon:SetTexture(sw.tex); sb.icon:Show()
        local qr, qg, qb = UI.QualityColor(sw.q)
        sb:SetBorderColor(qr, qg, qb, 1, 2)
        sb.ilvlText:SetText(sw.ilvl > 0 and tostring(sw.ilvl) or "")
        if cState.selSwap and cState.selSwap.bag == sw.bag and cState.selSwap.slot == sw.slot then
          sb.selGlow:Show()
        else
          sb.selGlow:Hide()
        end
        sb:Show()
      else
        sb._swap = nil
        sb:Hide()
      end
    end
    if #swaps == 0 then
      cf.swapHint:SetText("背包中暂无同部位可穿戴装备")
      cf.swapHint:Show()
    else
      cf.swapHint:Hide()
    end

    local inCombat = InCombatLockdown and InCombatLockdown()
    local isWeapon = (sid == 16 or sid == 17 or sid == 18)
    if cState.selSwap and (not inCombat or isWeapon) then
      cf.btnEquipSwap:Enable()
    else
      cf.btnEquipSwap:Disable()
    end
    if link and (not inCombat or isWeapon) then cf.btnUnequip:Enable() else cf.btnUnequip:Disable() end
    if link then cf.btnLink:Enable(); cf.btnToBar:Enable() else cf.btnLink:Disable(); cf.btnToBar:Disable() end
  end

  local function refreshCharMid()
    if not cf then return end
    local sf = cf.midScroll
    local content = sf.content
    for _, row in ipairs(cf.midPool) do row:Hide() end
    local cw = math.max(180, (sf:GetWidth() or 240) - 14)
    local y = -4
    local usedIdx = 0

    local function getRow(h)
      usedIdx = usedIdx + 1
      local r = cf.midPool[usedIdx]
      if not r then
        r = CreateFrame("Button", nil, content)
        local bg = r:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(r)
        bg:SetTexture("Interface\\Buttons\\WHITE8X8")
        r.bg = bg
        local lf = r:CreateFontString(nil, "OVERLAY")
        UI.SetFont(lf, 14, "")
        lf:SetPoint("LEFT", r, "LEFT", 8, 0)
        lf:SetJustifyH("LEFT")
        r.left = lf
        local rf = r:CreateFontString(nil, "OVERLAY")
        UI.SetFont(rf, 14, "")
        rf:SetPoint("RIGHT", r, "RIGHT", -8, 0)
        rf:SetJustifyH("RIGHT")
        r.right = rf
        cf.midPool[usedIdx] = r
      end
      r:ClearAllPoints()
      r:SetPoint("TOPLEFT", content, "TOPLEFT", 2, y)
      r:SetSize(cw, h)
      r:SetScript("OnClick", function()
        if UI.IsCompareShown and UI.IsCompareShown() then UI.HideCompare() end
      end)
      r:Show()
      y = y - (h + 2)
      return r
    end

    local function addHeader(text)
      local r = getRow(26)
      r.bg:SetVertexColor(0.22, 0.17, 0.12, 0.85)
      UI.SetFont(r.left, 14, "OUTLINE")
      r.left:SetTextColor(1.0, 0.82, 0.0)
      r.left:SetText("— " .. text .. " —")
      UI.SetFont(r.right, 14, "")
      r.right:SetText("")
    end

    local function addStat(name, val, rCol, gCol, bCol)
      local r = getRow(26)
      r.bg:SetVertexColor(0.10, 0.09, 0.08, 0.65)
      UI.SetFont(r.left, 14, "")
      r.left:SetTextColor(0.92, 0.88, 0.78)
      r.left:SetText(name)
      UI.SetFont(r.right, 14, "OUTLINE")
      r.right:SetTextColor(rCol or 1, gCol or 1, bCol or 1)
      r.right:SetText(tostring(val))
    end

    local function safeCall(fn, ...)
      if not fn then return nil end
      local ok, a, b, c, d = pcall(fn, ...)
      if ok then return a, b, c, d end
      return nil
    end

    if cState.midTab == 1 then
      -- 一体化全量滑屏属性（淘汰原版 2 个小下拉框）
      addHeader("基础属性")
      local statNames = { "力量", "敏捷", "耐力", "智力", "精神" }
      for i = 1, 5 do
        local _, eff, posB, negB = safeCall(UnitStat, "player", i)
        if (posB or 0) > 0 and (negB or 0) == 0 then
          addStat(statNames[i], eff or 0, 0.25, 1.0, 0.25)
        elseif (negB or 0) < 0 then
          addStat(statNames[i], eff or 0, 1.0, 0.25, 0.25)
        else
          addStat(statNames[i], eff or 0)
        end
      end
      local _, effArmor = safeCall(UnitArmor, "player")
      addStat("护甲", effArmor or 0)

      addHeader("近战 / 物理")
      local apBase, apPos, apNeg = safeCall(UnitAttackPower, "player")
      addStat("近战攻强", (apBase or 0) + (apPos or 0) + (apNeg or 0))
      if GetCombatRating then
        local hitR = safeCall(GetCombatRating, 6) or 0
        local hitB = safeCall(GetCombatRatingBonus, 6) or 0
        addStat("物理命中", string.format("%d (%.1f%%)", hitR, hitB))
      end
      if GetCritChance then addStat("物理爆击", string.format("%.2f%%", safeCall(GetCritChance) or 0)) end
      if GetExpertise then addStat("精准", safeCall(GetExpertise) or 0) end
      if GetArmorPenetration then addStat("护甲穿透", string.format("%.1f%%", safeCall(GetArmorPenetration) or 0)) end
      if GetCombatRating then
        local hasteR = safeCall(GetCombatRating, 18) or 0
        local hasteB = safeCall(GetCombatRatingBonus, 18) or 0
        addStat("急速等级", string.format("%d (%.1f%%)", hasteR, hasteB))
      end

      addHeader("法术属性")
      local maxSp = 0
      if GetSpellBonusDamage then
        for sch = 2, 7 do
          local v = safeCall(GetSpellBonusDamage, sch) or 0
          if v > maxSp then maxSp = v end
        end
      end
      local healSp = safeCall(GetSpellBonusHealing) or 0
      addStat("法术强度", math.max(maxSp, healSp))
      if GetSpellCritChance then
        local sc = 0
        for sch = 2, 7 do
          local v = safeCall(GetSpellCritChance, sch) or 0
          if v > sc then sc = v end
        end
        addStat("法术爆击", string.format("%.2f%%", sc))
      end
      if GetCombatRating then
        local shR = safeCall(GetCombatRating, 8) or 0
        local shB = safeCall(GetCombatRatingBonus, 8) or 0
        addStat("法术命中", string.format("%d (%.1f%%)", shR, shB))
        local spHasteR = safeCall(GetCombatRating, 20) or 0
        local spHasteB = safeCall(GetCombatRatingBonus, 20) or 0
        addStat("法术急速", string.format("%d (%.1f%%)", spHasteR, spHasteB))
      end

      addHeader("防御与抗性")
      if GetDodgeChance then addStat("躲闪", string.format("%.2f%%", safeCall(GetDodgeChance) or 0)) end
      if GetParryChance then addStat("招架", string.format("%.2f%%", safeCall(GetParryChance) or 0)) end
      if GetBlockChance then addStat("格挡", string.format("%.2f%%", safeCall(GetBlockChance) or 0)) end
      if GetCombatRating then addStat("韧性等级", safeCall(GetCombatRating, 15) or 0) end
      local resList = {
        { 2, "火焰抗性" },
        { 3, "自然抗性" },
        { 4, "冰霜抗性" },
        { 5, "暗影抗性" },
        { 6, "奥术抗性" },
      }
      for _, item in ipairs(resList) do
        local _, totalRes = safeCall(UnitResistance, "player", item[1])
        addStat(item[2], totalRes or 0, 0.45, 0.90, 1.0)
      end
    elseif cState.midTab == 2 then
      -- 称号列表
      local curTitle = GetCurrentTitle and GetCurrentTitle() or 0
      local r0 = getRow(38)
      r0.bg:SetVertexColor(curTitle == 0 and 0.35 or 0.11, curTitle == 0 and 0.25 or 0.10, 0.09, 0.9)
      UI.SetFont(r0.left, 14, "OUTLINE")
      r0.left:SetTextColor(curTitle == 0 and 1 or 0.85, curTitle == 0 and 0.85 or 0.82, curTitle == 0 and 0 or 0.72)
      r0.left:SetText("无称号")
      r0.right:SetText(curTitle == 0 and "✓" or "")
      r0:SetScript("OnClick", function()
        if SetCurrentTitle then SetCurrentTitle(0) end
        refreshCharMid()
      end)
      local n = GetNumTitles and GetNumTitles() or 0
      for i = 1, n do
        if IsTitleKnown and IsTitleKnown(i) then
          local tname = GetTitleName(i)
          if tname and tname ~= "" then
            local active = (curTitle == i)
            local r = getRow(38)
            r.bg:SetVertexColor(active and 0.35 or 0.11, active and 0.25 or 0.10, 0.09, 0.9)
            UI.SetFont(r.left, 14, active and "OUTLINE" or "")
            r.left:SetTextColor(active and 1 or 0.95, active and 0.85 or 0.92, active and 0.1 or 0.84)
            r.left:SetText(tname)
            r.right:SetText(active and "✓" or "")
            r.right:SetTextColor(0.2, 1.0, 0.2)
            r:SetScript("OnClick", function()
              if SetCurrentTitle then SetCurrentTitle(i) end
              refreshCharMid()
            end)
          end
        end
      end
    elseif cState.midTab == 3 then
      -- 3.3.5a 原生装备方案管理
      local n = GetNumEquipmentSets and GetNumEquipmentSets() or 0
      local addBtnRow = getRow(42)
      addBtnRow.bg:SetVertexColor(0.42, 0.08, 0.08, 0.95)
      UI.SetFont(addBtnRow.left, 14, "OUTLINE")
      addBtnRow.left:SetTextColor(1.0, 0.82, 0.0)
      addBtnRow.left:SetText("+ 将当前配装保存为新方案")
      addBtnRow.right:SetText("")
      addBtnRow:SetScript("OnClick", function()
        if SaveEquipmentSet then
          local setName = "方案" .. (n + 1)
          pcall(SaveEquipmentSet, setName, "INV_Chest_Plate06")
          UI.Toast("已保存配装方案：" .. setName, 0.3, 1.0, 0.35)
          refreshCharMid()
        end
      end)
      for i = 1, n do
        local sname, sicon = GetEquipmentSetInfo(i)
        if sname then
          local r = getRow(46)
          r.bg:SetVertexColor(0.14, 0.12, 0.10, 0.92)
          UI.SetFont(r.left, 15, "OUTLINE")
          r.left:SetTextColor(1, 0.88, 0.45)
          r.left:SetText(sname)
          UI.SetFont(r.right, 13, "OUTLINE")
          r.right:SetTextColor(0.25, 1.0, 0.35)
          r.right:SetText("[点击换装]")
          r:SetScript("OnClick", function()
            if UseEquipmentSet then
              pcall(UseEquipmentSet, sname)
              UI.Toast("已切换装备方案：" .. sname, 0.3, 1.0, 0.35)
            end
          end)
        end
      end
    end

    sf:SetContentHeight(-y + 10)
  end

  local function refreshCharPaperDoll()
    if not cf then return end
    local name = UnitName("player") or ""
    local lvl = UnitLevel("player") or 1
    local race = UnitRace("player") or ""
    local cls = UnitClass("player") or ""
    local avgIlvl, durPct = calcUnitAvgIlvlAndDur("player")
    cf.titleText:SetText(string.format("%s · %d级 %s %s  |  平均装等 %d  |  耐久 %d%%", name, lvl, race, cls, avgIlvl, durPct))
    if SetPortraitTexture and cf.portraitBadge then
      pcall(SetPortraitTexture, cf.portraitBadge.icon, "player")
    end

    for _, def in ipairs(SLOT_DEFS) do
      local btn = cf.equipBtns[def.id]
      if btn then
        local tex = GetInventoryItemTexture("player", def.id)
        local q = GetInventoryItemQuality("player", def.id)
        local link = GetInventoryItemLink("player", def.id)
        if tex then
          btn.icon:SetTexture(tex); btn.icon:Show()
          local qr, qg, qb = UI.QualityColor(q)
          btn:SetBorderColor(q and q >= 2 and qr or 0.55, q and q >= 2 and qg or 0.52, q and q >= 2 and qb or 0.47, 1, 2)
          local ilvl = link and GetItemInfo and select(4, GetItemInfo(link)) or 0
          btn.ilvlText:SetText((ilvl and ilvl > 1) and tostring(ilvl) or "")
          local dcur, dmax = GetInventoryItemDurability and GetInventoryItemDurability(def.id)
          if dcur and dmax and dmax > 0 then
            local pct = math.floor((dcur / dmax) * 100 + 0.5)
            if pct <= 40 then
              btn.countText:SetText(pct .. "%")
              if pct <= 15 then btn.countText:SetTextColor(1, 0.2, 0.2) else btn.countText:SetTextColor(1, 0.85, 0.15) end
            else
              btn.countText:SetText("")
            end
          else
            btn.countText:SetText("")
          end
        else
          btn.icon:Hide()
          btn.ilvlText:SetText("")
          btn.countText:SetText(def.label)
          btn.countText:SetTextColor(0.58, 0.55, 0.50)
          btn:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
        end
        if cState.selSlot == def.id then
          btn.selGlow:Show()
          btn:SetBorderColor(1.0, 0.84, 0.12, 1, 3)
        else
          btn.selGlow:Hide()
        end
      end
    end

    if cf.model and cf.model.SetUnit then
      pcall(cf.model.SetUnit, cf.model, "player")
      local rot = cf.model._rot or 0.61
      if cf.model.SetRotation then
        pcall(cf.model.SetRotation, cf.model, rot)
      elseif cf.model.SetFacing then
        pcall(cf.model.SetFacing, cf.model, rot)
      end
    end
    pcall(refreshCharMid)
    pcall(refreshCharRight)
  end

  local function refreshCharSubPage()
    if not cf or not cf:IsShown() then return end
    local showPaper = (cState.mainTab == 1)
    if showPaper then
      cf.paperPane:Show(); cf.listPane:Hide()
      refreshCharPaperDoll()
      return
    end
    cf.paperPane:Hide(); cf.listPane:Show()
    local sf = cf.listScroll
    local content = sf.content
    for _, row in ipairs(cf.listPool) do row:Hide() end
    local cw = math.max(300, (sf:GetWidth() or 600) - 16)
    local y = -6
    local idx = 0

    local function getRow(h)
      idx = idx + 1
      local r = cf.listPool[idx]
      if not r then
        r = CreateFrame("Button", nil, content)
        local bg = r:CreateTexture(nil, "BACKGROUND"); bg:SetAllPoints(r); bg:SetTexture("Interface\\Buttons\\WHITE8X8"); r.bg = bg
        local bar = r:CreateTexture(nil, "BORDER"); bar:SetPoint("TOPLEFT", r, "TOPLEFT", 2, -2); bar:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 2, 2); bar:SetTexture("Interface\\Buttons\\WHITE8X8"); bar:Hide(); r.bar = bar
        local lf = r:CreateFontString(nil, "OVERLAY"); UI.SetFont(lf, 14, ""); lf:SetPoint("LEFT", r, "LEFT", 12, 0); lf:SetJustifyH("LEFT"); r.left = lf
        local rf = r:CreateFontString(nil, "OVERLAY"); UI.SetFont(rf, 14, ""); rf:SetPoint("RIGHT", r, "RIGHT", -12, 0); rf:SetJustifyH("RIGHT"); r.right = rf
        cf.listPool[idx] = r
      end
      r:ClearAllPoints()
      r:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y)
      r:SetSize(cw, h)
      r.bar:Hide()
      r:SetScript("OnClick", nil)
      r:Show()
      y = y - (h + 4)
      return r
    end

    cf.listAction1:Hide(); cf.listAction2:Hide()
    if cState.mainTab == 2 then
      -- 宠物页
      if HasPetUI and HasPetUI() then
        local pname = UnitName("pet") or "宠物"
        local plvl = UnitLevel("pet") or 1
        cf.listDetail:SetLines({
          { left = pname .. " (等级 " .. plvl .. ")", lr = 1, lg = 0.82, lb = 0, right = "" },
          { left = "生命值上限", lr = 0.9, lg = 0.9, lb = 0.85, right = tostring(UnitHealthMax("pet") or 0), rr = 0.3, rg = 1, rb = 0.3 },
          { left = "力量 / 敏捷 / 耐力", lr = 0.9, lg = 0.9, lb = 0.85, right = string.format("%d / %d / %d", select(2, UnitStat("pet", 1)) or 0, select(2, UnitStat("pet", 2)) or 0, select(2, UnitStat("pet", 3)) or 0), rr = 1, rg = 1, rb = 1 },
          { left = "护甲", lr = 0.9, lg = 0.9, lb = 0.85, right = tostring(select(2, UnitArmor("pet")) or 0), rr = 1, rg = 1, rb = 1 },
        })
      else
        cf.listDetail:Clear("当前未召唤宠物")
      end
    elseif cState.mainTab == 3 then
      -- 声望页
      local STANDINGS = { [1]="仇恨", [2]="敌对", [3]="冷淡", [4]="中立", [5]="友善", [6]="尊敬", [7]="崇敬", [8]="崇拜" }
      local n = GetNumFactions and GetNumFactions() or 0
      for i = 1, n do
        local name, desc, standing, bMin, bMax, bVal, atWar, canWar, isHdr, isCol, _, isWatched, isChild = GetFactionInfo(i)
        if name then
          local r = getRow(isHdr and 36 or 44)
          if isHdr then
            r.bg:SetVertexColor(0.24, 0.18, 0.13, 0.92)
            UI.SetFont(r.left, 15, "OUTLINE"); r.left:SetTextColor(1, 0.82, 0)
            r.left:SetText((isCol and "▶ " or "▼ ") .. name)
            r.right:SetText("")
            r:SetScript("OnClick", function()
              if isCol then pcall(ExpandFactionHeader, i) else pcall(CollapseFactionHeader, i) end
              refreshCharSubPage()
            end)
          else
            local cur = (bVal or 0) - (bMin or 0)
            local span = math.max(1, (bMax or 1) - (bMin or 0))
            local pct = math.max(0, math.min(1, cur / span))
            r.bg:SetVertexColor(cState.selFaction == i and 0.28 or 0.11, cState.selFaction == i and 0.22 or 0.10, 0.09, 0.92)
            r.bar:SetWidth(math.max(2, (cw - 4) * pct))
            local fc = FACTION_BAR_COLORS and FACTION_BAR_COLORS[standing or 4]
            r.bar:SetVertexColor(fc and fc.r or 0.2, fc and fc.g or 0.7, fc and fc.b or 0.2, 0.32)
            r.bar:Show()
            UI.SetFont(r.left, 15, isWatched and "OUTLINE" or "")
            r.left:SetTextColor(1, 1, 1)
            r.left:SetText((isWatched and "★ " or "") .. name)
            UI.SetFont(r.right, 13, "OUTLINE")
            r.right:SetTextColor(0.95, 0.92, 0.82)
            r.right:SetText(string.format("%s %d/%d", STANDINGS[standing or 4] or "", cur, span))
            r:SetScript("OnClick", function()
              cState.selFaction = i
              cf.listDetail:SetLines({
                { left = name, lr = 1, lg = 0.82, lb = 0, right = STANDINGS[standing or 4] or "", rr = 0.3, rg = 1, rb = 0.3 },
                { left = desc or "", lr = 0.9, lg = 0.86, lb = 0.78, right = "" },
                { left = string.format("进度：%d / %d", cur, span), lr = 1, lg = 1, lb = 1, right = isWatched and "已追踪" or "", rr = 1, rg = 0.82, rb = 0 },
              })
              cf.listAction1:SetText(isWatched and "取消经验条追踪" or "在经验条上追踪")
              cf.listAction1:SetScript("OnClick", function()
                if SetWatchedFactionIndex then SetWatchedFactionIndex(isWatched and 0 or i) end
                refreshCharSubPage()
              end)
              cf.listAction1:Show()
              if canWar then
                cf.listAction2:SetText(atWar and "取消交战状态" or "设为交战状态")
                cf.listAction2:SetScript("OnClick", function()
                  if FactionToggleAtWar then FactionToggleAtWar(i) end
                  refreshCharSubPage()
                end)
                cf.listAction2:Show()
              else
                cf.listAction2:Hide()
              end
              refreshCharSubPage()
            end)
          end
        end
      end
    elseif cState.mainTab == 4 then
      -- 技能熟练度页
      local n = GetNumSkillLines and GetNumSkillLines() or 0
      for i = 1, n do
        local name, isHdr, isExp, rank, _, mod, maxRank = GetSkillLineInfo(i)
        if name then
          local r = getRow(isHdr and 34 or 40)
          if isHdr then
            r.bg:SetVertexColor(0.24, 0.18, 0.13, 0.92)
            UI.SetFont(r.left, 15, "OUTLINE"); r.left:SetTextColor(1, 0.82, 0)
            r.left:SetText((isExp and "▼ " or "▶ ") .. name)
            r.right:SetText("")
          else
            local pct = (maxRank and maxRank > 0) and math.min(1, (rank or 0) / maxRank) or 1
            r.bg:SetVertexColor(0.11, 0.10, 0.09, 0.92)
            r.bar:SetWidth(math.max(2, (cw - 4) * pct))
            r.bar:SetVertexColor(0.18, 0.45, 0.85, 0.35)
            r.bar:Show()
            UI.SetFont(r.left, 15, ""); r.left:SetTextColor(1, 1, 1); r.left:SetText(name)
            UI.SetFont(r.right, 14, "OUTLINE"); r.right:SetTextColor(1, 0.88, 0.35)
            r.right:SetText((maxRank and maxRank > 1) and (tostring(rank or 0) .. " / " .. tostring(maxRank)) or "已掌握")
          end
        end
      end
      cf.listDetail:Clear("技能与专业熟练度总览\n\n单指上下滑动可浏览所有武器、专业、护甲与语言熟练度。")
    elseif cState.mainTab == 5 then
      -- 货币与徽章页
      local n = GetCurrencyListSize and GetCurrencyListSize() or 0
      if n == 0 then
        cf.listDetail:Clear("当前暂未获得任何货币、荣誉或徽章。\n\n在地下城、战场或日常任务中获得货币后会显示于此。")
      end
      for i = 1, n do
        local name, isHdr, isExp, _, isWatched, count, extraType, icon = GetCurrencyListInfo(i)
        if name then
          local r = getRow(isHdr and 34 or 44)
          if isHdr then
            r.bg:SetVertexColor(0.24, 0.18, 0.13, 0.92)
            UI.SetFont(r.left, 15, "OUTLINE"); r.left:SetTextColor(1, 0.82, 0)
            r.left:SetText((isExp and "▼ " or "▶ ") .. name)
            r.right:SetText("")
            r:SetScript("OnClick", function()
              if ExpandCurrencyList then pcall(ExpandCurrencyList, i, isExp and 0 or 1) end
              refreshCharSubPage()
            end)
          else
            r.bg:SetVertexColor(cState.selToken == i and 0.28 or 0.11, cState.selToken == i and 0.22 or 0.10, 0.09, 0.92)
            UI.SetFont(r.left, 15, isWatched and "OUTLINE" or "")
            r.left:SetTextColor(1, 1, 1)
            local iconTag = (icon and icon ~= "") and ("|T" .. icon .. ":20:20:0:0|t ") or ""
            r.left:SetText((isWatched and "★ " or "") .. iconTag .. name)
            UI.SetFont(r.right, 15, "OUTLINE"); r.right:SetTextColor(1, 0.85, 0.15)
            r.right:SetText(tostring(count or 0))
            r:SetScript("OnClick", function()
              cState.selToken = i
              cf.listDetail:SetLines({
                { left = name, lr = 1, lg = 0.82, lb = 0, right = "持有 " .. tostring(count or 0), rr = 0.3, rg = 1, rb = 0.3 },
                { left = isWatched and "已显示在背包底栏（最多可追踪 3 项）" or "未在背包底栏显示", lr = 0.86, lg = 0.82, lb = 0.72, right = "" },
              })
              cf.listAction1:SetText(isWatched and "移出背包底栏" or "显示在背包底栏")
              cf.listAction1:SetScript("OnClick", function()
                if SetCurrencyBackpack then pcall(SetCurrencyBackpack, i, isWatched and 0 or 1) end
                refreshCharSubPage()
              end)
              cf.listAction1:Show()
              refreshCharSubPage()
            end)
          end
        end
      end
    end

    sf:SetContentHeight(-y + 12)
  end

  local function ensureCharFrame()
    if cf then return cf end
    local W, H = UI.SafeSize(1140, 668)
    local f = CreateFrame("Frame", "AnillaCharacterFrame", UIParent)
    f:SetSize(W, H)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 14)
    UI.ApplyWindowStyle(f, {
      title = "角色",
      portraitTex = "Interface\\Icons\\INV_Helmet_03",
      onClose = function(self) self:Hide() end,
    })

    local function hideCompareOnBlankClick()
      if UI.IsCompareShown and UI.IsCompareShown() then
        UI.HideCompare()
      end
    end
    f:SetScript("OnMouseDown", hideCompareOnBlankClick)
    if f.header then
      f.header:EnableMouse(true)
      f.header:SetScript("OnMouseDown", hideCompareOnBlankClick)
    end

    -- 底部 5 个经典魔兽梯形大页签（显示位置由 layoutMainTabs 按可见项左对齐紧排）
    local mainTabNames = { "角色", "宠物", "声望", "技能", "货币" }
    f.mainTabs = {}
    for i, label in ipairs(mainTabNames) do
      local t = UI.CreateTab(f, label, 126, 38, function()
        UI.HideCompare()
        cState.mainTab = i
        layoutMainTabs()
        refreshCharSubPage()
      end)
      t:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 20 + (i - 1) * 134, 4)
      t:SetActive(i == 1)
      f.mainTabs[i] = t
    end

    -- ── 页 1：三栏角色装备/模型/属性/快换区 ──
    local paper = CreateFrame("Frame", nil, f)
    paper:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    paper:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    f.paperPane = paper

    local leftW = math.floor((W - 44) * 0.46)
    local midW = math.floor((W - 44) * 0.25)
    local leftBox = UI.CreateInsetBox(paper, false)
    leftBox:SetPoint("TOPLEFT", paper, "TOPLEFT", 0, 0)
    leftBox:SetPoint("BOTTOMLEFT", paper, "BOTTOMLEFT", 0, 0)
    leftBox:SetWidth(leftW)
    leftBox:EnableMouse(true)
    leftBox:SetScript("OnMouseDown", hideCompareOnBlankClick)

    -- 19 格 52×52 装备槽
    f.equipBtns = {}
    local slotSz, slotGap = 52, 6
    for _, def in ipairs(SLOT_DEFS) do
      local b = UI.CreateItemSlot(leftBox, slotSz)
      if def.col == "L" then
        b:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 10, -(10 + (def.row - 1) * (slotSz + slotGap)))
      elseif def.col == "R" then
        b:SetPoint("TOPRIGHT", leftBox, "TOPRIGHT", -10, -(10 + (def.row - 1) * (slotSz + slotGap)))
      else
        local ox = (def.row - 2) * (slotSz + 10)
        b:SetPoint("BOTTOM", leftBox, "BOTTOM", ox, 10)
      end
      b:SetScript("OnClick", function()
        UI.HideCompare()
        if CursorHasItem and CursorHasItem() then
          pcall(EquipCursorItem, def.id)
          return
        end
        cState.selSlot = def.id
        cState.selSwap = nil
        refreshCharPaperDoll()
      end)
      b:SetScript("OnDragStart", function()
        UI.HideCompare()
        pcall(PickupInventoryItem, def.id)
      end)
      f.equipBtns[def.id] = b
    end

    -- 中央 3D 角色模型（单指左右拖动旋转）
    local model = CreateFrame("PlayerModel", "AnillaCharPlayerModel", leftBox)
    model:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 70, -12)
    model:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -70, 124)
    model:SetFrameLevel(leftBox:GetFrameLevel() + 2)
    attachDragRotate(model, 0.61)
    f.model = model

    local rotHint = leftBox:CreateFontString(nil, "OVERLAY")
    UI.SetFont(rotHint, 12, "")
    rotHint:SetTextColor(0.72, 0.68, 0.60, 0.85)
    rotHint:SetPoint("BOTTOM", leftBox, "BOTTOM", 0, 108)
    rotHint:SetText("单指左右拖动旋转")

    local btnResetRot = UI.CreateButton(leftBox, "重置视角", 104, 34, function()
      UI.HideCompare()
      model._rot = 0.61
      if model.SetRotation then
        pcall(model.SetRotation, model, 0.61)
      elseif model.SetFacing then
        pcall(model.SetFacing, model, 0.61)
      end
    end, { fontSize = 13 })
    btnResetRot:SetPoint("BOTTOM", leftBox, "BOTTOM", -58, 70)

    local btnHelmCloak = UI.CreateButton(leftBox, "头盔/披风", 104, 34, function()
      UI.HideCompare()
      if ShowHelm and ShowingHelm and ShowCloak and ShowingCloak then
        local hOn = ShowingHelm()
        local cOn = ShowingCloak()
        if hOn and cOn then ShowHelm(false)
        elseif not hOn and cOn then ShowCloak(false)
        elseif not hOn and not cOn then ShowHelm(true); ShowCloak(true)
        else ShowHelm(true) end
      end
    end, { fontSize = 13 })
    btnHelmCloak:SetPoint("BOTTOM", leftBox, "BOTTOM", 58, 70)

    -- 中栏：属性 / 称号 / 套装
    local midBox = UI.CreateInsetBox(paper, false)
    midBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
    midBox:SetPoint("BOTTOMLEFT", leftBox, "BOTTOMRIGHT", 10, 0)
    midBox:SetWidth(midW)
    midBox:EnableMouse(true)
    midBox:SetScript("OnMouseDown", hideCompareOnBlankClick)

    local subNames = { "属性", "称号", "套装" }
    local subW = math.floor((midW - 18) / 3)
    f.midTabs = {}
    for i, lbl in ipairs(subNames) do
      local st = UI.CreateTab(midBox, lbl, subW, 34, function()
        UI.HideCompare()
        cState.midTab = i
        for k, ot in ipairs(f.midTabs) do ot:SetActive(k == i) end
        refreshCharMid()
      end)
      st:SetPoint("TOPLEFT", midBox, "TOPLEFT", 6 + (i - 1) * (subW + 3), -6)
      st:SetActive(i == 1)
      f.midTabs[i] = st
    end

    f.midScroll = UI.CreateScrollBox(midBox, midW - 10, H - 130)
    f.midScroll:SetPoint("TOPLEFT", midBox, "TOPLEFT", 5, -44)
    f.midScroll:SetPoint("BOTTOMRIGHT", midBox, "BOTTOMRIGHT", -5, 6)
    f.midScroll:EnableMouse(true)
    f.midScroll:SetScript("OnMouseDown", hideCompareOnBlankClick)
    f.midScroll.content:EnableMouse(true)
    f.midScroll.content:SetScript("OnMouseDown", hideCompareOnBlankClick)
    f.midPool = {}

    -- 右栏：槽位属性详情 + 背包同部位替换 + 2×2 操作按钮
    local rightBox = UI.CreateInsetBox(paper, false)
    rightBox:SetPoint("TOPLEFT", midBox, "TOPRIGHT", 10, 0)
    rightBox:SetPoint("BOTTOMRIGHT", paper, "BOTTOMRIGHT", 0, 0)
    rightBox:EnableMouse(true)
    rightBox:SetScript("OnMouseDown", hideCompareOnBlankClick)
    local rw = math.max(240, W - 44 - leftW - midW - 20)

    f.detailViewer = UI.CreateTooltipViewer(rightBox, rw - 16, H - 280)
    f.detailViewer:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 8, -8)
    f.detailViewer:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -8, -8)
    f.detailViewer:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 188)
    f.detailViewer:EnableMouse(true)
    f.detailViewer:SetScript("OnMouseDown", hideCompareOnBlankClick)
    f.detailViewer.scroll:EnableMouse(true)
    f.detailViewer.scroll:SetScript("OnMouseDown", hideCompareOnBlankClick)
    f.detailViewer.scroll.content:EnableMouse(true)
    f.detailViewer.scroll.content:SetScript("OnMouseDown", hideCompareOnBlankClick)

    local swapTitle = rightBox:CreateFontString(nil, "OVERLAY")
    UI.SetFont(swapTitle, 14, "OUTLINE")
    swapTitle:SetTextColor(1, 0.82, 0)
    swapTitle:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 162)
    swapTitle:SetText("— 背包同部位替换 —")

    f.swapHint = rightBox:CreateFontString(nil, "OVERLAY")
    UI.SetFont(f.swapHint, 13, "")
    f.swapHint:SetTextColor(0.68, 0.65, 0.58)
    f.swapHint:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 12, 126)

    f.swapBtns = {}
    for i = 1, 5 do
      local sb = UI.CreateItemSlot(rightBox, 50)
      sb:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10 + (i - 1) * 56, 106)
      sb:SetScript("OnClick", function(self)
        if not self._swap then return end
        local sw = self._swap
        local now = GetTime and GetTime() or 0
        local key = sw.bag .. ":" .. sw.slot
        local dbl = ANILLA_DOUBLE_TAP_ACTION and cState._sk == key and (now - (cState._st or 0)) <= 0.35
        cState._sk, cState._st = key, now
        cState.selSwap = sw
        refreshCharRight()
        if dbl then
          local sid = cState.selSlot
          local isWpn = (sid == 16 or sid == 17 or sid == 18)
          if InCombatLockdown and InCombatLockdown() and not isWpn then
            UI.Toast("战斗中仅可更换武器", 1.0, 0.3, 0.25)
            return
          end
          UI.HideCompare()
          pcall(PickupContainerItem, sw.bag, sw.slot)
          pcall(PickupInventoryItem, sid)
          cState.selSwap = nil
        else
          UI.ShowCompare(rightBox, function(tt) tt:SetBagItem(sw.bag, sw.slot) end, "LEFT", {
            link = sw.link,
            compareOnly = false,
          })
        end
      end)
      sb:Hide()
      f.swapBtns[i] = sb
    end

    local bw = math.floor((rw - 24) / 2)
    f.btnEquipSwap = UI.CreateButton(rightBox, "替换穿戴", bw, 40, function()
      if not cState.selSwap then return end
      local sid = cState.selSlot
      local isWpn = (sid == 16 or sid == 17 or sid == 18)
      if InCombatLockdown and InCombatLockdown() and not isWpn then
        UI.Toast("战斗中仅可更换武器", 1.0, 0.3, 0.25)
        return
      end
      pcall(PickupContainerItem, cState.selSwap.bag, cState.selSwap.slot)
      pcall(PickupInventoryItem, sid)
      cState.selSwap = nil
      UI.HideCompare()
    end, { fontSize = 14 })
    f.btnEquipSwap:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 8, 56)

    f.btnUnequip = UI.CreateButton(rightBox, "卸下装备", bw, 40, function()
      UI.HideCompare()
      local sid = cState.selSlot
      local isWpn = (sid == 16 or sid == 17 or sid == 18)
      if InCombatLockdown and InCombatLockdown() and not isWpn then
        UI.Toast("战斗中仅可更换武器", 1.0, 0.3, 0.25)
        return
      end
      pcall(PickupInventoryItem, sid)
      if PutItemInBackpack then pcall(PutItemInBackpack) end
    end, { fontSize = 14 })
    f.btnUnequip:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -8, 56)

    f.btnLink = UI.CreateButton(rightBox, "发到聊天", bw, 40, function()
      UI.HideCompare()
      local link = GetInventoryItemLink("player", cState.selSlot)
      if link then UI.InsertChatLink(link) end
    end, { fontSize = 14 })
    f.btnLink:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 8, 10)

    f.btnToBar = UI.CreateButton(rightBox, "放技能栏", bw, 40, function()
      local sid = cState.selSlot
      if not sid then return end
      local link = GetInventoryItemLink and GetInventoryItemLink("player", sid)
      if not link then return end
      UI.HideCompare()
      if ClearCursor then ClearCursor() end
      pcall(PickupInventoryItem, sid)
      if CursorHasItem and CursorHasItem() then
        cState.reopenAfterPlace = true
        cState.reopenSince = GetTime and GetTime() or 0
        cState.placedAction = false
        charPlaceAccum = 0
        charPlaceWatch:Show()
        f:Hide()
        UI.Toast("已抓起装备，请点击动作条或快捷栏落槽", 1.0, 0.85, 0.2)
      else
        UI.Toast("该装备当前无法抓起", 1.0, 0.45, 0.3)
      end
    end, { fontSize = 14 })
    f.btnToBar:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -8, 10)

    -- ── 页 2~5 通用左列表 + 右详情操作容器 ──
    local lp = CreateFrame("Frame", nil, f)
    lp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    lp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    lp:Hide()
    f.listPane = lp

    local llW = math.floor((W - 34) * 0.62)
    local llBox = UI.CreateInsetBox(lp, false)
    llBox:SetPoint("TOPLEFT", lp, "TOPLEFT", 0, 0)
    llBox:SetPoint("BOTTOMLEFT", lp, "BOTTOMLEFT", 0, 0)
    llBox:SetWidth(llW)
    f.listScroll = UI.CreateScrollBox(llBox, llW - 10, H - 92)
    f.listScroll:SetPoint("TOPLEFT", llBox, "TOPLEFT", 5, -5)
    f.listScroll:SetPoint("BOTTOMRIGHT", llBox, "BOTTOMRIGHT", -5, 5)
    f.listPool = {}

    local lrBox = UI.CreateInsetBox(lp, false)
    lrBox:SetPoint("TOPLEFT", llBox, "TOPRIGHT", 10, 0)
    lrBox:SetPoint("BOTTOMRIGHT", lp, "BOTTOMRIGHT", 0, 0)
    f.listDetail = UI.CreateTooltipViewer(lrBox, 360, H - 200)
    f.listDetail:SetPoint("TOPLEFT", lrBox, "TOPLEFT", 8, -8)
    f.listDetail:SetPoint("TOPRIGHT", lrBox, "TOPRIGHT", -8, -8)
    f.listDetail:SetPoint("BOTTOM", lrBox, "BOTTOM", 0, 114)

    f.listAction1 = UI.CreateButton(lrBox, "追踪", 220, 44, nil, { fontSize = 15 })
    f.listAction1:SetPoint("BOTTOM", lrBox, "BOTTOM", 0, 60)
    f.listAction1:Hide()
    f.listAction2 = UI.CreateButton(lrBox, "状态", 220, 44, nil, { fontSize = 15 })
    f.listAction2:SetPoint("BOTTOM", lrBox, "BOTTOM", 0, 10)
    f.listAction2:Hide()

    f:SetScript("OnShow", function()
      cancelCharPlaceWatch()
      if CharacterFrame and CharacterFrame:IsShown() then CharacterFrame:Hide() end
      layoutMainTabs()
      refreshCharSubPage()
    end)
    f:Hide()
    UI.RegisterModal(f, { exclusive = true, combatClose = true })
    cf = f
    layoutMainTabs()
    return f
  end

  function UI.ToggleCharacter(tabName)
    local f = ensureCharFrame()
    local map = {
      PaperDollFrame = 1, PetPaperDollFrame = 2,
      ReputationFrame = 3, SkillFrame = 4, TokenFrame = 5,
    }
    local want = tabName and map[tabName] or nil
    if f:IsShown() and (not want or cState.mainTab == want) then
      f:Hide()
      return
    end
    if want then
      cState.mainTab = want
      layoutMainTabs()
    end
    if f:IsShown() then
      refreshCharSubPage()
    else
      f:Show()
    end
  end

  local origToggleCharacter = _G.ToggleCharacter
  _G.ToggleCharacter = function(tabName)
    if tabName == "PVPFrame" and origToggleCharacter then
      return origToggleCharacter(tabName)
    end
    UI.ToggleCharacter(tabName)
  end

  local cevt = CreateFrame("Frame")
  cevt:RegisterEvent("UNIT_INVENTORY_CHANGED")
  cevt:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
  cevt:RegisterEvent("BAG_UPDATE")
  cevt:RegisterEvent("UNIT_PET")
  cevt:RegisterEvent("UPDATE_FACTION")
  cevt:RegisterEvent("SKILL_LINES_CHANGED")
  cevt:RegisterEvent("CURRENCY_DISPLAY_UPDATE")
  cevt:RegisterEvent("PLAYER_DAMAGE_DONE_MODS")
  cevt:RegisterEvent("UNIT_STATS")
  cevt:RegisterEvent("UNIT_RESISTANCES")
  cevt:RegisterEvent("UNIT_ATTACK_POWER")
  cevt:RegisterEvent("COMBAT_RATING_UPDATE")
  cevt:SetScript("OnEvent", function(_, event, arg1)
    if not cf or not cf:IsShown() then return end
    if (event == "UNIT_INVENTORY_CHANGED" or event == "UNIT_PET" or event == "UNIT_STATS" or event == "UNIT_RESISTANCES" or event == "UNIT_ATTACK_POWER")
      and arg1 and arg1 ~= "player" and arg1 ~= "pet"
    then
      return
    end
    if event == "UNIT_PET" then
      layoutMainTabs()
    end
    refreshCharSubPage()
  end)
end

--------------------------------------------------------------------------------
-- B. 观察目标面板（AnillaInspectFrame：装备 / PvP / 天赋）
--------------------------------------------------------------------------------
if UI.ShouldTakeOver("inspectframe") then
  local insFrame = nil
  local insState = {
    unit = "target",
    mainTab = 1,       -- 1=装备 2=PvP 3=天赋
    selSlot = 1,       -- 当前选中的装备槽位
    talentGroup = nil, -- nil=自动跟随目标当前激活天赋组
    talentTab = nil,   -- nil=自动选中点数最多的主修系
    selTalent = nil,   -- 当前点选查看详情的天赋索引
  }

  local function safeInspectCall(fn, ...)
    if not fn then return nil end
    local ok, a, b, c, d, e, f, g, h = pcall(fn, ...)
    if ok then return a, b, c, d, e, f, g, h end
    return nil
  end

  local function refreshInspectEquip(autoCompare)
    if not insFrame then return end
    local unit = insState.unit
    if insFrame.model and insFrame.model.SetUnit then
      pcall(insFrame.model.SetUnit, insFrame.model, unit)
      local rot = insFrame.model._rot or 0.61
      if insFrame.model.SetRotation then
        pcall(insFrame.model.SetRotation, insFrame.model, rot)
      elseif insFrame.model.SetFacing then
        pcall(insFrame.model.SetFacing, insFrame.model, rot)
      end
    end

    for _, def in ipairs(SLOT_DEFS) do
      local b = insFrame.slots[def.id]
      local tex = GetInventoryItemTexture(unit, def.id)
      local q = GetInventoryItemQuality(unit, def.id)
      local link = GetInventoryItemLink(unit, def.id)
      if tex then
        b.icon:SetTexture(tex); b.icon:Show()
        local qr, qg, qb = UI.QualityColor(q)
        b:SetBorderColor(q and q >= 2 and qr or 0.55, q and q >= 2 and qg or 0.52, q and q >= 2 and qb or 0.47, 1, 2)
        local ilvl = link and GetItemInfo and select(4, GetItemInfo(link)) or 0
        b.ilvlText:SetText(ilvl > 1 and tostring(ilvl) or "")
        b.countText:SetText("")
      else
        b.icon:Hide(); b.ilvlText:SetText("")
        b.countText:SetText(def.label)
        b.countText:SetTextColor(0.58, 0.55, 0.50)
        b:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
      end
      if insState.selSlot == def.id then
        b.selGlow:Show()
        b:SetBorderColor(1.0, 0.84, 0.12, 1, 3)
      else
        b.selGlow:Hide()
      end
    end

    local link = GetInventoryItemLink(unit, insState.selSlot)
    if link then
      local lines = UI.ScanTooltip(function(tt) tt:SetInventoryItem(unit, insState.selSlot) end)
      if lines and #lines > 0 then
        insFrame.detail:SetLines(lines)
      else
        local iname = GetItemInfo and GetItemInfo(link) or link
        insFrame.detail:Clear(tostring(iname) .. "\n\n正在向服务器读取装备详情...")
      end
      insFrame.btnTry:Enable()
      insFrame.btnChat:Enable()
      if autoCompare then
        UI.ShowCompare(insFrame.equipRightBox, function(tt)
          tt:SetInventoryItem(unit, insState.selSlot)
        end, "LEFT", { link = link, compareOnly = true, silent = true })
      end
    else
      local def = SLOT_BY_ID[insState.selSlot]
      insFrame.detail:Clear("该部位 [" .. (def and def.label or "") .. "] 未装备物品，或正在向服务器请求观察数据...")
      insFrame.btnTry:Disable()
      insFrame.btnChat:Disable()
      if autoCompare then
        UI.HideCompare()
      end
    end
  end

  local function refreshInspectPvP()
    if not insFrame then return end
    local unit = insState.unit
    local hasData = (HasInspectHonorData and HasInspectHonorData()) and true or false
    if not hasData and RequestInspectHonorData then
      pcall(RequestInspectHonorData)
    end

    local todayHK, todayHonor, yestHK, yestHonor, lifeHK, highRank = 0, 0, 0, 0, 0, 0
    if GetInspectHonorData then
      local a, b, c, d, e, f = safeInspectCall(GetInspectHonorData)
      todayHK = a or 0
      todayHonor = b or 0
      yestHK = c or 0
      yestHonor = d or 0
      lifeHK = e or 0
      highRank = f or 0
    end

    local facEn, facZh = safeInspectCall(UnitFactionGroup, unit)
    local facLabel = facZh or (facEn == "Horde" and "部落" or (facEn == "Alliance" and "联盟" or "中立"))
    if facEn == "Horde" then
      insFrame.pvpFactionText:SetTextColor(1.0, 0.30, 0.25)
    elseif facEn == "Alliance" then
      insFrame.pvpFactionText:SetTextColor(0.32, 0.68, 1.0)
    else
      insFrame.pvpFactionText:SetTextColor(0.95, 0.85, 0.45)
    end
    insFrame.pvpFactionText:SetText(facLabel .. " · PvP 荣誉统计")
    if hasData then
      insFrame.pvpStatusText:SetText("已同步服务器荣誉与竞技场数据")
      insFrame.pvpStatusText:SetTextColor(0.42, 0.92, 0.46)
    else
      insFrame.pvpStatusText:SetText("正在向服务器请求目标 PvP 数据...")
      insFrame.pvpStatusText:SetTextColor(0.88, 0.78, 0.48)
    end

    insFrame.pvpLifeVal:SetText(tostring(math.floor(lifeHK)))
    local rows = {
      { "今日荣誉击杀", tostring(math.floor(todayHK)), 1.0, 0.92, 0.65 },
      { "今日获得荣誉", tostring(math.floor(todayHonor)), 1.0, 0.82, 0.15 },
      { "昨日荣誉击杀", tostring(math.floor(yestHK)), 0.92, 0.92, 0.92 },
      { "昨日获得荣誉", tostring(math.floor(yestHonor)), 0.92, 0.85, 0.65 },
      { "历史最高军衔", highRank > 0 and ("军衔 " .. tostring(math.floor(highRank))) or "无", 0.75, 0.88, 1.0 },
    }
    for i, info in ipairs(rows) do
      local r = insFrame.pvpStatRows[i]
      if r then
        r.left:SetText(info[1])
        r.right:SetText(info[2])
        r.right:SetTextColor(info[3], info[4], info[5])
      end
    end

    -- 扫描目标 3 支竞技场战队（2v2 / 3v3 / 5v5）
    local bySize = {}
    if GetInspectArenaTeamData then
      for idx = 1, 3 do
        local tname, tsize, rating, games, wins, played, personal = safeInspectCall(GetInspectArenaTeamData, idx)
        if tname and tname ~= "" and tsize and tsize > 0 then
          bySize[tsize] = {
            name = tname,
            size = tsize,
            rating = rating or 0,
            games = games or 0,
            wins = wins or 0,
            played = played or 0,
            personal = personal or 0,
          }
        end
      end
    end

    local brackets = {
      { size = 2, label = "2v2 竞技场" },
      { size = 3, label = "3v3 竞技场" },
      { size = 5, label = "5v5 竞技场" },
    }
    for i, br in ipairs(brackets) do
      local card = insFrame.arenaCards[i]
      local t = bySize[br.size]
      if t then
        local losses = math.max(0, t.games - t.wins)
        local winRate = t.games > 0 and math.floor((t.wins / t.games) * 100 + 0.5) or 0
        card:SetBackdropBorderColor(0.76, 0.65, 0.40, 1)
        card.title:SetText(string.format("[%s]  %s", br.label, t.name))
        card.title:SetTextColor(1.0, 0.84, 0.15)
        card.rating:SetText("战队等级 " .. tostring(math.floor(t.rating)))
        card.rating:SetTextColor(0.30, 1.0, 0.42)
        card.line1:SetText(string.format("个人等级：%d    个人参赛：%d 场", math.floor(t.personal), math.floor(t.played)))
        card.line1:SetTextColor(0.94, 0.90, 0.82)
        card.line2:SetText(string.format("本季战绩：%d 胜 / %d 负（共 %d 场 · 胜率 %d%%）", math.floor(t.wins), math.floor(losses), math.floor(t.games), winRate))
        card.line2:SetTextColor(0.78, 0.86, 0.96)
      else
        card:SetBackdropBorderColor(0.38, 0.35, 0.31, 0.95)
        card.title:SetText("[" .. br.label .. "]")
        card.title:SetTextColor(0.76, 0.72, 0.64)
        card.rating:SetText("未加入战队")
        card.rating:SetTextColor(0.58, 0.55, 0.50)
        card.line1:SetText("目标当前未加入此赛制竞技场战队")
        card.line1:SetTextColor(0.58, 0.56, 0.52)
        card.line2:SetText(hasData and "暂无战队战绩记录" or "等待服务器返回竞技场数据...")
        card.line2:SetTextColor(0.50, 0.48, 0.45)
      end
    end
  end

  local function refreshInspectTalentDetail(groupIdx, tabsMeta)
    if not insFrame then return end
    local tab = insState.talentTab or 1
    if insState.selTalent then
      local lines = UI.ScanTooltip(function(tt)
        tt:SetTalent(tab, insState.selTalent, true, false, groupIdx)
      end)
      if lines and #lines > 0 then
        insFrame.talentDetail:SetLines(lines)
        insFrame.btnTalentOverview:Show()
        return
      end
    end

    insFrame.btnTalentOverview:Hide()
    local lines = {}
    if not tabsMeta or #tabsMeta == 0 then
      insFrame.talentDetail:Clear("正在向服务器请求目标天赋数据...\n\n（10级以下角色或尚未分配天赋值时将显示为空）")
      return
    end

    local ptsParts = {}
    local totalPts = 0
    local primaryName, primaryPts = tabsMeta[1].name or "天赋", -1
    for _, tm in ipairs(tabsMeta) do
      ptsParts[#ptsParts + 1] = tostring(tm.points or 0)
      totalPts = totalPts + (tm.points or 0)
      if (tm.points or 0) > primaryPts then
        primaryPts = tm.points or 0
        primaryName = tm.name or "天赋"
      end
    end
    lines[#lines + 1] = {
      left = string.format("配点总览：%s（%s）", primaryPts > 0 and primaryName or "未分配", table.concat(ptsParts, " / ")),
      lr = 1.0, lg = 0.84, lb = 0.12,
      right = "共 " .. tostring(totalPts) .. " 点", rr = 0.45, rg = 0.95, rb = 0.55,
    }
    lines[#lines + 1] = {
      left = "轻点左侧任意天赋图标可查看完整说明",
      lr = 0.72, lg = 0.68, lb = 0.60, right = "",
    }

    local curMeta = tabsMeta[tab]
    if curMeta then
      lines[#lines + 1] = {
        left = "— " .. (curMeta.name or ("第" .. tab .. "系")) .. " 已点天赋 —",
        lr = 1.0, lg = 0.82, lb = 0.0, right = tostring(curMeta.points or 0) .. " 点", rr = 1.0, rg = 0.82, rb = 0.0,
      }
      local n = safeInspectCall(GetNumTalents, tab, true, false) or 0
      local added = 0
      for i = 1, n do
        local tname, _, tier, _, rank, maxRank = safeInspectCall(GetTalentInfo, tab, i, true, false, groupIdx)
        if tname and (rank or 0) > 0 then
          added = added + 1
          local full = (maxRank or 0) > 0 and rank >= maxRank
          lines[#lines + 1] = {
            left = string.format("第%d层 · %s", tier or 1, tname),
            lr = 0.95, lg = 0.92, lb = 0.84,
            right = string.format("%d / %d", rank or 0, maxRank or 0),
            rr = full and 1.0 or 0.30, rg = full and 0.84 or 1.0, rb = full and 0.12 or 0.35,
          }
        end
      end
      if added == 0 then
        lines[#lines + 1] = { left = "该系未投入天赋点数", lr = 0.65, lg = 0.62, lb = 0.56, right = "" }
      end
    end
    insFrame.talentDetail:SetLines(lines)
  end

  local function refreshInspectTalents()
    if not insFrame then return end
    local numGroups = safeInspectCall(GetNumTalentGroups, true, false) or 1
    local activeGroup = safeInspectCall(GetActiveTalentGroup, true, false) or 1
    if numGroups < 1 then numGroups = 1 end
    if not insState.talentGroup or insState.talentGroup < 1 or insState.talentGroup > numGroups then
      insState.talentGroup = activeGroup
    end
    local groupIdx = insState.talentGroup

    -- 双天赋按钮显示与高亮
    if numGroups >= 2 then
      for g = 1, 2 do
        local gb = insFrame.talentGroupBtns[g]
        local baseLbl = (g == 1) and "主天赋" or "副天赋"
        gb.label:SetText((g == activeGroup) and ("★ " .. baseLbl) or baseLbl)
        gb:SetActive(groupIdx == g)
        gb:Show()
      end
      insFrame.talentSummaryLabel:Hide()
    else
      for g = 1, 2 do insFrame.talentGroupBtns[g]:Hide() end
      insFrame.talentSummaryLabel:Show()
    end

    local numTabs = safeInspectCall(GetNumTalentTabs, true, false) or 0
    local tabsMeta = {}
    local bestTab, bestPts = 1, -1
    local ptsList = {}
    for t = 1, math.min(numTabs, 3) do
      local tname, ticon, spent = safeInspectCall(GetTalentTabInfo, t, true, false, groupIdx)
      spent = spent or 0
      tabsMeta[t] = { name = tname or ("天赋" .. t), icon = ticon, points = spent }
      ptsList[#ptsList + 1] = tostring(spent)
      if spent > bestPts then
        bestPts = spent
        bestTab = t
      end
    end

    if numTabs > 0 then
      if not insState.talentTab or insState.talentTab < 1 or insState.talentTab > numTabs then
        insState.talentTab = bestTab
      end
      insFrame.talentSummaryLabel:SetText("配点：" .. table.concat(ptsList, " / "))
    else
      insState.talentTab = 1
      insFrame.talentSummaryLabel:SetText("等待天赋数据...")
    end

    for t = 1, 3 do
      local tb = insFrame.talentTreeTabs[t]
      local meta = tabsMeta[t]
      if meta then
        tb.label:SetText(string.format("%s (%d)", meta.name, meta.points))
        tb:SetActive(insState.talentTab == t)
        tb:Show()
      else
        tb:Hide()
      end
    end

    -- 渲染选中天赋树的 4 列网格
    local sf = insFrame.talentScroll
    local content = sf.content
    for _, btn in ipairs(insFrame.talentPool) do btn:Hide() end

    if numTabs == 0 then
      insFrame.talentEmptyHint:SetText("正在向服务器请求目标天赋数据...")
      insFrame.talentEmptyHint:Show()
      sf:SetContentHeight(100)
      refreshInspectTalentDetail(groupIdx, tabsMeta)
      return
    end

    local curTab = insState.talentTab
    local numTalents = safeInspectCall(GetNumTalents, curTab, true, false) or 0
    if numTalents == 0 then
      insFrame.talentEmptyHint:SetText("该系暂无可展示的天赋数据")
      insFrame.talentEmptyHint:Show()
      sf:SetContentHeight(100)
      refreshInspectTalentDetail(groupIdx, tabsMeta)
      return
    end
    insFrame.talentEmptyHint:Hide()

    local cw = math.max(460, (sf:GetWidth() or 540) - 16)
    local colW = math.floor(cw / 4)
    local rowH = 84
    local maxTier = 1

    for i = 1, numTalents do
      local tname, ticon, tier, col, rank, maxRank = safeInspectCall(GetTalentInfo, curTab, i, true, false, groupIdx)
      tier = tier or 1
      col = col or 1
      rank = rank or 0
      maxRank = maxRank or 1
      if tier > maxTier then maxTier = tier end

      local node = insFrame.talentPool[i]
      if not node then
        node = CreateFrame("Button", nil, content)
        node:SetSize(colW - 6, rowH - 4)
        node:RegisterForClicks("LeftButtonUp")
        local slot = UI.CreateItemSlot(node, 52)
        slot:SetPoint("TOP", node, "TOP", 0, -2)
        slot:EnableMouse(false)
        node.slot = slot

        local nm = node:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nm, 11, "")
        nm:SetPoint("TOP", slot, "BOTTOM", 0, -3)
        nm:SetWidth(colW - 8)
        nm:SetJustifyH("CENTER")
        nm:SetWordWrap(false)
        node.nameText = nm

        node:SetScript("OnClick", function(self)
          UI.HideCompare()
          insState.selTalent = self._talentIdx
          refreshInspectTalents()
        end)
        insFrame.talentPool[i] = node
      end

      node._talentIdx = i
      node:SetSize(colW - 6, rowH - 4)
      node.nameText:SetWidth(colW - 8)
      node:ClearAllPoints()
      local x = (col - 1) * colW + 3
      local y = -(8 + (tier - 1) * rowH)
      node:SetPoint("TOPLEFT", content, "TOPLEFT", x, y)

      local slot = node.slot
      if ticon and ticon ~= "" then
        slot.icon:SetTexture(ticon)
        slot.icon:Show()
      else
        slot.icon:Hide()
      end
      slot.ilvlText:SetText("")
      slot.countText:SetText(string.format("%d/%d", rank, maxRank))
      if rank >= maxRank and maxRank > 0 then
        slot.icon:SetDesaturated(false)
        slot.icon:SetVertexColor(1, 1, 1)
        slot:SetBorderColor(1.0, 0.82, 0.12, 1, 2)
        slot.countText:SetTextColor(1.0, 0.86, 0.15)
        node.nameText:SetTextColor(1.0, 0.90, 0.45)
      elseif rank > 0 then
        slot.icon:SetDesaturated(false)
        slot.icon:SetVertexColor(1, 1, 1)
        slot:SetBorderColor(0.20, 0.90, 0.30, 1, 2)
        slot.countText:SetTextColor(0.30, 1.0, 0.35)
        node.nameText:SetTextColor(0.88, 0.95, 0.84)
      else
        slot.icon:SetDesaturated(true)
        slot.icon:SetVertexColor(0.45, 0.45, 0.45)
        slot:SetBorderColor(0.30, 0.28, 0.26, 0.85, 2)
        slot.countText:SetTextColor(0.55, 0.53, 0.50)
        node.nameText:SetTextColor(0.55, 0.53, 0.50)
      end
      if insState.selTalent == i then
        slot.selGlow:Show()
        slot:SetBorderColor(1.0, 0.88, 0.20, 1, 3)
      else
        slot.selGlow:Hide()
      end
      node.nameText:SetText(tname or "")
      node:Show()
    end

    sf:SetContentHeight(maxTier * rowH + 18)
    refreshInspectTalentDetail(groupIdx, tabsMeta)
  end

  local function refreshInspect(autoCompare)
    if not insFrame or not insFrame:IsShown() then return end
    local unit = insState.unit
    if not UnitExists(unit) then insFrame:Hide(); return end

    local name = UnitName(unit) or "目标"
    local lvl = UnitLevel(unit) or "??"
    local race = UnitRace(unit) or ""
    local cls = UnitClass(unit) or ""
    local avgIlvl = calcUnitAvgIlvlAndDur(unit)
    insFrame.titleText:SetText(string.format("观察：%s · %s级 %s %s  |  平均装等 %d", name, tostring(lvl), race, cls, avgIlvl))
    if SetPortraitTexture and insFrame.portraitBadge then
      pcall(SetPortraitTexture, insFrame.portraitBadge.icon, unit)
    end

    for k, tabBtn in ipairs(insFrame.mainTabs) do
      tabBtn:SetActive(insState.mainTab == k)
    end
    insFrame.equipPane:Hide()
    insFrame.pvpPane:Hide()
    insFrame.talentPane:Hide()

    if insState.mainTab == 1 then
      insFrame.equipPane:Show()
      pcall(refreshInspectEquip, autoCompare)
    elseif insState.mainTab == 2 then
      insFrame.pvpPane:Show()
      pcall(refreshInspectPvP)
    else
      insFrame.talentPane:Show()
      pcall(refreshInspectTalents)
    end
  end

  local function ensureInspect()
    if insFrame then return insFrame end
    local W, H = UI.SafeSize(1040, 656)
    local f = CreateFrame("Frame", "AnillaInspectFrame", UIParent)
    f:SetSize(W, H)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 14)
    UI.ApplyWindowStyle(f, {
      title = "观察目标",
      portraitTex = "Interface\\Icons\\INV_Misc_Spyglass_03",
      onClose = function(self) self:Hide() end,
    })

    -- 底部 3 个经典金属梯形大页签：装备 / PvP / 天赋
    local tabNames = { "装备", "PvP", "天赋" }
    f.mainTabs = {}
    for i, lbl in ipairs(tabNames) do
      local t = UI.CreateTab(f, lbl, 136, 38, function()
        UI.HideCompare()
        insState.mainTab = i
        if i == 2 and RequestInspectHonorData and not (HasInspectHonorData and HasInspectHonorData()) then
          pcall(RequestInspectHonorData)
        end
        refreshInspect(false)
      end)
      t:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 20 + (i - 1) * 144, 4)
      t:SetActive(i == 1)
      f.mainTabs[i] = t
    end

    -- ── 页 1：装备与 3D 模型（点击装备自动与自身同部位对比）──
    local eqPane = CreateFrame("Frame", nil, f)
    eqPane:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    eqPane:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    f.equipPane = eqPane

    local leftBox = UI.CreateInsetBox(eqPane, false)
    leftBox:SetPoint("TOPLEFT", eqPane, "TOPLEFT", 0, 0)
    leftBox:SetPoint("BOTTOMLEFT", eqPane, "BOTTOMLEFT", 0, 0)
    leftBox:SetWidth(520)
    UI.BindDismissCompare(leftBox, true)

    f.slots = {}
    for _, def in ipairs(SLOT_DEFS) do
      local b = UI.CreateItemSlot(leftBox, 50)
      if def.col == "L" then
        b:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 10, -(10 + (def.row - 1) * 56))
      elseif def.col == "R" then
        b:SetPoint("TOPRIGHT", leftBox, "TOPRIGHT", -10, -(10 + (def.row - 1) * 56))
      else
        b:SetPoint("BOTTOM", leftBox, "BOTTOM", (def.row - 2) * 60, 10)
      end
      b:SetScript("OnClick", function()
        insState.selSlot = def.id
        refreshInspect(true)
      end)
      f.slots[def.id] = b
    end

    local model = CreateFrame("PlayerModel", "AnillaInspectModel", leftBox)
    model:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 68, -12)
    model:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -68, 108)
    model:SetFrameLevel(leftBox:GetFrameLevel() + 2)
    attachDragRotate(model, 0.61)
    f.model = model

    local rotHint = leftBox:CreateFontString(nil, "OVERLAY")
    UI.SetFont(rotHint, 12, "")
    rotHint:SetTextColor(0.72, 0.68, 0.60, 0.85)
    rotHint:SetPoint("BOTTOM", leftBox, "BOTTOM", 0, 92)
    rotHint:SetText("单指左右拖动旋转")

    local btnResetRot = UI.CreateButton(leftBox, "重置视角", 98, 26, function()
      UI.HideCompare()
      model._rot = 0.61
      if model.SetRotation then
        pcall(model.SetRotation, model, 0.61)
      elseif model.SetFacing then
        pcall(model.SetFacing, model, 0.61)
      end
    end, { fontSize = 12 })
    btnResetRot:SetPoint("BOTTOM", leftBox, "BOTTOM", 0, 64)

    local rightBox = UI.CreateInsetBox(eqPane, false)
    rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
    rightBox:SetPoint("BOTTOMRIGHT", eqPane, "BOTTOMRIGHT", 0, 0)
    UI.BindDismissCompare(rightBox, true)
    f.equipRightBox = rightBox

    local rw = math.max(280, W - 24 - 520 - 10)
    f.detail = UI.CreateTooltipViewer(rightBox, rw - 16, H - 180)
    f.detail:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 8, -8)
    f.detail:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -8, -8)
    f.detail:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 82)
    UI.BindDismissCompare(f.detail, true)
    UI.BindDismissCompare(f.detail.scroll, true)
    UI.BindDismissCompare(f.detail.scroll.content, true)

    local cmpTip = rightBox:CreateFontString(nil, "OVERLAY")
    UI.SetFont(cmpTip, 12, "")
    cmpTip:SetTextColor(0.72, 0.68, 0.58)
    cmpTip:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 12, 60)
    cmpTip:SetText("轻点左侧装备自动与自身同部位对比")

    local bw = math.floor((rw - 28) / 2)
    local btnTry = UI.CreateButton(rightBox, "试穿外观", bw, 42, function()
      UI.HideCompare()
      local link = GetInventoryItemLink(insState.unit, insState.selSlot)
      if link and DressUpItemLink then DressUpItemLink(link) end
    end, { fontSize = 14 })
    btnTry:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 12)
    f.btnTry = btnTry

    local btnChat = UI.CreateButton(rightBox, "发到聊天", bw, 42, function()
      UI.HideCompare()
      local link = GetInventoryItemLink(insState.unit, insState.selSlot)
      if link then UI.InsertChatLink(link) end
    end, { fontSize = 14 })
    btnChat:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 12)
    f.btnChat = btnChat

    -- ── 页 2：PvP 荣誉与竞技场战队 ──
    local pvpPane = CreateFrame("Frame", nil, f)
    pvpPane:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    pvpPane:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    pvpPane:Hide()
    f.pvpPane = pvpPane

    local pvpLeftW = math.floor((W - 34) * 0.44)
    local pvpLeft = UI.CreateInsetBox(pvpPane, false)
    pvpLeft:SetPoint("TOPLEFT", pvpPane, "TOPLEFT", 0, 0)
    pvpLeft:SetPoint("BOTTOMLEFT", pvpPane, "BOTTOMLEFT", 0, 0)
    pvpLeft:SetWidth(pvpLeftW)

    local facTxt = pvpLeft:CreateFontString(nil, "OVERLAY")
    UI.SetFont(facTxt, 17, "OUTLINE")
    facTxt:SetPoint("TOPLEFT", pvpLeft, "TOPLEFT", 16, -16)
    facTxt:SetTextColor(1.0, 0.82, 0.0)
    facTxt:SetText("PvP 荣誉统计")
    f.pvpFactionText = facTxt

    local stTxt = pvpLeft:CreateFontString(nil, "OVERLAY")
    UI.SetFont(stTxt, 12, "")
    stTxt:SetPoint("TOPLEFT", facTxt, "BOTTOMLEFT", 0, -6)
    stTxt:SetTextColor(0.82, 0.78, 0.64)
    stTxt:SetText("")
    f.pvpStatusText = stTxt

    local lifeCard = UI.CreateInsetBox(pvpLeft, false)
    lifeCard:SetPoint("TOPLEFT", pvpLeft, "TOPLEFT", 14, -68)
    lifeCard:SetPoint("TOPRIGHT", pvpLeft, "TOPRIGHT", -14, -68)
    lifeCard:SetHeight(104)
    lifeCard:SetBackdropColor(0.14, 0.11, 0.09, 0.96)
    lifeCard:SetBackdropBorderColor(0.74, 0.62, 0.36, 1)

    local lifeLbl = lifeCard:CreateFontString(nil, "OVERLAY")
    UI.SetFont(lifeLbl, 14, "OUTLINE")
    lifeLbl:SetPoint("TOP", lifeCard, "TOP", 0, -16)
    lifeLbl:SetTextColor(0.92, 0.84, 0.62)
    lifeLbl:SetText("生涯总荣誉击杀")

    local lifeVal = lifeCard:CreateFontString(nil, "OVERLAY")
    UI.SetFont(lifeVal, 30, "OUTLINE")
    lifeVal:SetPoint("BOTTOM", lifeCard, "BOTTOM", 0, 18)
    lifeVal:SetTextColor(1.0, 0.85, 0.15)
    lifeVal:SetText("0")
    f.pvpLifeVal = lifeVal

    f.pvpStatRows = {}
    for i = 1, 5 do
      local row = CreateFrame("Frame", nil, pvpLeft)
      row:SetPoint("TOPLEFT", pvpLeft, "TOPLEFT", 14, -(188 + (i - 1) * 48))
      row:SetPoint("TOPRIGHT", pvpLeft, "TOPRIGHT", -14, -(188 + (i - 1) * 48))
      row:SetHeight(42)
      local bg = row:CreateTexture(nil, "BACKGROUND")
      bg:SetAllPoints(row)
      bg:SetTexture("Interface\\Buttons\\WHITE8X8")
      bg:SetVertexColor(0.12, 0.10, 0.09, 0.85)
      local lf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(lf, 15, "")
      lf:SetPoint("LEFT", row, "LEFT", 14, 0)
      lf:SetTextColor(0.90, 0.86, 0.78)
      lf:SetText("")
      local rf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(rf, 16, "OUTLINE")
      rf:SetPoint("RIGHT", row, "RIGHT", -14, 0)
      rf:SetTextColor(1, 1, 1)
      rf:SetText("0")
      row.left, row.right = lf, rf
      f.pvpStatRows[i] = row
    end

    local pvpRight = UI.CreateInsetBox(pvpPane, false)
    pvpRight:SetPoint("TOPLEFT", pvpLeft, "TOPRIGHT", 10, 0)
    pvpRight:SetPoint("BOTTOMRIGHT", pvpPane, "BOTTOMRIGHT", 0, 0)

    local arHdr = pvpRight:CreateFontString(nil, "OVERLAY")
    UI.SetFont(arHdr, 16, "OUTLINE")
    arHdr:SetPoint("TOPLEFT", pvpRight, "TOPLEFT", 16, -16)
    arHdr:SetTextColor(1.0, 0.82, 0.0)
    arHdr:SetText("— 竞技场战队（2v2 / 3v3 / 5v5）—")

    f.arenaCards = {}
    for i = 1, 3 do
      local card = UI.CreateInsetBox(pvpRight, false)
      card:SetPoint("TOPLEFT", pvpRight, "TOPLEFT", 14, -(54 + (i - 1) * 168))
      card:SetPoint("TOPRIGHT", pvpRight, "TOPRIGHT", -14, -(54 + (i - 1) * 168))
      card:SetHeight(154)
      card:SetBackdropColor(0.11, 0.10, 0.09, 0.94)

      local ct = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(ct, 16, "OUTLINE")
      ct:SetPoint("TOPLEFT", card, "TOPLEFT", 16, -16)
      ct:SetTextColor(1.0, 0.84, 0.15)
      ct:SetText("")

      local cr = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(cr, 17, "OUTLINE")
      cr:SetPoint("TOPRIGHT", card, "TOPRIGHT", -16, -16)
      cr:SetTextColor(0.30, 1.0, 0.42)
      cr:SetText("")

      local l1 = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(l1, 14, "")
      l1:SetPoint("TOPLEFT", card, "TOPLEFT", 16, -58)
      l1:SetPoint("TOPRIGHT", card, "TOPRIGHT", -16, -58)
      l1:SetJustifyH("LEFT")
      l1:SetTextColor(0.92, 0.88, 0.80)
      l1:SetText("")

      local l2 = card:CreateFontString(nil, "OVERLAY")
      UI.SetFont(l2, 14, "")
      l2:SetPoint("TOPLEFT", card, "TOPLEFT", 16, -94)
      l2:SetPoint("TOPRIGHT", card, "TOPRIGHT", -16, -94)
      l2:SetJustifyH("LEFT")
      l2:SetTextColor(0.78, 0.86, 0.96)
      l2:SetText("")

      card.title, card.rating, card.line1, card.line2 = ct, cr, l1, l2
      f.arenaCards[i] = card
    end

    -- ── 页 3：观察目标天赋（三系天赋树 + 双天赋切换 + 详情）──
    local talPane = CreateFrame("Frame", nil, f)
    talPane:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    talPane:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    talPane:Hide()
    f.talentPane = talPane

    local talTop = CreateFrame("Frame", nil, talPane)
    talTop:SetPoint("TOPLEFT", talPane, "TOPLEFT", 0, 0)
    talTop:SetPoint("TOPRIGHT", talPane, "TOPRIGHT", 0, 0)
    talTop:SetHeight(42)

    f.talentTreeTabs = {}
    for t = 1, 3 do
      local tb = UI.CreateTab(talTop, "天赋" .. t, 174, 36, function()
        UI.HideCompare()
        insState.talentTab = t
        insState.selTalent = nil
        refreshInspectTalents()
      end)
      tb:SetPoint("TOPLEFT", talTop, "TOPLEFT", (t - 1) * 182, -2)
      f.talentTreeTabs[t] = tb
    end

    f.talentGroupBtns = {}
    for g = 1, 2 do
      local gb = UI.CreateTab(talTop, g == 1 and "主天赋" or "副天赋", 104, 34, function()
        UI.HideCompare()
        insState.talentGroup = g
        insState.talentTab = nil
        insState.selTalent = nil
        refreshInspectTalents()
      end)
      gb:SetPoint("TOPRIGHT", talTop, "TOPRIGHT", -(2 - g) * 112, -3)
      gb:Hide()
      f.talentGroupBtns[g] = gb
    end

    local sumLbl = talTop:CreateFontString(nil, "OVERLAY")
    UI.SetFont(sumLbl, 14, "OUTLINE")
    sumLbl:SetPoint("RIGHT", talTop, "RIGHT", -8, 0)
    sumLbl:SetTextColor(1.0, 0.84, 0.25)
    sumLbl:SetText("")
    f.talentSummaryLabel = sumLbl

    local talLeftW = math.floor((W - 34) * 0.56)
    local talLeft = UI.CreateInsetBox(talPane, false)
    talLeft:SetPoint("TOPLEFT", talPane, "TOPLEFT", 0, -46)
    talLeft:SetPoint("BOTTOMLEFT", talPane, "BOTTOMLEFT", 0, 0)
    talLeft:SetWidth(talLeftW)

    f.talentScroll = UI.CreateScrollBox(talLeft, talLeftW - 10, H - 140)
    f.talentScroll:SetPoint("TOPLEFT", talLeft, "TOPLEFT", 5, -5)
    f.talentScroll:SetPoint("BOTTOMRIGHT", talLeft, "BOTTOMRIGHT", -5, 5)
    f.talentPool = {}

    local talEmpty = talLeft:CreateFontString(nil, "OVERLAY")
    UI.SetFont(talEmpty, 15, "")
    talEmpty:SetPoint("CENTER", talLeft, "CENTER", 0, 0)
    talEmpty:SetTextColor(0.75, 0.72, 0.64)
    talEmpty:SetText("")
    talEmpty:Hide()
    f.talentEmptyHint = talEmpty

    local talRight = UI.CreateInsetBox(talPane, false)
    talRight:SetPoint("TOPLEFT", talLeft, "TOPRIGHT", 10, 0)
    talRight:SetPoint("BOTTOMRIGHT", talPane, "BOTTOMRIGHT", 0, 0)

    local trW = math.max(260, W - 24 - talLeftW - 10)
    f.talentDetail = UI.CreateTooltipViewer(talRight, trW - 16, H - 190)
    f.talentDetail:SetPoint("TOPLEFT", talRight, "TOPLEFT", 8, -8)
    f.talentDetail:SetPoint("TOPRIGHT", talRight, "TOPRIGHT", -8, -8)
    f.talentDetail:SetPoint("BOTTOM", talRight, "BOTTOM", 0, 62)

    local btnOverview = UI.CreateButton(talRight, "返回配点总览", 180, 40, function()
      UI.HideCompare()
      insState.selTalent = nil
      refreshInspectTalents()
    end, { fontSize = 14 })
    btnOverview:SetPoint("BOTTOM", talRight, "BOTTOM", 0, 12)
    btnOverview:Hide()
    f.btnTalentOverview = btnOverview

    f:SetScript("OnShow", function()
      if InspectFrame and InspectFrame:IsShown() then InspectFrame:Hide() end
      refreshInspect(false)
    end)
    f:SetScript("OnHide", function()
      UI.HideCompare()
      if ClearInspectPlayer then pcall(ClearInspectPlayer) end
    end)
    f:Hide()
    UI.RegisterModal(f, { exclusive = true, combatClose = true })
    insFrame = f
    return f
  end

  local ievt = CreateFrame("Frame")
  ievt:RegisterEvent("INSPECT_TALENT_READY")
  ievt:RegisterEvent("INSPECT_HONOR_UPDATE")
  ievt:RegisterEvent("INSPECT_READY")
  ievt:RegisterEvent("UNIT_INVENTORY_CHANGED")
  ievt:SetScript("OnEvent", function(_, event, arg1)
    if not insFrame or not insFrame:IsShown() then return end
    if event == "UNIT_INVENTORY_CHANGED" and arg1 and arg1 ~= insState.unit then return end
    refreshInspect(false)
  end)

  _G.InspectUnit = function(unit)
    local targetUnit = unit or "target"
    if CanInspect and not CanInspect(targetUnit, true) then
      return
    end
    insState.unit = targetUnit
    insState.mainTab = 1
    insState.selSlot = 1
    insState.talentGroup = nil
    insState.talentTab = nil
    insState.selTalent = nil
    UI.HideCompare()
    if NotifyInspect then pcall(NotifyInspect, insState.unit) end
    if RequestInspectHonorData then pcall(RequestInspectHonorData) end
    local f = ensureInspect()
    if f:IsShown() then
      refreshInspect(false)
    else
      f:Show()
    end
  end
end

--------------------------------------------------------------------------------
-- C. 触控试衣间（AnillaDressUpFrame）
--------------------------------------------------------------------------------
if UI.ShouldTakeOver("dressupframe") then
  local duFrame = nil
  local duTriedLinks = {}
  local function ensureDressUp()
    if duFrame then return duFrame end
    local f = CreateFrame("Frame", "AnillaDressUpFrame", UIParent)
    f:SetSize(580, 620)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 8)
    UI.ApplyWindowStyle(f, {
      title = "试衣间（单指左右拖动旋转角色）",
      portraitTex = "Interface\\Icons\\INV_Chest_Cloth_17",
      strata = "DIALOG",
      onClose = function(self) self:Hide() end,
    })
    local stage = UI.CreateInsetBox(f, false)
    stage:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -68)
    stage:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -16, 68)
    stage:SetFrameLevel(f:GetFrameLevel() + 1)

    local m = CreateFrame("DressUpModel", "AnillaDressUpModel", stage)
    m:SetPoint("TOPLEFT", stage, "TOPLEFT", 6, -6)
    m:SetPoint("BOTTOMRIGHT", stage, "BOTTOMRIGHT", -6, 6)
    m:SetFrameLevel(stage:GetFrameLevel() + 2)
    attachDragRotate(m)
    f.model = m

    local bReset = UI.CreateButton(f, "重置外观", 156, 44, function()
      duTriedLinks = {}
      if m.Dress then pcall(m.Dress, m) end
      m._rot = 0.61
      if m.SetRotation then pcall(m.SetRotation, m, 0.61) end
    end)
    bReset:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 28, 14)

    -- 脱光角色原本穿着的装备，同时保留本次试衣间正在试穿的装备
    local bUndress = UI.CreateButton(f, "脱光试穿", 156, 44, function()
      if m.Undress then pcall(m.Undress, m) end
      if m.TryOn and #duTriedLinks > 0 then
        for _, triedLink in ipairs(duTriedLinks) do
          pcall(m.TryOn, m, triedLink)
        end
      end
    end)
    bUndress:SetPoint("BOTTOM", f, "BOTTOM", 0, 14)

    local bClose = UI.CreateButton(f, "关 闭", 156, 44, function() f:Hide() end)
    bClose:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -28, 14)

    f:Hide()
    UI.RegisterModal(f, { exclusive = false, combatClose = true })
    duFrame = f
    return f
  end

  if DressUpItemLink then
    _G.DressUpItemLink = function(link)
      if not link then return false end
      -- 检测当前角色能否穿戴该装备；不可穿戴时触发原版系统语音“我不能使用这个”与红字提示，不唤起试衣间。
      if AnillaCheckCanEquipItem then
        local canEquip = AnillaCheckCanEquipItem(link, true)
        if not canEquip then
          return false
        end
      end
      local f = ensureDressUp()
      local fresh = not f:IsShown()
      f:Show()
      if fresh then
        duTriedLinks = {}
        if f.model.SetUnit then
          pcall(f.model.SetUnit, f.model, "player")
        elseif f.model.Dress then
          pcall(f.model.Dress, f.model)
        end
        f.model._rot = 0.61
        if f.model.SetRotation then
          pcall(f.model.SetRotation, f.model, 0.61)
        end
      end
      -- 记录试穿列表（去重并更新到末尾，保证「脱光试穿」能精准保留正在试穿的装备）
      for idx = #duTriedLinks, 1, -1 do
        if duTriedLinks[idx] == link then
          table.remove(duTriedLinks, idx)
        end
      end
      duTriedLinks[#duTriedLinks + 1] = link
      if f.model.TryOn then
        pcall(f.model.TryOn, f.model, link)
      end
      return true
    end
  end
end
