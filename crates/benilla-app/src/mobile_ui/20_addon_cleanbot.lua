-- DRWOW Android 第三方插件专项手游化 · 20 CleanBot 机器人指挥动作条
-- 设计定案（见 docs/android/mobile-ui/18-ADDON-CLEANBOT-BAR.md）：
--   1. 默认停靠「聊天框右上」（动态锚定底中 ChatBar 右上沿，下距聊天框 6px、上距施法条 8px，0 遮挡 12 格技能弧）
--   2. 常驻 5 核高频战斗槽：集火 / 开怪 / 召唤 / 动态走位 / 被动 + 战备快捷卡 + 折叠把手
--   3. 单人无队时自动折叠为半透明 46×46 战术状态球，进队自动展开；打开大面板/HUD 编辑态自动退让隐藏
--   4. 三轨零修饰键手势：短按直出主指令 / 按住向上划选松手即发 / 静止长按弹出固定点选
--   5. 零侵入 CleanBot 原插件文件，100% 复用 CleanBotNS 指令通道、状态缓存、阵型图标、招募与一键成团

if ANILLA_ADDON_CLEANBOT_BOOTED then return end
ANILLA_ADDON_CLEANBOT_BOOTED = true

local UI = _G.AnillaUI
local Core = _G.AnillaAddons
if not UI or not Core then return end

local M = {}
_G.AnillaCleanBot = M

--------------------------------------------------------------------------------
-- 1. 常量与目录定义（收敛 local 数量，严格符合 Lua 5.1 规范）
--------------------------------------------------------------------------------
local ATK_BASE = "Interface\\AddOns\\CleanBot\\icons\\attack"
local FORM_BASE = "Interface\\AddOns\\CleanBot\\icons\\formation_"

local DEFAULT_SLOTS = { "attack", "pull", "summon", "movement", "passive" }

local DOCK_ORDER = { "chat", "right", "left", "top" }
local DOCK_LABEL = {
  chat = "聊天框右上",
  right = "右中技能弧上",
  left = "左中摇杆上方",
  top = "顶中悬浮条",
  custom = "自由拖动位置",
}

local FORMATIONS_META = {
  { token = "chaos",  name = "散开", hasIcon = true,  desc = "围绕队长松散分布" },
  { token = "near",   name = "紧跟", hasIcon = true,  desc = "队长身后短距跟随" },
  { token = "queue",  name = "纵队", hasIcon = true,  desc = "队长身后排成一列" },
  { token = "circle", name = "环绕", hasIcon = true,  desc = "环绕当前目标分散" },
  { token = "line",   name = "横排", hasIcon = true,  desc = "队长两侧水平横排" },
  { token = "shield", name = "盾墙", hasIcon = true,  desc = "坦克前排 奶/输出后排" },
  { token = "arrow",  name = "楔形", hasIcon = true,  desc = "队长身后 V 形阵" },
  { token = "melee",  name = "近战", hasIcon = true,  desc = "紧贴队长近战圈" },
  { token = "far",    name = "远距", hasIcon = false, desc = "与队长保持远距离" },
}

local CLASS_LIST = {
  { id = "WARRIOR",     name = "战士",   r = 0.78, g = 0.61, b = 0.43 },
  { id = "PALADIN",     name = "圣骑",   r = 0.96, g = 0.55, b = 0.73 },
  { id = "HUNTER",      name = "猎人",   r = 0.67, g = 0.83, b = 0.45 },
  { id = "ROGUE",       name = "盗贼",   r = 1.00, g = 0.96, b = 0.41 },
  { id = "PRIEST",      name = "牧师",   r = 1.00, g = 1.00, b = 1.00 },
  { id = "DEATHKNIGHT", name = "死骑",   r = 0.77, g = 0.12, b = 0.23 },
  { id = "SHAMAN",      name = "萨满",   r = 0.00, g = 0.44, b = 0.87 },
  { id = "MAGE",        name = "法师",   r = 0.41, g = 0.80, b = 0.94 },
  { id = "WARLOCK",     name = "术士",   r = 0.58, g = 0.51, b = 0.79 },
  { id = "DRUID",       name = "德鲁伊", r = 1.00, g = 0.49, b = 0.04 },
}

local ROLE_LABELS = { ANY = "随机职责", TANK = "坦克", HEAL = "治疗", DPS = "输出" }
local GENDER_LIST = {
  { id = nil,      label = "随机性别" },
  { id = "MALE",   label = "男性" },
  { id = "FEMALE", label = "女性" },
}

local SLOT_CATALOG = {
  attack = {
    id = "attack", label = "集火", icon = ATK_BASE,
    fallbackIcon = "Interface\\Icons\\Ability_DualWield",
    subs = {
      { id = "all",    label = "全体", icon = ATK_BASE,              desc = "全体集火当前目标" },
      { id = "tank",   label = "坦克", icon = ATK_BASE .. "_tank",   desc = "坦克攻击当前目标" },
      { id = "healer", label = "治疗", icon = ATK_BASE .. "_healer", desc = "治疗参与攻击目标" },
      { id = "dps",    label = "输出", icon = ATK_BASE .. "_dps",    desc = "全部输出转火目标" },
      { id = "melee",  label = "近战", icon = ATK_BASE .. "_melee",  desc = "近战集火当前目标" },
      { id = "ranged", label = "远程", icon = ATK_BASE .. "_ranged", desc = "远程转火当前目标" },
    },
  },
  pull = {
    id = "pull", label = "开怪", icon = "Interface\\Icons\\Ability_Hunter_Misdirection",
    subs = {
      { id = "pull",   label = "坦克开怪", icon = "Interface\\Icons\\Ability_Hunter_Misdirection", desc = "坦克开怪拉取目标" },
      { id = "attack", label = "全体集火", icon = ATK_BASE,                                       desc = "全体立即集火目标" },
    },
  },
  summon = {
    id = "summon", label = "召唤", icon = "Interface\\Icons\\Spell_Arcane_TeleportStormwind",
    subs = {
      { id = "summon", label = "召唤集合", icon = "Interface\\Icons\\Spell_Arcane_TeleportStormwind", desc = "召唤全队机器人到身边" },
      { id = "drink",  label = "全队吃喝", icon = "Interface\\Icons\\INV_Drink_07",                   desc = "全队进食/饮水回蓝" },
    },
  },
  movement = {
    id = "movement", label = "跟随", icon = "Interface\\Icons\\Ability_Hunter_BeastSoothe",
    subs = {
      { id = "follow",  label = "跟随", icon = "Interface\\Icons\\Ability_Hunter_BeastSoothe", desc = "全队跟随队长移动" },
      { id = "stay",    label = "停留", icon = "Interface\\Icons\\Spell_Nature_TimeStop",      desc = "全队原地停留待命" },
      { id = "runaway", label = "逃跑", icon = "Interface\\Icons\\Ability_Rogue_Sprint",       desc = "远离敌人(脱战自动恢复)" },
    },
  },
  passive = {
    id = "passive", label = "被动", icon = "Interface\\Icons\\Spell_Nature_Sleep",
    subs = {
      { id = "toggle",   label = "切换被动", icon = "Interface\\Icons\\Spell_Nature_Sleep",    desc = "一键切换全队被动停手" },
      { id = "fullstop", label = "停手原地", icon = "Interface\\Icons\\Spell_Nature_TimeStop", desc = "全队被动停火并原地停留" },
    },
  },
  drink = {
    id = "drink", label = "吃喝", icon = "Interface\\Icons\\INV_Drink_07",
    subs = {
      { id = "drink",  label = "全队吃喝", icon = "Interface\\Icons\\INV_Drink_07",                   desc = "全队进食/饮水回蓝" },
      { id = "summon", label = "召唤集合", icon = "Interface\\Icons\\Spell_Arcane_TeleportStormwind", desc = "召唤全队机器人到身边" },
    },
  },
  release = {
    id = "release", label = "复活", icon = "Interface\\Icons\\Spell_Holy_Resurrection",
    subs = {
      { id = "release", label = "释放灵魂", icon = "Interface\\Icons\\Spell_Holy_GuardianSpirit", desc = "阵亡机器人释放灵魂" },
      { id = "revive",  label = "尸体复活", icon = "Interface\\Icons\\Spell_Holy_Resurrection",   desc = "从尸体处复活机器人" },
    },
  },
}

local SLOT_CANDIDATE_ORDER = { "attack", "pull", "summon", "movement", "passive", "drink", "release" }

--------------------------------------------------------------------------------
-- 2. 运行时状态表与控件句柄
--------------------------------------------------------------------------------
local S = {
  booted = false,
  hookedCleanBot = false,
  hookedStockBar = false,
  slots = { "attack", "pull", "summon", "movement", "passive" },
  lastFormation = "chaos",
  deadReleased = false,
  anyDead = false,
  lowMana = false,
  groupCount = 0,
  wasGrouped = nil,
  modalYield = false,
  dragMode = false,
  readinessOpen = false,
  -- 聊天框实时逻辑矩形（由 11_chat.lua 的 PositionHudChatTicker 动态同步）
  chatRect = { left = 524, right = 968, bottom = 15, top = 136, w = 444, h = 121 },
  -- 划选状态机
  slide = nil,
  slidePinned = false,
  suppressNextClick = false,
  -- 弹窗临时选择态
  recruitCls = "PALADIN",
  recruitRole = "ANY",
  recruitGender = nil,
  qfSize = 5,
  qfRole = "DPS",
  cfgSlotIdx = 1,
}

local W = {} -- 全部 UI Frame 引用

--------------------------------------------------------------------------------
-- 3. 工具函数（无描边清晰字体、安全图标、坐标转换、CleanBot API 封装）
--------------------------------------------------------------------------------
local H = {}

function H.ApplyCrispFont(fs, size)
  UI.SetFont(fs, size or 14, "")
  if fs.SetShadowOffset then fs:SetShadowOffset(1, -1) end
  if fs.SetShadowColor then fs:SetShadowColor(0, 0, 0, 0.96) end
end

function H.GetNS()
  return _G.CleanBotNS
end

function H.HasCleanBot()
  local ns = H.GetNS()
  return type(ns) == "table" and type(ns.CB_SendGroupCommand) == "function"
end

