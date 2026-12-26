-- DRWOW Mobile UI P1 · 08 法术书、宠物法术与 3D 坐骑/小宠物收藏（纯原生 3.3.5a，经典羊皮纸法术书风格）
-- 共存规则（策略 A）：检测到启用 DragonUI spellbook/collections 时显示巨龙界面；无巨龙 UI 时启用本套原生手游界面。
-- 统一移动端触控体验（无论有无巨龙 UI 均生效）：
--   1. 法术书面板打开时点击任意技能只查看详情/提示，绝不意外释放法术；
--   2. 支持直接从法术书（图标或卡片）将技能/坐骑/小宠物拖出放到动作条或快捷栏；
--   3. 拖出瞬间自动隐藏法术书面板让出动作条与快捷栏，放好（或取消）后自动重新显示法术书面板。

if ANILLA_P1_SPELLBOOK_BOOTED then return end
ANILLA_P1_SPELLBOOK_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local INK_R, INK_G, INK_B = 0.17, 0.11, 0.05
local sbf = nil
local bindBar = nil
local sbState = {
  mode = "spell", -- "spell" | "pet" | "MOUNT" | "CRITTER"
  specTab = 1,
  onlyMaxRank = true,
  query = "",
  selSpell = nil,     -- { slot, bookType, name, rank, tex, passive }
  selComp = nil,      -- { ctype, idx, cid, name, icon, active }
}

-- 统一拖放隐藏/自动恢复状态（兼容 AnillaSpellBookFrame / DragonUI_SpellbookFrame / DragonUICollectionsFrame / 原生 SpellBookFrame）
local dragWatch = {
  active = false,
  hidden = nil,       -- { frame = Frame, kind = "anilla"|"dui_book"|"dui_coll"|"stock", soft = bool }
  pendingReopen = nil,
  needDuiPatch = false,
}

-- 商业/辅助打开界面技能白名单（原生法术书右侧仅对专业技能显示「打开商业技能」，普通战斗技能绝不误放）
local PROFESSION_OPENERS = {
  ["炼金术"] = true, ["鍊金術"] = true, ["Alchemy"] = true,
  ["锻造"] = true, ["鍛造"] = true, ["Blacksmithing"] = true,
  ["裁缝"] = true, ["裁縫"] = true, ["Tailoring"] = true,
  ["附魔"] = true, ["Enchanting"] = true,
  ["工程学"] = true, ["工程學"] = true, ["Engineering"] = true,
  ["珠宝加工"] = true, ["珠寶設計"] = true, ["Jewelcrafting"] = true,
  ["制皮"] = true, ["製皮"] = true, ["Leatherworking"] = true,
  ["铭文"] = true, ["銘文學"] = true, ["Inscription"] = true,
  ["熔炼"] = true, ["熔煉"] = true, ["Smelting"] = true,
  ["符文熔铸"] = true, ["符文鑄造"] = true, ["Runeforging"] = true,
  ["烹饪"] = true, ["烹飪"] = true, ["Cooking"] = true,
  ["急救"] = true, ["First Aid"] = true,
}

--------------------------------------------------------------------------------
-- 1. 统一法术书拖出隐藏 & 放好自动恢复控制器（无论有无巨龙 UI 全程生效）
--------------------------------------------------------------------------------
local function isCarryingDraggableSpell()
  if CursorHasSpell and CursorHasSpell() then return true end
  if GetCursorInfo then
    local kind = GetCursorInfo()
    if kind == "spell" or kind == "companion" or kind == "macro" or kind == "petaction" then
      return true
    end
  end
  return false
end

local function readCursorSpellLabel()
  if not GetCursorInfo then return "技能" end
  local kind, a, b = GetCursorInfo()
  if kind == "spell" and GetSpellName then
    local name = GetSpellName(a, b or BOOKTYPE_SPELL)
    if name and name ~= "" then return name end
  elseif kind == "companion" and GetCompanionInfo then
    local _, cname = GetCompanionInfo(b or "MOUNT", a)
    if cname and cname ~= "" then return cname end
  elseif kind == "macro" and GetMacroInfo then
    local mname = GetMacroInfo(a)
    if mname and mname ~= "" then return mname end
  end
  return "技能"
end

local function findVisibleSpellbookPanel()
  if sbf and sbf:IsShown() and (not sbf.GetAlpha or sbf:GetAlpha() > 0.05) then
    return { frame = sbf, kind = "anilla", soft = false }
  end
  local duiBook = _G.DragonUI_SpellbookFrame
  if duiBook and duiBook:IsShown() and (not duiBook.GetAlpha or duiBook:GetAlpha() > 0.05) then
    return { frame = duiBook, kind = "dui_book", soft = false }
  end
  local duiColl = _G.DragonUICollectionsFrame
  if duiColl and duiColl:IsShown() and (not duiColl.GetAlpha or duiColl:GetAlpha() > 0.05) then
    return { frame = duiColl, kind = "dui_coll", soft = false }
  end
  local stockBook = _G.SpellBookFrame
  if stockBook and stockBook:IsShown() and (not stockBook.GetAlpha or stockBook:GetAlpha() > 0.05) then
    return { frame = stockBook, kind = "stock", soft = false }
  end
  local macroFrame = _G.AnillaMacroFrame
  if macroFrame and macroFrame:IsShown() and (not macroFrame.GetAlpha or macroFrame:GetAlpha() > 0.05) then
    return { frame = macroFrame, kind = "anilla", soft = false }
  end
  return nil
end

