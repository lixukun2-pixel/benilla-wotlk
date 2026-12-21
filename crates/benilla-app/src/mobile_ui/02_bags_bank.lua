-- DRWOW Mobile UI P0 · 02 一体化随身背包、个人银行双栏与公会银行
-- 纯原生 3.3.5a API，经典魔兽石铁暗红配色；自动处理 DragonUI Bagster 冲突。

if ANILLA_P0_BAGS_BOOTED then return end
ANILLA_P0_BAGS_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end
if not UI.ShouldTakeOver("bagster", "DragonUI_BagsterFrame1") then return end

local BAG_IDS = { 0, 1, 2, 3, 4 }
local BANK_IDS = { -1, 5, 6, 7, 8, 9, 10, 11 }
local KEYRING_BAG = KEYRING_CONTAINER or -2
if ANILLA_BAG_MERGE == nil then ANILLA_BAG_MERGE = true end
local CATS = {
  { id = "all", label = "全部" },
  { id = "gear", label = "装备" },
  { id = "consumable", label = "消耗" },
  { id = "quest", label = "任务" },
  { id = "trade", label = "材料" },
  { id = "junk", label = "垃圾" },
}

local function hideStockContainers()
  for i = 1, 13 do
    local cf = _G["ContainerFrame" .. i]
    if cf and cf:IsShown() then cf:Hide() end
  end
end

local function isMerchantOpen()
  return (AnillaMerchantFrame and AnillaMerchantFrame:IsShown())
    or (MerchantFrame and MerchantFrame:IsShown())
end

local function classifyItem(bag, slot, link, quality)
  if GetContainerItemQuestInfo then
    local ok, isQ, qid = pcall(GetContainerItemQuestInfo, bag, slot)
    if ok and (isQ or qid) then return "quest" end
  end
  if quality == 0 then return "junk" end
  if not link or not GetItemInfo then return "other" end
  local _, _, _, _, _, itemType, _, _, equipLoc = GetItemInfo(link)
  if equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG" then
    return "gear"
  end
  if itemType == "武器" or itemType == "护甲" or itemType == "Weapon" or itemType == "Armor" then
    return "gear"
  end
  if itemType == "消耗品" or itemType == "Consumable" then
    return "consumable"
  end
  if itemType == "任务" or itemType == "Quest" then
    return "quest"
  end
  if itemType == "商品" or itemType == "材料" or itemType == "配方" or itemType == "珠宝"
    or itemType == "Trade Goods" or itemType == "Recipe" or itemType == "Gem" then
    return "trade"
  end
  return "other"
end

local function matchesFilter(bag, slot, link, quality, cat, query)
  if cat and cat ~= "all" then
    if not link then return false end
    if classifyItem(bag, slot, link, quality) ~= cat then return false end
  end
  if query and query ~= "" then
    if not link then return false end
    local name = GetItemInfo and GetItemInfo(link) or ""
    if not string.find(string.lower(name), string.lower(query), 1, true) then
      return false
    end
  end
  return true
end

--------------------------------------------------------------------------------
-- A. 客户端安全一键整理与节流一键卖灰（3.3.5a 无服务端 SortBags，全本地状态机）
--------------------------------------------------------------------------------
local sortDriver = CreateFrame("Frame")
sortDriver:Hide()
local sortQueue = {}
local sortAccum = 0

local function sortWeight(bag, slot)
  local tex, count, _, quality, _, _, link = GetContainerItemInfo(bag, slot)
  if not tex or not link then return 999999, 0, "" end
  local itemId = GetContainerItemID and GetContainerItemID(bag, slot) or 0
  if itemId == 6948 then return 1, 999, "" end -- 炉石最前
  local cat = classifyItem(bag, slot, link, quality)
  local catOrd = (cat == "quest" and 2)
    or (cat == "gear" and 3)
    or (cat == "consumable" and 4)
    or (cat == "trade" and 5)
    or (cat == "junk" and 7)
    or 6
  local name, _, _, ilvl = GetItemInfo(link)
  local score = catOrd * 100000 - (quality or 1) * 5000 - (ilvl or 0) * 10
  return score, -(count or 1), name or ""
end