function H.GetUiCursor()
  if not GetCursorPosition or not UIParent then return 0, 0 end
  local cx, cy = GetCursorPosition()
  local sc = (UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
  if not sc or sc <= 0 then sc = 1 end
  return (cx or 0) / sc, (cy or 0) / sc
end

function H.GetUiSize()
  local w = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
  local h = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
  if w < 320 then w = 1365 end
  if h < 240 then h = 768 end
  return w, h
end

function H.ParseSlotsPref(str)
  local out = {}
  local seen = {}
  if type(str) == "string" then
    for tok in string.gmatch(str, "[^,%s]+") do
      if SLOT_CATALOG[tok] and not seen[tok] and #out < 5 then
        seen[tok] = true
        out[#out + 1] = tok
      end
    end
  end
  for _, defId in ipairs(DEFAULT_SLOTS) do
    if #out >= 5 then break end
    if not seen[defId] then
      seen[defId] = true
      out[#out + 1] = defId
    end
  end
  return out
end

function H.SaveSlotsPref()
  Core.Prefs.cbSlots = table.concat(S.slots, ",")
  Core.MarkPrefsDirty()
end

function H.ScanGroupStatus()
  local raidN = (GetNumRaidMembers and GetNumRaidMembers()) or 0
  local partyN = (GetNumPartyMembers and GetNumPartyMembers()) or 0
  local count = 0
  local anyDead = false
  local lowMana = false
  if raidN > 0 then
    count = math.max(0, raidN - 1)
    for i = 1, raidN do
      local u = "raid" .. i
      if UnitExists and UnitExists(u) and not (UnitIsUnit and UnitIsUnit(u, "player")) then
        if UnitIsDeadOrGhost and UnitIsDeadOrGhost(u) then
          anyDead = true
        elseif UnitPowerType and UnitPowerType(u) == 0 and UnitMana and UnitManaMax then
          local mx = UnitManaMax(u) or 0
          if mx > 0 and (UnitMana(u) or 0) / mx < 0.50 then lowMana = true end
        end
      end
    end
  elseif partyN > 0 then
    count = partyN
    for i = 1, partyN do
      local u = "party" .. i
      if UnitExists and UnitExists(u) then
        if UnitIsDeadOrGhost and UnitIsDeadOrGhost(u) then
          anyDead = true
        elseif UnitPowerType and UnitPowerType(u) == 0 and UnitMana and UnitManaMax then
          local mx = UnitManaMax(u) or 0
          if mx > 0 and (UnitMana(u) or 0) / mx < 0.50 then lowMana = true end
        end
      end
    end
  end
  S.groupCount = count
  S.anyDead = anyDead
  S.lowMana = lowMana
  if not anyDead then S.deadReleased = false end
end

function H.IsInGroup()
  return S.groupCount > 0
end

function H.IsPassiveActive()
  local ns = H.GetNS()
  if ns and type(ns.CB_GetGroupPassive) == "function" then
    local ok, val = pcall(ns.CB_GetGroupPassive)
    if ok then return val and true or false end
  end
  return false
end

function H.GetActiveMovement()
  local ns = H.GetNS()
  if not ns or type(ns.CB_GroupMovementActive) ~= "function" then return "follow" end
  local section = (UnitAffectingCombat and UnitAffectingCombat("player")) and "combat" or "nonCombat"
  local okR, isRun = pcall(ns.CB_GroupMovementActive, section, "mRunaway")
  if okR and isRun then return "runaway" end
  local okS, isStay = pcall(ns.CB_GroupMovementActive, section, "mStay")
  if okS and isStay then return "stay" end
  local okF, isFol = pcall(ns.CB_GroupMovementActive, section, "mFollow")
  if okF and isFol then return "follow" end
  return "follow"
end

function H.SendGroupCmd(cmd, toastText)
  local ns = H.GetNS()
  if not ns or type(ns.CB_SendGroupCommand) ~= "function" then
    UI.Toast("未检测到 CleanBot 插件", 1.0, 0.4, 0.3)
    return false
  end
  if not H.IsInGroup() then
    UI.Toast("当前未组队 · 点「战备」可随机招人或一键成团", 1.0, 0.82, 0.25)
    return false
  end
  pcall(ns.CB_SendGroupCommand, cmd)
  if toastText and toastText ~= "" then
    UI.Toast(toastText, 1.0, 0.85, 0.20)
  end
  return true
end

function H.ExecAttack(qual)
  if not H.IsInGroup() then
    UI.Toast("当前未组队 · 点「战备」招募机器人", 1.0, 0.82, 0.25)
    return
  end
  if UnitExists and not UnitExists("target") then
    UI.Toast("请先选中一个攻击目标", 1.0, 0.72, 0.30)
    return
  end
  local map = {
    all    = { nil,       "已令全体机器人集火目标" },
    tank   = { "@tank",   "已令坦克攻击当前目标" },
    healer = { "@heal",   "已令治疗参与攻击目标" },
    dps    = { "@dps",    "已令全部输出转火目标" },
    melee  = { "@melee",  "已令近战集火目标" },
    ranged = { "@ranged", "已令远程转火目标" },
  }
  local entry = map[qual or "all"] or map.all
  local cmd = (entry[1] and (entry[1] .. " ") or "") .. "do attack my target"
  H.SendGroupCmd(cmd, entry[2])
end

function H.ExecPull()
  if not H.IsInGroup() then
    UI.Toast("当前未组队 · 点「战备」招募机器人", 1.0, 0.82, 0.25)
    return
  end
  if UnitExists and not UnitExists("target") then
    UI.Toast("请先选中要开怪的目标", 1.0, 0.72, 0.30)
    return
  end
  H.SendGroupCmd("pull my target", "已令坦克开怪拉取目标")
end

function H.ExecMovement(mode)
  if not H.IsInGroup() then
    UI.Toast("当前未组队", 1.0, 0.82, 0.25)
    return
  end
  -- 优先复用 CleanBot 原版 ActionBar 按钮闭包（自动继承 runaway 脱战还原机制！）
  local followBtn = _G.CleanBotActionFollowBtn
  if followBtn and type(followBtn._actionsById) == "table" then
    local act = followBtn._actionsById[mode]
    if act and type(act.onClick) == "function" then
      pcall(act.onClick)
      local msg = (mode == "runaway" and "全队逃跑远离敌人（脱战自动恢复）")
        or (mode == "stay" and "全队原地停留待命")
        or "全队跟随队长移动"
      UI.Toast(msg, 0.65, 0.90, 1.0)
      M.RefreshBarState()
      return
    end
  end
  -- 兜底直调 CleanBotNS.CB_SetGroupMovement
  local ns = H.GetNS()
  if ns and type(ns.CB_SetGroupMovement) == "function" then
    local inCombat = UnitAffectingCombat and UnitAffectingCombat("player")
    if mode == "runaway" then
      pcall(ns.CB_SetGroupMovement, "combat", "mRunaway")
      UI.Toast("全队逃跑远离敌人", 0.50, 0.85, 1.0)
    elseif mode == "stay" then
      pcall(ns.CB_SetGroupMovement, inCombat and "combat" or "nonCombat", "mStay")
      UI.Toast("全队原地停留待命", 1.0, 0.84, 0.28)
    else
      pcall(ns.CB_SetGroupMovement, inCombat and "combat" or "nonCombat", "mFollow")
      UI.Toast("全队跟随队长移动", 0.45, 0.96, 0.55)
    end
    if type(ns.CB_RefreshCommands) == "function" then pcall(ns.CB_RefreshCommands) end
  end
  M.RefreshBarState()
end

function H.ExecSmartMovementTap()
  if not H.IsInGroup() then
    UI.Toast("当前未组队", 1.0, 0.82, 0.25)
    return
  end
  local cur = H.GetActiveMovement()
  local inCombat = UnitAffectingCombat and UnitAffectingCombat("player")
  if inCombat then
    H.ExecMovement(cur == "runaway" and "follow" or "runaway")
  else
    H.ExecMovement(cur == "stay" and "follow" or "stay")
  end
end

function H.ExecTogglePassive(forceOn)
  if not H.IsInGroup() then
    UI.Toast("当前未组队", 1.0, 0.82, 0.25)
    return
  end
  local ns = H.GetNS()
  if not ns or type(ns.CB_SetGroupPassive) ~= "function" then return end
  local nextOn = (forceOn ~= nil) and (forceOn and true or false) or (not H.IsPassiveActive())
  pcall(ns.CB_SetGroupPassive, nextOn)
  if type(ns.CB_RefreshCommands) == "function" then pcall(ns.CB_RefreshCommands) end
  if nextOn then
    UI.Toast("全队已进入「被动停火」状态", 1.0, 0.42, 0.28)
  else
    UI.Toast("已取消被动，机器人恢复作战", 0.45, 0.96, 0.55)
  end
  M.RefreshBarState()
end

function H.ExecPrimary(slotId)
  if slotId == "attack" then
    H.ExecAttack("all")
  elseif slotId == "pull" then
    H.ExecPull()
  elseif slotId == "summon" then
    H.SendGroupCmd("summon", "召唤全队机器人到身边")
  elseif slotId == "movement" then
    H.ExecSmartMovementTap()
  elseif slotId == "passive" then
    H.ExecTogglePassive(nil)
  elseif slotId == "drink" then
    H.SendGroupCmd("drink", "全队进食/饮水回蓝")
  elseif slotId == "release" then
    if S.anyDead and not S.deadReleased then
      S.deadReleased = true
      H.SendGroupCmd("release", "已令阵亡机器人释放灵魂")
    else
      S.deadReleased = false
      H.SendGroupCmd("revive", "从尸体处复活机器人")
    end
    M.RefreshBarState()
  end
end

function H.ExecSub(slotId, subId)
  if slotId == "attack" then
    H.ExecAttack(subId)
  elseif slotId == "pull" then
    if subId == "attack" then H.ExecAttack("all") else H.ExecPull() end
  elseif slotId == "summon" then
    if subId == "drink" then H.SendGroupCmd("drink", "全队进食/饮水回蓝")
    else H.SendGroupCmd("summon", "召唤全队机器人到身边") end
  elseif slotId == "movement" then
    H.ExecMovement(subId)
  elseif slotId == "passive" then
    if subId == "fullstop" then
      H.ExecTogglePassive(true)
      H.ExecMovement("stay")
    else
      H.ExecTogglePassive(nil)
    end
  elseif slotId == "drink" then
    if subId == "summon" then H.SendGroupCmd("summon", "召唤全队机器人到身边")
    else H.SendGroupCmd("drink", "全队进食/饮水回蓝") end
  elseif slotId == "release" then
    if subId == "release" then
      S.deadReleased = true
      H.SendGroupCmd("release", "已令阵亡机器人释放灵魂")
    else
      S.deadReleased = false
      H.SendGroupCmd("revive", "从尸体处复活机器人")
    end
    M.RefreshBarState()
  elseif slotId == "_orb" then
    if subId == "runaway" then H.ExecMovement("runaway")
    else H.ExecPrimary(subId) end
  end
end

--------------------------------------------------------------------------------
-- 4. 划选浮轨（Press-Slide-Release + 静止长按固定点选，向上弹出绝不遮手）
--------------------------------------------------------------------------------
local function ensureSlideRail()
  if W.slideRail then return W.slideRail end

  -- 固定点选态的外部点击关闭透明层
  local bd = CreateFrame("Button", "AnillaCleanBotSlideDismiss", UIParent)
  bd:SetAllPoints(UIParent)
  bd:SetFrameStrata("FULLSCREEN")
  bd:SetFrameLevel(30)
  bd:EnableMouse(true)
  bd:Hide()
  bd:SetScript("OnClick", function() H.CloseSlideRail(false) end)
  W.slideDismiss = bd

  local rail = CreateFrame("Frame", "AnillaCleanBotSlideRail", UIParent)
  rail:SetFrameStrata("FULLSCREEN")
  rail:SetFrameLevel(40)
  rail:SetClampedToScreen(true)
  rail:SetBackdrop(UI.BACKDROP_INSET)
  rail:SetBackdropColor(0.08, 0.072, 0.065, 0.97)
  rail:SetBackdropBorderColor(0.84, 0.72, 0.44, 1)
  rail:Hide()

  -- 顶部大字预览胶囊（手指上方完全可见）
  local prev = CreateFrame("Frame", nil, rail)
  prev:SetHeight(28)
  prev:SetPoint("BOTTOM", rail, "TOP", 0, 6)
  prev:SetBackdrop(UI.BACKDROP_INSET)
  prev:SetBackdropColor(0.06, 0.055, 0.05, 0.96)
  prev:SetBackdropBorderColor(0.95, 0.80, 0.25, 1)
  local ptxt = prev:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(ptxt, 14)
  ptxt:SetPoint("CENTER", prev, "CENTER", 0, 0)
  ptxt:SetTextColor(1.0, 0.86, 0.18)
  prev.text = ptxt
  rail.preview = prev

  rail.items = {}
  for i = 1, 6 do
    local b = CreateFrame("Button", nil, rail)
    b:SetSize(56, 58)
    b:SetBackdrop(UI.BACKDROP_INSET)
    b:SetBackdropColor(0.14, 0.125, 0.11, 0.96)
    b:SetBackdropBorderColor(0.54, 0.48, 0.41, 1)
    local ic = b:CreateTexture(nil, "ARTWORK")
    ic:SetSize(34, 34)
    ic:SetPoint("TOP", b, "TOP", 0, -5)
    ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    b.icon = ic
    local lb = b:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(lb, 12)
    lb:SetPoint("BOTTOM", b, "BOTTOM", 0, 4)
    lb:SetTextColor(0.95, 0.90, 0.80)
    b.label = lb
    b:Hide()
    rail.items[i] = b
  end

  -- 60fps 实时手指滑动跟踪计时器
  local ticker = CreateFrame("Frame", nil, UIParent)
  ticker:Hide()
  W.slideTicker = ticker
  W.slideRail = rail
  return rail
end

function H.UpdateSlidePreview(text, isCancel)
  local rail = W.slideRail
  if not rail or not rail.preview then return end
  rail.preview.text:SetText(text)
  if isCancel then
    rail.preview:SetBackdropBorderColor(0.58, 0.54, 0.48, 1)
    rail.preview.text:SetTextColor(0.80, 0.76, 0.68)
  else
    rail.preview:SetBackdropBorderColor(1.0, 0.84, 0.15, 1)
    rail.preview.text:SetTextColor(1.0, 0.86, 0.18)
  end
  local tw = (rail.preview.text.GetStringWidth and rail.preview.text:GetStringWidth()) or 180
  rail.preview:SetWidth(math.max(170, math.min(360, tw + 26)))
end

function H.ShowSlideRail(anchorBtn, slotId, subs, pinned)
  if not subs or #subs == 0 then return end
  local rail = ensureSlideRail()
  local count = math.min(6, #subs)
  local itemW, itemH, gap, pad = 56, 58, 6, 7
  local rw = pad * 2 + count * itemW + (count - 1) * gap
  local rh = pad * 2 + itemH
  rail:SetSize(rw, rh)

  for i = 1, 6 do
    local b = rail.items[i]
    local sub = subs[i]
    if sub then
      b:ClearAllPoints()
      b:SetPoint("LEFT", rail, "LEFT", pad + (i - 1) * (itemW + gap), 0)
      b.icon:SetTexture(sub.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
      b.label:SetText(sub.label or "")
      b:SetBackdropColor(0.14, 0.125, 0.11, 0.96)
      b:SetBackdropBorderColor(0.54, 0.48, 0.41, 1)
      b.label:SetTextColor(0.95, 0.90, 0.80)
      b:EnableMouse(pinned and true or false)
      if pinned then
        b:SetScript("OnClick", function()
          H.CloseSlideRail(false)
          H.ExecSub(slotId, sub.id)
        end)
      else
        b:SetScript("OnClick", nil)
      end
      b:Show()
    else
      b:Hide()
    end
  end

  -- 默认弹出在锚点按钮正上方 12px（绝不被右下/下方手指遮挡）；若靠屏幕顶边则改为下方弹出
  local uiW, uiH = H.GetUiSize()
  local uiSc = (UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
  local aSc = (anchorBtn and anchorBtn.GetEffectiveScale and anchorBtn:GetEffectiveScale()) or uiSc
  local ratio = (uiSc > 0) and (aSc / uiSc) or 1
  local rawCx = anchorBtn.GetCenter and select(1, anchorBtn:GetCenter())
  local rawTop = anchorBtn.GetTop and anchorBtn:GetTop()
  local rawBot = anchorBtn.GetBottom and anchorBtn:GetBottom()
  local ax = rawCx and (rawCx * ratio) or (uiW * 0.5)
  local aTop = rawTop and (rawTop * ratio) or (uiH * 0.3)
  local aBot = rawBot and (rawBot * ratio) or (uiH * 0.2)
  local left = math.max(18, math.min(uiW - rw - 18, ax - rw * 0.5))
  local bottom
  if aTop + 12 + rh + 38 <= uiH - 18 then
    bottom = aTop + 12
  else
    bottom = math.max(18, aBot - 12 - rh)
  end
  rail:ClearAllPoints()
  rail:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
  rail:Show()

  S.slidePinned = pinned and true or false
  if pinned then
    W.slideDismiss:Show()
    H.UpdateSlidePreview("轻点选择子指令 · 点空白处关闭", false)
  else
    W.slideDismiss:Hide()
    H.UpdateSlidePreview("滑动至目标松手即发 · 滑离取消", true)
  end
end

function H.CloseSlideRail(commit)
  if W.slideTicker then
    W.slideTicker:SetScript("OnUpdate", nil)
    W.slideTicker:Hide()
  end
  local st = S.slide
  S.slide = nil
  S.slidePinned = false
  if W.slideDismiss then W.slideDismiss:Hide() end
  if W.slideRail then W.slideRail:Hide() end
  if commit and st and st.opened and st.hoverIdx and st.hoverIdx > 0 then
    local sub = st.subs and st.subs[st.hoverIdx]
    if sub then
      H.ExecSub(st.slotId, sub.id)
    end
  end
end

local function onSlideTick()
  local st = S.slide
  if not st then
    if W.slideTicker then W.slideTicker:SetScript("OnUpdate", nil); W.slideTicker:Hide() end
    return
  end
  local ux, uy = H.GetUiCursor()
  local dx, dy = ux - st.downX, uy - st.downY
  local dist = math.sqrt(dx * dx + dy * dy)
  local held = ((GetTime and GetTime()) or 0) - st.downAt

  -- 轻点短按（dist<8 且 held<0.14s）绝不弹出；一旦开始滑动或按住即刻弹出向上浮轨
  if not st.opened then
    if dist >= 8 or held >= 0.14 then
      st.opened = true
      H.CloseReadiness()
      H.ShowSlideRail(st.btn, st.slotId, st.subs, false)
    else
      return
    end
  end

  local rail = W.slideRail
  if not rail or not rail:IsShown() then return end
  local hit = 0
  local count = math.min(6, #st.subs)
  for i = 1, count do
    local b = rail.items[i]
    local bl, br, bb, bt = b:GetLeft(), b:GetRight(), b:GetBottom(), b:GetTop()
    if bl and br and bb and bt then
      if ux >= bl - 4 and ux <= br + 4 and uy >= bb - 16 and uy <= bt + 22 then
        hit = i
      end
    end
  end
  if hit ~= st.hoverIdx then
    st.hoverIdx = hit
    for i = 1, count do
      local b = rail.items[i]
      if i == hit then
        b:SetBackdropColor(0.46, 0.10, 0.10, 0.98)
        b:SetBackdropBorderColor(1.0, 0.85, 0.15, 1)
        b.label:SetTextColor(1.0, 0.88, 0.20)
      else
        b:SetBackdropColor(0.14, 0.125, 0.11, 0.96)
        b:SetBackdropBorderColor(0.54, 0.48, 0.41, 1)
        b.label:SetTextColor(0.95, 0.90, 0.80)
      end
    end
    if hit > 0 and st.subs[hit] then
      local sub = st.subs[hit]
      H.UpdateSlidePreview("松手执行：" .. sub.label .. " · " .. (sub.desc or ""), false)
    else
      H.UpdateSlidePreview("松手取消（未选中选项）", true)
    end
  end
end

function H.WireTripleGesture(btn, getSlotAndSubs, onPrimary)
  btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  btn:SetScript("OnMouseDown", function(self, mouseBtn)
    if mouseBtn ~= "LeftButton" or S.dragMode then return end
    local slotId, subs = getSlotAndSubs()
    if not subs or #subs == 0 then return end
    local ux, uy = H.GetUiCursor()
    S.slide = {
      btn = self,
      slotId = slotId,
      subs = subs,
      downX = ux,
      downY = uy,
      downAt = (GetTime and GetTime()) or 0,
      opened = false,
      hoverIdx = 0,
    }
    ensureSlideRail()
    W.slideTicker:SetScript("OnUpdate", onSlideTick)
    W.slideTicker:Show()
  end)

  btn:SetScript("OnMouseUp", function(self, mouseBtn)
    if mouseBtn ~= "LeftButton" then return end
    if S.slide and S.slide.btn == self then
      local wasOpened = S.slide.opened
      H.CloseSlideRail(wasOpened)
      if wasOpened then
        S.suppressNextClick = true
      end
    end
  end)

  btn:SetScript("OnClick", function(self, mouseBtn)
    if S.dragMode then return end
    if mouseBtn == "RightButton" then
      -- Android 静止长按 0.45s 自动触发 RightButton：展开固定可点子选项轨
      H.CloseSlideRail(false)
      H.CloseReadiness()
      local slotId, subs = getSlotAndSubs()
      if subs and #subs > 0 then
        H.ShowSlideRail(self, slotId, subs, true)
      end
      return
    end
    if S.suppressNextClick then
      S.suppressNextClick = false
      return
    end
    H.CloseReadiness()
    onPrimary()
  end)
end

--------------------------------------------------------------------------------
-- 5. 3 步卡片式定向招募器 / 一键成团 / 自定义 5 核 弹窗（纯手游零悬停）
--------------------------------------------------------------------------------
local function refreshRecruitModal()
  local m = W.recruitModal
  if not m then return end
  local ns = H.GetNS()
  for _, cb in ipairs(m.clsBtns) do
    local on = (cb._clsId == S.recruitCls)
    cb:SetBackdropColor(on and 0.42 or 0.13, on and 0.09 or 0.12, on and 0.09 or 0.11, 0.96)
    cb:SetBackdropBorderColor(on and 1.0 or 0.48, on and 0.84 or 0.43, on and 0.14 or 0.37, 1)
  end

  local validRoles = { "ANY" }
  local allowed = { ANY = true }
  if ns and type(ns.CB_RecruiterRolesForClass) == "function" then
    local ok, list = pcall(ns.CB_RecruiterRolesForClass, S.recruitCls)
    if ok and type(list) == "table" then
      for _, r in ipairs(list) do
        validRoles[#validRoles + 1] = r
        allowed[r] = true
      end
    end
  else
    validRoles = { "ANY", "TANK", "HEAL", "DPS" }
    allowed = { ANY = true, TANK = true, HEAL = true, DPS = true }
  end
  if not allowed[S.recruitRole] then S.recruitRole = "ANY" end

  local rw = math.floor((512 - (#validRoles - 1) * 8) / #validRoles)
  for i, rb in ipairs(m.roleBtns) do
    local rk = validRoles[i]
    if rk then
      rb._roleKey = rk
      rb:SetText(ROLE_LABELS[rk] or rk)
      rb:SetSize(rw, 40)
      rb:ClearAllPoints()
      rb:SetPoint("TOPLEFT", m.roleRow, "TOPLEFT", (i - 1) * (rw + 8), 0)
      local nt = rb:GetNormalTexture()
      if nt and nt.SetVertexColor then
        if S.recruitRole == rk then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.46, 0.44, 0.42) end
      end
      rb:Show()
    else
      rb:Hide()
    end
  end

  for _, gb in ipairs(m.genderBtns) do
    local nt = gb:GetNormalTexture()
    if nt and nt.SetVertexColor then
      if S.recruitGender == gb._genderVal then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.46, 0.44, 0.42) end
    end
  end

  local clsName = S.recruitCls
  for _, c in ipairs(CLASS_LIST) do
    if c.id == S.recruitCls then clsName = c.name; break end
  end
  local gTxt = S.recruitGender == "MALE" and "男" or (S.recruitGender == "FEMALE" and "女" or "随机性别")
  m.summary:SetText("已选：" .. (ROLE_LABELS[S.recruitRole] or "随机") .. " · " .. clsName .. "（" .. gTxt .. "）")
end

local function openRecruitModal()
  H.CloseReadiness()
  if not W.recruitModal then
    local f = CreateFrame("Frame", "AnillaCleanBotRecruitModal", UIParent)
    f:SetSize(560, 412)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    UI.ApplyWindowStyle(f, {
      title = "定向招募机器人（3 步点选）",
      portraitTex = "Interface\\Icons\\INV_Misc_GroupLooking",
      strata = "DIALOG",
      headerH = 48,
    })

    local l1 = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(l1, 14)
    l1:SetTextColor(1.0, 0.85, 0.15)
    l1:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -62)
    l1:SetText("第 1 步 · 选择职业")

    local clsBtns = {}
    local coordsTbl = (_G.CleanBotNS and _G.CleanBotNS.CLASS_ICON_COORDS) or _G.CLASS_ICON_TCOORDS or {}
    for idx, c in ipairs(CLASS_LIST) do
      local col = (idx - 1) % 5
      local row = math.floor((idx - 1) / 5)
      local b = CreateFrame("Button", nil, f)
      b:SetSize(96, 52)
      b:SetPoint("TOPLEFT", f, "TOPLEFT", 22 + col * 104, -86 - row * 58)
      b:SetBackdrop(UI.BACKDROP_INSET)
      local ic = b:CreateTexture(nil, "ARTWORK")
      ic:SetSize(28, 28)
      ic:SetPoint("LEFT", b, "LEFT", 8, 0)
      ic:SetTexture("Interface\\WorldStateFrame\\Icons-Classes")
      local tc = coordsTbl[c.id]
      if tc then ic:SetTexCoord(tc[1], tc[2], tc[3], tc[4]) end
      local tx = b:CreateFontString(nil, "OVERLAY")
      H.ApplyCrispFont(tx, 14)
      tx:SetPoint("LEFT", ic, "RIGHT", 6, 0)
      tx:SetTextColor(c.r, c.g, c.b)
      tx:SetText(c.name)
      b._clsId = c.id
      b:SetScript("OnClick", function()
        S.recruitCls = c.id
        refreshRecruitModal()
      end)
      clsBtns[idx] = b
    end
    f.clsBtns = clsBtns

    local l2 = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(l2, 14)
    l2:SetTextColor(1.0, 0.85, 0.15)
    l2:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -210)
    l2:SetText("第 2 步 · 选择职责")

    local roleRow = CreateFrame("Frame", nil, f)
    roleRow:SetSize(512, 42)
    roleRow:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -234)
    f.roleRow = roleRow
    f.roleBtns = {}
    for i = 1, 4 do
      local rb = UI.CreateButton(roleRow, "", 120, 40, function(self)
        S.recruitRole = self._roleKey or "ANY"
        refreshRecruitModal()
      end, { fontSize = 14 })
      f.roleBtns[i] = rb
    end

    local l3 = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(l3, 14)
    l3:SetTextColor(1.0, 0.85, 0.15)
    l3:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -284)
    l3:SetText("第 3 步 · 选择性别")

    f.genderBtns = {}
    for i, g in ipairs(GENDER_LIST) do
      local gb = UI.CreateButton(f, g.label, 165, 40, function()
        S.recruitGender = g.id
        refreshRecruitModal()
      end, { fontSize = 14 })
      gb._genderVal = g.id
      gb:SetPoint("TOPLEFT", f, "TOPLEFT", 22 + (i - 1) * 173, -308)
      f.genderBtns[i] = gb
    end

    local sum = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(sum, 14)
    sum:SetTextColor(0.92, 0.88, 0.78)
    sum:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 22, 24)
    f.summary = sum

    local okBtn = UI.CreateButton(f, "立即招募（可连点）", 176, 42, function()
      local ns = H.GetNS()
      if not ns or type(ns.CB_Recruit) ~= "function" then
        UI.Toast("CleanBot 招募接口不可用", 1.0, 0.4, 0.3)
        return
      end
      local spec = nil
      if S.recruitRole ~= "ANY" and type(ns.CB_RecruiterSpec) == "function" then
        local okS, sp = pcall(ns.CB_RecruiterSpec, S.recruitCls, S.recruitRole)
        if okS then spec = sp end
      end
      local clsDisp = (ns.CLASS_DISPLAY and ns.CLASS_DISPLAY[S.recruitCls]) or S.recruitCls
      local lbl = (S.recruitRole ~= "ANY" and (ROLE_LABELS[S.recruitRole] .. " ") or "") .. clsDisp
      pcall(ns.CB_Recruit, S.recruitCls, spec, S.recruitGender, ns.CB_Print, lbl)
      UI.Toast("已发出招募：" .. lbl, 0.45, 0.96, 0.55)
    end, { fontSize = 14 })
    okBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -22, 16)

    f:Hide()
    UI.RegisterModal(f, { exclusive = true, combatClose = true, useBackdrop = true, closeOnBackdrop = true })
    W.recruitModal = f
  end
  refreshRecruitModal()
  W.recruitModal:Show()
end

local function refreshQuickFormModal()
  local m = W.qfModal
  if not m then return end
  for _, b in ipairs(m.sizeBtns) do
    local nt = b:GetNormalTexture()
    if nt and nt.SetVertexColor then
      if b._sz == S.qfSize then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.45, 0.43, 0.41) end
    end
  end
  for _, b in ipairs(m.roleBtns) do
    local nt = b:GetNormalTexture()
    if nt and nt.SetVertexColor then
      if b._rk == S.qfRole then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.45, 0.43, 0.41) end
    end
  end
end

local function openQuickFormModal()
  H.CloseReadiness()
  if not W.qfModal then
    local f = CreateFrame("Frame", "AnillaCleanBotQuickFormModal", UIParent)
    f:SetSize(500, 294)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    UI.ApplyWindowStyle(f, {
      title = "一键成团（自动配齐坦/奶/输出）",
      portraitTex = "Interface\\Icons\\Ability_Warrior_BattleShout",
      strata = "DIALOG",
      headerH = 48,
    })

    local l1 = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(l1, 14)
    l1:SetTextColor(1.0, 0.85, 0.15)
    l1:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -64)
    l1:SetText("第 1 步 · 选择副本规模")

    f.sizeBtns = {}
    local sizes = { 5, 10, 20, 25, 40 }
    for i, sz in ipairs(sizes) do
      local b = UI.CreateButton(f, sz == 5 and "5人本" or (sz .. "人团"), 84, 42, function()
        S.qfSize = sz
        refreshQuickFormModal()
      end, { fontSize = 14 })
      b._sz = sz
      b:SetPoint("TOPLEFT", f, "TOPLEFT", 22 + (i - 1) * 92, -90)
      f.sizeBtns[i] = b
    end

    local l2 = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(l2, 14)
    l2:SetTextColor(1.0, 0.85, 0.15)
    l2:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -148)
    l2:SetText("第 2 步 · 选择你自己的职责（为你空出对应位置）")

    f.roleBtns = {}
    local myRoles = {
      { key = "TANK", label = "我当坦克" },
      { key = "HEAL", label = "我当治疗" },
      { key = "DPS",  label = "我当输出" },
    }
    for i, r in ipairs(myRoles) do
      local b = UI.CreateButton(f, r.label, 146, 44, function()
        S.qfRole = r.key
        refreshQuickFormModal()
      end, { fontSize = 14 })
      b._rk = r.key
      b:SetPoint("TOPLEFT", f, "TOPLEFT", 22 + (i - 1) * 154, -174)
      f.roleBtns[i] = b
    end

    local goBtn = UI.CreateButton(f, "一键召唤成团", 176, 44, function()
      local ns = H.GetNS()
      if ns and type(ns.QuickForm_DoQuickForm) == "function" then
        f:Hide()
        pcall(ns.QuickForm_DoQuickForm, S.qfRole, S.qfSize)
        UI.Toast("正在一键召唤 " .. (S.qfSize - 1) .. " 名机器人成团...", 1.0, 0.85, 0.2)
      else
        UI.Toast("CleanBot 一键成团模块未就绪", 1.0, 0.4, 0.3)
      end
    end, { fontSize = 15 })
    goBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -22, 18)

    local cancelBtn = UI.CreateButton(f, "取消", 94, 44, function() f:Hide() end, { fontSize = 14 })
    cancelBtn:SetPoint("RIGHT", goBtn, "LEFT", -10, 0)

    f:Hide()
    UI.RegisterModal(f, { exclusive = true, combatClose = true, useBackdrop = true, closeOnBackdrop = true })
    W.qfModal = f
  end
  refreshQuickFormModal()
  W.qfModal:Show()