local function reopenSavedBook(saved)
  if not saved or not saved.frame then return end
  local inCombat = InCombatLockdown and InCombatLockdown()
  if saved.soft then
    pcall(function()
      saved.frame:SetAlpha(1)
      if saved.frame.EnableMouse then saved.frame:EnableMouse(true) end
    end)
    return
  end
  if saved.kind == "dui_book" then
    if inCombat then
      dragWatch.pendingReopen = saved
      return
    end
    local dui = _G.DragonUI
    local book = dui and dui.SpellbookModule
    if book and type(book.OpenBook) == "function" then
      pcall(book.OpenBook, saved.wasPet and true or false)
    else
      pcall(saved.frame.Show, saved.frame)
    end
  elseif saved.kind == "stock" then
    if inCombat then
      dragWatch.pendingReopen = saved
      return
    end
    pcall(saved.frame.Show, saved.frame)
  else
    pcall(saved.frame.Show, saved.frame)
  end
end

local function finishSpellDragRestore(reopen)
  dragWatch.active = false
  if bindBar then bindBar:Hide() end
  local saved = dragWatch.hidden
  dragWatch.hidden = nil
  if reopen ~= false and saved then
    reopenSavedBook(saved)
  end
end

local function ensureBindHelperBar()
  if bindBar then return bindBar end
  local b = CreateFrame("Button", "AnillaSpellBindHelperBar", UIParent)
  b:SetSize(560, 46)
  b:SetPoint("TOP", UIParent, "TOP", 0, -44)
  b:SetFrameStrata("DIALOG")
  b:SetBackdrop(UI.BACKDROP_WINDOW)
  b:SetBackdropColor(0.16, 0.06, 0.06, 0.96)
  b:SetBackdropBorderColor(1.0, 0.84, 0.12, 1)
  local fs = b:CreateFontString(nil, "OVERLAY")
  UI.SetFont(fs, 15, "OUTLINE")
  fs:SetTextColor(1.0, 0.86, 0.15)
  fs:SetPoint("CENTER", b, "CENTER", 0, 0)
  b.text = fs
  b:SetScript("OnClick", function()
    if ClearCursor then pcall(ClearCursor) end
    finishSpellDragRestore(true)
  end)
  b:SetScript("OnUpdate", function(self)
    if not dragWatch.active then self:Hide(); return end
    if not isCarryingDraggableSpell() then
      finishSpellDragRestore(true)
    end
  end)
  b:Hide()
  bindBar = b
  return b
end

local function beginSpellDragHide(label)
  local panel = dragWatch.hidden or findVisibleSpellbookPanel()
  if not panel then return end
  dragWatch.hidden = panel
  dragWatch.active = true

  local inCombat = InCombatLockdown and InCombatLockdown()
  if panel.kind == "dui_book" then
    local dui = _G.DragonUI
    local book = dui and dui.SpellbookModule
    if book and panel.frame.GetAttribute then
      panel.wasPet = (panel.frame:GetAttribute("cat") == book.PET)
    end
    if inCombat then
      panel.soft = true
      pcall(function()
        panel.frame:SetAlpha(0)
        if panel.frame.EnableMouse then panel.frame:EnableMouse(false) end
      end)
    else
      if book and type(book.CloseBook) == "function" then
        pcall(book.CloseBook)
      else
        pcall(panel.frame.Hide, panel.frame)
      end
    end
  elseif panel.kind == "stock" then
    if inCombat then
      panel.soft = true
      pcall(function()
        panel.frame:SetAlpha(0)
        if panel.frame.EnableMouse then panel.frame:EnableMouse(false) end
      end)
    else
      pcall(panel.frame.Hide, panel.frame)
    end
  else
    pcall(panel.frame.Hide, panel.frame)
  end

  local bar = ensureBindHelperBar()
  local txt = label or readCursorSpellLabel()
  local isMacro = (panel.frame and panel.frame == _G.AnillaMacroFrame)
  if isMacro then
    bar.text:SetText("已抓起宏 [" .. tostring(txt) .. "] · 点击动作条或快捷栏放入（点此取消并返回宏界面）")
  else
    bar.text:SetText("已抓起 [" .. tostring(txt) .. "] · 拖放到动作条或快捷栏（点此取消并返回法术书）")
  end
  bar:Show()
end

-- 对外暴露统一拖放隐藏接口（供宏编辑器「放入技能栏」直接调用，不依赖底层是否触发 CURSOR_UPDATE）
function UI.BeginSpellDragHide(label)
  beginSpellDragHide(label)
end

--------------------------------------------------------------------------------
-- 2. DragonUI 法术书 + 原生 SpellBookFrame 防误施法与卡片可拖放补丁
--------------------------------------------------------------------------------
local function disarmSecureSpellButton(btn, ownerFrame)
  if not btn or (InCombatLockdown and InCombatLockdown()) then return end
  pcall(function()
    btn:SetAttribute("type", nil)
    btn:SetAttribute("type1", nil)
    btn:SetAttribute("type2", nil)
    btn:SetAttribute("self-type*", nil)
    btn:SetAttribute("spell", nil)
    if not btn.__anillaNoCastWrap then
      btn.__anillaNoCastWrap = true
      if SecureHandlerUnwrapScript then
        pcall(SecureHandlerUnwrapScript, btn, "OnClick")
      end
      if SecureHandlerWrapScript and ownerFrame then
        pcall(SecureHandlerWrapScript, btn, "OnClick", ownerFrame, [[
          self:SetAttribute("type", nil)
          self:SetAttribute("type1", nil)
          self:SetAttribute("type2", nil)
          self:SetAttribute("self-type*", nil)
          return false
        ]])
      end
    end
  end)