function UI.StartBagSort(bagList)
  if InCombatLockdown and InCombatLockdown() then
    UI.Toast("战斗中无法整理背包", 1.0, 0.3, 0.25)
    return
  end
  sortQueue = {}
  -- 仅整理普通背包（bagType == 0），保留草药/矿石/灵魂/箭袋等专业专用包原样不乱塞
  local targets = {}
  for _, b in ipairs(bagList or BAG_IDS) do
    local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    local _, bagType = 0, 0
    if GetContainerNumFreeSlots then
      _, bagType = GetContainerNumFreeSlots(b)
    end
    if num > 0 and (b == 0 or b == -1 or (bagType or 0) == 0) then
      for s = 1, num do
        targets[#targets + 1] = { bag = b, slot = s }
      end
    end
  end
  if #targets < 2 then return end

  -- 收集非空物品并计算期望顺序
  local items = {}
  for idx, t in ipairs(targets) do
    local tex, count, locked, quality, _, _, link = GetContainerItemInfo(t.bag, t.slot)
    if locked then
      UI.Toast("有物品正被锁定，请稍后再整理", 1.0, 0.75, 0.2)
      return
    end
    if tex and link then
      local w, c, n = sortWeight(t.bag, t.slot)
      items[#items + 1] = {
        cur = idx, w = w, c = c, name = n,
        id = GetContainerItemID and GetContainerItemID(t.bag, t.slot) or 0,
        count = count or 1,
        maxStack = select(8, GetItemInfo(link)) or 1,
      }
    end
  end

  -- 1) 同类可堆叠物品先合并
  for i = 1, #items do
    local a = items[i]
    if a.id > 0 and a.maxStack > 1 and a.count < a.maxStack then
      for j = i + 1, #items do
        local b = items[j]
        if b.id == a.id and b.count > 0 and b.count < b.maxStack and a.count < a.maxStack then
          local src = targets[b.cur]
          local dst = targets[a.cur]
          sortQueue[#sortQueue + 1] = { src.bag, src.slot, dst.bag, dst.slot }
          local move = math.min(a.maxStack - a.count, b.count)
          a.count = a.count + move
          b.count = b.count - move
        end
      end
    end
  end

  -- 2) 过滤掉合并后变空的条目，按权重排序并生成交换步骤
  local live = {}
  for _, it in ipairs(items) do
    if it.count > 0 then live[#live + 1] = it end
  end
  table.sort(live, function(x, y)
    if x.w ~= y.w then return x.w < y.w end
    if x.name ~= y.name then return x.name < y.name end
    return x.c < y.c
  end)

  -- 追踪每个目标位置当前实际是哪件物品（通过映射表避免二次扫描错误）
  local posToItem = {}
  for _, it in ipairs(live) do posToItem[it.cur] = it end
  for destIdx, it in ipairs(live) do
    if it.cur ~= destIdx then
      local fromIdx = it.cur
      local occupant = posToItem[destIdx]
      local src = targets[fromIdx]
      local dst = targets[destIdx]
      sortQueue[#sortQueue + 1] = { src.bag, src.slot, dst.bag, dst.slot }
      posToItem[destIdx] = it
      posToItem[fromIdx] = occupant
      it.cur = destIdx
      if occupant then occupant.cur = fromIdx end
    end
  end

  if #sortQueue == 0 then
    UI.Toast("背包已整齐，无需调整", 0.75, 0.95, 0.65)
    return
  end
  sortAccum = 0
  sortDriver:Show()
end

sortDriver:SetScript("OnUpdate", function(self, dt)
  if (InCombatLockdown and InCombatLockdown()) or #sortQueue == 0 then
    sortQueue = {}
    self:Hide()
    return
  end
  sortAccum = sortAccum + dt
  if sortAccum < 0.08 then return end
  sortAccum = 0
  local op = sortQueue[1]
  local _, _, l1 = GetContainerItemInfo(op[1], op[2])
  local _, _, l2 = GetContainerItemInfo(op[3], op[4])
  if l1 or l2 then return end
  table.remove(sortQueue, 1)
  if ClearCursor then ClearCursor() end
  pcall(PickupContainerItem, op[1], op[2])
  pcall(PickupContainerItem, op[3], op[4])
  if ClearCursor then ClearCursor() end
  if #sortQueue == 0 then
    self:Hide()
    UI.Toast("整理完成", 0.35, 1.0, 0.35)
  end
end)

-- 节流安全一键卖灰（0.08s 每批最多 6 件，防服务端踢线）
local junkDriver = CreateFrame("Frame")
junkDriver:Hide()
local junkQueue = {}
local junkTotalCopper = 0
local junkSoldCount = 0
local junkAccum = 0

function UI.SellAllJunk()
  if not isMerchantOpen() then
    UI.Toast("请先与商人对话再卖灰", 1.0, 0.7, 0.2)
    return
  end
  junkQueue = {}
  junkTotalCopper = 0
  junkSoldCount = 0
  for _, b in ipairs(BAG_IDS) do
    local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for s = 1, num do
      local _, cnt, locked, q, _, _, link = GetContainerItemInfo(b, s)
      if link and q == 0 and not locked then
        local sellPrice = select(11, GetItemInfo(link)) or 0
        if sellPrice > 0 then
          junkQueue[#junkQueue + 1] = { b, s, sellPrice * (cnt or 1) }
        end
      end
    end
  end
  if #junkQueue == 0 then
    UI.Toast("背包里没有可出售的灰色物品", 0.85, 0.82, 0.72)
    return
  end
  junkAccum = 0.08
  junkDriver:Show()
end

junkDriver:SetScript("OnUpdate", function(self, dt)
  if not isMerchantOpen() or #junkQueue == 0 then
    self:Hide()
    if junkSoldCount > 0 then
      UI.Toast("已售出 " .. junkSoldCount .. " 件灰色物品，获得 " .. UI.FormatMoney(junkTotalCopper), 0.3, 1.0, 0.35)
    end
    junkQueue = {}
    return
  end
  junkAccum = junkAccum + dt
  if junkAccum < 0.08 then return end
  junkAccum = 0
  local n = math.min(6, #junkQueue)
  for _ = 1, n do
    local entry = table.remove(junkQueue, 1)
    pcall(UseContainerItem, entry[1], entry[2])
    junkSoldCount = junkSoldCount + 1
    junkTotalCopper = junkTotalCopper + entry[3]
  end
  if #junkQueue == 0 then
    self:Hide()
    UI.Toast("已售出 " .. junkSoldCount .. " 件灰色物品，获得 " .. UI.FormatMoney(junkTotalCopper), 0.3, 1.0, 0.35)
  end
end)

--------------------------------------------------------------------------------
-- B. 一体化随身手游背包（AnillaBagFrame）
--------------------------------------------------------------------------------
local bagFrame = nil
local bagState = {
  cat = "all",
  query = "",
  filterBag = nil, -- nil=全部, 0..4=单包过滤, -2=钥匙链模式
  selBag = nil,
  selSlot = nil,
  lastClickKey = nil,
  lastClickTime = 0,
  dirty = false,
  reopenAfterPlace = false,
  reopenSince = 0,
  placedAction = false,
}

-- 查找距离 (srcBag, srcSlot) 最近的兼容空格（优先同包邻近格，同距优先向后，其次其余兼容包）
local function findNearestFreeSlot(srcBag, srcSlot, link, bagList)
  local itemFam = (link and GetItemFamily and GetItemFamily(link)) or 0
  local function bagAccepts(b)
    if b == 0 or b == -1 then return true end
    local _, bagFam = 0, 0
    if GetContainerNumFreeSlots then
      _, bagFam = GetContainerNumFreeSlots(b)
    end
    bagFam = bagFam or 0
    if bagFam == 0 then return true end
    return itemFam > 0 and bit and bit.band and bit.band(itemFam, bagFam) ~= 0
  end

  -- 1) 优先同包中找最近空格
  local srcNum = GetContainerNumSlots and GetContainerNumSlots(srcBag) or 0
  if srcNum > 0 and bagAccepts(srcBag) then
    local bestSlot, bestScore = nil, 999999
    for s = 1, srcNum do
      if s ~= srcSlot then
        local tex = GetContainerItemInfo(srcBag, s)
        if not tex then
          local dist = math.abs(s - srcSlot)
          -- 同距离优先紧挨右侧（s > srcSlot）
          local score = dist * 2 + (s > srcSlot and 0 or 1)
          if score < bestScore then
            bestScore = score
            bestSlot = s
          end
        end
      end
    end
    if bestSlot then return srcBag, bestSlot end
  end

  -- 2) 其次在其余兼容背包中按包号距离由近及远查找空格
  local others = {}
  for _, b in ipairs(bagList or BAG_IDS) do
    if b ~= srcBag and bagAccepts(b) then
      others[#others + 1] = b
    end
  end
  table.sort(others, function(a, b)
    local da, db = math.abs(a - srcBag), math.abs(b - srcBag)
    if da ~= db then return da < db end
    return a < b
  end)
  for _, b in ipairs(others) do
    local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    for s = 1, num do
      local tex = GetContainerItemInfo(b, s)
      if not tex then
        return b, s
      end
    end
  end
  return nil, nil
end

-- 「放技能栏」抓取后隐藏背包，放好（或取消抓取）后自动重新展开背包
local placeWatch = CreateFrame("Frame")
placeWatch:Hide()
placeWatch:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
placeWatch:RegisterEvent("CURSOR_UPDATE")
placeWatch:RegisterEvent("PLAYER_REGEN_DISABLED")
local placeCheckAccum = 0

local function cancelPlaceWatch()
  bagState.reopenAfterPlace = false
  bagState.placedAction = false
  placeWatch:Hide()
end

local function checkReopenBagAfterPlace()
  if not bagState.reopenAfterPlace then
    placeWatch:Hide()
    return
  end
  if InCombatLockdown and InCombatLockdown() then
    cancelPlaceWatch()
    return
  end
  local now = GetTime and GetTime() or 0
  if (now - bagState.reopenSince) > 30 then
    cancelPlaceWatch()
    return
  end
  if (AnillaBankFrame and AnillaBankFrame:IsShown())
    or (AnillaMerchantFrame and AnillaMerchantFrame:IsShown())
    or (AnillaGuildBankFrame and AnillaGuildBankFrame:IsShown())
  then
    cancelPlaceWatch()
    return
  end
  local carryingAny = (CursorHasItem and CursorHasItem())
    or (CursorHasSpell and CursorHasSpell())
    or (CursorHasMacro and CursorHasMacro())
  if not carryingAny and (now - bagState.reopenSince) >= 0.12 then
    local wasPlaced = bagState.placedAction
    cancelPlaceWatch()
    if UI.OpenBags then UI.OpenBags() end
    if wasPlaced then
      UI.Toast("已放入技能栏", 0.35, 1.0, 0.4)
    end
  end
end

placeWatch:SetScript("OnEvent", function(_, event)
  if not bagState.reopenAfterPlace then return end
  if event == "PLAYER_REGEN_DISABLED" then
    cancelPlaceWatch()
    return
  end
  if event == "ACTIONBAR_SLOT_CHANGED" then
    bagState.placedAction = true
  end
  checkReopenBagAfterPlace()
end)

placeWatch:SetScript("OnUpdate", function(_, dt)
  if not bagState.reopenAfterPlace then
    placeWatch:Hide()
    return
  end
  placeCheckAccum = placeCheckAccum + dt
  if placeCheckAccum < 0.08 then return end
  placeCheckAccum = 0
  checkReopenBagAfterPlace()
end)

local function updateBagDetail()
  if not bagFrame then return end
  local b, s = bagState.selBag, bagState.selSlot
  local tex, cnt, _, q, readable, _, link = nil, nil, nil, nil, nil, nil, nil
  if b ~= nil and s ~= nil then
    tex, cnt, _, q, readable, _, link = GetContainerItemInfo(b, s)
  end
  if not tex or not link then
    bagState.selBag, bagState.selSlot = nil, nil
    bagFrame.detailIcon:Hide()
    bagFrame.detailName:SetText("未选中物品")
    bagFrame.detailName:SetTextColor(0.85, 0.80, 0.68)
    bagFrame.detailMeta:SetText("轻点左侧物品查看详情 · 双击快捷操作 · 长按拖放")
    bagFrame.detailViewer:Clear("提示：\n• 轻点任意物品查看完整属性与操作按钮\n• 点击底栏「包1~4」可过滤或更换背包\n• 点击底栏「钥匙链」可查看随身钥匙")
    bagFrame.btnCompare:Disable()
    bagFrame.btnPrimary:SetText("请选择物品")
    bagFrame.btnPrimary:Disable()
    for _, sb in ipairs(bagFrame.secBtns) do sb:Disable() end
    return
  end

  local name, _, _, ilvl, _, itemType, itemSubType, _, equipLoc, _, sellPrice = GetItemInfo(link)
  local qr, qg, qb = UI.QualityColor(q)
  bagFrame.detailIcon:SetTexture(tex)
  bagFrame.detailIcon:Show()
  bagFrame.detailName:SetText(name or "物品")
  bagFrame.detailName:SetTextColor(qr, qg, qb)
  local metaParts = {}
  if ilvl and ilvl > 0 then metaParts[#metaParts + 1] = "装等 " .. ilvl end
  if itemType and itemType ~= "" then metaParts[#metaParts + 1] = itemType end
  if itemSubType and itemSubType ~= "" and itemSubType ~= itemType then metaParts[#metaParts + 1] = itemSubType end
  bagFrame.detailMeta:SetText(table.concat(metaParts, " · "))

  local lines = UI.ScanTooltip(function(tt) tt:SetBagItem(b, s) end)
  if sellPrice and sellPrice > 0 then
    lines[#lines + 1] = {
      left = "单件售价", lr = 0.82, lg = 0.78, lb = 0.66,
      right = UI.FormatMoney(sellPrice), rr = 1, rg = 1, rb = 1,
    }
  end
  bagFrame.detailViewer:SetLines(lines)

  local isEquip = equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG"
  local isBagItem = equipLoc == "INVTYPE_BAG"
  if isEquip then bagFrame.btnCompare:Enable() else bagFrame.btnCompare:Disable() end

  -- 情境主按钮文本 + 战斗安全属性
  local inCombat = InCombatLockdown and InCombatLockdown()
  local merch = isMerchantOpen()
  local bankOpen = (AnillaBankFrame and AnillaBankFrame:IsShown()) or (BankFrame and BankFrame:IsShown())
  local mailOpen = MailFrame and MailFrame:IsShown()
  local tradeOpen = TradeFrame and TradeFrame:IsShown()
  local primaryLabel = "使 用"
  local useSecureItem = false

  if merch then
    if sellPrice and sellPrice > 0 then
      primaryLabel = "出 售 (" .. UI.FormatMoney(sellPrice * (cnt or 1)) .. ")"
    else
      primaryLabel = "不可出售"
    end
  elseif bankOpen then
    primaryLabel = "存入银行"
  elseif mailOpen then
    primaryLabel = "添加为附件"
  elseif tradeOpen then
    primaryLabel = "放入交易栏"
  elseif isBagItem then
    primaryLabel = "装备到空包位"
  elseif isEquip then
    primaryLabel = "装 备"
    useSecureItem = true
  elseif readable then
    primaryLabel = "阅 读"
    useSecureItem = true
  else
    primaryLabel = "使 用"
    useSecureItem = true
  end

  if inCombat and useSecureItem then
    bagFrame.btnPrimary:SetText("战中请用快捷栏")
    bagFrame.btnPrimary:Disable()
  else
    bagFrame.btnPrimary:SetText(primaryLabel)
    if merch and (not sellPrice or sellPrice <= 0) then
      bagFrame.btnPrimary:Disable()
    else
      bagFrame.btnPrimary:Enable()
    end
    if not inCombat then
      if useSecureItem and not merch and not bankOpen and not mailOpen and not tradeOpen then
        bagFrame.btnPrimary:SetAttribute("type", "item")
        bagFrame.btnPrimary:SetAttribute("bag", b)
        bagFrame.btnPrimary:SetAttribute("slot", s)
      else
        bagFrame.btnPrimary:SetAttribute("type", nil)
        bagFrame.btnPrimary:SetAttribute("bag", nil)
        bagFrame.btnPrimary:SetAttribute("slot", nil)
      end
    end
  end

  -- 2×3 次级按钮状态
  bagFrame.btnToBar:Enable()
  if (cnt or 1) > 1 and not inCombat then bagFrame.btnSplit:Enable() else bagFrame.btnSplit:Disable() end
  bagFrame.btnChat:Enable()
  if isEquip then bagFrame.btnDress:Enable() else bagFrame.btnDress:Disable() end
  if not inCombat then bagFrame.btnMoveBag:Enable() else bagFrame.btnMoveBag:Disable() end
  if not inCombat then bagFrame.btnDelete:Enable() else bagFrame.btnDelete:Disable() end
end

local function getKeyRingSlotCount()
  local n1 = GetKeyRingSize and GetKeyRingSize() or 0
  local n2 = GetContainerNumSlots and GetContainerNumSlots(KEYRING_BAG) or 0
  return math.max(n1 or 0, n2 or 0)
end

local function refreshBagGrid()
  if not bagFrame or not bagFrame:IsShown() then return end
  bagState.dirty = false

  local isMerged = (ANILLA_BAG_MERGE ~= false)
  if bagFrame.mergeCheckMark then
    if isMerged then
      bagFrame.mergeCheckMark:Show()
      bagFrame.setMergeBoxColor(0.95, 0.80, 0.28, 1)
    else
      bagFrame.mergeCheckMark:Hide()
      bagFrame.setMergeBoxColor(0.58, 0.52, 0.44, 1)
    end
  end

  -- 统计容量与更新顶栏
  local used, total = 0, 0
  for _, b in ipairs(BAG_IDS) do
    local n = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    local free = GetContainerNumFreeSlots and GetContainerNumFreeSlots(b) or 0
    total = total + n
    used = used + math.max(0, n - free)
  end
  local krSlots = getKeyRingSlotCount()
  local krUsed = 0
  for s = 1, krSlots do
    if GetContainerItemInfo(KEYRING_BAG, s) then krUsed = krUsed + 1 end
  end

  local titleStr = (bagState.filterBag == KEYRING_BAG)
    and ("钥匙链 " .. krUsed .. "/" .. krSlots)
    or ("背包 " .. used .. "/" .. total)
  bagFrame.titleText:SetText(titleStr)
  if total - used <= 5 and bagState.filterBag ~= KEYRING_BAG then
    bagFrame.titleText:SetTextColor(1.0, 0.35, 0.25)
  else
    bagFrame.titleText:SetTextColor(1.0, 0.82, 0.0)
  end

  -- 商人开时显示「一键卖灰」
  if isMerchantOpen() then
    bagFrame.btnSellJunk:Show()
  else
    bagFrame.btnSellJunk:Hide()
  end

  -- 收集当前需要展示的格子列表（支持「启用背包整合」连续大网格 / 「未启用整合」按包分组独立显示）
  local scanBags = BAG_IDS
  if bagState.filterBag == KEYRING_BAG then
    scanBags = { KEYRING_BAG }
  elseif bagState.filterBag ~= nil then
    scanBags = { bagState.filterBag }
  end

  local isFiltered = (bagState.cat ~= "all") or (bagState.query ~= "")
  local splitByBag = (not isMerged) and (bagState.filterBag == nil)
  local cols = 10
  local cell = 56
  local gap = 6
  local content = bagFrame.gridScroll.content
  local contentW = math.max(520, (bagFrame.gridScroll:GetWidth() or 640) - 14)

  local function acquireSlotBtn(poolIdx)
    local btn = bagFrame.slotPool[poolIdx]
    if not btn then
      btn = UI.CreateItemSlot(content, cell)
      btn:SetScript("OnClick", function(self)
        local b, s = self._bag, self._slot
        if CursorHasItem and CursorHasItem() then
          pcall(PickupContainerItem, b, s)
          return
        end
        local now = GetTime and GetTime() or 0
        local key = b .. ":" .. s
        local isDouble = ANILLA_DOUBLE_TAP_ACTION
          and bagState.lastClickKey == key
          and (now - bagState.lastClickTime) <= 0.35
        bagState.lastClickKey = key
        bagState.lastClickTime = now

        bagState.selBag, bagState.selSlot = b, s
        UI.HideCompare()
        refreshBagGrid()
        if isDouble and not (InCombatLockdown and InCombatLockdown()) then
          local tex = GetContainerItemInfo(b, s)
          if tex and UseContainerItem then
            pcall(UseContainerItem, b, s)
          end
        end
      end)
      btn:SetScript("OnDragStart", function(self)
        if self._bag ~= nil and self._slot ~= nil then
          local tex = GetContainerItemInfo(self._bag, self._slot)
          if tex then
            UI.HideCompare()
            pcall(PickupContainerItem, self._bag, self._slot)
          end
        end
      end)
      btn:SetScript("OnReceiveDrag", function(self)
        if self._bag ~= nil and self._slot ~= nil then
          UI.HideCompare()
          pcall(PickupContainerItem, self._bag, self._slot)
          bagState.selBag, bagState.selSlot = self._bag, self._slot
          refreshBagGrid()
        end
      end)
      bagFrame.slotPool[poolIdx] = btn
    end
    return btn
  end

  local function populateSlotBtn(btn, e)
    btn._bag = e.bag
    btn._slot = e.slot
    if e.tex then
      btn.icon:SetTexture(e.tex)
      btn.icon:Show()
      if btn.icon.SetDesaturated then btn.icon:SetDesaturated(e.locked and true or false) end
      local qr, qg, qb = UI.QualityColor(e.q)
      if e.q and e.q >= 2 then
        btn:SetBorderColor(qr, qg, qb, 1, 2)
      elseif e.q == 0 then
        btn:SetBorderColor(0.45, 0.45, 0.45, 0.9, 2)
      else
        btn:SetBorderColor(0.55, 0.52, 0.47, 0.95, 2)
      end
      btn.countText:SetText(e.cnt > 1 and tostring(e.cnt) or "")
      local ilvlStr = ""
      if e.link and GetItemInfo then
        local _, _, _, ilvl, _, _, _, _, equipLoc = GetItemInfo(e.link)
        if equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG" and ilvl and ilvl > 1 then
          ilvlStr = tostring(ilvl)
        end
      end
      btn.ilvlText:SetText(ilvlStr)
      local isQuest = false
      if GetContainerItemQuestInfo then
        local ok, iq, qid = pcall(GetContainerItemQuestInfo, e.bag, e.slot)
        isQuest = ok and (iq or qid) and true or false
      end
      if isQuest then btn.questMark:Show() else btn.questMark:Hide() end
      if GetContainerItemCooldown and btn.cooldown then
        local st, dur, en = GetContainerItemCooldown(e.bag, e.slot)
        if en == 1 and dur and dur > 1.5 and st and st > 0 then
          btn.cooldown:SetCooldown(st, dur)
        else
          btn.cooldown:SetCooldown(0, 0)
        end
      end
    else
      btn.icon:Hide()
      btn.countText:SetText("")
      btn.ilvlText:SetText("")
      btn.questMark:Hide()
      btn:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
      if btn.cooldown then btn.cooldown:SetCooldown(0, 0) end
    end

    if bagState.selBag == e.bag and bagState.selSlot == e.slot then
      btn.selGlow:Show()
      btn:SetBorderColor(1.0, 0.84, 0.12, 1, 3)
    else
      btn.selGlow:Hide()
    end
    btn:Show()
  end

  local function acquireGroupHeader(gIdx)
    bagFrame.groupHeaders = bagFrame.groupHeaders or {}
    local hdr = bagFrame.groupHeaders[gIdx]
    if not hdr then
      hdr = CreateFrame("Frame", nil, content)
      hdr:SetHeight(26)
      hdr:EnableMouse(true)
      hdr:SetScript("OnMouseDown", function()
        if UI.IsCompareShown() then UI.HideCompare() end
      end)
      local bg = hdr:CreateTexture(nil, "BACKGROUND")
      bg:SetAllPoints(hdr)
      bg:SetTexture("Interface\\Buttons\\WHITE8X8")
      bg:SetVertexColor(0.15, 0.13, 0.11, 0.92)
      local line = hdr:CreateTexture(nil, "BORDER")
      line:SetHeight(1)
      line:SetPoint("BOTTOMLEFT", hdr, "BOTTOMLEFT", 0, 0)
      line:SetPoint("BOTTOMRIGHT", hdr, "BOTTOMRIGHT", 0, 0)
      line:SetTexture("Interface\\Buttons\\WHITE8X8")
      line:SetVertexColor(0.50, 0.44, 0.34, 0.85)
      local icon = hdr:CreateTexture(nil, "ARTWORK")
      icon:SetSize(18, 18)
      icon:SetPoint("LEFT", hdr, "LEFT", 6, 0)
      icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
      local nameFs = hdr:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nameFs, 13, "OUTLINE")
      nameFs:SetPoint("LEFT", icon, "RIGHT", 6, 0)
      nameFs:SetTextColor(1.0, 0.85, 0.25)
      local capFs = hdr:CreateFontString(nil, "OVERLAY")
      UI.SetFont(capFs, 12, "OUTLINE")
      capFs:SetPoint("RIGHT", hdr, "RIGHT", -8, 0)
      capFs:SetTextColor(0.84, 0.80, 0.70)
      hdr.icon = icon
      hdr.nameFs = nameFs
      hdr.capFs = capFs
      bagFrame.groupHeaders[gIdx] = hdr
    end
    return hdr
  end

  local usedSlots = 0
  local usedHeaders = 0
  local totalH = 12

  if splitByBag then
    -- 未启用背包整合：按行囊 / 包1~包4 各自独立分块展示，带包图标、包名与容量头
    local y = 4
    for _, b in ipairs(BAG_IDS) do
      local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
      if num > 0 then
        local bEntries = {}
        local bUsed = 0
        for s = 1, num do
          local tex, cnt, locked, q, readable, _, link = GetContainerItemInfo(b, s)
          if tex then bUsed = bUsed + 1 end
          if not isFiltered or matchesFilter(b, s, link, q, bagState.cat, bagState.query) then
            bEntries[#bEntries + 1] = {
              bag = b, slot = s, tex = tex, cnt = cnt or 0, locked = locked,
              q = q, link = link,
            }
          end
        end
        if (not isFiltered) or (#bEntries > 0) then
          usedHeaders = usedHeaders + 1
          local hdr = acquireGroupHeader(usedHeaders)
          hdr:ClearAllPoints()
          hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, -y)
          hdr:SetWidth(contentW - 12)
          local bTex = "Interface\\Icons\\INV_Misc_Bag_08"
          local bName = "行囊"
          if b > 0 then
            local invSlot = ContainerIDToInventoryID and ContainerIDToInventoryID(b)
            bTex = (invSlot and GetInventoryItemTexture("player", invSlot)) or bTex
            local rawName = GetBagName and GetBagName(b) or nil
            bName = (rawName and rawName ~= "") and ("包" .. b .. " · " .. rawName) or ("包" .. b)
          end
          hdr.icon:SetTexture(bTex)
          hdr.nameFs:SetText(bName)
          hdr.capFs:SetText(bUsed .. "/" .. num)
          hdr:Show()
          y = y + 30

          for idx, e in ipairs(bEntries) do
            usedSlots = usedSlots + 1
            local btn = acquireSlotBtn(usedSlots)
            local col = (idx - 1) % cols
            local row = math.floor((idx - 1) / cols)
            btn:ClearAllPoints()
            btn:SetPoint("TOPLEFT", content, "TOPLEFT", 6 + col * (cell + gap), -(y + row * (cell + gap)))
            populateSlotBtn(btn, e)
          end
          local bRows = math.max(1, math.ceil(#bEntries / cols))
          y = y + bRows * (cell + gap) + 8
        end
      end
    end
    totalH = y + 8
  else
    -- 启用背包整合（或单包过滤 / 钥匙链视图）：单一连续 10 列网格
    local entries = {}
    for _, b in ipairs(scanBags) do
      local num = (b == KEYRING_BAG)
        and krSlots
        or (GetContainerNumSlots and GetContainerNumSlots(b) or 0)
      for s = 1, num do
        local tex, cnt, locked, q, readable, _, link = GetContainerItemInfo(b, s)
        if not isFiltered or matchesFilter(b, s, link, q, bagState.cat, bagState.query) then
          entries[#entries + 1] = {
            bag = b, slot = s, tex = tex, cnt = cnt or 0, locked = locked,
            q = q, link = link,
          }
        end
      end
    end

    for i, e in ipairs(entries) do
      usedSlots = usedSlots + 1
      local btn = acquireSlotBtn(usedSlots)
      local col = (i - 1) % cols
      local row = math.floor((i - 1) / cols)
      btn:ClearAllPoints()
      btn:SetPoint("TOPLEFT", content, "TOPLEFT", 6 + col * (cell + gap), -(6 + row * (cell + gap)))
      populateSlotBtn(btn, e)
    end
    local rows = math.max(1, math.ceil(#entries / cols))
    totalH = rows * (cell + gap) + 12
  end

  for i = usedSlots + 1, #bagFrame.slotPool do
    bagFrame.slotPool[i]:Hide()
  end
  if bagFrame.groupHeaders then
    for i = usedHeaders + 1, #bagFrame.groupHeaders do
      bagFrame.groupHeaders[i]:Hide()
    end
  end

  if bagFrame.emptyHint then
    if usedSlots == 0 then
      if bagState.filterBag == KEYRING_BAG then
        bagFrame.emptyHint:SetText("钥匙链当前为空\n获得第一把钥匙后将自动启用并存放在此")
      elseif isFiltered then
        bagFrame.emptyHint:SetText("当前筛选条件下没有匹配的物品")
      else
        bagFrame.emptyHint:SetText("当前背包为空")
      end
      bagFrame.emptyHint:Show()
    else
      bagFrame.emptyHint:Hide()
    end
  end

  bagFrame.gridScroll:SetContentHeight(totalH)

  -- 更新底栏 5 个包位（行囊 + 包1~4）与钥匙链（始终显示钥匙链图标，有钥匙时右下显示数量）
  for idx = 0, 4 do
    local bb = bagFrame.bagBtns[idx]
    if bb then
      if idx == 0 then
        bb.icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_08")
        bb.icon:Show()
      else
        local invSlot = ContainerIDToInventoryID and ContainerIDToInventoryID(idx)
        local btex = invSlot and GetInventoryItemTexture("player", invSlot) or nil
        if btex then
          bb.icon:SetTexture(btex)
          bb.icon:Show()
        else
          bb.icon:Hide()
        end
      end
      if bagState.filterBag == idx then
        bb.selGlow:Show()
      else
        bb.selGlow:Hide()
      end
    end
  end
  if bagFrame.keyBtn then
    bagFrame.keyBtn:Show()
    bagFrame.keyBtn.countText:SetText(krUsed > 0 and tostring(krUsed) or "")
    if bagState.filterBag == KEYRING_BAG then
      bagFrame.keyBtn.selGlow:Show()
    else
      bagFrame.keyBtn.selGlow:Hide()
    end
  end

  -- 底栏金币 + 最多 3 枚追踪徽章
  local moneyStr = UI.FormatMoney(GetMoney and GetMoney() or 0)
  local curParts = {}
  if GetBackpackCurrencyInfo then
    for c = 1, 3 do
      local ok, cname, ccount, cextra, cicon = pcall(GetBackpackCurrencyInfo, c)
      if ok and cname and cname ~= "" then
        local tex = (cextra == 1) and "Interface\\PVPFrame\\PVP-ArenaPoints-Icon"
          or (cextra == 2) and ("Interface\\PVPFrame\\PVP-Currency-" .. (select(1, UnitFactionGroup("player")) or "Alliance"))
          or cicon
        if tex and tex ~= "" then
          curParts[#curParts + 1] = "|T" .. tex .. ":15:15:0:0|t " .. tostring(ccount or 0)
        else
          curParts[#curParts + 1] = cname .. "×" .. tostring(ccount or 0)
        end
      end
    end
  end
  bagFrame.moneyText:SetText(moneyStr)
  bagFrame.currencyText:SetText(table.concat(curParts, "   "))

  updateBagDetail()
end

local function ensureBagFrame()
  if bagFrame then return bagFrame end
  local W, H = UI.SafeSize(1040, 672)
  local f = CreateFrame("Frame", "AnillaBagFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 4)
  UI.ApplyWindowStyle(f, {
    title = "背包",
    portraitTex = "Interface\\Icons\\INV_Misc_Bag_08",
    onClose = function(self) self:Hide() end,
  })

  -- 顶栏搜索框 + 一键整理 + 一键卖灰
  local search = CreateFrame("EditBox", "AnillaBagSearchBox", f.header)
  search:SetSize(230, 34)
  search:SetPoint("LEFT", f.header, "LEFT", 215, 0)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.95)
  search:SetBackdropBorderColor(0.45, 0.41, 0.36, 1)
  search:SetTextInsets(10, 28, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetTextColor(1, 1, 1)
  local ph = search:CreateFontString(nil, "ARTWORK")
  UI.SetFont(ph, 13, "")
  ph:SetPoint("LEFT", search, "LEFT", 10, 0)
  ph:SetText("搜索物品名称...")
  ph:SetTextColor(0.55, 0.52, 0.47)
  search:SetScript("OnTextChanged", function(self)
    local txt = self:GetText() or ""
    bagState.query = txt
    if txt == "" then ph:Show() else ph:Hide() end
    refreshBagGrid()
  end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  search:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  local clr = CreateFrame("Button", nil, search)
  clr:SetSize(28, 28)
  clr:SetPoint("RIGHT", search, "RIGHT", -2, 0)
  local clrFs = clr:CreateFontString(nil, "OVERLAY")
  UI.SetFont(clrFs, 15, "OUTLINE")
  clrFs:SetPoint("CENTER", clr, "CENTER", 0, 0)
  clrFs:SetText("×")
  clrFs:SetTextColor(0.85, 0.78, 0.65)
  clr:SetScript("OnClick", function() search:SetText(""); search:ClearFocus() end)

  local btnSort = UI.CreateButton(f.header, "一键整理", 106, 36, function()
    UI.StartBagSort(BAG_IDS)
  end, { fontSize = 14 })
  btnSort:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  -- 一键整理旁边的「背包整合」方框复选框（勾选打钩启用整合连续网格，取消勾选按背包独立分组展示）
  local chkMerge = CreateFrame("Button", "AnillaBagMergeCheck", f.header)
  chkMerge:SetSize(116, 36)
  chkMerge:SetPoint("RIGHT", btnSort, "LEFT", -10, 0)
  local chkBox = CreateFrame("Frame", nil, chkMerge)
  chkBox:SetSize(22, 22)
  chkBox:SetPoint("LEFT", chkMerge, "LEFT", 4, 0)
  local chkBg = chkBox:CreateTexture(nil, "BACKGROUND")
  chkBg:SetAllPoints(chkBox)
  chkBg:SetTexture("Interface\\Buttons\\WHITE8X8")
  chkBg:SetVertexColor(0.05, 0.045, 0.04, 0.96)
  local function makeChkEdge()
    local t = chkBox:CreateTexture(nil, "BORDER")
    t:SetTexture("Interface\\Buttons\\WHITE8X8")
    return t
  end
  local cbT, cbB, cbL, cbR = makeChkEdge(), makeChkEdge(), makeChkEdge(), makeChkEdge()
  cbT:SetPoint("TOPLEFT", chkBox, "TOPLEFT", 0, 0); cbT:SetPoint("TOPRIGHT", chkBox, "TOPRIGHT", 0, 0); cbT:SetHeight(2)
  cbB:SetPoint("BOTTOMLEFT", chkBox, "BOTTOMLEFT", 0, 0); cbB:SetPoint("BOTTOMRIGHT", chkBox, "BOTTOMRIGHT", 0, 0); cbB:SetHeight(2)
  cbL:SetPoint("TOPLEFT", chkBox, "TOPLEFT", 0, 0); cbL:SetPoint("BOTTOMLEFT", chkBox, "BOTTOMLEFT", 0, 0); cbL:SetWidth(2)
  cbR:SetPoint("TOPRIGHT", chkBox, "TOPRIGHT", 0, 0); cbR:SetPoint("BOTTOMRIGHT", chkBox, "BOTTOMRIGHT", 0, 0); cbR:SetWidth(2)
  local chkEdges = { cbT, cbB, cbL, cbR }
  f.setMergeBoxColor = function(r, g, b, a)
    for _, t in ipairs(chkEdges) do t:SetVertexColor(r, g, b, a or 1) end
  end
  f.setMergeBoxColor(0.95, 0.80, 0.28, 1)
  local chkMark = chkBox:CreateTexture(nil, "OVERLAY")
  chkMark:SetSize(26, 26)
  chkMark:SetPoint("CENTER", chkBox, "CENTER", 1, 1)
  chkMark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
  local chkLbl = chkMerge:CreateFontString(nil, "OVERLAY")
  UI.SetFont(chkLbl, 14, "OUTLINE")
  chkLbl:SetPoint("LEFT", chkBox, "RIGHT", 6, 0)
  chkLbl:SetText("背包整合")
  chkLbl:SetTextColor(1.0, 0.88, 0.35)
  chkMerge:SetScript("OnClick", function()
    UI.HideCompare()
    ANILLA_BAG_MERGE = not (ANILLA_BAG_MERGE ~= false)
    if not ANILLA_BAG_MERGE and bagState.filterBag ~= nil and bagState.filterBag ~= KEYRING_BAG then
      bagState.filterBag = nil
    end
    refreshBagGrid()
    UI.Toast(
      ANILLA_BAG_MERGE and "已启用背包整合" or "已关闭背包整合（分包独立显示）",
      0.95, 0.86, 0.42
    )
  end)
  f.mergeCheckBtn = chkMerge
  f.mergeCheckBox = chkBox
  f.mergeCheckMark = chkMark

  local btnSell = UI.CreateButton(f.header, "一键卖灰", 106, 36, function()
    UI.SellAllJunk()
  end, { fontSize = 14 })
  btnSell:SetPoint("RIGHT", chkMerge, "LEFT", -8, 0)
  btnSell:Hide()
  f.btnSellJunk = btnSell

  -- 左侧分类页签行（经典梯形金属页签）
  local leftW = W - 364
  f.catTabs = {}
  local tabW = math.floor((leftW - 24) / #CATS) - 4
  for idx, cat in ipairs(CATS) do
    local t = UI.CreateTab(f, cat.label, tabW, 34, function()
      bagState.cat = cat.id
      for _, ot in ipairs(f.catTabs) do ot:SetActive(ot._catId == cat.id) end
      refreshBagGrid()
    end)
    t._catId = cat.id
    t:SetPoint("TOPLEFT", f, "TOPLEFT", 14 + (idx - 1) * (tabW + 4), -66)
    t:SetActive(idx == 1)
    f.catTabs[idx] = t
  end

  -- 左侧物品滚动网格盒
  local gridBox = UI.CreateInsetBox(f, false)
  gridBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -100)
  gridBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 74)
  gridBox:SetWidth(leftW)
  gridBox:EnableMouse(true)
  local sf = UI.CreateScrollBox(gridBox, leftW - 10, H - 186)
  sf:SetPoint("TOPLEFT", gridBox, "TOPLEFT", 5, -5)
  sf:SetPoint("BOTTOMRIGHT", gridBox, "BOTTOMRIGHT", -5, 5)
  sf:EnableMouse(true)
  sf.content:EnableMouse(true)
  local emptyHint = gridBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(emptyHint, 15, "OUTLINE")
  emptyHint:SetPoint("CENTER", gridBox, "CENTER", 0, 12)
  emptyHint:SetJustifyH("CENTER")
  emptyHint:SetTextColor(0.74, 0.70, 0.60)
  emptyHint:Hide()
  f.emptyHint = emptyHint
  f.gridScroll = sf
  f.slotPool = {}
  f.groupHeaders = {}

  -- 右侧固定物品详情与操作栏（336px 宽）
  local rightBox = UI.CreateInsetBox(f, false)
  rightBox:SetPoint("TOPLEFT", gridBox, "TOPRIGHT", 10, 34)
  rightBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 74)
  rightBox:EnableMouse(true)
  local rw = rightBox:GetWidth()
  if not rw or rw < 240 then rw = 330 end

  -- 点击背包内任意空白区域即可关闭装备对比浮卡（子按钮与物品格会先消费点击，互不冲突）
  local function hideCompareOnBlankClick()
    if UI.IsCompareShown() then
      UI.HideCompare()
    end
  end
  f:SetScript("OnMouseDown", hideCompareOnBlankClick)
  f.header:EnableMouse(true)
  f.header:SetScript("OnMouseDown", hideCompareOnBlankClick)
  gridBox:SetScript("OnMouseDown", hideCompareOnBlankClick)
  sf:SetScript("OnMouseDown", hideCompareOnBlankClick)
  sf.content:SetScript("OnMouseDown", hideCompareOnBlankClick)
  rightBox:SetScript("OnMouseDown", hideCompareOnBlankClick)

  local dIcon = rightBox:CreateTexture(nil, "ARTWORK")
  dIcon:SetSize(48, 48)
  dIcon:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 12, -12)
  dIcon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  dIcon:Hide()
  f.detailIcon = dIcon

  local dName = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(dName, 16, "OUTLINE")
  dName:SetPoint("TOPLEFT", dIcon, "TOPRIGHT", 10, -2)
  dName:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -10, -14)
  dName:SetJustifyH("LEFT")
  f.detailName = dName

  local dMeta = rightBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(dMeta, 13, "")
  dMeta:SetPoint("TOPLEFT", dName, "BOTTOMLEFT", 0, -4)
  dMeta:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -10, -36)
  dMeta:SetJustifyH("LEFT")
  dMeta:SetTextColor(0.82, 0.78, 0.68)
  f.detailMeta = dMeta

  local viewer = UI.CreateTooltipViewer(rightBox, rw - 20, H - 418)
  viewer:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 10, -68)
  viewer:SetPoint("TOPRIGHT", rightBox, "TOPRIGHT", -10, -68)
  viewer:SetPoint("BOTTOM", rightBox, "BOTTOM", 0, 232)
  viewer:EnableMouse(true)
  viewer:SetScript("OnMouseDown", hideCompareOnBlankClick)
  viewer.scroll:EnableMouse(true)
  viewer.scroll:SetScript("OnMouseDown", hideCompareOnBlankClick)
  viewer.scroll.content:EnableMouse(true)
  viewer.scroll.content:SetScript("OnMouseDown", hideCompareOnBlankClick)
  f.detailViewer = viewer

  local btnCmp = UI.CreateButton(rightBox, "对比当前装备", 148, 34, function()
    if bagState.selBag == nil or bagState.selSlot == nil then return end
    if UI.IsCompareShown() then
      UI.HideCompare()
    else
      local link = GetContainerItemLink and GetContainerItemLink(bagState.selBag, bagState.selSlot) or nil
      UI.ShowCompare(rightBox, function(tt) tt:SetBagItem(bagState.selBag, bagState.selSlot) end, "LEFT", { link = link, compareOnly = true })
    end
  end, { fontSize = 13 })
  btnCmp:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 192)
  f.btnCompare = btnCmp

  -- 主情境安全操作大按钮（46px 高）
  local btnPri = UI.CreateButton(rightBox, "使 用", rw - 20, 46, function()
    local b, s = bagState.selBag, bagState.selSlot
    if b == nil or s == nil then return end
    local _, _, _, _, _, _, link = GetContainerItemInfo(b, s)
    if not link then return end
    local equipLoc = select(9, GetItemInfo(link))
    if isMerchantOpen() or (AnillaBankFrame and AnillaBankFrame:IsShown()) or (BankFrame and BankFrame:IsShown()) then
      pcall(UseContainerItem, b, s)
    elseif MailFrame and MailFrame:IsShown() then
      pcall(PickupContainerItem, b, s)
      if ClickSendMailItemButton then pcall(ClickSendMailItemButton) end
    elseif TradeFrame and TradeFrame:IsShown() then
      pcall(PickupContainerItem, b, s)
      if ClickTradeButton then pcall(ClickTradeButton, 1) end
    elseif equipLoc == "INVTYPE_BAG" then
      -- 智能装备新背包到第一个空包位
      pcall(PickupContainerItem, b, s)
      local placed = false
      for slotIdx = 1, 4 do
        local inv = ContainerIDToInventoryID and ContainerIDToInventoryID(slotIdx)
        if inv and not GetInventoryItemTexture("player", inv) then
          pcall(PutItemInBag, inv)
          placed = true
          break
        end
      end
      if not placed then UI.Toast("4 个背包位已满，请先卸下空包", 1.0, 0.7, 0.2) end
    end
  end, { secure = true, fontSize = 16 })
  btnPri:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 140)
  btnPri:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 140)
  f.btnPrimary = btnPri

  -- 2×3 次级操作按钮
  local secW = math.floor((rw - 28) / 2)
  local btnToBar = UI.CreateButton(rightBox, "放技能栏", secW, 38, function()
    local b, s = bagState.selBag, bagState.selSlot
    if b == nil or s == nil then return end
    UI.HideCompare()
    if ClearCursor then ClearCursor() end
    pcall(PickupContainerItem, b, s)
    if CursorHasItem and CursorHasItem() then
      bagState.reopenAfterPlace = true
      bagState.reopenSince = GetTime and GetTime() or 0
      bagState.placedAction = false
      placeCheckAccum = 0
      placeWatch:Show()
      f:Hide()
      UI.Toast("已抓起物品，请点击动作条或快捷栏落槽", 1.0, 0.85, 0.2)
    else
      UI.Toast("该物品当前无法抓起", 1.0, 0.45, 0.3)
    end
  end, { fontSize = 14 })
  btnToBar:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 96)

  local btnSplit = UI.CreateButton(rightBox, "拆分数量", secW, 38, function()
    local b, s = bagState.selBag, bagState.selSlot
    if b == nil or s == nil then return end
    local _, cnt, _, _, _, _, link = GetContainerItemInfo(b, s)
    if (cnt or 1) <= 1 then return end
    UI.HideCompare()
    UI.OpenSplit(cnt - 1, "拆分物品", "确定拆分", function(qty)
      local dstBag, dstSlot = findNearestFreeSlot(b, s, link, BAG_IDS)
      if not dstBag or not dstSlot then
        UI.Toast("背包没有空位，无法拆分", 1.0, 0.35, 0.25)
        return
      end
      if ClearCursor then ClearCursor() end
      pcall(SplitContainerItem, b, s, qty)
      pcall(PickupContainerItem, dstBag, dstSlot)
      UI.Toast("已拆分 " .. qty .. " 个并放入附近空位", 0.35, 1.0, 0.4)
    end)
  end, { fontSize = 14 })
  btnSplit:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 96)

  local btnChat = UI.CreateButton(rightBox, "发到聊天", secW, 38, function()
    if bagState.selBag ~= nil and bagState.selSlot ~= nil then
      local link = GetContainerItemLink and GetContainerItemLink(bagState.selBag, bagState.selSlot) or nil
      if not link then
        link = select(7, GetContainerItemInfo(bagState.selBag, bagState.selSlot))
      end
      if link then
        UI.HideCompare()
        UI.InsertChatLink(link)
      end
    end
  end, { fontSize = 14 })
  btnChat:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 52)

  local btnDress = UI.CreateButton(rightBox, "试穿外观", secW, 38, function()
    if bagState.selBag ~= nil and bagState.selSlot ~= nil then
      local link = GetContainerItemLink and GetContainerItemLink(bagState.selBag, bagState.selSlot) or nil
      if not link then
        link = select(7, GetContainerItemInfo(bagState.selBag, bagState.selSlot))
      end
      if link and DressUpItemLink then
        UI.HideCompare()
        DressUpItemLink(link)
      end
    end
  end, { fontSize = 14 })
  btnDress:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 52)

  local btnMove = UI.CreateButton(rightBox, "抓起移动", secW, 38, function()
    if bagState.selBag ~= nil and bagState.selSlot ~= nil then
      UI.HideCompare()
      pcall(PickupContainerItem, bagState.selBag, bagState.selSlot)
      UI.Toast("请点击目标空格或直接拖动换位", 0.85, 0.9, 1.0)
    end
  end, { fontSize = 14 })
  btnMove:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 10, 8)

  local btnDel = UI.CreateButton(rightBox, "摧 毁", secW, 38, function()
    local b, s = bagState.selBag, bagState.selSlot
    if b == nil or s == nil then return end
    local _, _, _, q, _, _, link = GetContainerItemInfo(b, s)
    if not link then return end
    UI.HideCompare()
    pcall(PickupContainerItem, b, s)
    if StaticPopup_Show then
      if q and q >= 3 then
        StaticPopup_Show("DELETE_GOOD_ITEM", link)
      else
        StaticPopup_Show("DELETE_ITEM", link)
      end
    end
  end, { fontSize = 14, danger = true })
  btnDel:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -10, 8)

  f.btnToBar, f.btnSplit, f.btnChat, f.btnDress, f.btnMoveBag, f.btnDelete =
    btnToBar, btnSplit, btnChat, btnDress, btnMove, btnDel
  f.secBtns = { btnToBar, btnSplit, btnChat, btnDress, btnMove, btnDel }

  -- 底栏：包位管理 [行囊][包1~4] + [钥匙链] + 金币与纹章
  local foot = CreateFrame("Frame", nil, f)
  foot:SetHeight(58)
  foot:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
  foot:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
  foot:EnableMouse(true)
  foot:SetScript("OnMouseDown", hideCompareOnBlankClick)
  f.bagBtns = {}
  local bagLabels = { [0] = "行囊", [1] = "包1", [2] = "包2", [3] = "包3", [4] = "包4" }
  for idx = 0, 4 do
    local bb = UI.CreateItemSlot(foot, 46)
    bb:SetPoint("LEFT", foot, "LEFT", 6 + idx * 54, 4)
    local lbl = bb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(lbl, 11, "OUTLINE")
    lbl:SetPoint("TOP", bb, "BOTTOM", 0, -1)
    lbl:SetText(bagLabels[idx])
    lbl:SetTextColor(0.88, 0.82, 0.68)
    bb:SetScript("OnClick", function(_, mouseBtn)
      if idx > 0 and CursorHasItem and CursorHasItem() then
        local inv = ContainerIDToInventoryID and ContainerIDToInventoryID(idx)
        if inv then pcall(PutItemInBag, inv) end
        return
      end
      if idx > 0 and mouseBtn == "RightButton" then
        local inv = ContainerIDToInventoryID and ContainerIDToInventoryID(idx)
        if inv then pcall(PickupBagFromSlot, inv) end
        return
      end
      if bagState.filterBag == idx then
        bagState.filterBag = nil
      else
        bagState.filterBag = idx
      end
      refreshBagGrid()
    end)
    bb:SetScript("OnDragStart", function()
      if idx > 0 then
        local inv = ContainerIDToInventoryID and ContainerIDToInventoryID(idx)
        if inv then pcall(PickupBagFromSlot, inv) end
      end
    end)
    bb:SetScript("OnReceiveDrag", function()
      if idx > 0 and CursorHasItem and CursorHasItem() then
        local inv = ContainerIDToInventoryID and ContainerIDToInventoryID(idx)
        if inv then pcall(PutItemInBag, inv) end
      end
    end)
    f.bagBtns[idx] = bb
  end

  local keyDiv = foot:CreateTexture(nil, "ARTWORK")
  keyDiv:SetSize(2, 38)
  keyDiv:SetPoint("LEFT", foot, "LEFT", 6 + 5 * 54 + 4, 4)
  keyDiv:SetTexture("Interface\\Buttons\\WHITE8X8")
  keyDiv:SetVertexColor(0.45, 0.40, 0.34, 0.75)

  local keyBtn = UI.CreateItemSlot(foot, 46)
  keyBtn:SetPoint("LEFT", foot, "LEFT", 6 + 5 * 54 + 14, 4)
  keyBtn.icon:SetTexture("Interface\\Icons\\INV_Misc_Key_04")
  keyBtn.icon:Show()
  local klbl = keyBtn:CreateFontString(nil, "OVERLAY")
  UI.SetFont(klbl, 11, "OUTLINE")
  klbl:SetPoint("TOP", keyBtn, "BOTTOM", 0, -1)
  klbl:SetText("钥匙链")
  klbl:SetTextColor(1.0, 0.84, 0.25)
  local function putCursorInKeyRing()
    if PutKeyInKeyRing then
      pcall(PutKeyInKeyRing)
      return
    end
    local n = getKeyRingSlotCount()
    for s = 1, n do
      if not GetContainerItemInfo(KEYRING_BAG, s) then
        pcall(PickupContainerItem, KEYRING_BAG, s)
        return
      end
    end
  end
  keyBtn:SetScript("OnClick", function()
    if CursorHasItem and CursorHasItem() then
      putCursorInKeyRing()
      return
    end
    if bagState.filterBag == KEYRING_BAG then
      bagState.filterBag = nil
    else
      bagState.filterBag = KEYRING_BAG
    end
    refreshBagGrid()
  end)
  keyBtn:SetScript("OnReceiveDrag", function()
    if CursorHasItem and CursorHasItem() then
      putCursorInKeyRing()
    end
  end)
  f.keyBtn = keyBtn

  local mText = foot:CreateFontString(nil, "OVERLAY")
  UI.SetFont(mText, 16, "OUTLINE")
  mText:SetPoint("TOPRIGHT", foot, "TOPRIGHT", -10, -6)
  mText:SetTextColor(1, 1, 1)
  f.moneyText = mText

  local cText = foot:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cText, 14, "OUTLINE")
  cText:SetPoint("BOTTOMRIGHT", foot, "BOTTOMRIGHT", -10, 4)
  cText:SetTextColor(0.92, 0.88, 0.78)
  f.currencyText = cText

  f:SetScript("OnShow", function()
    hideStockContainers()
    refreshBagGrid()
  end)
  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  bagFrame = f
  return f