end

local function refreshSlotCfgModal()
  local m = W.slotCfgModal
  if not m then return end
  for i = 1, 5 do
    local b = m.curBtns[i]
    local sid = S.slots[i] or DEFAULT_SLOTS[i]
    local meta = SLOT_CATALOG[sid] or SLOT_CATALOG.attack
    b:SetText("槽" .. i .. " " .. meta.label)
    local nt = b:GetNormalTexture()
    if nt and nt.SetVertexColor then
      if S.cfgSlotIdx == i then nt:SetVertexColor(1, 1, 1) else nt:SetVertexColor(0.45, 0.43, 0.41) end
    end
  end
  local dock = Core.Prefs.cbDock or "chat"
  m.dockInfo:SetText("当前停靠：" .. (DOCK_LABEL[dock] or dock) .. string.format("  ·  缩放 %d%%", math.floor((Core.Prefs.cbScale or 1.0) * 100 + 0.5)))
end

local function openSlotCfgModal()
  H.CloseReadiness()
  if not W.slotCfgModal then
    local f = CreateFrame("Frame", "AnillaCleanBotSlotCfgModal", UIParent)
    f:SetSize(560, 358)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    UI.ApplyWindowStyle(f, {
      title = "自定义 5 核槽位与停靠位置",
      portraitTex = "Interface\\Icons\\INV_Misc_Wrench_01",
      strata = "DIALOG",
      headerH = 48,
    })

    local l1 = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(l1, 14)
    l1:SetTextColor(1.0, 0.85, 0.15)
    l1:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -62)
    l1:SetText("先点要改的槽位，再选下方指令替换（同指令自动互换）：")

    f.curBtns = {}
    for i = 1, 5 do
      local b = UI.CreateButton(f, "槽" .. i, 96, 40, function()
        S.cfgSlotIdx = i
        refreshSlotCfgModal()
      end, { fontSize = 13 })
      b:SetPoint("TOPLEFT", f, "TOPLEFT", 22 + (i - 1) * 104, -88)
      f.curBtns[i] = b
    end

    for idx, cid in ipairs(SLOT_CANDIDATE_ORDER) do
      local meta = SLOT_CATALOG[cid]
      local col = (idx - 1) % 4
      local row = math.floor((idx - 1) / 4)
      local b = UI.CreateButton(f, meta.label, 122, 38, function()
        local targetIdx = S.cfgSlotIdx
        local existing = nil
        for k = 1, 5 do
          if S.slots[k] == cid then existing = k; break end
        end
        if existing and existing ~= targetIdx then
          S.slots[existing] = S.slots[targetIdx]
        end
        S.slots[targetIdx] = cid
        H.SaveSlotsPref()
        M.RefreshBarState()
        refreshSlotCfgModal()
      end, { fontSize = 13 })
      b:SetPoint("TOPLEFT", f, "TOPLEFT", 22 + col * 130, -142 - row * 44)
    end

    local dockInfo = f:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(dockInfo, 14)
    dockInfo:SetTextColor(0.92, 0.88, 0.78)
    dockInfo:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -238)
    f.dockInfo = dockInfo

    local dockBtn = UI.CreateButton(f, "切换预设停靠", 128, 38, function()
      M.CycleDock()
      refreshSlotCfgModal()
    end, { fontSize = 13 })
    dockBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -264)

    local dragBtn = UI.CreateButton(f, "单指拖动位置", 128, 38, function()
      f:Hide()
      M.SetDragMode(true)
    end, { fontSize = 13 })
    dragBtn:SetPoint("LEFT", dockBtn, "RIGHT", 8, 0)

    local sDown = UI.CreateButton(f, "缩小 -", 76, 38, function()
      Core.Prefs.cbScale = math.max(0.80, math.floor(((Core.Prefs.cbScale or 1.0) - 0.05) * 20 + 0.5) / 20)
      Core.MarkPrefsDirty()
      M.ApplyBarPosition()
      refreshSlotCfgModal()
    end, { fontSize = 13 })
    sDown:SetPoint("LEFT", dragBtn, "RIGHT", 8, 0)

    local sUp = UI.CreateButton(f, "放大 +", 76, 38, function()
      Core.Prefs.cbScale = math.min(1.30, math.floor(((Core.Prefs.cbScale or 1.0) + 0.05) * 20 + 0.5) / 20)
      Core.MarkPrefsDirty()
      M.ApplyBarPosition()
      refreshSlotCfgModal()
    end, { fontSize = 13 })
    sUp:SetPoint("LEFT", sDown, "RIGHT", 6, 0)

    local rstBtn = UI.CreateButton(f, "恢复默认", 92, 38, function()
      S.slots = { "attack", "pull", "summon", "movement", "passive" }
      Core.Prefs.cbDock = "chat"
      Core.Prefs.cbScale = 1.0
      H.SaveSlotsPref()
      M.ApplyBarPosition()
      M.RefreshBarState()
      refreshSlotCfgModal()
      UI.Toast("已恢复默认 5 核与聊天框右上停靠", 1.0, 0.85, 0.2)
    end, { fontSize = 13 })
    rstBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 22, 16)

    local legacyBtn = UI.CreateButton(f, "切回原版条", 112, 38, function()
      Core.Prefs.cbUseMobile = false
      Core.MarkPrefsDirty()
      f:Hide()
      M.ApplyModeSwitch()
      UI.Toast("已切回 CleanBot 原版条（可在龙头抽屉恢复手游条）", 1.0, 0.82, 0.25)
    end, { fontSize = 13 })
    legacyBtn:SetPoint("LEFT", rstBtn, "RIGHT", 10, 0)

    local doneBtn = UI.CreateButton(f, "完成", 104, 38, function() f:Hide() end, { fontSize = 14 })
    doneBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -22, 16)

    f:Hide()
    UI.RegisterModal(f, { exclusive = true, combatClose = true, useBackdrop = true, closeOnBackdrop = true })
    W.slotCfgModal = f
  end
  refreshSlotCfgModal()
  W.slotCfgModal:Show()