end

local function makeDragonCardDraggable(card, Book)
  if not card or card.__anillaCardDrag then return end
  card.__anillaCardDrag = true
  if card.RegisterForDrag then pcall(card.RegisterForDrag, card, "LeftButton") end
  if card.HookScript then
    pcall(card.HookScript, card, "OnDragStart", function(self)
      if self.entry and Book and type(Book.PickUp) == "function" then
        Book.PickUp(self.entry)
      end
    end)
  end
end

local function patchDragonUISpellbook()
  local dui = _G.DragonUI
  local Book = dui and dui.SpellbookModule
  if not Book then return end

  if InCombatLockdown and InCombatLockdown() then
    dragWatch.needDuiPatch = true
    return
  end
  dragWatch.needDuiPatch = false

  -- 2a. 拦截 ArmCaster，让之后懒创建的技能格/降级菜单/飞出条都不绑定点击施法
  if type(Book.ArmCaster) == "function" and not Book.__anillaArmPatch then
    Book.__anillaArmPatch = true
    Book.ArmCaster = function(button)
      if not button or (InCombatLockdown and InCombatLockdown()) then return end
      pcall(function()
        button:SetAttribute("type", nil)
        button:SetAttribute("type1", nil)
        button:SetAttribute("type2", nil)
        button:SetAttribute("self-type*", nil)
        button:SetAttribute("spell", nil)
      end)
    end
  end

  -- 2a2. 拦截 OpenBook，确保懒构建窗口首次打开后立即解除全部槽位点击施法
  if type(Book.OpenBook) == "function" and not Book.__anillaOpenPatch then
    Book.__anillaOpenPatch = true
    local origOpen = Book.OpenBook
    Book.OpenBook = function(...)
      local res = origOpen(...)
      patchDragonUISpellbook()
      return res
    end
  end

  -- 2b. 拦截 PaintCard，让巨龙法术书整张卡片（含技能文字区）都能直接拖出技能
  if type(Book.PaintCard) == "function" and not Book.__anillaPaintPatch then
    Book.__anillaPaintPatch = true
    local origPaint = Book.PaintCard
    Book.PaintCard = function(card, entry, ...)
      makeDragonCardDraggable(card, Book)
      return origPaint(card, entry, ...)
    end
  end

  -- 2c. 拦截 NotePickup，拖出瞬间零延迟隐藏巨龙法术书让出动作条
  if type(Book.NotePickup) == "function" and not Book.__anillaPickupPatch then
    Book.__anillaPickupPatch = true
    local origNote = Book.NotePickup
    Book.NotePickup = function(index, bookType, ...)
      local res = origNote(index, bookType, ...)
      local name = (index and GetSpellName) and GetSpellName(index, bookType or BOOKTYPE_SPELL) or nil
      beginSpellDragHide(name)
      return res
    end
  end

  -- 2d. 扫描已创建的技能按钮解除左/右键点击施法（完整保留 _ondragstart 拖出与悬停提示）
  local root = Book.root or _G.DragonUI_SpellbookFrame
  if root then
    if not root.__anillaShowPatch and root.HookScript then
      root.__anillaShowPatch = true
      root:HookScript("OnShow", function()
        patchDragonUISpellbook()
      end)
    end
    if root.GetChildren then
      local children = { root:GetChildren() }
      for _, child in ipairs(children) do
        if child and child.GetObjectType and child:GetObjectType() == "Button" then
          local t1 = child.GetAttribute and child:GetAttribute("type1")
          local t2 = child.GetAttribute and child:GetAttribute("type2")
          local st = child.GetAttribute and child:GetAttribute("self-type*")
          local od = child.GetAttribute and child:GetAttribute("_ondragstart")
          local isSecureSpell = (t1 == "spell" or t2 == "spell" or st == "spell" or od ~= nil)
          local isMobileSlot = (Book.SlotEnter and child.GetScript and child:GetScript("OnEnter") == Book.SlotEnter)
          if isSecureSpell then
            disarmSecureSpellButton(child, root)
          elseif isMobileSlot and not child.__anillaMobileNoCast then
            -- 兼容旧版未更新的 book_secure_mobile.lua：移除点击直接 CastSpell，仅保留 PostClick 与拖出
            child.__anillaMobileNoCast = true
            child:SetScript("OnClick", function(self)
              if Book.SlotPostClick then Book.SlotPostClick(self) end
            end)
          end
        end
      end
    end
  end

  -- 2e. 扫描已创建的卡片使整卡可拖
  local stage = Book.stage
  if stage and stage.GetChildren then
    local children = { stage:GetChildren() }
    for _, child in ipairs(children) do
      if child and child.GetObjectType and child:GetObjectType() == "Button" and child.entry ~= nil then
        makeDragonCardDraggable(child, Book)
      end
    end
  end
end

-- 原生 Blizzard SpellBookFrame 兜底防误施法（非 Shift 点击不再释放法术）
if _G.SpellButton_OnClick and not ANILLA_STOCK_SPELLCLICK_PATCHED then
  ANILLA_STOCK_SPELLCLICK_PATCHED = true
  local origStockSpellClick = _G.SpellButton_OnClick
  _G.SpellButton_OnClick = function(self, button, ...)
    if IsModifiedClick and (IsModifiedClick("CHATLINK") or IsModifiedClick("PICKUPACTION")) then
      return origStockSpellClick(self, button, ...)
    end
    -- 手机上法术书内轻点技能只查看提示、绝不释放法术；拖出动作条仍走 OnDragStart
  end