end

function UI.RefreshBags()
  if bagFrame and bagFrame:IsShown() then
    refreshBagGrid()
  end
end

function UI.OpenBags()
  if AnillaBankFrame and AnillaBankFrame:IsShown() then return end
  if AnillaMerchantFrame and AnillaMerchantFrame:IsShown() then return end
  ensureBagFrame():Show()
end

function UI.CloseBags()
  if bagFrame and bagFrame:IsShown() then bagFrame:Hide() end
  hideStockContainers()
end

function UI.ToggleBags()
  local f = ensureBagFrame()
  if f:IsShown() then
    f:Hide()
  else
    UI.OpenBags()
  end
end

-- 接管原版 3.3.5a 全局背包入口
_G.OpenAllBags = function() UI.OpenBags() end
_G.ToggleAllBags = function() UI.ToggleBags() end
_G.ToggleBackpack = function() UI.ToggleBags() end
_G.OpenBackpack = function() UI.OpenBags() end
_G.CloseAllBags = function() UI.CloseBags() end
_G.ToggleBag = function() UI.ToggleBags() end
_G.OpenBag = function() UI.OpenBags() end
_G.CloseBag = function() UI.CloseBags() end

--------------------------------------------------------------------------------
-- C. 个人银行双栏并排（AnillaBankFrame：左银行 + 右随身背包 + 底栏快传）
--------------------------------------------------------------------------------
local bankFrame = nil
local bankState = {
  query = "",
  bankCat = "all",
  invCat = "all",
  bankFilterBag = nil,
  invFilterBag = nil,
  selSide = nil, -- "bank" | "inv"
  selBag = nil,
  selSlot = nil,
}