end

--------------------------------------------------------------------------------
-- 6. 轻量《机器人战备快捷卡》（轻点「战备」向内侧展开）
--------------------------------------------------------------------------------
function H.CloseReadiness()
  S.readinessOpen = false
  if W.readinessDismiss then W.readinessDismiss:Hide() end
  if W.readinessCard then W.readinessCard:Hide() end
end

local function refreshReadinessCard()
  local c = W.readinessCard
  if not c then return end
  local curName = "散开"
  for _, fm in ipairs(FORMATIONS_META) do
    if fm.token == S.lastFormation then curName = fm.name; break end
  end
  c.subTitle:SetText("当前阵型：" .. curName .. "  ·  队伍人数：" .. tostring(S.groupCount))
  for _, fb in ipairs(c.formBtns) do
    local active = (fb._token == S.lastFormation)
    fb:SetBackdropColor(active and 0.42 or 0.13, active and 0.09 or 0.12, active and 0.09 or 0.11, 0.96)
    fb:SetBackdropBorderColor(active and 1.0 or 0.46, active and 0.84 or 0.41, active and 0.14 or 0.35, 1)
    fb.label:SetTextColor(active and 1.0 or 0.92, active and 0.86 or 0.88, active and 0.16 or 0.78)
  end
end

local function ensureReadinessCard()
  if W.readinessCard then return W.readinessCard end

  local bd = CreateFrame("Button", "AnillaCleanBotReadinessDismiss", UIParent)
  bd:SetAllPoints(UIParent)
  bd:SetFrameStrata("DIALOG")
  bd:SetFrameLevel(20)
  bd:EnableMouse(true)
  bd:Hide()
  bd:SetScript("OnClick", H.CloseReadiness)
  W.readinessDismiss = bd

  local c = CreateFrame("Frame", "AnillaCleanBotReadiness", UIParent)
  c:SetSize(356, 366)
  c:SetFrameStrata("DIALOG")
  c:SetFrameLevel(30)
  c:SetClampedToScreen(true)
  c:EnableMouse(true)
  c:SetBackdrop(UI.BACKDROP_WINDOW)
  c:SetBackdropColor(0.085, 0.078, 0.072, 0.97)
  c:SetBackdropBorderColor(0.80, 0.73, 0.62, 1)

  local title = c:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(title, 16)
  title:SetTextColor(1.0, 0.85, 0.15)
  title:SetPoint("TOPLEFT", c, "TOPLEFT", 14, -12)
  title:SetText("CleanBot 机器人战备")

  local sub = c:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(sub, 12)
  sub:SetTextColor(0.75, 0.70, 0.60)
  sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
  c.subTitle = sub

  local close = CreateFrame("Button", nil, c)
  close:SetSize(32, 32)
  close:SetPoint("TOPRIGHT", c, "TOPRIGHT", -8, -8)
  close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
  close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
  close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
  close:SetScript("OnClick", H.CloseReadiness)

  -- 第一区：战间高频 4 键（召唤 / 吃喝 / 释放 / 复活）
  local s1 = c:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(s1, 12)
  s1:SetTextColor(0.84, 0.76, 0.58)
  s1:SetPoint("TOPLEFT", c, "TOPLEFT", 14, -52)
  s1:SetText("战间高频补给与救援")

  local prepItems = {
    { label = "召唤集合", fn = function() H.SendGroupCmd("summon", "召唤全队机器人到身边"); H.CloseReadiness() end },
    { label = "全队吃喝", fn = function() H.SendGroupCmd("drink", "全队进食/饮水回蓝"); H.CloseReadiness() end },
    { label = "释放灵魂", fn = function() S.deadReleased = true; H.SendGroupCmd("release", "已令阵亡机器人释放灵魂"); M.RefreshBarState(); H.CloseReadiness() end },
    { label = "尸体复活", fn = function() S.deadReleased = false; H.SendGroupCmd("revive", "从尸体处复活机器人"); M.RefreshBarState(); H.CloseReadiness() end },
  }
  for i, it in ipairs(prepItems) do
    local b = UI.CreateButton(c, it.label, 78, 40, it.fn, { fontSize = 13 })
    b:SetPoint("TOPLEFT", c, "TOPLEFT", 14 + (i - 1) * 83, -70)
  end

  -- 第二区：3×3 可视化阵型九宫格
  local s2 = c:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(s2, 12)
  s2:SetTextColor(0.84, 0.76, 0.58)
  s2:SetPoint("TOPLEFT", c, "TOPLEFT", 14, -120)
  s2:SetText("阵型九宫格（轻点实时变阵）")

  c.formBtns = {}
  for idx, fm in ipairs(FORMATIONS_META) do
    local col = (idx - 1) % 3
    local row = math.floor((idx - 1) / 3)
    local fb = CreateFrame("Button", nil, c)
    fb:SetSize(104, 38)
    fb:SetPoint("TOPLEFT", c, "TOPLEFT", 14 + col * 111, -138 - row * 43)
    fb:SetBackdrop(UI.BACKDROP_INSET)
    local ic = fb:CreateTexture(nil, "ARTWORK")
    ic:SetSize(24, 24)
    ic:SetPoint("LEFT", fb, "LEFT", 7, 0)
    ic:SetTexture(fm.hasIcon and (FORM_BASE .. fm.token) or "Interface\\Icons\\Ability_Hunter_SniperShot")
    ic:SetTexCoord(0.06, 0.94, 0.06, 0.94)
    local lb = fb:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(lb, 13)
    lb:SetPoint("LEFT", ic, "RIGHT", 6, 0)
    lb:SetText(fm.name)
    fb.label = lb
    fb._token = fm.token
    fb:SetScript("OnClick", function()
      S.lastFormation = fm.token
      H.SendGroupCmd("formation " .. fm.token, "阵型已切换为「" .. fm.name .. "」")
      refreshReadinessCard()
      H.CloseReadiness()
    end)
    c.formBtns[idx] = fb
  end

  -- 第三区：招募 / 一键成团 / 定制 / 主窗
  local s3 = c:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(s3, 12)
  s3:SetTextColor(0.84, 0.76, 0.58)
  s3:SetPoint("TOPLEFT", c, "TOPLEFT", 14, -274)
  s3:SetText("招募 · 成团 · 指挥条设置")

  local f1 = UI.CreateButton(c, "随机招1人", 104, 34, function()
    local ns = H.GetNS()
    if ns and type(ns.CB_RecruiterAllClasses) == "function" and type(ns.CB_Recruit) == "function" then
      local ok, classes = pcall(ns.CB_RecruiterAllClasses)
      if ok and type(classes) == "table" and #classes > 0 then
        local cls = classes[math.random(#classes)]
        local disp = (ns.CLASS_DISPLAY and ns.CLASS_DISPLAY[cls]) or cls
        pcall(ns.CB_Recruit, cls, nil, nil, ns.CB_Print, disp)
        UI.Toast("已随机招募：" .. disp, 0.45, 0.96, 0.55)
      end
    end
    H.CloseReadiness()
  end, { fontSize = 13 })
  f1:SetPoint("TOPLEFT", c, "TOPLEFT", 14, -292)

  local f2 = UI.CreateButton(c, "定向招募", 104, 34, openRecruitModal, { fontSize = 13 })
  f2:SetPoint("LEFT", f1, "RIGHT", 7, 0)

  local f3 = UI.CreateButton(c, "一键成团", 104, 34, openQuickFormModal, { fontSize = 13 })
  f3:SetPoint("LEFT", f2, "RIGHT", 7, 0)

  local f4 = UI.CreateButton(c, "自定义5核", 104, 34, openSlotCfgModal, { fontSize = 13 })
  f4:SetPoint("TOPLEFT", c, "TOPLEFT", 14, -330)

  local f5 = UI.CreateButton(c, "拖动位置", 104, 34, function()
    H.CloseReadiness()
    M.SetDragMode(true)
  end, { fontSize = 13 })
  f5:SetPoint("LEFT", f4, "RIGHT", 7, 0)

  local f6 = UI.CreateButton(c, "CleanBot主窗", 104, 34, function()
    H.CloseReadiness()
    local ns = H.GetNS()
    if ns and type(ns.CleanBot_Toggle) == "function" then pcall(ns.CleanBot_Toggle) end
  end, { fontSize = 12 })
  f6:SetPoint("LEFT", f5, "RIGHT", 7, 0)

  c:Hide()
  W.readinessCard = c
  return c
end

function M.OpenReadiness()
  if S.readinessOpen then
    H.CloseReadiness()
    return
  end
  H.CloseSlideRail(false)
  local c = ensureReadinessCard()
  refreshReadinessCard()

  local uiW, uiH = H.GetUiSize()
  local cw, ch = c:GetWidth(), c:GetHeight()
  local anchor = W.root
  local sc = (anchor and anchor.GetScale and anchor:GetScale()) or 1
  local rawR = anchor and anchor.GetRight and anchor:GetRight()
  local rawT = anchor and anchor.GetTop and anchor:GetTop()
  local rawB = anchor and anchor.GetBottom and anchor:GetBottom()
  local bx = rawR and (rawR * sc) or S.chatRect.right
  local bTop = rawT and (rawT * sc) or (S.chatRect.top + 62)
  local bBot = rawB and (rawB * sc) or (S.chatRect.top + 6)
  local left = math.max(18, math.min(uiW - cw - 18, bx - cw))
  local bottom
  if bTop + 10 + ch <= uiH - 22 then
    bottom = bTop + 10
  else
    bottom = math.max(22, bBot - 10 - ch)
  end
  c:ClearAllPoints()
  c:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
  W.readinessDismiss:Show()
  c:Show()
  S.readinessOpen = true
end

--------------------------------------------------------------------------------
-- 7. 主指挥条（5 核展开条 + 半透明 46×46 折叠状态球 + 阵亡救援浮槽 + 60fps 拖动手柄）
--------------------------------------------------------------------------------
local function buildBarUi()
  if W.root then return end

  local root = CreateFrame("Frame", "AnillaCleanBotBar", UIParent)
  root:SetFrameStrata("MEDIUM")
  root:SetFrameLevel(20)
  root:SetClampedToScreen(true)
  root:SetSize(346, 56)
  W.root = root

  -- 展开态 5 核外壳
  local dock = CreateFrame("Frame", nil, root)
  dock:SetAllPoints(root)
  dock:EnableMouse(true)
  dock:SetBackdrop(UI.BACKDROP_INSET)
  dock:SetBackdropColor(0.085, 0.076, 0.068, 0.94)
  dock:SetBackdropBorderColor(0.62, 0.56, 0.46, 1)
  W.dock = dock

  W.slotBtns = {}
  for i = 1, 5 do
    local b = CreateFrame("Button", "AnillaCleanBotSlot" .. i, dock)
    b:SetSize(48, 50)
    b:SetPoint("LEFT", dock, "LEFT", 5 + (i - 1) * 53, 0)
    b:SetBackdrop(UI.BACKDROP_INSET)
    b:SetBackdropColor(0.13, 0.115, 0.10, 0.96)
    b:SetBackdropBorderColor(0.55, 0.49, 0.41, 1)
    if b.SetHitRectInsets then b:SetHitRectInsets(-2, -2, -3, -3) end

    local ic = b:CreateTexture(nil, "ARTWORK")
    ic:SetSize(40, 40)
    ic:SetPoint("TOP", b, "TOP", 0, -3)
    ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    b.icon = ic

    local lblBg = b:CreateTexture(nil, "OVERLAY")
    lblBg:SetHeight(16)
    lblBg:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 2, 2)
    lblBg:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -2, 2)
    lblBg:SetTexture("Interface\\Buttons\\WHITE8X8")
    lblBg:SetVertexColor(0.04, 0.035, 0.03, 0.84)

    local lb = b:CreateFontString(nil, "OVERLAY")
    H.ApplyCrispFont(lb, 12)
    lb:SetPoint("BOTTOM", b, "BOTTOM", 0, 3)
    lb:SetTextColor(0.96, 0.92, 0.84)
    b.label = lb

    -- 右上角极简暗金划选指示点（标示可按住向上划选）
    local ind = b:CreateTexture(nil, "OVERLAY")
    ind:SetSize(6, 6)
    ind:SetPoint("TOPRIGHT", b, "TOPRIGHT", -4, -4)
    ind:SetTexture("Interface\\Buttons\\WHITE8X8")
    ind:SetVertexColor(1.0, 0.84, 0.18, 0.92)
    b.subDot = ind

    local slotIndex = i
    H.WireTripleGesture(b, function()
      local sid = S.slots[slotIndex] or DEFAULT_SLOTS[slotIndex]
      local meta = SLOT_CATALOG[sid]
      return sid, meta and meta.subs or nil
    end, function()
      local sid = S.slots[slotIndex] or DEFAULT_SLOTS[slotIndex]
      H.ExecPrimary(sid)
    end)

    W.slotBtns[i] = b
  end

  -- 末端「战备」按钮
  local moreBtn = UI.CreateButton(dock, "战备", 46, 50, function()
    if S.dragMode then return end
    M.OpenReadiness()
  end, { fontSize = 13 })
  moreBtn:SetPoint("LEFT", dock, "LEFT", 5 + 5 * 53 + 2, 0)
  local manaDot = moreBtn:CreateTexture(nil, "OVERLAY")
  manaDot:SetSize(8, 8)
  manaDot:SetPoint("TOPRIGHT", moreBtn, "TOPRIGHT", -4, -4)
  manaDot:SetTexture("Interface\\Buttons\\WHITE8X8")
  manaDot:SetVertexColor(0.24, 0.68, 1.0, 1.0)
  manaDot:Hide()
  moreBtn.manaDot = manaDot
  W.moreBtn = moreBtn

  -- 末端紧凑折叠把手（一键折为半透明状态球）
  local colBtn = CreateFrame("Button", nil, dock)
  colBtn:SetSize(22, 50)
  colBtn:SetPoint("LEFT", moreBtn, "RIGHT", 4, 0)
  colBtn:SetBackdrop(UI.BACKDROP_INSET)
  colBtn:SetBackdropColor(0.16, 0.14, 0.12, 0.95)
  colBtn:SetBackdropBorderColor(0.55, 0.49, 0.41, 1)
  local colTxt = colBtn:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(colTxt, 12)
  colTxt:SetPoint("CENTER", colBtn, "CENTER", 0, 0)
  colTxt:SetTextColor(0.88, 0.80, 0.60)
  colTxt:SetText("收")
  colBtn:SetScript("OnClick", function()
    if S.dragMode then return end
    H.CloseReadiness()
    H.CloseSlideRail(false)
    Core.Prefs.cbCollapsed = true
    Core.MarkPrefsDirty()
    M.RefreshBarState()
    M.ApplyBarPosition()
  end)
  W.collapseBtn = colBtn

  -- 情境自动浮现：队友阵亡救援键（停靠在主条左侧，全员存活时自动隐藏）
  local rescue = CreateFrame("Button", "AnillaCleanBotRescueBtn", root)
  rescue:SetSize(84, 52)
  rescue:SetPoint("RIGHT", root, "LEFT", -6, 0)
  rescue:SetBackdrop(UI.BACKDROP_INSET)
  rescue:SetBackdropColor(0.45, 0.09, 0.08, 0.97)
  rescue:SetBackdropBorderColor(1.0, 0.45, 0.25, 1)
  local rIc = rescue:CreateTexture(nil, "ARTWORK")
  rIc:SetSize(26, 26)
  rIc:SetPoint("LEFT", rescue, "LEFT", 6, 0)
  rIc:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  rescue.icon = rIc
  local rTx = rescue:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(rTx, 13)
  rTx:SetPoint("LEFT", rIc, "RIGHT", 4, 0)
  rTx:SetTextColor(1.0, 0.88, 0.20)
  rescue.label = rTx
  rescue:SetScript("OnClick", function()
    if S.deadReleased then
      S.deadReleased = false
      H.SendGroupCmd("revive", "从尸体处复活全部机器人")
    else
      S.deadReleased = true
      H.SendGroupCmd("release", "已令阵亡机器人释放灵魂")
    end
    M.RefreshBarState()
  end)
  rescue:Hide()
  W.rescueBtn = rescue

  -- 折叠态：46×46 半透明战术状态球（单人无队默认呈现，轻点展开 / 划选快捷 4 核）
  local orb = CreateFrame("Button", "AnillaCleanBotOrb", root)
  orb:SetSize(46, 46)
  orb:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
  orb:SetBackdrop(UI.BACKDROP_INSET)
  orb:SetBackdropColor(0.10, 0.09, 0.08, 0.94)
  orb:SetBackdropBorderColor(0.75, 0.65, 0.45, 1)
  if orb.SetHitRectInsets then orb:SetHitRectInsets(-4, -4, -4, -4) end

  local oIc = orb:CreateTexture(nil, "ARTWORK")
  oIc:SetSize(34, 34)
  oIc:SetPoint("CENTER", orb, "CENTER", 0, 0)
  oIc:SetTexture("Interface\\Icons\\INV_Misc_Wrench_01")
  oIc:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  orb.icon = oIc

  local oCntBg = orb:CreateTexture(nil, "OVERLAY")
  oCntBg:SetSize(18, 15)
  oCntBg:SetPoint("BOTTOMRIGHT", orb, "BOTTOMRIGHT", -2, 2)
  oCntBg:SetTexture("Interface\\Buttons\\WHITE8X8")
  oCntBg:SetVertexColor(0.56, 0.09, 0.09, 0.95)
  orb.cntBg = oCntBg

  local oCnt = orb:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(oCnt, 11)
  oCnt:SetPoint("CENTER", oCntBg, "CENTER", 0, 0)
  oCnt:SetTextColor(1.0, 0.92, 0.45)
  orb.cnt = oCnt

  local orbQuickSubs = {
    { id = "attack",  label = "全体集火", icon = ATK_BASE,                                 desc = "命令全队攻击当前目标" },
    { id = "pull",    label = "坦克开怪", icon = "Interface\\Icons\\Ability_Hunter_Misdirection", desc = "坦克开怪拉取目标" },
    { id = "summon",  label = "召唤集合", icon = "Interface\\Icons\\Spell_Arcane_TeleportStormwind", desc = "召唤全队到身边" },
    { id = "runaway", label = "全队逃跑", icon = "Interface\\Icons\\Ability_Rogue_Sprint", desc = "远离敌人(脱战自动恢复)" },
    { id = "passive", label = "切换被动", icon = "Interface\\Icons\\Spell_Nature_Sleep",   desc = "一键停火 / 恢复作战" },
  }
  H.WireTripleGesture(orb, function()
    return "_orb", orbQuickSubs
  end, function()
    Core.Prefs.cbCollapsed = false
    Core.MarkPrefsDirty()
    M.RefreshBarState()
    M.ApplyBarPosition()
  end)
  orb:Hide()
  W.orb = orb

  -- 60fps 单指拖动手柄（AnillaAddonDrag 前缀命中 Rust pointer.rs direct_drag=true）
  local dragOv = CreateFrame("Button", "AnillaAddonDragCleanBot", root)
  dragOv:SetAllPoints(root)
  dragOv:SetFrameLevel(root:GetFrameLevel() + 12)
  dragOv:SetMovable(false)
  dragOv:EnableMouse(true)
  dragOv:SetBackdrop(UI.BACKDROP_INSET)
  dragOv:SetBackdropColor(0.18, 0.36, 0.62, 0.48)
  dragOv:SetBackdropBorderColor(1.0, 0.85, 0.15, 1)
  local dTxt = dragOv:CreateFontString(nil, "OVERLAY")
  H.ApplyCrispFont(dTxt, 14)
  dTxt:SetPoint("CENTER", dragOv, "CENTER", 0, 0)
  dTxt:SetTextColor(1.0, 0.92, 0.35)
  dTxt:SetText("单指按住拖动指挥条位置")

  local doneBar = CreateFrame("Frame", nil, dragOv)
  doneBar:SetSize(250, 34)
  doneBar:SetPoint("BOTTOM", dragOv, "TOP", 0, 6)
  local btnLock = UI.CreateButton(doneBar, "保存锁定", 96, 32, function() M.SetDragMode(false) end, { fontSize = 13 })
  btnLock:SetPoint("LEFT", doneBar, "LEFT", 0, 0)
  local btnChat = UI.CreateButton(doneBar, "归位聊天框右上", 136, 32, function()
    Core.Prefs.cbDock = "chat"
    Core.MarkPrefsDirty()
    M.ApplyBarPosition()
    M.SetDragMode(false)
    UI.Toast("已归位至聊天框右上", 1.0, 0.85, 0.2)
  end, { fontSize = 13 })
  btnChat:SetPoint("LEFT", btnLock, "RIGHT", 8, 0)

  local dragTick = CreateFrame("Frame", nil, dragOv)
  dragTick:Hide()
  local dragOffX, dragOffY = 0, 0
  dragOv:SetScript("OnMouseDown", function(_, mb)
    if mb ~= "LeftButton" then return end
    local ux, uy = H.GetUiCursor()
    local sc = (root.GetScale and root:GetScale()) or 1
    dragOffX = ux - (root:GetLeft() or 0) * sc
    dragOffY = uy - (root:GetBottom() or 0) * sc
    dragTick:SetScript("OnUpdate", function()
      local cx, cy = H.GetUiCursor()
      local uiW, uiH = H.GetUiSize()
      local sc = root:GetScale() or 1
      local rw = (root:GetWidth() or 346) * sc
      local rh = (root:GetHeight() or 56) * sc
      local nx = math.max(24, math.min(uiW - rw - 24, cx - dragOffX))
      local ny = math.max(18, math.min(uiH - rh - 26, cy - dragOffY))
      Core.Prefs.cbDock = "custom"
      Core.Prefs.cbCustomX = nx
      Core.Prefs.cbCustomY = ny
      root:ClearAllPoints()
      root:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", nx / sc, ny / sc)
    end)
    dragTick:Show()
  end)
  dragOv:SetScript("OnMouseUp", function()
    dragTick:SetScript("OnUpdate", nil)
    dragTick:Hide()
    Core.MarkPrefsDirty()
  end)
  dragOv:Hide()
  W.dragOv = dragOv