end

--------------------------------------------------------------------------------
-- 3. 原生手游羊皮纸法术书 + 3D 坐骑/小宠物收藏（无 DragonUI 时启用）
--------------------------------------------------------------------------------
local function startNativeSpellDrag(sp)
  if not sp then return end
  if sp.passive then
    UI.Toast("被动技能无需放入技能栏", 1.0, 0.78, 0.25)
    return
  end
  if InCombatLockdown and InCombatLockdown() then
    UI.Toast("战斗中无法修改动作条", 1.0, 0.35, 0.28)
    return
  end
  if PickupSpell then
    pcall(PickupSpell, sp.slot, sp.bookType)
    beginSpellDragHide(sp.name)
  end
end

local function startNativeCompDrag(c)
  if not c then return end
  if InCombatLockdown and InCombatLockdown() then
    UI.Toast("战斗中无法修改动作条", 1.0, 0.35, 0.28)
    return
  end
  if PickupCompanion then
    pcall(PickupCompanion, c.ctype, c.idx)
    beginSpellDragHide(c.name)
  end
end

local function collectSpells()
  local list = {}
  local qlow = string.lower(sbState.query or "")
  if sbState.mode == "pet" then
    local numPet = HasPetSpells and HasPetSpells() or 0
    for i = 1, numPet do
      local name, rank = GetSpellName(i, BOOKTYPE_PET)
      if name then
        if qlow == "" or string.find(string.lower(name), qlow, 1, true) then
          local tex = GetSpellTexture(i, BOOKTYPE_PET)
          local passive = IsPassiveSpell and IsPassiveSpell(i, BOOKTYPE_PET)
          local autoAllow, autoOn = nil, nil
          if GetSpellAutocast then autoAllow, autoOn = GetSpellAutocast(i, BOOKTYPE_PET) end
          list[#list + 1] = {
            slot = i, bookType = BOOKTYPE_PET, name = name, rank = rank or "",
            tex = tex, passive = passive, autoAllow = autoAllow, autoOn = autoOn,
          }
        end
      end
    end
    return list
  end

  local numTabs = GetNumSpellTabs and GetNumSpellTabs() or 0
  local tabsToScan = {}
  if qlow ~= "" then
    for t = 1, numTabs do tabsToScan[#tabsToScan + 1] = t end
  else
    local t = math.max(1, math.min(numTabs, sbState.specTab))
    if t >= 1 then tabsToScan[1] = t end
  end

  local seenByName = {}
  for _, t in ipairs(tabsToScan) do
    local _, _, offset, numSpells = GetSpellTabInfo(t)
    offset = offset or 0; numSpells = numSpells or 0
    for i = offset + 1, offset + numSpells do
      local name, rank = GetSpellName(i, BOOKTYPE_SPELL)
      if name then
        if qlow == "" or string.find(string.lower(name), qlow, 1, true) then
          local entry = {
            slot = i, bookType = BOOKTYPE_SPELL, name = name, rank = rank or "",
            tex = GetSpellTexture(i, BOOKTYPE_SPELL),
            passive = IsPassiveSpell and IsPassiveSpell(i, BOOKTYPE_SPELL),
          }
          if sbState.onlyMaxRank then
            local idx = seenByName[name]
            if idx then
              list[idx] = entry
            else
              list[#list + 1] = entry
              seenByName[name] = #list
            end
          else
            list[#list + 1] = entry
          end
        end
      end
    end
  end
  return list
end

local function refreshSpellDetail()
  if not sbf then return end
  if sbState.mode == "spell" or sbState.mode == "pet" then
    local sel = sbState.selSpell
    if not sel then
      sbf.detIcon:Hide()
      sbf.detTitle:SetText("请选择一个技能")
      sbf.detViewer:Clear("轻点左侧法术卡片查看详情（不会误放技能）；按住图标直接拖出，或点下方「放入技能栏」即可自动隐藏面板并落槽。")
      sbf.btnPutBar:Disable(); sbf.btnOpenProf:Hide(); sbf.btnChat:Disable(); sbf.btnAuto:Hide()
      return
    end
    sbf.detIcon:SetTexture(sel.tex); sbf.detIcon:Show()
    local rTag = (sel.rank and sel.rank ~= "") and (" (" .. sel.rank .. ")") or ""
    sbf.detTitle:SetText(sel.name .. rTag)
    sbf.detViewer:SetLines(UI.ScanTooltip(function(tt) tt:SetSpell(sel.slot, sel.bookType) end))

    local inCombat = InCombatLockdown and InCombatLockdown()
    if sel.passive then
      sbf.btnPutBar:SetText("被动技能（无需拖放）")
      sbf.btnPutBar:Disable()
      sbf.btnOpenProf:Hide()
    else
      sbf.btnPutBar:SetText("放 入 技 能 栏")
      if inCombat then sbf.btnPutBar:Disable() else sbf.btnPutBar:Enable() end
      -- 仅对商业技能专业入口显示「打开商业技能」，普通技能绝不在法术书内提供施放入口防误触
      if PROFESSION_OPENERS[sel.name] and not inCombat then
        sbf.btnOpenProf:SetAttribute("type", "spell")
        sbf.btnOpenProf:SetAttribute("spell", sel.name)
        sbf.btnOpenProf:SetText("打开 " .. sel.name)
        sbf.btnOpenProf:Show()
      else
        sbf.btnOpenProf:Hide()
      end
    end
    sbf.btnChat:Enable()
    if sbState.mode == "pet" and sel.autoAllow then
      sbf.btnAuto:SetText(sel.autoOn and "关闭自动施法" or "开启自动施法")
      sbf.btnAuto:Show()
    else
      sbf.btnAuto:Hide()
    end
  else
    local c = sbState.selComp
    if not c then
      sbf.compName:SetText("未选中收藏")
      sbf.btnCompSummon:Disable(); sbf.btnCompToBar:Disable()
      return
    end
    sbf.compName:SetText(c.name .. (c.active and " |cff33ff33(已召唤)|r" or ""))
    if sbf.compModel and sbf.compModel.SetCreature and c.cid then
      pcall(sbf.compModel.SetCreature, sbf.compModel, c.cid)
    end
    sbf.btnCompSummon:SetText(c.active and "解 散" or (c.ctype == "MOUNT" and "召唤坐骑" or "召唤小宠物"))
    sbf.btnCompSummon:Enable()
    if InCombatLockdown and InCombatLockdown() then sbf.btnCompToBar:Disable() else sbf.btnCompToBar:Enable() end
  end
end

local function ensureSpellCard(sc, i)
  local card = sbf.cardPool[i]
  if card then return card end
  card = CreateFrame("Button", nil, sc)
  card:SetBackdrop(UI.BACKDROP_INSET)
  card:RegisterForDrag("LeftButton")
  -- 左侧 48×48 技能图标设为独立拖拽热区（AnillaSpellDrag*），支持任意方向直接拖出到动作条
  local sl = UI.CreateItemSlot(card, 48, { name = "AnillaSpellDrag" .. i })
  sl:SetPoint("LEFT", card, "LEFT", 8, 0)
  sl:EnableMouse(true)
  sl:RegisterForDrag("LeftButton")
  card.slot = sl
  local nm = card:CreateFontString(nil, "OVERLAY"); UI.SetFont(nm, 15, "")
  nm:SetPoint("TOPLEFT", sl, "TOPRIGHT", 10, -4); nm:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -4); nm:SetJustifyH("LEFT"); card.nm = nm
  local sub = card:CreateFontString(nil, "OVERLAY"); UI.SetFont(sub, 12, "")
  sub:SetPoint("BOTTOMLEFT", sl, "BOTTOMRIGHT", 10, 4); card.sub = sub
  sbf.cardPool[i] = card
  return card
end

local function refreshSpellBook()
  if not sbf or not sbf:IsShown() then return end
  local isCompMode = (sbState.mode == "MOUNT" or sbState.mode == "CRITTER")
  local numMounts = GetNumCompanions and GetNumCompanions("MOUNT") or 0
  local numPets = GetNumCompanions and GetNumCompanions("CRITTER") or 0
  local hasPet = HasPetSpells and (HasPetSpells() or 0) > 0

  sbf.bottomTabs[1]:SetActive(sbState.mode == "spell")
  if hasPet then sbf.bottomTabs[2]:Show(); sbf.bottomTabs[2]:SetActive(sbState.mode == "pet") else sbf.bottomTabs[2]:Hide() end
  sbf.bottomTabs[3].label:SetText("坐骑收藏 (" .. numMounts .. ")")
  sbf.bottomTabs[3]:SetActive(sbState.mode == "MOUNT")
  sbf.bottomTabs[4].label:SetText("小宠物 (" .. numPets .. ")")
  sbf.bottomTabs[4]:SetActive(sbState.mode == "CRITTER")

  local numSpec = GetNumSpellTabs and GetNumSpellTabs() or 0
  for i = 1, 5 do
    local st = sbf.specTabs[i]
    if sbState.mode == "spell" and i <= numSpec then
      local tname = GetSpellTabInfo(i)
      st.label:SetText(tname or ("系" .. i))
      st:SetActive(sbState.specTab == i)
      st:Show()
    else
      st:Hide()
    end
  end

  if isCompMode then
    sbf.spellDetailPane:Hide(); sbf.compDetailPane:Show()
    sbf.chkMaxRank:Hide()
    if sbState.mode == "MOUNT" then sbf.btnRandMount:Show() else sbf.btnRandMount:Hide() end

    local qlow = string.lower(sbState.query or "")
    local comps = {}
    local n = GetNumCompanions and GetNumCompanions(sbState.mode) or 0
    for i = 1, n do
      local cid, cname, spellId, icon, active = GetCompanionInfo(sbState.mode, i)
      if cname and (qlow == "" or string.find(string.lower(cname), qlow, 1, true)) then
        comps[#comps + 1] = { ctype = sbState.mode, idx = i, cid = cid, name = cname, spellId = spellId, icon = icon, active = active }
      end
    end
    if not sbState.selComp or sbState.selComp.ctype ~= sbState.mode then
      sbState.selComp = comps[1]
    end
    local sc = sbf.gridScroll.content
    local cardW = math.floor(((sbf.gridScroll:GetWidth() or 680) - 22) / 2)
    for i, c in ipairs(comps) do
      local card = ensureSpellCard(sc, i)
      local col = (i - 1) % 2
      local row = math.floor((i - 1) / 2)
      card:ClearAllPoints()
      card:SetSize(cardW, 64)
      card:SetPoint("TOPLEFT", sc, "TOPLEFT", 4 + col * (cardW + 8), -(4 + row * 70))
      card.slot.icon:SetTexture(c.icon); card.slot.icon:Show()
      if card.slot.icon.SetDesaturated then card.slot.icon:SetDesaturated(false) end
      card.slot:SetBorderColor(c.active and 0.2 or 0.55, c.active and 1.0 or 0.45, c.active and 0.2 or 0.30, 1, 2)
      card.nm:SetText(c.name); card.nm:SetTextColor(INK_R, INK_G, INK_B)
      card.sub:SetText(c.active and "已召唤 · 可拖出图标" or (c.ctype == "MOUNT" and "坐骑 · 拖出图标放动作条" or "小宠物 · 拖出图标放动作条"))
      card.sub:SetTextColor(c.active and 0.1 or 0.36, c.active and 0.52 or 0.25, c.active and 0.1 or 0.14)
      local sel = sbState.selComp and sbState.selComp.idx == c.idx and sbState.selComp.ctype == c.ctype
      card:SetBackdropColor(sel and 0.99 or 0.96, sel and 0.92 or 0.87, sel and 0.66 or 0.67, sel and 0.92 or 0.72)
      card:SetBackdropBorderColor(sel and 0.94 or 0.58, sel and 0.72 or 0.43, sel and 0.09 or 0.22, 0.95)
      local function selectThis()
        sbState.selComp = c
        refreshSpellBook()
      end
      card:SetScript("OnClick", selectThis)
      card:SetScript("OnDragStart", function() startNativeCompDrag(c) end)
      card.slot:SetScript("OnClick", selectThis)
      card.slot:SetScript("OnDragStart", function() startNativeCompDrag(c) end)
      card:Show()
    end
    for i = #comps + 1, #sbf.cardPool do sbf.cardPool[i]:Hide() end
    sbf.gridScroll:SetContentHeight(math.max(1, math.ceil(#comps / 2)) * 70 + 10)
    refreshSpellDetail()
    return
  end

  sbf.spellDetailPane:Show(); sbf.compDetailPane:Hide()
  if sbState.mode == "spell" then sbf.chkMaxRank:Show() else sbf.chkMaxRank:Hide() end
  local spells = collectSpells()
  if not sbState.selSpell and #spells > 0 then sbState.selSpell = spells[1] end
  local sc = sbf.gridScroll.content
  local cardW = math.floor(((sbf.gridScroll:GetWidth() or 680) - 22) / 2)
  for i, sp in ipairs(spells) do
    local card = ensureSpellCard(sc, i)
    local col = (i - 1) % 2
    local row = math.floor((i - 1) / 2)
    card:ClearAllPoints()
    card:SetSize(cardW, 64)
    card:SetPoint("TOPLEFT", sc, "TOPLEFT", 4 + col * (cardW + 8), -(4 + row * 70))
    card.slot.icon:SetTexture(sp.tex); card.slot.icon:Show()
    if card.slot.icon.SetDesaturated then card.slot.icon:SetDesaturated(sp.passive and true or false) end
    card.slot:SetBorderColor(sp.autoOn and 1.0 or 0.48, sp.autoOn and 0.85 or 0.40, sp.autoOn and 0.1 or 0.28, 1, 2)
    card.nm:SetText(sp.name); card.nm:SetTextColor(INK_R, INK_G, INK_B)
    local subStr = sp.passive and "[被动]" or ((sp.rank ~= "" and sp.rank or "拖出图标放动作条") .. (sp.autoOn and " · 自动施法" or ""))
    card.sub:SetText(subStr)
    card.sub:SetTextColor(0.38, 0.26, 0.14)
    local sel = sbState.selSpell and sbState.selSpell.slot == sp.slot and sbState.selSpell.bookType == sp.bookType
    card:SetBackdropColor(sel and 0.99 or 0.96, sel and 0.92 or 0.87, sel and 0.66 or 0.67, sel and 0.92 or 0.72)
    card:SetBackdropBorderColor(sel and 0.94 or 0.58, sel and 0.72 or 0.43, sel and 0.09 or 0.22, 0.95)
    local function selectThis()
      sbState.selSpell = sp
      refreshSpellBook()
    end
    card:SetScript("OnClick", selectThis)
    card:SetScript("OnDragStart", function() startNativeSpellDrag(sp) end)
    card.slot:SetScript("OnClick", selectThis)
    card.slot:SetScript("OnDragStart", function() startNativeSpellDrag(sp) end)
    card:Show()
  end
  for i = #spells + 1, #sbf.cardPool do sbf.cardPool[i]:Hide() end
  sbf.gridScroll:SetContentHeight(math.max(1, math.ceil(#spells / 2)) * 70 + 10)
  refreshSpellDetail()
end

local function ensureSpellBookFrame()
  if sbf then return sbf end
  local W, H = UI.SafeSize(1140, 668)
  local f = CreateFrame("Frame", "AnillaSpellBookFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 14)
  UI.ApplyWindowStyle(f, {
    title = "法术书与收藏",
    portraitTex = "Interface\\Icons\\INV_Misc_Book_09",
    onClose = function(self) self:Hide() end,
  })

  local search = CreateFrame("EditBox", "AnillaSpellSearchBox", f.header)
  search:SetSize(220, 34)
  search:SetPoint("LEFT", f.header, "LEFT", 250, 0)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.95)
  search:SetTextInsets(10, 10, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetScript("OnTextChanged", function(self) sbState.query = self:GetText() or ""; refreshSpellBook() end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  f.chkMaxRank = UI.CreateButton(f.header, "只显最高等级: 开", 148, 34, function(self)
    sbState.onlyMaxRank = not sbState.onlyMaxRank
    self:SetText(sbState.onlyMaxRank and "只显最高等级: 开" or "只显最高等级: 关")
    refreshSpellBook()
  end, { fontSize = 13 })
  f.chkMaxRank:SetPoint("RIGHT", f.closeBtn, "LEFT", -12, 0)

  local leftW = math.floor((W - 34) * 0.62)
  local rightW = (W - 34) - leftW

  f.specTabs = {}
  for i = 1, 5 do
    local st = UI.CreateTab(f, "系" .. i, 114, 34, function()
      sbState.specTab = i; sbState.selSpell = nil; refreshSpellBook()
    end)
    st:SetPoint("TOPLEFT", f, "TOPLEFT", 16 + (i - 1) * 118, -66)
    f.specTabs[i] = st
  end

  local paper = UI.CreateInsetBox(f, true)
  paper:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -100)
  paper:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
  paper:SetWidth(leftW)
  f.gridScroll = UI.CreateScrollBox(paper, leftW - 12, H - 124)
  f.gridScroll:SetPoint("TOPLEFT", paper, "TOPLEFT", 6, -6)
  f.gridScroll:SetPoint("BOTTOMRIGHT", paper, "BOTTOMRIGHT", -6, 6)
  f.cardPool = {}

  local spPane = UI.CreateInsetBox(f, false)
  spPane:SetPoint("TOPLEFT", paper, "TOPRIGHT", 10, 34)
  spPane:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
  f.spellDetailPane = spPane

  f.detIcon = spPane:CreateTexture(nil, "ARTWORK")
  f.detIcon:SetSize(48, 48); f.detIcon:SetPoint("TOPLEFT", spPane, "TOPLEFT", 12, -12)
  f.detIcon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  f.detTitle = spPane:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detTitle, 17, "OUTLINE"); f.detTitle:SetTextColor(1, 0.84, 0.12)
  f.detTitle:SetPoint("LEFT", f.detIcon, "RIGHT", 10, 0)
  f.detTitle:SetWidth(rightW - 84); f.detTitle:SetJustifyH("LEFT")

  f.detViewer = UI.CreateTooltipViewer(spPane, rightW - 20, H - 350)
  f.detViewer:SetPoint("TOPLEFT", spPane, "TOPLEFT", 10, -70)
  f.detViewer:SetPoint("TOPRIGHT", spPane, "TOPRIGHT", -10, -70)
  f.detViewer:SetPoint("BOTTOM", spPane, "BOTTOM", 0, 194)

  f.btnPutBar = UI.CreateButton(spPane, "放 入 技 能 栏", rightW - 20, 48, function()
    startNativeSpellDrag(sbState.selSpell)
  end, { fontSize = 16 })
  f.btnPutBar:SetPoint("BOTTOMLEFT", spPane, "BOTTOMLEFT", 10, 138)
  f.btnPutBar:SetPoint("BOTTOMRIGHT", spPane, "BOTTOMRIGHT", -10, 138)

  -- 仅对商业技能专业入口可见（用于打开专业制作窗口，普通战斗法术绝不显示施放按钮）
  f.btnOpenProf = UI.CreateButton(spPane, "打开商业技能", rightW - 20, 42, nil, { secure = true, fontSize = 15 })
  f.btnOpenProf:SetPoint("BOTTOMLEFT", spPane, "BOTTOMLEFT", 10, 88)
  f.btnOpenProf:SetPoint("BOTTOMRIGHT", spPane, "BOTTOMRIGHT", -10, 88)
  f.btnOpenProf:Hide()

  local hw = math.floor((rightW - 28) / 2)
  f.btnChat = UI.CreateButton(spPane, "发到聊天", hw, 38, function()
    local sel = sbState.selSpell
    if sel and GetSpellLink and ChatEdit_InsertLink then
      local link = GetSpellLink(sel.slot, sel.bookType)
      if link then
        if ANILLA_FOCUS_CHAT then ANILLA_FOCUS_CHAT() end
        ChatEdit_InsertLink(link)
      end
    end
  end, { fontSize = 14 })
  f.btnChat:SetPoint("BOTTOMLEFT", spPane, "BOTTOMLEFT", 10, 40)

  f.btnAuto = UI.CreateButton(spPane, "自动施法", hw, 38, function()
    local sel = sbState.selSpell
    if sel and ToggleSpellAutocast then
      pcall(ToggleSpellAutocast, sel.slot, BOOKTYPE_PET)
      refreshSpellBook()
    end
  end, { fontSize = 14 })
  f.btnAuto:SetPoint("BOTTOMRIGHT", spPane, "BOTTOMRIGHT", -10, 40)
  f.btnAuto:Hide()

  -- 右侧坐骑/小宠物 3D 预览与召唤面板
  local cpPane = UI.CreateInsetBox(f, false)
  cpPane:SetAllPoints(spPane)
  cpPane:Hide()
  f.compDetailPane = cpPane

  f.compName = cpPane:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.compName, 17, "OUTLINE"); f.compName:SetTextColor(1, 0.84, 0.12)
  f.compName:SetPoint("TOP", cpPane, "TOP", 0, -14)

  local cm = CreateFrame("PlayerModel", "AnillaCompanionPreviewModel", cpPane)
  cm:SetPoint("TOPLEFT", cpPane, "TOPLEFT", 12, -44)
  cm:SetPoint("BOTTOMRIGHT", cpPane, "BOTTOMRIGHT", -12, 166)
  cm:EnableMouse(true)
  cm._rot = 0
  cm:SetScript("OnMouseDown", function(self) self._drag = true; self._lx = select(1, GetCursorPosition()) or 0 end)
  cm:SetScript("OnMouseUp", function(self) self._drag = false end)
  cm:SetScript("OnHide", function(self) self._drag = false end)
  cm:SetScript("OnUpdate", function(self)
    if not self._drag then return end
    local cx = select(1, GetCursorPosition()) or self._lx
    if cx ~= self._lx then
      self._rot = self._rot + (cx - self._lx) * 0.015
      self._lx = cx
      if self.SetRotation then pcall(self.SetRotation, self, self._rot) end
    end
  end)
  f.compModel = cm

  f.btnCompSummon = UI.CreateButton(cpPane, "召唤坐骑", rightW - 20, 46, function()
    local c = sbState.selComp
    if not c then return end
    if c.active and DismissCompanion then
      pcall(DismissCompanion, c.ctype)
    elseif CallCompanion then
      pcall(CallCompanion, c.ctype, c.idx)
    end
  end, { fontSize = 16 })
  f.btnCompSummon:SetPoint("BOTTOMLEFT", cpPane, "BOTTOMLEFT", 10, 110)
  f.btnCompSummon:SetPoint("BOTTOMRIGHT", cpPane, "BOTTOMRIGHT", -10, 110)

  f.btnCompToBar = UI.CreateButton(cpPane, "放入技能栏", rightW - 20, 42, function()
    startNativeCompDrag(sbState.selComp)
  end, { fontSize = 15 })
  f.btnCompToBar:SetPoint("BOTTOMLEFT", cpPane, "BOTTOMLEFT", 10, 60)
  f.btnCompToBar:SetPoint("BOTTOMRIGHT", cpPane, "BOTTOMRIGHT", -10, 60)

  f.btnRandMount = UI.CreateButton(cpPane, "随机召唤坐骑", rightW - 20, 40, function()
    local n = GetNumCompanions and GetNumCompanions("MOUNT") or 0
    if n > 0 and CallCompanion then
      pcall(CallCompanion, "MOUNT", math.random(1, n))
    end
  end, { fontSize = 14 })
  f.btnRandMount:SetPoint("BOTTOMLEFT", cpPane, "BOTTOMLEFT", 10, 12)
  f.btnRandMount:SetPoint("BOTTOMRIGHT", cpPane, "BOTTOMRIGHT", -10, 12)

  local bDefs = {
    { "spell", "职业法术" },
    { "pet", "宠物技能" },
    { "MOUNT", "坐骑收藏" },
    { "CRITTER", "小宠物" },
  }
  f.bottomTabs = {}
  for i, bd in ipairs(bDefs) do
    local bt = UI.CreateTab(f, bd[2], 144, 38, function()
      sbState.mode = bd[1]; sbState.selSpell = nil
      refreshSpellBook()
    end)
    bt:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18 + (i - 1) * 150, 4)
    f.bottomTabs[i] = bt
  end

  f:SetScript("OnShow", function()
    if SpellBookFrame and SpellBookFrame:IsShown() then SpellBookFrame:Hide() end
    refreshSpellBook()
  end)
  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  sbf = f
  return f
end

-- 策略 A 入口：检测到 DragonUI spellbook 启用时自动补丁并走巨龙界面；无巨龙 UI 启用本界面
local origToggleSpellBook = _G.ToggleSpellBook
function UI.ToggleSpellBook(bookType)
  if UI.YieldIfDuiActive("spellbook", "DragonUI_SpellbookFrame") then
    patchDragonUISpellbook()
    if origToggleSpellBook then return origToggleSpellBook(bookType) end
    return
  end
  local wantMode = (bookType == BOOKTYPE_PET) and "pet" or "spell"
  local f = ensureSpellBookFrame()
  if f:IsShown() and sbState.mode == wantMode then
    f:Hide()
    return
  end
  sbState.mode = wantMode
  sbState.selSpell = nil
  f:Show()
end

_G.ToggleSpellBook = function(bookType)
  UI.ToggleSpellBook(bookType)
end

-- 启动即尝试对已加载的 DragonUI 法术书打上防误施法与卡片拖拽补丁
patchDragonUISpellbook()

local sbevt = CreateFrame("Frame")
sbevt:RegisterEvent("PLAYER_ENTERING_WORLD")
sbevt:RegisterEvent("PLAYER_REGEN_ENABLED")
sbevt:RegisterEvent("CURSOR_UPDATE")
sbevt:RegisterEvent("SPELLS_CHANGED")
sbevt:RegisterEvent("LEARNED_SPELL_IN_TAB")
sbevt:RegisterEvent("COMPANION_UPDATE")
sbevt:RegisterEvent("COMPANION_LEARNED")
sbevt:RegisterEvent("PET_BAR_UPDATE")
sbevt:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_ENTERING_WORLD" then
    patchDragonUISpellbook()
  elseif event == "PLAYER_REGEN_ENABLED" then
    if dragWatch.needDuiPatch then patchDragonUISpellbook() end
    if dragWatch.pendingReopen then
      local saved = dragWatch.pendingReopen
      dragWatch.pendingReopen = nil
      reopenSavedBook(saved)
    end
  elseif event == "CURSOR_UPDATE" then
    if isCarryingDraggableSpell() then
      if not dragWatch.active then
        local panel = findVisibleSpellbookPanel()
        if panel then
          beginSpellDragHide(readCursorSpellLabel())
        end
      end
    elseif dragWatch.active then
      finishSpellDragRestore(true)
    end
  elseif sbf and sbf:IsShown() then
    refreshSpellBook()
  end
end)