local function refreshBank()
  if not bankFrame or not bankFrame:IsShown() then return end
  local bUsed, bTotal = 0, 0
  for _, b in ipairs(BANK_IDS) do
    local n = GetContainerNumSlots and GetContainerNumSlots(b) or 0
    local free = GetContainerNumFreeSlots and GetContainerNumFreeSlots(b) or 0
    bTotal = bTotal + n
    bUsed = bUsed + math.max(0, n - free)
  end
  bankFrame.titleText:SetText("个人银行 " .. bUsed .. "/" .. bTotal)

  local numBought, full = 0, true
  if GetNumBankSlots then numBought, full = GetNumBankSlots() end
  if not full and GetBankSlotCost then
    local cost = GetBankSlotCost(numBought)
    bankFrame.btnBuySlot:SetText("购买包位(" .. UI.FormatMoney(cost) .. ")")
    bankFrame.btnBuySlot:Show()
  else
    bankFrame.btnBuySlot:Hide()
  end

  local function populateGrid(scroll, pool, bagIds, filterBag, cat, side)
    local scan = filterBag ~= nil and { filterBag } or bagIds
    local entries = {}
    local isFilt = (cat ~= "all") or (bankState.query ~= "")
    for _, b in ipairs(scan) do
      local num = GetContainerNumSlots and GetContainerNumSlots(b) or 0
      for s = 1, num do
        local tex, cnt, locked, q, _, _, link = GetContainerItemInfo(b, s)
        if not isFilt or matchesFilter(b, s, link, q, cat, bankState.query) then
          entries[#entries + 1] = { bag = b, slot = s, tex = tex, cnt = cnt or 0, locked = locked, q = q, link = link }
        end
      end
    end
    local cols, cell, gap = 8, 54, 6
    local content = scroll.content
    for i, e in ipairs(entries) do
      local btn = pool[i]
      if not btn then
        btn = UI.CreateItemSlot(content, cell)
        btn:SetScript("OnClick", function(self)
          local b, s = self._bag, self._slot
          if CursorHasItem and CursorHasItem() then
            pcall(PickupContainerItem, b, s)
            return
          end
          local now = GetTime and GetTime() or 0
          local key = side .. ":" .. b .. ":" .. s
          local dbl = ANILLA_DOUBLE_TAP_ACTION and bankState._lk == key and (now - (bankState._lt or 0)) <= 0.35
          bankState._lk, bankState._lt = key, now
          bankState.selSide, bankState.selBag, bankState.selSlot = side, b, s
          refreshBank()
          if dbl and GetContainerItemInfo(b, s) then
            pcall(UseContainerItem, b, s)
          end
        end)
        btn:SetScript("OnDragStart", function(self) pcall(PickupContainerItem, self._bag, self._slot) end)
        btn:SetScript("OnReceiveDrag", function(self) pcall(PickupContainerItem, self._bag, self._slot) end)
        pool[i] = btn
      end
      local col = (i - 1) % cols
      local row = math.floor((i - 1) / cols)
      btn:ClearAllPoints()
      btn:SetPoint("TOPLEFT", content, "TOPLEFT", 6 + col * (cell + gap), -(6 + row * (cell + gap)))
      btn._bag, btn._slot = e.bag, e.slot
      if e.tex then
        btn.icon:SetTexture(e.tex); btn.icon:Show()
        local qr, qg, qb = UI.QualityColor(e.q)
        btn:SetBorderColor(e.q and e.q >= 2 and qr or 0.55, e.q and e.q >= 2 and qg or 0.52, e.q and e.q >= 2 and qb or 0.47, 1, 2)
        btn.countText:SetText(e.cnt > 1 and tostring(e.cnt) or "")
      else
        btn.icon:Hide(); btn.countText:SetText("")
        btn:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
      end
      if bankState.selSide == side and bankState.selBag == e.bag and bankState.selSlot == e.slot then
        btn.selGlow:Show(); btn:SetBorderColor(1.0, 0.84, 0.12, 1, 3)
      else
        btn.selGlow:Hide()
      end
      btn:Show()
    end
    for i = #entries + 1, #pool do pool[i]:Hide() end
    local rows = math.max(1, math.ceil(#entries / cols))
    scroll:SetContentHeight(rows * (cell + gap) + 12)
  end

  populateGrid(bankFrame.bankScroll, bankFrame.bankPool, BANK_IDS, bankState.bankFilterBag, bankState.bankCat, "bank")
  populateGrid(bankFrame.invScroll, bankFrame.invPool, BAG_IDS, bankState.invFilterBag, bankState.invCat, "inv")

  -- 更新银行包位状态（主库 + 包5..11 + 锁定标志）
  for idx = 1, 7 do
    local bb = bankFrame.bankBagBtns[idx]
    local unlocked = idx <= numBought
    if unlocked then
      local inv = BankButtonIDToInvSlotID and BankButtonIDToInvSlotID(idx, 1)
      local tex = inv and GetInventoryItemTexture("player", inv)
      if tex then bb.icon:SetTexture(tex); bb.icon:Show() else bb.icon:Hide() end
      bb.countText:SetText("")
    else
      bb.icon:Hide()
      bb.countText:SetText("锁")
    end
    if bankState.bankFilterBag == (4 + idx) then bb.selGlow:Show() else bb.selGlow:Hide() end
  end
  bankFrame.invMoney:SetText(UI.FormatMoney(GetMoney and GetMoney() or 0))

  -- 底部快速操作条
  local b, s = bankState.selBag, bankState.selSlot
  local tex, cnt, _, q, _, _, link = nil
  if b ~= nil and s ~= nil then tex, cnt, _, q, _, _, link = GetContainerItemInfo(b, s) end
  if tex and link then
    local name = GetItemInfo(link) or "物品"
    local qr, qg, qb = UI.QualityColor(q)
    bankFrame.qIcon:SetTexture(tex); bankFrame.qIcon:Show()
    bankFrame.qName:SetText(name .. ((cnt or 1) > 1 and (" ×" .. cnt) or ""))
    bankFrame.qName:SetTextColor(qr, qg, qb)
    bankFrame.qSub:SetText(bankState.selSide == "bank" and "银行物品 · 点按钮或双击取出" or "随身背包 · 点按钮或双击存入")
    bankFrame.btnTransfer:SetText(bankState.selSide == "bank" and "← 取出到背包" or "存入银行 →")
    bankFrame.btnTransfer:Enable()
    bankFrame.btnInspect:Enable()
    if (cnt or 1) > 1 then bankFrame.btnSplit:Enable() else bankFrame.btnSplit:Disable() end
  else
    bankFrame.qIcon:Hide()
    bankFrame.qName:SetText("未选中物品")
    bankFrame.qName:SetTextColor(0.82, 0.78, 0.68)
    bankFrame.qSub:SetText("轻点任意物品查看操作 · 双击可一键双向存取")
    bankFrame.btnTransfer:SetText("双向存取")
    bankFrame.btnTransfer:Disable()
    bankFrame.btnInspect:Disable()
    bankFrame.btnSplit:Disable()
  end
end

local function ensureBankFrame()
  if bankFrame then return bankFrame end
  local W, H = UI.SafeSize(1240, 686)
  local f = CreateFrame("Frame", "AnillaBankFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 2)
  UI.ApplyWindowStyle(f, {
    title = "个人银行",
    portraitTex = "Interface\\Icons\\INV_Box_02",
    onClose = function(self)
      self:Hide()
      if CloseBankFrame then pcall(CloseBankFrame) end
    end,
  })

  local search = CreateFrame("EditBox", "AnillaBankSearchBox", f.header)
  search:SetSize(210, 34)
  search:SetPoint("LEFT", f.header, "LEFT", 240, 0)
  search:SetAutoFocus(false)
  search:SetBackdrop(UI.BACKDROP_INSET)
  search:SetBackdropColor(0.05, 0.045, 0.04, 0.95)
  search:SetTextInsets(10, 10, 0, 0)
  UI.SetFont(search, 14, "")
  search:SetScript("OnTextChanged", function(self)
    bankState.query = self:GetText() or ""
    refreshBank()
  end)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  local btnDepMat = UI.CreateButton(f.header, "一键存材料", 112, 36, function()
    local moved = 0
    for _, b in ipairs(BAG_IDS) do
      local n = GetContainerNumSlots(b) or 0
      for s = 1, n do
        local _, _, locked, q, _, _, link = GetContainerItemInfo(b, s)
        if link and not locked and classifyItem(b, s, link, q) == "trade" then
          pcall(UseContainerItem, b, s)
          moved = moved + 1
        end
      end
    end
    UI.Toast(moved > 0 and ("已尝试存入 " .. moved .. " 组商业材料") or "背包中无可存入的商业材料", 0.4, 1.0, 0.4)
  end, { fontSize = 14 })
  btnDepMat:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  local btnBuy = UI.CreateButton(f.header, "购买包位", 136, 36, function()
    if StaticPopup_Show then StaticPopup_Show("CONFIRM_BUY_BANK_SLOT") elseif PurchaseSlot then pcall(PurchaseSlot) end
  end, { fontSize = 13 })
  btnBuy:SetPoint("RIGHT", btnDepMat, "LEFT", -8, 0)
  f.btnBuySlot = btnBuy

  local btnSortBank = UI.CreateButton(f.header, "整理银行", 98, 36, function()
    UI.StartBagSort(BANK_IDS)
  end, { fontSize = 14 })
  btnSortBank:SetPoint("RIGHT", btnBuy, "LEFT", -8, 0)

  local halfW = math.floor((W - 34) / 2)
  local leftPane = UI.CreateInsetBox(f, false)
  leftPane:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  leftPane:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 82)
  leftPane:SetWidth(halfW)

  local rightPane = UI.CreateInsetBox(f, false)
  rightPane:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -68)
  rightPane:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 82)
  rightPane:SetWidth(halfW)

  local bHdr = leftPane:CreateFontString(nil, "OVERLAY")
  UI.SetFont(bHdr, 16, "OUTLINE"); bHdr:SetTextColor(1, 0.82, 0)
  bHdr:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 12, -10); bHdr:SetText("银行物品")

  local iHdr = rightPane:CreateFontString(nil, "OVERLAY")
  UI.SetFont(iHdr, 16, "OUTLINE"); iHdr:SetTextColor(1, 0.82, 0)
  iHdr:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 12, -10); iHdr:SetText("随身背包")

  f.bankScroll = UI.CreateScrollBox(leftPane, halfW - 14, H - 246)
  f.bankScroll:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 7, -36)
  f.bankScroll:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", -7, 62)
  f.bankPool = {}

  f.invScroll = UI.CreateScrollBox(rightPane, halfW - 14, H - 246)
  f.invScroll:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 7, -36)
  f.invScroll:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -7, 62)
  f.invPool = {}

  -- 银行底包位（主库 + 包5..11）
  local mainB = UI.CreateItemSlot(leftPane, 44)
  mainB:SetPoint("BOTTOMLEFT", leftPane, "BOTTOMLEFT", 10, 10)
  mainB.icon:SetTexture("Interface\\Icons\\INV_Box_02"); mainB.icon:Show()
  mainB:SetScript("OnClick", function()
    bankState.bankFilterBag = (bankState.bankFilterBag == -1) and nil or -1
    refreshBank()
  end)
  f.bankBagBtns = {}
  for idx = 1, 7 do
    local bb = UI.CreateItemSlot(leftPane, 44)
    bb:SetPoint("LEFT", mainB, "RIGHT", 6 + (idx - 1) * 50, 0)
    bb:SetScript("OnClick", function()
      local numBought = GetNumBankSlots and GetNumBankSlots() or 0
      if idx > numBought then
        if StaticPopup_Show then StaticPopup_Show("CONFIRM_BUY_BANK_SLOT") elseif PurchaseSlot then pcall(PurchaseSlot) end
        return
      end
      if CursorHasItem and CursorHasItem() then
        local inv = BankButtonIDToInvSlotID and BankButtonIDToInvSlotID(idx, 1)
        if inv then pcall(PutItemInBag, inv) end
        return
      end
      local bid = 4 + idx
      bankState.bankFilterBag = (bankState.bankFilterBag == bid) and nil or bid
      refreshBank()
    end)
    f.bankBagBtns[idx] = bb
  end

  f.invMoney = rightPane:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.invMoney, 15, "OUTLINE")
  f.invMoney:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -12, 22)

  -- 底部通栏快速操作条
  local qBar = UI.CreateInsetBox(f, false)
  qBar:SetHeight(64)
  qBar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
  qBar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)

  f.qIcon = qBar:CreateTexture(nil, "ARTWORK")
  f.qIcon:SetSize(46, 46); f.qIcon:SetPoint("LEFT", qBar, "LEFT", 10, 0)
  f.qIcon:SetTexCoord(0.07, 0.93, 0.07, 0.93); f.qIcon:Hide()
  f.qName = qBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.qName, 16, "OUTLINE"); f.qName:SetPoint("TOPLEFT", f.qIcon, "TOPRIGHT", 10, -4)
  f.qSub = qBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.qSub, 13, ""); f.qSub:SetPoint("BOTTOMLEFT", f.qIcon, "BOTTOMRIGHT", 10, 4)
  f.qSub:SetTextColor(0.75, 0.72, 0.65)

  f.btnInspect = UI.CreateButton(qBar, "查看属性", 112, 42, function()
    if bankState.selBag ~= nil and bankState.selSlot ~= nil then
      if UI.IsCompareShown() then
        UI.HideCompare()
      else
        local link = GetContainerItemLink and GetContainerItemLink(bankState.selBag, bankState.selSlot) or nil
        UI.ShowCompare(qBar, function(tt) tt:SetBagItem(bankState.selBag, bankState.selSlot) end, "LEFT", link)
      end
    end
  end, { fontSize = 14 })
  f.btnInspect:SetPoint("RIGHT", qBar, "RIGHT", -12, 0)

  f.btnSplit = UI.CreateButton(qBar, "拆分", 92, 42, function()
    local b, s = bankState.selBag, bankState.selSlot
    if b == nil or s == nil then return end
    local _, cnt, _, _, _, _, link = GetContainerItemInfo(b, s)
    if (cnt or 1) <= 1 then return end
    local targetBags = (bankState.selSide == "bank") and BANK_IDS or BAG_IDS
    UI.OpenSplit(cnt - 1, "拆分物品", "确定拆分", function(qty)
      local dstBag, dstSlot = findNearestFreeSlot(b, s, link, targetBags)
      if not dstBag or not dstSlot then
        UI.Toast("没有空位，无法拆分", 1.0, 0.35, 0.25)
        return
      end
      if ClearCursor then ClearCursor() end
      pcall(SplitContainerItem, b, s, qty)
      pcall(PickupContainerItem, dstBag, dstSlot)
      UI.Toast("已拆分 " .. qty .. " 个并放入附近空位", 0.35, 1.0, 0.4)
    end)
  end, { fontSize = 14 })
  f.btnSplit:SetPoint("RIGHT", f.btnInspect, "LEFT", -8, 0)

  f.btnTransfer = UI.CreateButton(qBar, "存入银行 →", 156, 42, function()
    if bankState.selBag ~= nil and bankState.selSlot ~= nil then
      pcall(UseContainerItem, bankState.selBag, bankState.selSlot)
    end
  end, { fontSize = 15 })
  f.btnTransfer:SetPoint("RIGHT", f.btnSplit, "LEFT", -8, 0)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseBankFrame then pcall(CloseBankFrame) end
    end,
  })
  bankFrame = f
  return f