end

--------------------------------------------------------------------------------
-- 8. 位置定位、状态刷新与大面板退让
--------------------------------------------------------------------------------
function M.SetDragMode(on)
  S.dragMode = on and true or false
  if S.dragMode then
    H.CloseReadiness()
    H.CloseSlideRail(false)
    Core.Prefs.cbCollapsed = false
    M.RefreshBarState()
    M.ApplyBarPosition()
  end
  if W.dragOv then
    if S.dragMode then W.dragOv:Show() else W.dragOv:Hide() end
  end
end

function M.ApplyBarPosition()
  local root = W.root
  if not root then return end
  local sc = tonumber(Core.Prefs.cbScale) or 1.0
  if sc < 0.80 then sc = 0.80 elseif sc > 1.30 then sc = 1.30 end
  root:SetScale(sc)

  local collapsed = Core.Prefs.cbCollapsed and not S.dragMode
  local barW = collapsed and 46 or 346
  local barH = collapsed and 46 or 56
  root:SetSize(barW, barH)

  local uiW, uiH = H.GetUiSize()
  local dock = Core.Prefs.cbDock or "chat"
  local left, bottom

  if dock == "chat" then
    -- ★ 定案默认位：聊天框右上（底边紧贴 ChatBar 顶沿上方 6px，右边对齐 ChatBar 右沿）
    local cr = S.chatRect
    left = (cr.right or 968) - barW * sc
    bottom = (cr.top or 136) + 6
  elseif dock == "right" then
    left = uiW - 56 - barW * sc
    bottom = 394
  elseif dock == "left" then
    left = 46
    bottom = 328
  elseif dock == "top" then
    left = (uiW - barW * sc) * 0.5
    bottom = uiH - 34 - barH * sc
  else -- custom
    left = tonumber(Core.Prefs.cbCustomX) or ((S.chatRect.right or 968) - barW * sc)
    bottom = tonumber(Core.Prefs.cbCustomY) or ((S.chatRect.top or 136) + 6)
  end

  left = math.max(18, math.min(uiW - barW * sc - 18, left))
  bottom = math.max(16, math.min(uiH - barH * sc - 26, bottom))

  root:ClearAllPoints()
  root:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left / sc, bottom / sc)
