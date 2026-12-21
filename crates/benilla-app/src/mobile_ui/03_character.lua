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
-- B. 观察目标面板（AnillaInspectFrame）
--------------------------------------------------------------------------------
if UI.ShouldTakeOver("inspectframe") then
  local insFrame = nil
  local insUnit = "target"
  local insSelSlot = 1

  local function refreshInspect()
    if not insFrame or not insFrame:IsShown() then return end
    if not UnitExists(insUnit) then insFrame:Hide(); return end
    local name = UnitName(insUnit) or "目标"
    local lvl = UnitLevel(insUnit) or "??"
    local race = UnitRace(insUnit) or ""
    local cls = UnitClass(insUnit) or ""
    local avgIlvl = calcUnitAvgIlvlAndDur(insUnit)
    insFrame.titleText:SetText(string.format("观察：%s · %s级 %s %s  |  平均装等 %d", name, tostring(lvl), race, cls, avgIlvl))
    if SetPortraitTexture and insFrame.portraitBadge then
      pcall(SetPortraitTexture, insFrame.portraitBadge.icon, insUnit)
    end
    if insFrame.model and insFrame.model.SetUnit then
      pcall(insFrame.model.SetUnit, insFrame.model, insUnit)
    end
    for _, def in ipairs(SLOT_DEFS) do
      local b = insFrame.slots[def.id]
      local tex = GetInventoryItemTexture(insUnit, def.id)
      local q = GetInventoryItemQuality(insUnit, def.id)
      local link = GetInventoryItemLink(insUnit, def.id)
      if tex then
        b.icon:SetTexture(tex); b.icon:Show()
        local qr, qg, qb = UI.QualityColor(q)
        b:SetBorderColor(q and q >= 2 and qr or 0.55, q and q >= 2 and qg or 0.52, q and q >= 2 and qb or 0.47, 1, 2)
        local ilvl = link and GetItemInfo and select(4, GetItemInfo(link)) or 0
        b.ilvlText:SetText(ilvl > 1 and tostring(ilvl) or "")
      else
        b.icon:Hide(); b.ilvlText:SetText("")
        b:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
      end
      if insSelSlot == def.id then b.selGlow:Show() else b.selGlow:Hide() end
    end
    local link = GetInventoryItemLink(insUnit, insSelSlot)
    if link then
      insFrame.detail:SetLines(UI.ScanTooltip(function(tt) tt:SetInventoryItem(insUnit, insSelSlot) end))
    else
      insFrame.detail:Clear("该部位未装备物品，或正在向服务器请求观察数据...")
    end
  end

  local function ensureInspect()
    if insFrame then return insFrame end
    local W, H = UI.SafeSize(960, 650)
    local f = CreateFrame("Frame", "AnillaInspectFrame", UIParent)
    f:SetSize(W, H)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 6)
    UI.ApplyWindowStyle(f, {
      title = "观察目标",
      portraitTex = "Interface\\Icons\\INV_Misc_Spyglass_03",
      onClose = function(self) self:Hide() end,
    })

    local leftBox = UI.CreateInsetBox(f, false)
    leftBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -66)
    leftBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
    leftBox:SetWidth(520)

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
        insSelSlot = def.id
        refreshInspect()
      end)
      f.slots[def.id] = b
    end

    local model = CreateFrame("PlayerModel", "AnillaInspectModel", leftBox)
    model:SetPoint("TOPLEFT", leftBox, "TOPLEFT", 68, -12)
    model:SetPoint("BOTTOMRIGHT", leftBox, "BOTTOMRIGHT", -68, 72)
    model:SetFrameLevel(leftBox:GetFrameLevel() + 2)
    attachDragRotate(model, 0.61)
    f.model = model

    local rightBox = UI.CreateInsetBox(f, false)
    rightBox:SetPoint("TOPLEFT", leftBox, "TOPRIGHT", 10, 0)
    rightBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    f.detail = UI.CreateTooltipViewer(rightBox, W - 564, H - 150)
    f.detail:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 8, -8)
    f.detail:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -8, -8)
    f.detail:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 62)

    local btnCmp = UI.CreateButton(rightBox, "对比我的装备", 170, 42, function()
      UI.ShowCompare(rightBox, function(tt) tt:SetInventoryItem(insUnit, insSelSlot) end, "LEFT")
    end, { fontSize = 14 })
    btnCmp:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 12)

    local btnTry = UI.CreateButton(rightBox, "试穿外观", 130, 42, function()
      local link = GetInventoryItemLink(insUnit, insSelSlot)
      if link and DressUpItemLink then DressUpItemLink(link) end
    end, { fontSize = 14 })
    btnTry:SetPoint("LEFT", btnCmp, "RIGHT", 10, 0)

    f:Hide()
    UI.RegisterModal(f, { exclusive = true, combatClose = true })
    insFrame = f
    return f
  end

  local ievt = CreateFrame("Frame")
  ievt:RegisterEvent("INSPECT_READY")
  ievt:SetScript("OnEvent", function()
    if insFrame and insFrame:IsShown() then refreshInspect() end
  end)

  if InspectUnit then
    _G.InspectUnit = function(unit)
      insUnit = unit or "target"
      if NotifyInspect then pcall(NotifyInspect, insUnit) end
      ensureInspect():Show()
      refreshInspect()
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