end

--------------------------------------------------------------------------------
-- D. 公会银行三栏（AnillaGuildBankFrame）
--------------------------------------------------------------------------------
local gbFrame = nil
local gbState = { selSide = nil, selTab = 1, selSlot = nil, selBag = nil }

local function refreshGuildBank()
  if not gbFrame or not gbFrame:IsShown() then return end
  local curTab = GetCurrentGuildBankTab and GetCurrentGuildBankTab() or 1
  local numTabs = GetNumGuildBankTabs and GetNumGuildBankTabs() or 0
  for i = 1, 6 do
    local tb = gbFrame.tabBtns[i]
    if i <= numTabs then
      local name, icon, isViewable, _, _, rem = GetGuildBankTabInfo(i)
      tb.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
      tb.icon:Show()
      tb.countText:SetText(rem and (rem < 0 and "∞" or tostring(rem)) or "")
      tb._viewable = isViewable
      if i == curTab then tb.selGlow:Show() else tb.selGlow:Hide() end
      tb:Show()
    else
      tb:Hide()
    end
  end

  local tName, _, isViewable, canDeposit, _, remaining = GetGuildBankTabInfo(curTab)
  gbFrame.titleText:SetText("公会银行 · " .. (tName or ("标签 " .. curTab)))
  gbFrame.moneyText:SetText("公会资金: " .. UI.FormatMoney(GetGuildBankMoney and GetGuildBankMoney() or 0))

  -- 中间 98 格公会库（7 列 × 14 行滑屏）
  local cols, cell, gap = 7, 52, 5
  local content = gbFrame.gbScroll.content
  for slot = 1, 98 do
    local btn = gbFrame.gbPool[slot]
    if not btn then
      btn = UI.CreateItemSlot(content, cell)
      btn:SetScript("OnClick", function(self)
        local t = GetCurrentGuildBankTab and GetCurrentGuildBankTab() or 1
        if CursorHasItem and CursorHasItem() then
          pcall(PickupGuildBankItem, t, self._slot)
          return
        end
        local now = GetTime and GetTime() or 0
        local dbl = ANILLA_DOUBLE_TAP_ACTION and gbState._lk == self._slot and (now - (gbState._lt or 0)) <= 0.35
        gbState._lk, gbState._lt = self._slot, now
        gbState.selSide, gbState.selTab, gbState.selSlot = "gb", t, self._slot
        refreshGuildBank()
        if dbl and AutoStoreGuildBankItem then
          pcall(AutoStoreGuildBankItem, t, self._slot)
        end
      end)
      gbFrame.gbPool[slot] = btn
    end
    local col = (slot - 1) % cols
    local row = math.floor((slot - 1) / cols)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", content, "TOPLEFT", 6 + col * (cell + gap), -(6 + row * (cell + gap)))
    btn._slot = slot
    local tex, cnt, locked = GetGuildBankItemInfo(curTab, slot)
    if isViewable and tex then
      btn.icon:SetTexture(tex); btn.icon:Show()
      btn.countText:SetText((cnt or 0) > 1 and tostring(cnt) or "")
      local link = GetGuildBankItemLink(curTab, slot)
      local q = link and select(3, GetItemInfo(link)) or 1
      local qr, qg, qb = UI.QualityColor(q)
      btn:SetBorderColor(q >= 2 and qr or 0.55, q >= 2 and qg or 0.52, q >= 2 and qb or 0.47, 1, 2)
    else
      btn.icon:Hide(); btn.countText:SetText("")
      btn:SetBorderColor(0.32, 0.29, 0.26, 0.85, 2)
    end
    if gbState.selSide == "gb" and gbState.selSlot == slot then
      btn.selGlow:Show()
    else
      btn.selGlow:Hide()
    end
    btn:Show()
  end
  gbFrame.gbScroll:SetContentHeight(14 * (cell + gap) + 12)

  -- 右侧 6 列迷你随身背包
  local invEntries = {}
  for _, b in ipairs(BAG_IDS) do
    local n = GetContainerNumSlots(b) or 0
    for s = 1, n do
      local tex, cnt, _, q, _, _, link = GetContainerItemInfo(b, s)
      if tex then invEntries[#invEntries + 1] = { b = b, s = s, tex = tex, cnt = cnt or 0, q = q, link = link } end
    end
  end
  local ic = gbFrame.invScroll.content
  for i, e in ipairs(invEntries) do
    local btn = gbFrame.invPool[i]
    if not btn then
      btn = UI.CreateItemSlot(ic, 50)
      btn:SetScript("OnClick", function(self)
        gbState.selSide, gbState.selBag, gbState.selSlot = "inv", self._bag, self._slot
        refreshGuildBank()
      end)
      gbFrame.invPool[i] = btn
    end
    local col = (i - 1) % 6
    local row = math.floor((i - 1) / 6)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", ic, "TOPLEFT", 6 + col * 55, -(6 + row * 55))
    btn._bag, btn._slot = e.b, e.s
    btn.icon:SetTexture(e.tex); btn.icon:Show()
    btn.countText:SetText(e.cnt > 1 and tostring(e.cnt) or "")
    local qr, qg, qb = UI.QualityColor(e.q)
    btn:SetBorderColor(e.q and e.q >= 2 and qr or 0.55, e.q and e.q >= 2 and qg or 0.52, e.q and e.q >= 2 and qb or 0.47, 1, 2)
    if gbState.selSide == "inv" and gbState.selBag == e.b and gbState.selSlot == e.s then btn.selGlow:Show() else btn.selGlow:Hide() end
    btn:Show()
  end
  for i = #invEntries + 1, #gbFrame.invPool do gbFrame.invPool[i]:Hide() end
  gbFrame.invScroll:SetContentHeight(math.max(1, math.ceil(#invEntries / 6)) * 55 + 12)

  -- 操作按钮状态
  if gbState.selSide == "gb" and gbState.selSlot then
    gbFrame.btnAction:SetText("← 取出到背包")
    if isViewable and (not remaining or remaining ~= 0) then gbFrame.btnAction:Enable() else gbFrame.btnAction:Disable() end
  elseif gbState.selSide == "inv" and gbState.selBag ~= nil then
    gbFrame.btnAction:SetText("存入当前标签 →")
    if canDeposit then gbFrame.btnAction:Enable() else gbFrame.btnAction:Disable() end
  else
    gbFrame.btnAction:SetText("请选物品")
    gbFrame.btnAction:Disable()
  end
end

local function ensureGuildBankFrame()
  if gbFrame then return gbFrame end
  local W, H = UI.SafeSize(1240, 686)
  local f = CreateFrame("Frame", "AnillaGuildBankFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 2)
  UI.ApplyWindowStyle(f, {
    title = "公会银行",
    portraitTex = "Interface\\Icons\\INV_Misc_Coin_02",
    onClose = function(self)
      self:Hide()
      if CloseGuildBankFrame then pcall(CloseGuildBankFrame) end
    end,
  })

  f.moneyText = f.header:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.moneyText, 15, "OUTLINE")
  f.moneyText:SetPoint("RIGHT", f.closeBtn, "LEFT", -210, 0)

  local btnDep = UI.CreateButton(f.header, "存款", 86, 36, function()
    if StaticPopup_Show then StaticPopup_Show("GUILDBANK_DEPOSIT") end
  end, { fontSize = 14 })
  btnDep:SetPoint("RIGHT", f.closeBtn, "LEFT", -104, 0)

  local btnWdr = UI.CreateButton(f.header, "取款", 86, 36, function()
    if StaticPopup_Show then StaticPopup_Show("GUILDBANK_WITHDRAW") end
  end, { fontSize = 14 })
  btnWdr:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  -- 左页签竖列
  f.tabBtns = {}
  for i = 1, 6 do
    local tb = UI.CreateItemSlot(f, 56)
    tb:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -(72 + (i - 1) * 66))
    tb:SetScript("OnClick", function()
      if SetCurrentGuildBankTab then SetCurrentGuildBankTab(i) end
      if QueryGuildBankTab then QueryGuildBankTab(i) end
      gbState.selSide, gbState.selSlot = nil, nil
      refreshGuildBank()
    end)
    f.tabBtns[i] = tb
  end

  local midBox = UI.CreateInsetBox(f, false)
  midBox:SetPoint("TOPLEFT", f, "TOPLEFT", 82, -68)
  midBox:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 82, 14)
  midBox:SetWidth(428)
  f.gbScroll = UI.CreateScrollBox(midBox, 416, H - 96)
  f.gbScroll:SetPoint("TOPLEFT", midBox, "TOPLEFT", 6, -6)
  f.gbScroll:SetPoint("BOTTOMRIGHT", midBox, "BOTTOMRIGHT", -6, 6)
  f.gbPool = {}

  local rightBox = UI.CreateInsetBox(f, false)
  rightBox:SetPoint("TOPLEFT", midBox, "TOPRIGHT", 10, 0)
  rightBox:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  local gbRightW = math.max(320, W - 82 - 428 - 22)
  f.invScroll = UI.CreateScrollBox(rightBox, gbRightW - 12, H - 180)
  f.invScroll:SetPoint("TOPLEFT", rightBox, "TOPLEFT", 6, -8)
  f.invScroll:SetPoint("BOTTOMRIGHT", rightBox, "BOTTOMRIGHT", -6, 78)
  f.invPool = {}

  f.btnAction = UI.CreateButton(rightBox, "存取物品", 220, 44, function()
    local tab = GetCurrentGuildBankTab and GetCurrentGuildBankTab() or 1
    if gbState.selSide == "gb" and gbState.selSlot and AutoStoreGuildBankItem then
      pcall(AutoStoreGuildBankItem, tab, gbState.selSlot)
    elseif gbState.selSide == "inv" and gbState.selBag ~= nil and gbState.selSlot then
      pcall(UseContainerItem, gbState.selBag, gbState.selSlot)
    end
  end, { fontSize = 15 })
  f.btnAction:SetPoint("BOTTOMLEFT", rightBox, "BOTTOMLEFT", 12, 16)

  local btnInfo = UI.CreateButton(rightBox, "查看属性", 116, 44, function()
    local tab = GetCurrentGuildBankTab and GetCurrentGuildBankTab() or 1
    if gbState.selSide == "gb" and gbState.selSlot then
      UI.ShowCompare(rightBox, function(tt) tt:SetGuildBankItem(tab, gbState.selSlot) end, "LEFT")
    elseif gbState.selSide == "inv" and gbState.selBag ~= nil then
      UI.ShowCompare(rightBox, function(tt) tt:SetBagItem(gbState.selBag, gbState.selSlot) end, "LEFT")
    end
  end, { fontSize = 14 })
  btnInfo:SetPoint("LEFT", f.btnAction, "RIGHT", 10, 0)

  f:Hide()
  UI.RegisterModal(f, {
    exclusive = true,
    combatClose = true,
    onClose = function(self)
      self:Hide()
      if CloseGuildBankFrame then pcall(CloseGuildBankFrame) end
    end,
  })
  gbFrame = f
  return f
end

--------------------------------------------------------------------------------
-- E. 单帧脏合并事件驱动（面板关闭时零刷新开销）
--------------------------------------------------------------------------------
local evt = CreateFrame("Frame")
evt:RegisterEvent("BAG_UPDATE")
evt:RegisterEvent("BAG_UPDATE_COOLDOWN")
evt:RegisterEvent("ITEM_LOCK_CHANGED")
evt:RegisterEvent("PLAYER_MONEY")
evt:RegisterEvent("CURRENCY_DISPLAY_UPDATE")
evt:RegisterEvent("BANKFRAME_OPENED")
evt:RegisterEvent("BANKFRAME_CLOSED")
evt:RegisterEvent("PLAYERBANKSLOTS_CHANGED")
evt:RegisterEvent("PLAYERBANKBAGSLOTS_CHANGED")
evt:RegisterEvent("GUILDBANKFRAME_OPENED")
evt:RegisterEvent("GUILDBANKFRAME_CLOSED")
evt:RegisterEvent("GUILDBANKBAGSLOTS_CHANGED")
evt:RegisterEvent("GUILDBANK_UPDATE_TABS")
evt:RegisterEvent("GUILDBANK_UPDATE_MONEY")
evt:RegisterEvent("MERCHANT_SHOW")
evt:RegisterEvent("MERCHANT_CLOSED")

local dirtyDriver = CreateFrame("Frame")
dirtyDriver:Hide()
dirtyDriver:SetScript("OnUpdate", function(self)
  self:Hide()
  if bagFrame and bagFrame:IsShown() then refreshBagGrid() end
  if bankFrame and bankFrame:IsShown() then refreshBank() end
  if gbFrame and gbFrame:IsShown() then refreshGuildBank() end
end)

evt:SetScript("OnEvent", function(_, event)
  if event == "BANKFRAME_OPENED" then
    if BankFrame then BankFrame:SetAlpha(0); BankFrame:ClearAllPoints(); BankFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000) end
    hideStockContainers()
    if bagFrame and bagFrame:IsShown() then bagFrame:Hide() end
    ensureBankFrame():Show()
    refreshBank()
    return
  elseif event == "BANKFRAME_CLOSED" then
    if bankFrame then bankFrame:Hide() end
    return
  elseif event == "GUILDBANKFRAME_OPENED" then
    if GuildBankFrame then GuildBankFrame:SetAlpha(0); GuildBankFrame:ClearAllPoints(); GuildBankFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2000, 2000) end
    ensureGuildBankFrame():Show()
    refreshGuildBank()
    return
  elseif event == "GUILDBANKFRAME_CLOSED" then
    if gbFrame then gbFrame:Hide() end
    return
  end
  if (bagFrame and bagFrame:IsShown())
    or (bankFrame and bankFrame:IsShown())
    or (gbFrame and gbFrame:IsShown())
  then
    dirtyDriver:Show()
  end
end)