end

function M.RefreshBarState()
  if not W.root then return end
  if not H.HasCleanBot() or Core.Prefs.cbEnabled == false or Core.Prefs.cbUseMobile == false then
    W.root:Hide()
    return
  end
  if S.modalYield or ANILLA_EDIT_MODE then
    H.CloseReadiness()
    H.CloseSlideRail(false)
    W.root:Hide()
    return
  end

  H.ScanGroupStatus()
  local inGroup = H.IsInGroup()

  -- 进队/离队自动形态切换：单人无队自动折叠为半透明状态球，进队自动展开 5 核！
  if S.wasGrouped ~= inGroup then
    S.wasGrouped = inGroup
    if not inGroup then
      Core.Prefs.cbCollapsed = true
    else
      Core.Prefs.cbCollapsed = false
    end
  end

  local collapsed = Core.Prefs.cbCollapsed and not S.dragMode
  local passive = H.IsPassiveActive()
  local moveMode = H.GetActiveMovement()
  local hasTarget = UnitExists and UnitExists("target")
  local inCombat = UnitAffectingCombat and UnitAffectingCombat("player")

  W.root:Show()
  if collapsed then
    W.dock:Hide()
    W.rescueBtn:Hide()
    W.orb:Show()
    -- 单人状态球呈清爽半透明（0.58），组队手动折叠呈清晰态（0.92）
    W.orb:SetAlpha(inGroup and 0.94 or 0.58)
    if not inGroup then
      W.orb:SetBackdropBorderColor(0.76, 0.68, 0.50, 1)
      W.orb.icon:SetTexture("Interface\\Icons\\INV_Misc_Wrench_01")
      W.orb.cntBg:Hide()
      W.orb.cnt:Hide()
    else
      W.orb.cntBg:Show()
      W.orb.cnt:Show()
      W.orb.cnt:SetText(tostring(S.groupCount))
      if passive then
        W.orb:SetBackdropBorderColor(1.0, 0.34, 0.20, 1)
        W.orb.icon:SetTexture("Interface\\Icons\\Spell_Nature_Sleep")
      elseif moveMode == "runaway" then
        W.orb:SetBackdropBorderColor(0.24, 0.72, 1.0, 1)
        W.orb.icon:SetTexture("Interface\\Icons\\Ability_Rogue_Sprint")
      elseif moveMode == "stay" then
        W.orb:SetBackdropBorderColor(0.95, 0.72, 0.16, 1)
        W.orb.icon:SetTexture("Interface\\Icons\\Spell_Nature_TimeStop")
      else
        W.orb:SetBackdropBorderColor(0.22, 0.80, 0.42, 1)
        W.orb.icon:SetTexture("Interface\\Icons\\Ability_Hunter_BeastSoothe")
      end
    end
    M.ApplyBarPosition()
    return
  end

  W.orb:Hide()
  W.dock:Show()
  W.dock:SetAlpha(1.0)

  for i = 1, 5 do
    local b = W.slotBtns[i]
    local sid = S.slots[i] or DEFAULT_SLOTS[i]
    local meta = SLOT_CATALOG[sid] or SLOT_CATALOG.attack
    local lbl = meta.label
    local tex = meta.icon
    local br, bg, bb = 0.55, 0.49, 0.41
    local kr, kg, kb = 0.13, 0.115, 0.10
    local tr, tg, tb = 0.96, 0.92, 0.84
    local desat = false

    if sid == "attack" then
      if hasTarget then br, bg, bb = 0.90, 0.74, 0.28 else desat = true end
    elseif sid == "pull" then
      if (not inCombat) and hasTarget then br, bg, bb = 0.90, 0.74, 0.28
      elseif inCombat then desat = true end
    elseif sid == "movement" then
      if moveMode == "runaway" then
        lbl = "逃跑"
        tex = "Interface\\Icons\\Ability_Rogue_Sprint"
        br, bg, bb = 0.24, 0.72, 1.0
        kr, kg, kb = 0.08, 0.20, 0.32
        tr, tg, tb = 0.65, 0.92, 1.0
      elseif moveMode == "stay" then
        lbl = "停留"
        tex = "Interface\\Icons\\Spell_Nature_TimeStop"
        br, bg, bb = 0.95, 0.72, 0.16
        kr, kg, kb = 0.24, 0.18, 0.07
        tr, tg, tb = 1.0, 0.90, 0.45
      else
        lbl = "跟随"
        tex = "Interface\\Icons\\Ability_Hunter_BeastSoothe"
        br, bg, bb = 0.22, 0.80, 0.42
      end
    elseif sid == "passive" then
      if passive then
        lbl = "被动中"
        br, bg, bb = 1.0, 0.34, 0.20
        kr, kg, kb = 0.42, 0.10, 0.07
        tr, tg, tb = 1.0, 0.82, 0.45
      else
        lbl = "被动"
        desat = true
      end
    end

    b.icon:SetTexture(tex)
    if b.icon.SetDesaturated then pcall(b.icon.SetDesaturated, b.icon, desat) end
    b.label:SetText(lbl)
    b.label:SetTextColor(tr, tg, tb)
    b:SetBackdropColor(kr, kg, kb, 0.96)
    b:SetBackdropBorderColor(br, bg, bb, 1)
    if meta.subs and #meta.subs > 0 then b.subDot:Show() else b.subDot:Hide() end
  end

  if W.moreBtn and W.moreBtn.manaDot then
    if (not inCombat) and S.lowMana then W.moreBtn.manaDot:Show() else W.moreBtn.manaDot:Hide() end
  end

  -- 脱战且有机器人阵亡时自动浮现高对比救援槽
  if inGroup and S.anyDead and not inCombat then
    if S.deadReleased then
      W.rescueBtn.icon:SetTexture("Interface\\Icons\\Spell_Holy_Resurrection")
      W.rescueBtn.label:SetText("复活")
    else
      W.rescueBtn.icon:SetTexture("Interface\\Icons\\Spell_Holy_GuardianSpirit")
      W.rescueBtn.label:SetText("释放")
    end
    W.rescueBtn:Show()
  else
    W.rescueBtn:Hide()
  end

  M.ApplyBarPosition()
end

--------------------------------------------------------------------------------
-- 9. CleanBot 零侵入接管钩子 + 外部公开控制接口
--------------------------------------------------------------------------------
function M.ApplyModeSwitch()
  local stockBar = _G.CleanBotActionBarFrame
  local useMobile = (Core.Prefs.cbUseMobile ~= false)
  if stockBar then
    if useMobile then
      stockBar:Hide()
    elseif Core.Prefs.cbEnabled ~= false then
      stockBar:Show()
    end
  end
  M.RefreshBarState()
end

function M.ToggleCollapsed()
  if not H.HasCleanBot() then return end
  Core.Prefs.cbCollapsed = not Core.Prefs.cbCollapsed
  Core.MarkPrefsDirty()
  M.RefreshBarState()
  M.ApplyBarPosition()
end

function M.ToggleEnabled()
  if not H.HasCleanBot() then return end
  Core.Prefs.cbEnabled = not (Core.Prefs.cbEnabled ~= false)
  Core.Prefs.cbUseMobile = true
  Core.MarkPrefsDirty()
  M.ApplyModeSwitch()
  UI.Toast(Core.Prefs.cbEnabled and "CleanBot 手游指挥条已开启" or "CleanBot 手游指挥条已隐藏", 1.0, 0.85, 0.2)
end

function M.CycleDock()
  local cur = Core.Prefs.cbDock or "chat"
  local nextDock = "chat"
  for i, d in ipairs(DOCK_ORDER) do
    if d == cur then
      nextDock = DOCK_ORDER[(i % #DOCK_ORDER) + 1]
      break
    end
  end
  Core.Prefs.cbDock = nextDock
  Core.MarkPrefsDirty()
  M.ApplyBarPosition()
  UI.Toast("CleanBot 指挥条停靠：" .. (DOCK_LABEL[nextDock] or nextDock), 1.0, 0.85, 0.2)
end

function M.SyncFromPrefs()
  S.slots = H.ParseSlotsPref(Core.Prefs.cbSlots)
  if S.booted then
    M.ApplyModeSwitch()
    M.ApplyBarPosition()
  end
end

-- 静默隐藏原版 32px 动作条并锁定其 OnShow（独立追踪 hookedStockBar，防止加载时序先于 CleanBot/ActionBar.lua）
local function suppressStockBar()
  local stockBar = _G.CleanBotActionBarFrame
  if not stockBar then return false end
  if not stockBar._anillaMobileHooked then
    stockBar._anillaMobileHooked = true
    stockBar:HookScript("OnShow", function(self)
      if Core.Prefs.cbUseMobile ~= false then
        self:Hide()
      end
    end)
  end
  S.hookedStockBar = true
  if Core.Prefs.cbUseMobile ~= false then
    stockBar:Hide()
  end
  return true
end

local function hookCleanBotRuntime()
  suppressStockBar()
  if S.hookedCleanBot or not H.HasCleanBot() then return end
  local ns = H.GetNS()
  S.hookedCleanBot = true

  -- 双向联动 CleanBot 设置页签的「显示动作条」与「动作条编辑模式」
  if type(ns.CB_SetActionBarShown) == "function" then
    local origSetShown = ns.CB_SetActionBarShown
    ns.CB_SetActionBarShown = function(on)
      origSetShown(on)
      if Core.Prefs.cbUseMobile ~= false then
        Core.Prefs.cbEnabled = on and true or false
        Core.MarkPrefsDirty()
        suppressStockBar()
        M.RefreshBarState()
      end
    end
  end
  if type(ns.CB_SetActionBarEditMode) == "function" then
    local origSetEdit = ns.CB_SetActionBarEditMode
    ns.CB_SetActionBarEditMode = function(on)
      if Core.Prefs.cbUseMobile ~= false then
        origSetEdit(false)
        suppressStockBar()
        M.SetDragMode(on and true or false)
        return
      end
      origSetEdit(on)
    end
  end

  -- 注册进 CleanBot 命令状态刷新回调，主窗口切换被动/走位时实时同步手游条！
  if type(ns.commandRefreshers) == "table" then
    ns.commandRefreshers[#ns.commandRefreshers + 1] = function()
      M.RefreshBarState()
    end
  end
end

-- 挂载 11_chat.lua 聊天框实时坐标与大面板退让钩子
local function hookChatAndYield()
  if type(UI.PositionHudChatTicker) == "function" and not UI._anillaCbChatHooked then
    UI._anillaCbChatHooked = true
    local origPos = UI.PositionHudChatTicker
    UI.PositionHudChatTicker = function(cx, cy, cw, ch, sw, sh, uiW, uiH, force)
      origPos(cx, cy, cw, ch, sw, sh, uiW, uiH, force)
      if sw and sw > 1 and sh and sh > 1 and uiW and uiH then
        local sx = uiW / sw
        local sy = uiH / sh
        local leftUi = cx * sx
        local rightUi = (cx + cw) * sx
        local bottomUi = (sh - (cy + ch)) * sy
        local topUi = (sh - cy) * sy
        local cr = S.chatRect
        if math.abs(cr.right - rightUi) >= 0.75 or math.abs(cr.top - topUi) >= 0.75 then
          S.chatRect = { left = leftUi, right = rightUi, bottom = bottomUi, top = topUi, w = rightUi - leftUi, h = topUi - bottomUi }
          if S.booted and (Core.Prefs.cbDock or "chat") == "chat" then
            M.ApplyBarPosition()
          end
        end
      end
    end
  end

  if type(UI.SyncHudChatTicker) == "function" and not UI._anillaCbYieldHooked then
    UI._anillaCbYieldHooked = true
    local origSync = UI.SyncHudChatTicker
    UI.SyncHudChatTicker = function(forceModalOpen)
      origSync(forceModalOpen)
      local modalOpen
      if forceModalOpen ~= nil then
        modalOpen = forceModalOpen and true or false
      else
        modalOpen = (ANILLA_HAS_MODAL_PANEL and ANILLA_HAS_MODAL_PANEL()) and true or false
      end
      local chatPanelShown = (_G.AnillaChatFrame and _G.AnillaChatFrame:IsShown()) and true or false
      local nextYield = modalOpen or chatPanelShown or (ANILLA_EDIT_MODE and true or false)
      if nextYield ~= S.modalYield then
        S.modalYield = nextYield
        if S.booted then M.RefreshBarState() end
      end
    end
  end
end

--------------------------------------------------------------------------------
-- 10. 启动与事件驱动循环
--------------------------------------------------------------------------------
local function tryBoot()
  if S.booted then
    hookCleanBotRuntime()
    M.ApplyModeSwitch()
    return
  end
  if not H.HasCleanBot() then return end
  S.booted = true
  S.slots = H.ParseSlotsPref(Core.Prefs.cbSlots)
  buildBarUi()
  hookCleanBotRuntime()
  M.ApplyModeSwitch()
end

hookChatAndYield()

local evFrame = CreateFrame("Frame", "AnillaCleanBotDriver")
evFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
evFrame:RegisterEvent("PARTY_MEMBERS_CHANGED")
evFrame:RegisterEvent("RAID_ROSTER_UPDATE")
evFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
evFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
evFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
evFrame:RegisterEvent("UNIT_HEALTH")
evFrame:RegisterEvent("UNIT_MANA")

local refreshQueued = false
local delayElapsed = 0
local bootTimer = 0
local bootChecks = 0

evFrame:SetScript("OnUpdate", function(_, dt)
  if not S.booted or not S.hookedCleanBot or not S.hookedStockBar then
    bootTimer = bootTimer + dt
    if bootTimer >= 0.45 then
      bootTimer = 0
      bootChecks = bootChecks + 1
      tryBoot()
      if bootChecks >= 10 and not H.HasCleanBot() then
        -- 玩家未安装 CleanBot：彻底休眠零开销
        evFrame:SetScript("OnUpdate", nil)
      end
    end
  end
  if refreshQueued then
    delayElapsed = delayElapsed + dt
    if delayElapsed >= 0.18 then
      refreshQueued = false
      delayElapsed = 0
      if S.booted then M.RefreshBarState() end
    end
  end
end)

evFrame:SetScript("OnEvent", function(_, ev, unit)
  if ev == "PLAYER_ENTERING_WORLD" then
    bootTimer = 0
    bootChecks = 0
    tryBoot()
    return
  end
  if not S.booted then return end
  if ev == "PLAYER_REGEN_DISABLED" then
    H.CloseReadiness()
    M.RefreshBarState()
  elseif ev == "PLAYER_REGEN_ENABLED" or ev == "PLAYER_TARGET_CHANGED"
    or ev == "PARTY_MEMBERS_CHANGED" or ev == "RAID_ROSTER_UPDATE"
  then
    M.RefreshBarState()
  elseif ev == "UNIT_HEALTH" or ev == "UNIT_MANA" then
    if unit and (string.sub(unit, 1, 5) == "party" or string.sub(unit, 1, 4) == "raid") then
      refreshQueued = true
    end
  end
end)
