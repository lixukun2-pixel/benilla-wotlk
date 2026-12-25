-- DRWOW Mobile UI · 11 聊天系统整体重构（底中纯文字滚动 HUD + 按 ▲ 展开独立 AnillaChatFrame）
-- 规则：纯原生 3.3.5a API（零插件依赖）、纯手机横屏触控、纯正暴雪 3.3.5a 原版石铁暗红视觉风格。
-- 架构：
--   1. 将原版 ChatFrame1 / ChatFrame2 / GeneralDockManager / 综合与战斗记录页签 / 边框彻底离屏静默运行为事件管线；
--   2. 游戏内底中原有古铜框体（HudGroup::ChatBar）内部仅绘制无框纯文字滚动层 AnillaHudChatTicker（零杂物、穿透点击）；
--   3. 点击底中 ▲ 展开箭头，拉起全新独立聊天面板 AnillaChatFrame（7 频道导航 + 200条历史滑屏 + 免/切频 + 常用短语 + 语音直发 + 软键盘防遮挡）。

if ANILLA_MOBILE_CHAT_BOOTED then return end
ANILLA_MOBILE_CHAT_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

--------------------------------------------------------------------------------
-- 1. 常量配置与运行时状态表（收敛 local 数量，远低于 Lua 5.1 的 200 上限）
--------------------------------------------------------------------------------
local MAX_BUF = 200
local MAX_TICKER = 40

local TABS = {
  { id = "all",     label = "全部综合",    r = 1.00, g = 0.82, b = 0.00 },
  { id = "group",   label = "小队 / 团队", r = 1.00, g = 0.50, b = 0.00 },
  { id = "guild",   label = "公会",        r = 0.25, g = 1.00, b = 0.25 },
  { id = "whisper", label = "密语",        r = 1.00, g = 0.50, b = 1.00 },
  { id = "world",   label = "世界 / 交易", r = 1.00, g = 0.75, b = 0.75 },
  { id = "system",  label = "系统 / 拾取", r = 1.00, g = 1.00, b = 0.00 },
  { id = "combat",  label = "战斗记录",    r = 0.86, g = 0.36, b = 0.30 },
}

local QUICK_PHRASES = {
  "开怪", "等回蓝", "救我", "111", "拉我", "谢谢", "稍等", "打断",
}

local PRESET_CHANNELS = {
  "大脚世界频道", "寻求组队", "综合", "交易",
}

local EVENT_TO_TAB = {
  CHAT_MSG_SAY = "world",
  CHAT_MSG_YELL = "world",
  CHAT_MSG_EMOTE = "world",
  CHAT_MSG_TEXT_EMOTE = "world",
  CHAT_MSG_CHANNEL = "world",
  CHAT_MSG_PARTY = "group",
  CHAT_MSG_PARTY_LEADER = "group",
  CHAT_MSG_PARTY_GUIDE = "group",
  CHAT_MSG_RAID = "group",
  CHAT_MSG_RAID_LEADER = "group",
  CHAT_MSG_RAID_WARNING = "group",
  CHAT_MSG_BATTLEGROUND = "group",
  CHAT_MSG_BATTLEGROUND_LEADER = "group",
  CHAT_MSG_GUILD = "guild",
  CHAT_MSG_OFFICER = "guild",
  CHAT_MSG_GUILD_ACHIEVEMENT = "guild",
  CHAT_MSG_WHISPER = "whisper",
  CHAT_MSG_WHISPER_INFORM = "whisper",
  CHAT_MSG_AFK = "whisper",
  CHAT_MSG_DND = "whisper",
  CHAT_MSG_SYSTEM = "system",
  CHAT_MSG_LOOT = "system",
  CHAT_MSG_MONEY = "system",
  CHAT_MSG_COMBAT_XP_GAIN = "system",
  CHAT_MSG_COMBAT_HONOR_GAIN = "system",
  CHAT_MSG_COMBAT_FACTION_CHANGE = "system",
  CHAT_MSG_SKILL = "system",
  CHAT_MSG_ACHIEVEMENT = "system",
  CHAT_MSG_MONSTER_SAY = "system",
  CHAT_MSG_MONSTER_YELL = "system",
  CHAT_MSG_MONSTER_EMOTE = "system",
  CHAT_MSG_MONSTER_WHISPER = "system",
  CHAT_MSG_RAID_BOSS_EMOTE = "group",
  CHAT_MSG_RAID_BOSS_WHISPER = "group",
  CHAT_MSG_CHANNEL_NOTICE = "system",
  CHAT_MSG_CHANNEL_NOTICE_USER = "system",
  CHAT_MSG_IGNORED = "system",
}

local SEND_COLORS = {
  SAY          = { 1.00, 1.00, 1.00, "说" },
  PARTY        = { 0.67, 0.67, 1.00, "小队" },
  RAID         = { 1.00, 0.50, 0.00, "团队" },
  BATTLEGROUND = { 1.00, 0.50, 0.00, "战场" },
  GUILD        = { 0.25, 1.00, 0.25, "公会" },
  WHISPER      = { 1.00, 0.50, 1.00, "密语" },
  CHANNEL      = { 1.00, 0.75, 0.75, "世界" },
}

local S = {
  fontSize = tonumber(ANILLA_CHAT_FONT_SIZE) or 15,
  showTimestamps = (ANILLA_CHAT_TIMESTAMPS ~= false),
  activeTab = (type(ANILLA_CHAT_LAST_TAB) == "string" and ANILLA_CHAT_LAST_TAB) or "all",
  sendType = (type(ANILLA_CHAT_SEND_TYPE) == "string" and ANILLA_CHAT_SEND_TYPE) or "SAY",
  whisperTarget = nil,
  channelTargetNum = 1,
  channelTargetName = "综合",
  buffers = {},
  unread = {},
  whisperContacts = {},
  lastEvent = nil,
  scrolledUnread = 0,
  phrasesOpen = false,
  chanMgrOpen = false,
  worldPickerOpen = false,
  dockLifted = false,
  playerActionTarget = nil,
  lastTickerRect = nil,
  hidingStock = false,
  ticker = nil,
  panel = nil,
  quickBar = nil,
}

for _, t in ipairs(TABS) do
  S.buffers[t.id] = {}
  S.unread[t.id] = 0
end

--------------------------------------------------------------------------------
-- 2. 工具函数：短前缀格式化、频道探测、密语联系人与发送管线
--------------------------------------------------------------------------------
local H = {}

function H.Trim(str)
  if type(str) ~= "string" then return "" end
  return (string.gsub(string.gsub(str, "^%s+", ""), "%s+$", ""))
end

function H.SafeTimePrefix()
  if type(date) == "function" then
    local ok, ts = pcall(date, "[%H:%M] ")
    if ok and type(ts) == "string" and ts ~= "" then
      return ts
    end
  end
  return ""
end

function H.ShortenForTicker(msg)
  if type(msg) ~= "string" then return "" end
  local s = msg
  s = string.gsub(s, "%[团队领袖%]", "[团]")
  s = string.gsub(s, "%[团队警报%]", "[警]")
  s = string.gsub(s, "%[团队%]", "[团]")
  s = string.gsub(s, "%[小队队长%]", "[队]")
  s = string.gsub(s, "%[小队%]", "[队]")
  s = string.gsub(s, "%[战场领袖%]", "[战]")
  s = string.gsub(s, "%[战场%]", "[战]")
  s = string.gsub(s, "%[公会%]", "[会]")
  s = string.gsub(s, "%[官员%]", "[官]")
  s = string.gsub(s, "%[(%d+)%.%s*大脚世界频道%]", "[世]")
  s = string.gsub(s, "%[(%d+)%.%s*综合[^%]]*%]", "[综]")
  s = string.gsub(s, "%[(%d+)%.%s*交易[^%]]*%]", "[交]")
  s = string.gsub(s, "%[(%d+)%.%s*寻求组队[^%]]*%]", "[组]")
  s = string.gsub(s, "%[Raid Leader%]", "[团]")
  s = string.gsub(s, "%[Raid%]", "[团]")
  s = string.gsub(s, "%[Party Leader%]", "[队]")
  s = string.gsub(s, "%[Party%]", "[队]")
  s = string.gsub(s, "%[Guild%]", "[会]")
  return s
end

function H.IsInBg()
  if IsInInstance then
    local ok, inInst, instType = pcall(IsInInstance)
    if ok and inInst and (instType == "pvp" or instType == "arena") then
      return true
    end
  end
  return (GetNumBattlefieldScores and (GetNumBattlefieldScores() or 0) > 0) and true or false
end

function H.IsInRaid()
  return (GetNumRaidMembers and (GetNumRaidMembers() or 0) > 0) and true or false
end

function H.IsInParty()
  return (GetNumPartyMembers and (GetNumPartyMembers() or 0) > 0) and true or false
end

function H.IsInGuildNow()
  return (IsInGuild and IsInGuild()) and true or false
end

function H.ListJoinedChannels()
  local list = {}
  if not GetChannelList then return list end
  local ok, raw = pcall(function() return { GetChannelList() } end)
  if not ok or type(raw) ~= "table" then return list end
  local i = 1
  while i <= #raw do
    local num = tonumber(raw[i])
    local name = raw[i + 1]
    if num and type(name) == "string" and name ~= "" then
      list[#list + 1] = { num = num, name = name }
      i = i + 2
    else
      i = i + 1
    end
  end
  return list
end

function H.PickBestWorldChannel()
  local chans = H.ListJoinedChannels()
  if #chans == 0 then return nil, nil end
  -- 优先保留当前已选频道
  for _, c in ipairs(chans) do
    if c.num == S.channelTargetNum then
      S.channelTargetName = c.name
      return c.num, c.name
    end
  end
  -- 次优选择世界/交易/综合
  for _, c in ipairs(chans) do
    if string.find(c.name, "世界", 1, true) or string.find(string.lower(c.name), "world", 1, true) then
      S.channelTargetNum = c.num
      S.channelTargetName = c.name
      return c.num, c.name
    end
  end
  S.channelTargetNum = chans[1].num
  S.channelTargetName = chans[1].name
  return chans[1].num, chans[1].name
end

function H.ShortName(name, maxBytes)
  if type(name) ~= "string" or name == "" then return "" end
  local base = string.match(name, "^([^%-]+)") or name
  maxBytes = maxBytes or 12
  if #base <= maxBytes then return base end
  -- 避免截断 UTF-8 多字节中文字符
  local i = 1
  local lastOk = 1
  while i <= #base and i <= maxBytes do
    local b = string.byte(base, i)
    local step = 1
    if b >= 240 then step = 4
    elseif b >= 224 then step = 3
    elseif b >= 192 then step = 2 end
    if i + step - 1 <= maxBytes then
      lastOk = i + step - 1
    end
    i = i + step
  end
  return string.sub(base, 1, lastOk)
end

function H.PushWhisperContact(name)
  if type(name) ~= "string" or name == "" then return end
  local clean = H.Trim(name)
  if clean == "" then return end
  local myName = UnitName and UnitName("player") or nil
  if myName and clean == myName then return end
  for idx = #S.whisperContacts, 1, -1 do
    if S.whisperContacts[idx] == clean then
      table.remove(S.whisperContacts, idx)
    end
  end
  table.insert(S.whisperContacts, 1, clean)
  while #S.whisperContacts > 5 do
    table.remove(S.whisperContacts)
  end
  if not S.whisperTarget or S.whisperTarget == "" then
    S.whisperTarget = clean
  end
end

function H.ResolveSendChannel(wantType, allowFallback)
  local ct = wantType or S.sendType or "SAY"
  local target = nil
  if ct == "RAID" or ct == "BATTLEGROUND" then
    if H.IsInBg() then
      ct = "BATTLEGROUND"
    elseif H.IsInRaid() then
      ct = "RAID"
    elseif allowFallback and H.IsInParty() then
      ct = "PARTY"
    elseif allowFallback then
      ct = "SAY"
    else
      return nil, nil, "当前不在团队或战场中"
    end
  elseif ct == "PARTY" then
    if not H.IsInParty() then
      if H.IsInRaid() then
        ct = "RAID"
      elseif allowFallback then
        ct = "SAY"
      else
        return nil, nil, "当前未加入小队"
      end
    end
  elseif ct == "GUILD" then
    if not H.IsInGuildNow() then
      if allowFallback then
        ct = "SAY"
      else
        return nil, nil, "当前未加入公会"
      end
    end
  elseif ct == "WHISPER" then
    target = S.whisperTarget
    if (not target or target == "") and #S.whisperContacts > 0 then
      target = S.whisperContacts[1]
      S.whisperTarget = target
    end
    if not target or target == "" then
      if allowFallback then
        ct = "SAY"
        target = nil
      else
        return nil, nil, "暂无密语对象，请在聊天中轻点玩家名发起密语"
      end
    end
  elseif ct == "CHANNEL" then
    local cnum = H.PickBestWorldChannel()
    if cnum then
      target = cnum
    elseif allowFallback then
      ct = "SAY"
      target = nil
    else
      return nil, nil, "尚未加入任何公共频道，请点左侧「频道管理」加入"
    end
  else
    ct = "SAY"
  end
  return ct, target, nil
end

function H.GetSendBadge()
  local ct = S.sendType or "SAY"
  if ct == "RAID" and H.IsInBg() then ct = "BATTLEGROUND" end
  local info = SEND_COLORS[ct] or SEND_COLORS.SAY
  local label = info[4]
  if ct == "WHISPER" then
    if S.whisperTarget and S.whisperTarget ~= "" then
      label = "密:" .. H.ShortName(S.whisperTarget, 9)
    else
      label = "密语"
    end
  elseif ct == "CHANNEL" then
    local cnum, cname = H.PickBestWorldChannel()
    if cnum and cname then
      label = cnum .. "." .. H.ShortName(cname, 6)
    else
      label = "世界"
    end
  end
  return "[" .. label .. "]", info[1], info[2], info[3]
end

function H.ExecuteSlashCommand(line)
  local stockEb = ChatFrame1EditBox or ChatFrameEditBox
  if stockEb and ChatEdit_SendText then
    local ok = pcall(function()
      stockEb:SetText(line)
      ChatEdit_SendText(stockEb, 0)
      stockEb:SetText("")
    end)
    if ok then return true end
  end
  -- 兜底解析常用斜杠指令
  local cmd, rest = string.match(line, "^(/%S+)%s*(.*)$")
  if not cmd then return false end
  local low = string.lower(cmd)
  if low == "/reload" or low == "/rl" then
    if ReloadUI then pcall(ReloadUI) end
    return true
  elseif low == "/s" or low == "/say" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "SAY") end
    return true
  elseif low == "/y" or low == "/yell" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "YELL") end
    return true
  elseif low == "/p" or low == "/party" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "PARTY") end
    return true
  elseif low == "/ra" or low == "/raid" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "RAID") end
    return true
  elseif low == "/rw" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "RAID_WARNING") end
    return true
  elseif low == "/bg" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "BATTLEGROUND") end
    return true
  elseif low == "/g" or low == "/guild" then
    if rest ~= "" and SendChatMessage then pcall(SendChatMessage, rest, "GUILD") end
    return true
  elseif low == "/w" or low == "/whisper" or low == "/tell" then
    local who, body = string.match(rest, "^(%S+)%s+(.+)$")
    if who and body and SendChatMessage then
      S.whisperTarget = who
      H.PushWhisperContact(who)
      pcall(SendChatMessage, body, "WHISPER", nil, who)
      return true
    end
  elseif low == "/join" and rest ~= "" and JoinChannelByName then
    pcall(JoinChannelByName, rest)
    return true
  elseif low == "/leave" and rest ~= "" and LeaveChannelByName then
    pcall(LeaveChannelByName, rest)
    return true
  end
  if SlashCmdList then
    for k, fn in pairs(SlashCmdList) do
      for idx = 1, 8 do
        local alias = _G["SLASH_" .. k .. idx]
        if not alias then break end
        if string.lower(alias) == low and type(fn) == "function" then
          pcall(fn, rest or "")
          return true
        end
      end
    end
  end
  return false
end

function H.SendText(rawMsg, allowFallback)
  local msg = H.Trim(rawMsg)
  if msg == "" then return false end
  if string.sub(msg, 1, 1) == "/" then
    return H.ExecuteSlashCommand(msg)
  end
  local ct, target, err = H.ResolveSendChannel(S.sendType, allowFallback)
  if not ct then
    if err and UI.Toast then UI.Toast(err, 1.0, 0.36, 0.30) end
    return false
  end
  if SendChatMessage then
    pcall(SendChatMessage, msg, ct, nil, target)
    return true
  end
  return false
end

function H.SetSendChannel(newType, whisperName, chanNum, chanName)
  if newType == "WHISPER" and whisperName and whisperName ~= "" then
    S.whisperTarget = whisperName
    H.PushWhisperContact(whisperName)
  elseif newType == "CHANNEL" and chanNum then
    S.channelTargetNum = chanNum
    if chanName and chanName ~= "" then
      S.channelTargetName = chanName
    end
  end
  S.sendType = newType or "SAY"
  ANILLA_CHAT_SEND_TYPE = S.sendType
  -- 同步给原版 ChatFrame1EditBox 属性，保持插件与外部接口一致
  pcall(function()
    local eb = ChatFrame1EditBox or ChatFrameEditBox
    if eb and eb.SetAttribute then
      eb:SetAttribute("chatType", S.sendType)
      if S.sendType == "WHISPER" and S.whisperTarget then
        eb:SetAttribute("tellTarget", S.whisperTarget)
      elseif S.sendType == "CHANNEL" and S.channelTargetNum then
        eb:SetAttribute("channelTarget", S.channelTargetNum)
      end
    end
  end)
  if H.RefreshSendControls then H.RefreshSendControls() end
  if H.RefreshQuickBarControls then H.RefreshQuickBarControls() end
end

--------------------------------------------------------------------------------
-- 3. 原版 ChatFrame 离屏隔离与纯文字 HUD 滚动层 AnillaHudChatTicker
--------------------------------------------------------------------------------
function H.SilenceStockFrame(f)
  if not f then return end
  pcall(function()
    f:Hide()
    f:SetAlpha(0)
    if f.EnableMouse then f:EnableMouse(false) end
    if f.HookScript and not f.__anillaChatSilent then
      f.__anillaChatSilent = true
      f:HookScript("OnShow", function(self)
        self:Hide()
      end)
    end
  end)
end

function H.HideAllStockChatChrome()
  if S.hidingStock then return end
  S.hidingStock = true
  pcall(function()
    -- 若用户安装了未裁剪版 DragonUI chatmods，温和关闭以免争夺原版聊天框锚点
    if UI.IsDuiActive and UI.IsDuiActive("chatmods") then
      local dui = _G.DragonUI
      if dui and type(dui.SetModuleEnabled) == "function" then
        pcall(dui.SetModuleEnabled, dui, "chatmods", false)
      end
    end

    H.SilenceStockFrame(GeneralDockManager)
    H.SilenceStockFrame(GeneralDockManagerOverflowButton)
    H.SilenceStockFrame(GeneralDockManagerScrollFrame)
    H.SilenceStockFrame(ChatFrameMenuButton)
    H.SilenceStockFrame(FriendsMicroButton)

    local maxWin = NUM_CHAT_WINDOWS or 10
    for i = 1, maxWin do
      local cf = _G["ChatFrame" .. i]
      if cf then
        if cf.SetClampedToScreen then cf:SetClampedToScreen(false) end
        if cf.SetAlpha then cf:SetAlpha(0) end
        if cf.EnableMouse then cf:EnableMouse(false) end
        if cf.EnableMouseWheel then cf:EnableMouseWheel(false) end
        if cf.SetHyperlinksEnabled then cf:SetHyperlinksEnabled(false) end
        -- 保持 ChatFrame1/ChatFrame2 逻辑存活以接收事件，但彻底移出屏幕且透明不可见
        if cf.ClearAllPoints and UIParent then
          cf:ClearAllPoints()
          cf:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", -3600, -3600)
          cf:SetSize(240, 120)
        end
      end
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "Tab"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "Background"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "ButtonFrame"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "ResizeButton"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "UpButton"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "DownButton"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "BottomButton"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "ButtonFrameUpButton"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "ButtonFrameDownButton"])
      H.SilenceStockFrame(_G["ChatFrame" .. i .. "ButtonFrameBottomButton"])
      if CHAT_FRAME_TEXTURES then
        for _, suf in ipairs(CHAT_FRAME_TEXTURES) do
          local tex = _G["ChatFrame" .. i .. suf]
          if tex then
            if tex.SetAlpha then tex:SetAlpha(0) end
            if tex.Hide then tex:Hide() end
          end
        end
      end
    end
  end)
  S.hidingStock = false
end

function H.EnsureHudTicker()
  if S.ticker then return S.ticker end
  local tk = CreateFrame("ScrollingMessageFrame", "AnillaHudChatTicker", UIParent)
  tk:SetFrameStrata("LOW")
  tk:SetFrameLevel(5)
  tk:EnableMouse(false)
  if tk.EnableMouseWheel then tk:EnableMouseWheel(false) end
  if tk.SetHyperlinksEnabled then tk:SetHyperlinksEnabled(false) end
  if tk.SetFont then pcall(tk.SetFont, tk, UI.FontPath(), 13.5, "") end
  if tk.SetShadowColor then pcall(tk.SetShadowColor, tk, 0, 0, 0, 0.96) end
  if tk.SetShadowOffset then pcall(tk.SetShadowOffset, tk, 1, -1) end
  if tk.SetJustifyH then pcall(tk.SetJustifyH, tk, "LEFT") end
  if tk.SetInsertMode then pcall(tk.SetInsertMode, tk, "BOTTOM") end
  if tk.SetMaxLines then pcall(tk.SetMaxLines, tk, MAX_TICKER) end
  if tk.SetFading then pcall(tk.SetFading, tk, true) end
  if tk.SetTimeVisible then pcall(tk.SetTimeVisible, tk, 90) end
  if tk.SetFadeDuration then pcall(tk.SetFadeDuration, tk, 4) end
  tk:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 420, 24)
  tk:SetSize(380, 90)
  tk:Show()
  S.ticker = tk
  return tk
end

function H.SyncTickerVisibility(forceModalOpen)
  local tk = S.ticker
  if not tk then return end
  local panelShown = (S.panel and S.panel:IsShown()) and true or false
  local modalOpen
  if forceModalOpen ~= nil then
    modalOpen = forceModalOpen and true or false
  else
    modalOpen = (ANILLA_HAS_MODAL_PANEL and ANILLA_HAS_MODAL_PANEL()) and true or false
  end
  if panelShown or modalOpen or ANILLA_EDIT_MODE then
    if tk:IsShown() then tk:Hide() end
  else
    if not tk:IsShown() then tk:Show() end
  end
end
UI.SyncHudChatTicker = H.SyncTickerVisibility

function UI.PositionHudChatTicker(cx, cy, cw, ch, sw, sh, uiW, uiH, force)
  H.HideAllStockChatChrome()
  local tk = H.EnsureHudTicker()
  if not sh or sh <= 1 or not sw or sw <= 1 then return end
  local sx = uiW / sw
  local sy = uiH / sh
  -- 顶部精准避让右上角 3 颗圆形按钮（半径 18*chs + 上边 6*chs -> 约 42*chs），左右下留 6~8px 内边距
  local btnBand = math.max(30, math.min(54, ch * 0.29))
  local leftUi = (cx + 8) * sx
  local bottomUi = (sh - (cy + ch) + 6) * sy
  local wUi = math.max(160, (cw - 16) * sx)
  local hUi = math.max(46, (ch - btnBand - 6) * sy)
  local prev = S.lastTickerRect
  if force or not prev
    or math.abs(prev[1] - leftUi) >= 0.75
    or math.abs(prev[2] - bottomUi) >= 0.75
    or math.abs(prev[3] - wUi) >= 0.75
    or math.abs(prev[4] - hUi) >= 0.75
  then
    S.lastTickerRect = { leftUi, bottomUi, wUi, hUi }
    tk:ClearAllPoints()
    tk:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", leftUi, bottomUi)
    tk:SetSize(wUi, hUi)
  end
  H.SyncTickerVisibility()
end

--------------------------------------------------------------------------------
-- 4. 消息采集、频道归类、缓冲分发与超链接解析
--------------------------------------------------------------------------------
function H.ClassifyMessage(text, r, g, b)
  local now = (GetTime and GetTime()) or 0
  if S.lastEvent and (now - S.lastEvent.at) <= 0.15 then
    local tab = EVENT_TO_TAB[S.lastEvent.event]
    if tab then
      return tab, S.lastEvent.author
    end
  end
  -- 无近期事件匹配时按文字前缀或经典频道色稳健归类
  local s = tostring(text or "")
  if string.find(s, "悄悄地说", 1, true) or string.find(s, "发送给", 1, true)
    or string.find(s, "whispers:", 1, true) or string.find(s, "To ", 1, true)
  then
    return "whisper", nil
  end
  if string.find(s, "[团队", 1, true) or string.find(s, "[小队", 1, true)
    or string.find(s, "[战场", 1, true) or string.find(s, "[Raid", 1, true) or string.find(s, "[Party", 1, true)
  then
    return "group", nil
  end
  if string.find(s, "[公会]", 1, true) or string.find(s, "[官员]", 1, true) or string.find(s, "[Guild]", 1, true) then
    return "guild", nil
  end
  if string.find(s, "%[%d+%.%s*") then
    return "world", nil
  end
  -- 经典频道色兜底
  if r and g and b then
    if r > 0.90 and g < 0.60 and b > 0.90 then return "whisper", nil end
    if r < 0.40 and g > 0.85 and b < 0.40 then return "guild", nil end
    if (r > 0.90 and g > 0.35 and g < 0.65 and b < 0.15)
      or (r > 0.55 and r < 0.80 and g > 0.55 and g < 0.80 and b > 0.90)
    then
      return "group", nil
    end
    if r > 0.90 and g > 0.90 and b < 0.25 then return "system", nil end
  end
  return "system", nil
end

function H.PushToBuffer(tabId, entry)
  local buf = S.buffers[tabId]
  if not buf then return end
  buf[#buf + 1] = entry
  if #buf > MAX_BUF then
    table.remove(buf, 1)
  end
end

function H.FormatEntry(entry)
  if S.showTimestamps and entry.ts and entry.ts ~= "" then
    return "|cff8e877a" .. entry.ts .. "|r" .. entry.text
  end
  return entry.text
end

function H.RecordMessage(text, r, g, b, isCombatLog)
  if text == nil then return end
  local msg = tostring(text)
  if msg == "" then return end
  r = tonumber(r) or 1.0
  g = tonumber(g) or 1.0
  b = tonumber(b) or 1.0

  local cat, sender = "combat", nil
  if not isCombatLog then
    cat, sender = H.ClassifyMessage(msg, r, g, b)
  end

  local entry = {
    text = msg,
    ts = H.SafeTimePrefix(),
    r = r,
    g = g,
    b = b,
    cat = cat,
    sender = sender,
  }

  if isCombatLog then
    H.PushToBuffer("combat", entry)
  else
    H.PushToBuffer("all", entry)
    if cat ~= "all" then
      H.PushToBuffer(cat, entry)
    end
    -- 同步输出到游戏内底中纯文字滚动层（绝不混入战斗记录）
    local tk = H.EnsureHudTicker()
    if tk and tk.AddMessage then
      pcall(tk.AddMessage, tk, H.ShortenForTicker(msg), r, g, b)
    end
  end

  -- 刷新展开态聊天面板或累加未读角标
  local panelShown = S.panel and S.panel:IsShown()
  local matchesActive = panelShown and ((S.activeTab == "all" and not isCombatLog) or (S.activeTab == cat))
  if matchesActive then
    local feed = S.panel.feed
    if feed and feed.AddMessage then
      local wasBottom = (not feed.AtBottom) or feed:AtBottom()
      pcall(feed.AddMessage, feed, H.FormatEntry(entry), r, g, b)
      if not wasBottom then
        S.scrolledUnread = S.scrolledUnread + 1
      end
      if H.UpdateScrollBottomBtn then H.UpdateScrollBottomBtn() end
    end
  elseif not isCombatLog and (cat == "whisper" or cat == "group" or cat == "guild") then
    S.unread[cat] = (S.unread[cat] or 0) + 1
    if panelShown and H.RefreshTabRail then H.RefreshTabRail() end
  end
end

-- 事件监听器：精准捕捉发信人、密语对象与频道分类，完全不干扰原版事件流
local spy = CreateFrame("Frame", "AnillaChatEventSpy", UIParent)
for evName in pairs(EVENT_TO_TAB) do
  pcall(spy.RegisterEvent, spy, evName)
end
pcall(spy.RegisterEvent, spy, "PLAYER_ENTERING_WORLD")
pcall(spy.RegisterEvent, spy, "PARTY_MEMBERS_CHANGED")
pcall(spy.RegisterEvent, spy, "RAID_ROSTER_UPDATE")
pcall(spy.RegisterEvent, spy, "GUILD_ROSTER_UPDATE")
pcall(spy.RegisterEvent, spy, "CHANNEL_UI_UPDATE")
spy:SetScript("OnEvent", function(_, event, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9)
  if EVENT_TO_TAB[event] then
    S.lastEvent = {
      event = event,
      author = (type(arg2) == "string" and arg2 ~= "") and arg2 or nil,
      chanNum = tonumber(arg8),
      chanName = (type(arg9) == "string" and arg9 ~= "") and arg9 or nil,
      at = (GetTime and GetTime()) or 0,
    }
    if (event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_WHISPER_INFORM") and S.lastEvent.author then
      H.PushWhisperContact(S.lastEvent.author)
      if event == "CHAT_MSG_WHISPER" then
        S.whisperTarget = S.lastEvent.author
      end
      if S.panel and S.panel:IsShown() then
        if H.RefreshWhisperBar then H.RefreshWhisperBar() end
        if H.RefreshSendControls then H.RefreshSendControls() end
      end
    end
  elseif event == "PLAYER_ENTERING_WORLD" then
    H.HideAllStockChatChrome()
    H.EnsureHudTicker()
    H.SyncTickerVisibility()
  else
    if S.panel and S.panel:IsShown() then
      if H.RefreshSendControls then H.RefreshSendControls() end
      if S.chanMgrOpen and H.RefreshChannelManager then H.RefreshChannelManager() end
    end
  end
end)

-- 挂载原版 ChatFrame1 / ChatFrame2 的 AddMessage 钩子（100% 保留暴雪格式化与插件输出）
if ChatFrame1 and ChatFrame1.AddMessage and not ChatFrame1.__anillaChatHooked then
  ChatFrame1.__anillaChatHooked = true
  local origAdd1 = ChatFrame1.AddMessage
  ChatFrame1.AddMessage = function(self, text, r, g, b, id, ...)
    local ok, ret = pcall(origAdd1, self, text, r, g, b, id, ...)
    pcall(H.RecordMessage, text, r, g, b, false)
    if ok then return ret end
  end
end

if ChatFrame2 and ChatFrame2.AddMessage and not ChatFrame2.__anillaChatHooked then
  ChatFrame2.__anillaChatHooked = true
  local origAdd2 = ChatFrame2.AddMessage
  ChatFrame2.AddMessage = function(self, text, r, g, b, id, ...)
    local ok, ret = pcall(origAdd2, self, text, r, g, b, id, ...)
    pcall(H.RecordMessage, text, r, g, b, true)
    if ok then return ret end
  end
end

-- 挂载暴雪聊天框重置函数，防止原版标签/边框重新出现
if hooksecurefunc then
  pcall(hooksecurefunc, "FCF_DockUpdate", H.HideAllStockChatChrome)
  pcall(hooksecurefunc, "FCF_UpdateDockPosition", H.HideAllStockChatChrome)
  pcall(hooksecurefunc, "FCF_FadeInChatFrame", H.HideAllStockChatChrome)
  pcall(hooksecurefunc, "FCF_OpenNewWindow", H.HideAllStockChatChrome)
end

-- 同步其他模态大面板（背包/人物/社交等）开关时隐藏/恢复底中纯文字层，避免 HudMode::PanelYield 期间出现悬空文字
if AnillaModalBackdrop and AnillaModalBackdrop.HookScript and not AnillaModalBackdrop.__anillaTickerSync then
  AnillaModalBackdrop.__anillaTickerSync = true
  AnillaModalBackdrop:HookScript("OnShow", function()
    if S.ticker and S.ticker:IsShown() then S.ticker:Hide() end
  end)
  AnillaModalBackdrop:HookScript("OnHide", function()
    H.SyncTickerVisibility()
  end)
end

--------------------------------------------------------------------------------
-- 5. 全新展开态聊天面板 AnillaChatFrame（纯正 3.3.5a 石铁暗红风格）
--------------------------------------------------------------------------------
function H.CreateChannelPill(parent, text, w, h, r, g, b, onClick)
  local btn = CreateFrame("Button", nil, parent)
  btn:SetSize(w, h)
  btn:SetBackdrop(UI.BACKDROP_INSET)
  btn:SetBackdropColor(0.11, 0.10, 0.09, 0.96)
  btn:SetBackdropBorderColor(0.42, 0.38, 0.33, 1)
  local fs = btn:CreateFontString(nil, "OVERLAY")
  UI.SetFont(fs, 14, "OUTLINE")
  fs:SetPoint("CENTER", btn, "CENTER", 0, 0)
  fs:SetText(text)
  fs:SetTextColor(r, g, b)
  btn.label = fs
  btn.cr, btn.cg, btn.cb = r, g, b

  function btn:SetSelected(sel)
    if sel then
      self:SetBackdropColor(0.24, 0.14, 0.06, 0.98)
      self:SetBackdropBorderColor(self.cr, self.cg, self.cb, 1)
    else
      self:SetBackdropColor(0.11, 0.10, 0.09, 0.95)
      self:SetBackdropBorderColor(0.40, 0.36, 0.31, 0.95)
    end
  end

  if onClick then btn:SetScript("OnClick", onClick) end
  return btn
end

function H.UpdateScrollBottomBtn()
  local p = S.panel
  if not p or not p.scrollBottomBtn or not p.feed then return end
  local atBot = (not p.feed.AtBottom) or p.feed:AtBottom()
  if atBot then
    S.scrolledUnread = 0
    p.scrollBottomBtn:Hide()
  else
    if S.scrolledUnread > 0 then
      p.scrollBottomBtn:SetText("▼ 回到底部 (" .. S.scrolledUnread .. ")")
    else
      p.scrollBottomBtn:SetText("▼ 回到底部")
    end
    p.scrollBottomBtn:Show()
  end
end

function H.RebuildFeed()
  local p = S.panel
  if not p or not p.feed then return end
  local feed = p.feed
  if feed.Clear then feed:Clear() end
  if feed.SetFont then pcall(feed.SetFont, feed, UI.FontPath(), S.fontSize, "") end
  local buf = S.buffers[S.activeTab] or {}
  for i = 1, #buf do
    local e = buf[i]
    pcall(feed.AddMessage, feed, H.FormatEntry(e), e.r, e.g, e.b)
  end
  if feed.ScrollToBottom then feed:ScrollToBottom() end
  S.scrolledUnread = 0
  H.UpdateScrollBottomBtn()
end

function H.RefreshTabRail()
  local p = S.panel
  if not p or not p.tabBtns then return end
  for _, t in ipairs(TABS) do
    local b = p.tabBtns[t.id]
    if b then
      local active = (S.activeTab == t.id)
      if active then
        b:SetBackdropColor(0.36, 0.08, 0.07, 0.98)
        b:SetBackdropBorderColor(0.84, 0.72, 0.42, 1)
        b.bar:Show()
        b.dot:Hide()
        b.label:SetTextColor(1.0, 0.85, 0.14)
      else
        b:SetBackdropColor(0.11, 0.10, 0.09, 0.94)
        b:SetBackdropBorderColor(0.36, 0.33, 0.29, 0.95)
        b.bar:Hide()
        b.dot:Show()
        b.label:SetTextColor(0.92, 0.88, 0.80)
      end
      local cnt = S.unread[t.id] or 0
      if cnt > 0 and not active then
        b.badgeText:SetText(cnt > 99 and "99+" or tostring(cnt))
        b.badge:Show()
      else
        b.badge:Hide()
      end
    end
  end
end

function H.RefreshWhisperBar()
  local p = S.panel
  if not p or not p.whisperBar or not p.feedBox then return end
  local showBar = (S.activeTab == "whisper" and #S.whisperContacts > 0 and not S.chanMgrOpen)
  if showBar then
    p.whisperBar:Show()
    for i = 1, 5 do
      local btn = p.whisperBtns[i]
      local who = S.whisperContacts[i]
      if btn then
        if who then
          btn:SetText(H.ShortName(who, 12))
          btn._who = who
          btn:Show()
          if S.whisperTarget == who then
            btn:SetBackdropBorderColor(1.0, 0.50, 1.0, 1.0)
            btn:SetBackdropColor(0.28, 0.10, 0.26, 0.96)
          else
            btn:SetBackdropBorderColor(0.45, 0.38, 0.44, 0.95)
            btn:SetBackdropColor(0.13, 0.10, 0.13, 0.94)
          end
        else
          btn:Hide()
        end
      end
    end
  else
    p.whisperBar:Hide()
  end
  H.LayoutRightPane()
end

function H.RefreshSendControls()
  local p = S.panel
  if not p or not p.sendBtns then return end
  local activeType = S.sendType or "SAY"
  local raidLabel = H.IsInBg() and "战场" or "团队"
  if p.sendBtns.RAID then
    p.sendBtns.RAID.label:SetText(raidLabel)
  end
  if p.sendBtns.WHISPER then
    local wl = (S.whisperTarget and S.whisperTarget ~= "")
      and ("密:" .. H.ShortName(S.whisperTarget, 8))
      or "密语"
    p.sendBtns.WHISPER.label:SetText(wl)
  end
  if p.sendBtns.CHANNEL then
    local cnum, cname = H.PickBestWorldChannel()
    local cl = (cnum and cname) and (H.ShortName(cname, 6) .. " ▾") or "世界 ▾"
    p.sendBtns.CHANNEL.label:SetText(cl)
  end
  for key, btn in pairs(p.sendBtns) do
    local isSel = (activeType == key) or (key == "RAID" and activeType == "BATTLEGROUND")
    btn:SetSelected(isSel)
  end
  if p.chanBadge then
    local txt, r, g, b = H.GetSendBadge()
    p.chanBadge:SetText(txt)
    p.chanBadge:SetTextColor(r, g, b)
    local bw = math.max(54, math.min(116, (p.chanBadge.GetStringWidth and p.chanBadge:GetStringWidth() or 54) + 12))
    p.chanBadgeBox:SetWidth(bw)
  end
end

function H.ShowPlayerActionBar(playerName)
  local p = S.panel
  if not p or not p.playerBar or not playerName or playerName == "" then return end
  S.playerActionTarget = playerName
  p.playerBarName:SetText("|cffffd100" .. playerName .. "|r")
  p.playerBar:Show()
end

function H.HidePlayerActionBar()
  S.playerActionTarget = nil
  if S.panel and S.panel.playerBar then
    S.panel.playerBar:Hide()
  end
end

function H.RefreshWorldPicker()
  local p = S.panel
  if not p or not p.worldPicker then return end
  if not S.worldPickerOpen then
    p.worldPicker:Hide()
    return
  end
  local chans = H.ListJoinedChannels()
  if #chans == 0 then
    S.worldPickerOpen = false
    p.worldPicker:Hide()
    UI.Toast("尚未加入公共频道，请点左侧「频道管理」加入", 1.0, 0.82, 0.25)
    return
  end
  local count = math.min(6, #chans)
  for i = 1, 6 do
    local b = p.worldPickerBtns[i]
    local c = chans[i]
    if b then
      if c then
        b:SetText(c.num .. ". " .. H.ShortName(c.name, 14))
        b._cnum = c.num
        b._cname = c.name
        b:Show()
      else
        b:Hide()
      end
    end
  end
  p.worldPicker:SetHeight(16 + count * 38)
  p.worldPicker:Show()
end

function H.RefreshChannelManager()
  local p = S.panel
  if not p or not p.chanMgr then return end
  if not S.chanMgrOpen then
    p.chanMgr:Hide()
    return
  end
  local chans = H.ListJoinedChannels()
  for i = 1, 6 do
    local row = p.chanMgrRows[i]
    local c = chans[i]
    if row then
      if c then
        row.label:SetText(string.format("|cffffc0c0[%d. %s]|r", c.num, c.name))
        row._cnum = c.num
        row._cname = c.name
        row:Show()
      else
        row:Hide()
      end
    end
  end
  if #chans == 0 then
    p.chanMgrEmpty:Show()
  else
    p.chanMgrEmpty:Hide()
  end
  p.chanMgr:Show()
end

function H.LayoutRightPane()
  local p = S.panel
  if not p or not p.feedBox then return end
  local topOff = (p.whisperBar and p.whisperBar:IsShown()) and -46 or 0
  local botOff = 104
  if S.phrasesOpen then botOff = botOff + 50 end
  p.feedBox:ClearAllPoints()
  p.feedBox:SetPoint("TOPLEFT", p.rightPane, "TOPLEFT", 0, topOff)
  p.feedBox:SetPoint("BOTTOMRIGHT", p.rightPane, "BOTTOMRIGHT", 0, botOff)
  if p.phrasesBar then
    if S.phrasesOpen then p.phrasesBar:Show() else p.phrasesBar:Hide() end
  end
end

-- 软键盘防遮挡：输入聚焦时将「发言频道快切栏 + 输入栏」抬升到屏幕上中部，失焦/发送后无缝归位底部
function H.SetInputDockLifted(lifted)
  local p = S.panel
  if not p or not p.dockHolder then return end
  lifted = lifted and true or false
  if S.dockLifted == lifted then return end
  S.dockLifted = lifted
  local dock = p.dockHolder
  dock:ClearAllPoints()
  if lifted then
    dock:SetFrameStrata("DIALOG")
    dock:SetFrameLevel(96)
    local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
    local dw = math.min(920, uiW - 96)
    dock:SetSize(dw, 98)
    dock:SetPoint("CENTER", UIParent, "CENTER", 0, 108)
    if dock.liftBg then dock.liftBg:Show() end
  else
    dock:SetFrameStrata("HIGH")
    dock:SetFrameLevel((p:GetFrameLevel() or 20) + 6)
    dock:SetPoint("BOTTOMLEFT", p.rightPane, "BOTTOMLEFT", 0, 0)
    dock:SetPoint("BOTTOMRIGHT", p.rightPane, "BOTTOMRIGHT", 0, 0)
    dock:SetHeight(98)
    if dock.liftBg then dock.liftBg:Hide() end
  end
end

function H.SelectTab(tabId)
  S.activeTab = tabId
  ANILLA_CHAT_LAST_TAB = tabId
  S.unread[tabId] = 0
  S.chanMgrOpen = false
  S.worldPickerOpen = false
  H.HidePlayerActionBar()
  if S.panel then
    if S.panel.chanMgr then S.panel.chanMgr:Hide() end
    if S.panel.worldPicker then S.panel.worldPicker:Hide() end
    if S.panel.feedBox then S.panel.feedBox:Show() end
  end
  -- 切换阅读页签时智能联动对应发言频道，减少手指操作
  if tabId == "group" then
    if H.IsInBg() then H.SetSendChannel("BATTLEGROUND")
    elseif H.IsInRaid() then H.SetSendChannel("RAID")
    elseif H.IsInParty() then H.SetSendChannel("PARTY") end
  elseif tabId == "guild" then
    if H.IsInGuildNow() then H.SetSendChannel("GUILD") end
  elseif tabId == "whisper" then
    if S.whisperTarget or #S.whisperContacts > 0 then
      H.SetSendChannel("WHISPER", S.whisperTarget or S.whisperContacts[1])
    end
  elseif tabId == "world" then
    local cnum, cname = H.PickBestWorldChannel()
    if cnum then H.SetSendChannel("CHANNEL", nil, cnum, cname) end
  end
  H.RefreshTabRail()
  H.RefreshWhisperBar()
  H.RefreshSendControls()
  H.RebuildFeed()
end

function H.CloseChatPanel()
  if not S.panel then return end
  S.phrasesOpen = false
  S.chanMgrOpen = false
  S.worldPickerOpen = false
  H.HidePlayerActionBar()
  H.SetInputDockLifted(false)
  if S.panel.editBox and S.panel.editBox.ClearFocus then
    S.panel.editBox:ClearFocus()
  end
  S.panel:Hide()
  H.SyncTickerVisibility()
end

function H.EnsureChatPanel()
  if S.panel then return S.panel end
  local w, h = UI.SafeSize(1140, 650)
  local f = CreateFrame("Frame", "AnillaChatFrame", UIParent)
  f:SetSize(w, h)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  UI.ApplyWindowStyle(f, {
    title = "聊天频道",
    portraitTex = "Interface\\Icons\\INV_Misc_Note_01",
    headerH = 48,
    strata = "HIGH",
    onClose = H.CloseChatPanel,
  })
  UI.RegisterModal(f, {
    combatClose = false,
    useBackdrop = true,
    closeOnBackdrop = true,
    onClose = H.CloseChatPanel,
  })

  -- 顶栏快捷操作组（右至左：收起 ▼ / 清空 / 时间戳 / A+ / A-）
  local btnCollapse = UI.CreateButton(f.header, "收起 ▼", 86, 34, H.CloseChatPanel, { fontSize = 14 })
  btnCollapse:SetPoint("RIGHT", f.closeBtn, "LEFT", -8, 0)

  local btnClear = UI.CreateButton(f.header, "清空", 68, 34, function()
    S.buffers[S.activeTab] = {}
    H.RebuildFeed()
    UI.Toast("已清空当前页签显示", 1.0, 0.85, 0.25)
  end, { fontSize = 14 })
  btnClear:SetPoint("RIGHT", btnCollapse, "LEFT", -8, 0)

  local btnTs = UI.CreateButton(f.header, "时间戳", 78, 34, function()
    S.showTimestamps = not S.showTimestamps
    ANILLA_CHAT_TIMESTAMPS = S.showTimestamps
    H.RebuildFeed()
    UI.Toast(S.showTimestamps and "已开启消息时间戳" or "已隐藏消息时间戳", 1.0, 0.85, 0.25)
  end, { fontSize = 14 })
  btnTs:SetPoint("RIGHT", btnClear, "LEFT", -8, 0)

  local btnFontPlus = UI.CreateButton(f.header, "A+", 46, 34, function()
    S.fontSize = math.min(18, (S.fontSize or 15) + 1)
    ANILLA_CHAT_FONT_SIZE = S.fontSize
    H.RebuildFeed()
    UI.Toast("聊文字号：" .. S.fontSize .. "pt", 1.0, 0.85, 0.25)
  end, { fontSize = 14 })
  btnFontPlus:SetPoint("RIGHT", btnTs, "LEFT", -8, 0)

  local btnFontMinus = UI.CreateButton(f.header, "A-", 46, 34, function()
    S.fontSize = math.max(12, (S.fontSize or 15) - 1)
    ANILLA_CHAT_FONT_SIZE = S.fontSize
    H.RebuildFeed()
    UI.Toast("聊文字号：" .. S.fontSize .. "pt", 1.0, 0.85, 0.25)
  end, { fontSize = 14 })
  btnFontMinus:SetPoint("RIGHT", btnFontPlus, "LEFT", -6, 0)

  -- 左侧 7 频道导航栏（宽 186）
  local leftRail = UI.CreateInsetBox(f, false)
  leftRail:SetBackdropColor(0.06, 0.055, 0.05, 0.96)
  leftRail:SetWidth(186)
  leftRail:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -62)
  leftRail:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
  f.leftRail = leftRail

  f.tabBtns = {}
  local tabStep = math.min(54, math.floor((h - 146) / #TABS))
  local tabH = math.max(40, tabStep - 6)
  for idx, t in ipairs(TABS) do
    local b = CreateFrame("Button", nil, leftRail)
    b:SetSize(170, tabH)
    b:SetPoint("TOP", leftRail, "TOP", 0, -8 - (idx - 1) * tabStep)
    b:SetBackdrop(UI.BACKDROP_INSET)
    local bar = b:CreateTexture(nil, "OVERLAY")
    bar:SetTexture("Interface\\Buttons\\WHITE8X8")
    bar:SetVertexColor(1.0, 0.82, 0.0, 1.0)
    bar:SetSize(4, tabH - 8)
    bar:SetPoint("LEFT", b, "LEFT", 4, 0)
    bar:Hide()
    b.bar = bar

    local dot = b:CreateTexture(nil, "ARTWORK")
    dot:SetTexture("Interface\\Buttons\\WHITE8X8")
    dot:SetVertexColor(t.r, t.g, t.b, 0.95)
    dot:SetSize(8, 8)
    dot:SetPoint("LEFT", b, "LEFT", 12, 0)
    b.dot = dot

    local lbl = b:CreateFontString(nil, "OVERLAY")
    UI.SetFont(lbl, 15, "OUTLINE")
    lbl:SetPoint("LEFT", b, "LEFT", 28, 0)
    lbl:SetText(t.label)
    b.label = lbl

    local badge = CreateFrame("Frame", nil, b)
    badge:SetSize(26, 20)
    badge:SetPoint("RIGHT", b, "RIGHT", -8, 0)
    badge:SetBackdrop(UI.BACKDROP_INSET)
    badge:SetBackdropColor(0.55, 0.08, 0.08, 0.98)
    badge:SetBackdropBorderColor(0.95, 0.78, 0.25, 1)
    local btxt = badge:CreateFontString(nil, "OVERLAY")
    UI.SetFont(btxt, 12, "OUTLINE")
    btxt:SetPoint("CENTER", badge, "CENTER", 0, 0)
    btxt:SetTextColor(1, 0.92, 0.45)
    badge:Hide()
    b.badge = badge
    b.badgeText = btxt

    b:SetScript("OnClick", function() H.SelectTab(t.id) end)
    f.tabBtns[t.id] = b
  end

  local railSep = leftRail:CreateTexture(nil, "BORDER")
  railSep:SetTexture("Interface\\Buttons\\WHITE8X8")
  railSep:SetVertexColor(0.38, 0.34, 0.29, 0.9)
  railSep:SetHeight(2)
  railSep:SetPoint("BOTTOMLEFT", leftRail, "BOTTOMLEFT", 10, 56)
  railSep:SetPoint("BOTTOMRIGHT", leftRail, "BOTTOMRIGHT", -10, 56)

  local btnChanMgr = UI.CreateButton(leftRail, "频道管理", 168, 40, function()
    S.chanMgrOpen = not S.chanMgrOpen
    S.worldPickerOpen = false
    H.HidePlayerActionBar()
    if S.chanMgrOpen then
      f.feedBox:Hide()
      if f.whisperBar then f.whisperBar:Hide() end
      H.RefreshChannelManager()
    else
      f.chanMgr:Hide()
      f.feedBox:Show()
      H.RefreshWhisperBar()
    end
  end, { fontSize = 15 })
  btnChanMgr:SetPoint("BOTTOM", leftRail, "BOTTOM", 0, 10)

  -- 右侧主内容区
  local rightPane = CreateFrame("Frame", nil, f)
  rightPane:SetPoint("TOPLEFT", leftRail, "TOPRIGHT", 10, 0)
  rightPane:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
  f.rightPane = rightPane

  -- 密语页签专属：顶部最近联系人条
  local whisperBar = UI.CreateInsetBox(rightPane, false)
  whisperBar:SetHeight(40)
  whisperBar:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 0, 0)
  whisperBar:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", 0, 0)
  local wLbl = whisperBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(wLbl, 13, "OUTLINE")
  wLbl:SetTextColor(1.0, 0.55, 1.0)
  wLbl:SetPoint("LEFT", whisperBar, "LEFT", 10, 0)
  wLbl:SetText("最近密语:")
  f.whisperBtns = {}
  for i = 1, 5 do
    local wb = CreateFrame("Button", nil, whisperBar)
    wb:SetSize(134, 30)
    wb:SetBackdrop(UI.BACKDROP_INSET)
    local wfs = wb:CreateFontString(nil, "OVERLAY")
    UI.SetFont(wfs, 13, "OUTLINE")
    wfs:SetPoint("CENTER", wb, "CENTER", 0, 0)
    wfs:SetTextColor(1.0, 0.78, 1.0)
    wb:SetFontString(wfs)
    wb:SetPoint("LEFT", whisperBar, "LEFT", 82 + (i - 1) * 140, 0)
    wb:SetScript("OnClick", function(self)
      if self._who then
        H.SetSendChannel("WHISPER", self._who)
        H.RefreshWhisperBar()
      end
    end)
    wb:Hide()
    f.whisperBtns[i] = wb
  end
  whisperBar:Hide()
  f.whisperBar = whisperBar

  -- 消息主视图外框（深黑曜石内凹槽）
  local feedBox = UI.CreateInsetBox(rightPane, false)
  feedBox:SetBackdropColor(0.045, 0.042, 0.038, 0.98)
  feedBox:SetBackdropBorderColor(0.46, 0.42, 0.36, 1)
  f.feedBox = feedBox

  local feed = CreateFrame("ScrollingMessageFrame", "AnillaChatFeed", feedBox)
  feed:SetPoint("TOPLEFT", feedBox, "TOPLEFT", 12, -10)
  feed:SetPoint("BOTTOMRIGHT", feedBox, "BOTTOMRIGHT", -12, 10)
  feed:EnableMouse(true)
  if feed.EnableMouseWheel then feed:EnableMouseWheel(true) end
  if feed.SetHyperlinksEnabled then feed:SetHyperlinksEnabled(true) end
  if feed.SetFont then pcall(feed.SetFont, feed, UI.FontPath(), S.fontSize, "") end
  if feed.SetShadowColor then pcall(feed.SetShadowColor, feed, 0, 0, 0, 0.95) end
  if feed.SetShadowOffset then pcall(feed.SetShadowOffset, feed, 1, -1) end
  if feed.SetJustifyH then pcall(feed.SetJustifyH, feed, "LEFT") end
  if feed.SetInsertMode then pcall(feed.SetInsertMode, feed, "BOTTOM") end
  if feed.SetMaxLines then pcall(feed.SetMaxLines, feed, MAX_BUF) end
  if feed.SetFading then pcall(feed.SetFading, feed, false) end
  feed:SetScript("OnMouseWheel", function(self, delta)
    if delta and delta > 0 then
      if self.ScrollUp then self:ScrollUp(); self:ScrollUp() end
    elseif delta and delta < 0 then
      if self.ScrollDown then self:ScrollDown(); self:ScrollDown() end
    end
    H.UpdateScrollBottomBtn()
  end)
  feed:SetScript("OnHyperlinkClick", function(_, link, text, button)
    if type(link) ~= "string" then return end
    local pname = string.match(link, "^player:([^:]+)")
    if pname and pname ~= "" then
      H.ShowPlayerActionBar(pname)
      return
    end
    if SetItemRef then
      pcall(SetItemRef, link, text or link, button or "LeftButton")
    end
  end)
  f.feed = feed

  -- 离底自动浮现「▼ 回到底部」按钮
  local scrollBot = UI.CreateButton(feedBox, "▼ 回到底部", 132, 36, function()
    if feed.ScrollToBottom then feed:ScrollToBottom() end
    S.scrolledUnread = 0
    H.UpdateScrollBottomBtn()
  end, { fontSize = 14 })
  scrollBot:SetFrameLevel(feedBox:GetFrameLevel() + 8)
  scrollBot:SetPoint("BOTTOMRIGHT", feedBox, "BOTTOMRIGHT", -14, 12)
  scrollBot:Hide()
  f.scrollBottomBtn = scrollBot

  -- 点击玩家名弹出的大号快捷操作浮条
  local playerBar = UI.CreateInsetBox(feedBox, false)
  playerBar:SetFrameLevel(feedBox:GetFrameLevel() + 12)
  playerBar:SetBackdropColor(0.08, 0.07, 0.06, 0.98)
  playerBar:SetBackdropBorderColor(0.84, 0.72, 0.42, 1)
  playerBar:SetSize(646, 52)
  playerBar:SetPoint("BOTTOM", feedBox, "BOTTOM", 0, 12)
  local pName = playerBar:CreateFontString(nil, "OVERLAY")
  UI.SetFont(pName, 15, "OUTLINE")
  pName:SetPoint("LEFT", playerBar, "LEFT", 12, 0)
  pName:SetWidth(116)
  pName:SetJustifyH("LEFT")
  f.playerBarName = pName

  local pActions = {
    { "密语", 86, function()
      local who = S.playerActionTarget
      H.HidePlayerActionBar()
      if who then
        H.SetSendChannel("WHISPER", who)
        if f.editBox then f.editBox:SetFocus() end
      end
    end },
    { "组队", 86, function()
      local who = S.playerActionTarget
      H.HidePlayerActionBar()
      if who and InviteUnit then pcall(InviteUnit, who); UI.Toast("已邀请 " .. who .. " 组队") end
    end },
    { "加好友", 92, function()
      local who = S.playerActionTarget
      H.HidePlayerActionBar()
      if who and AddFriend then pcall(AddFriend, who); UI.Toast("已添加好友：" .. who) end
    end },
    { "复制名", 92, function()
      local who = S.playerActionTarget
      H.HidePlayerActionBar()
      if who and f.editBox then
        local cur = f.editBox:GetText() or ""
        f.editBox:SetText(cur .. who .. " ")
        f.editBox:SetFocus()
      end
    end },
    { "屏蔽", 76, function()
      local who = S.playerActionTarget
      H.HidePlayerActionBar()
      if who and AddIgnore then pcall(AddIgnore, who); UI.Toast("已屏蔽玩家：" .. who, 1.0, 0.45, 0.35) end
    end, true },
  }
  local px = 132
  for _, pa in ipairs(pActions) do
    local pb = UI.CreateButton(playerBar, pa[1], pa[2], 36, pa[3], { fontSize = 14, danger = pa[4] })
    pb:SetPoint("LEFT", playerBar, "LEFT", px, 0)
    px = px + pa[2] + 6
  end
  local pClose = UI.CreateButton(playerBar, "×", 38, 36, H.HidePlayerActionBar, { fontSize = 16 })
  pClose:SetPoint("RIGHT", playerBar, "RIGHT", -8, 0)
  playerBar:Hide()
  f.playerBar = playerBar

  -- 频道管理子页面（点击左侧「频道管理」切换）
  local chanMgr = UI.CreateInsetBox(rightPane, false)
  chanMgr:SetBackdropColor(0.06, 0.055, 0.05, 0.98)
  chanMgr:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 0, 0)
  chanMgr:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", 0, 104)
  local cmTitle = chanMgr:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cmTitle, 17, "OUTLINE")
  cmTitle:SetTextColor(1.0, 0.82, 0.0)
  cmTitle:SetPoint("TOPLEFT", chanMgr, "TOPLEFT", 16, -14)
  cmTitle:SetText("公共与自定义频道管理（点击加入或退出）")

  local cmClose = UI.CreateButton(chanMgr, "返回聊天", 104, 34, function()
    S.chanMgrOpen = false
    chanMgr:Hide()
    feedBox:Show()
    H.RefreshWhisperBar()
  end, { fontSize = 14 })
  cmClose:SetPoint("TOPRIGHT", chanMgr, "TOPRIGHT", -14, -10)

  local cmQuickLbl = chanMgr:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cmQuickLbl, 14, "OUTLINE")
  cmQuickLbl:SetTextColor(0.92, 0.86, 0.72)
  cmQuickLbl:SetPoint("TOPLEFT", chanMgr, "TOPLEFT", 16, -54)
  cmQuickLbl:SetText("一键加入常用频道：")
  for idx, cname in ipairs(PRESET_CHANNELS) do
    local jb = UI.CreateButton(chanMgr, "+ " .. cname, 146, 36, function()
      if JoinChannelByName then pcall(JoinChannelByName, cname) end
      UI.Toast("正在加入频道：" .. cname, 0.45, 0.95, 0.55)
      H.RefreshChannelManager()
    end, { fontSize = 14 })
    jb:SetPoint("TOPLEFT", chanMgr, "TOPLEFT", 16 + (idx - 1) * 154, -80)
  end

  local cmListLbl = chanMgr:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cmListLbl, 14, "OUTLINE")
  cmListLbl:SetTextColor(0.92, 0.86, 0.72)
  cmListLbl:SetPoint("TOPLEFT", chanMgr, "TOPLEFT", 16, -130)
  cmListLbl:SetText("当前已加入频道：")

  local cmEmpty = chanMgr:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cmEmpty, 15, "")
  cmEmpty:SetTextColor(0.65, 0.62, 0.58)
  cmEmpty:SetPoint("TOPLEFT", chanMgr, "TOPLEFT", 20, -162)
  cmEmpty:SetText("当前未加入任何编号公共频道")
  f.chanMgrEmpty = cmEmpty

  f.chanMgrRows = {}
  for i = 1, 6 do
    local row = UI.CreateInsetBox(chanMgr, false)
    row:SetHeight(42)
    row:SetPoint("TOPLEFT", chanMgr, "TOPLEFT", 16, -156 - (i - 1) * 46)
    row:SetPoint("TOPRIGHT", chanMgr, "TOPRIGHT", -16, -156 - (i - 1) * 46)
    local rlbl = row:CreateFontString(nil, "OVERLAY")
    UI.SetFont(rlbl, 15, "OUTLINE")
    rlbl:SetPoint("LEFT", row, "LEFT", 14, 0)
    row.label = rlbl

    local bUse = UI.CreateButton(row, "设为发言", 104, 32, function()
      if row._cnum then
        H.SetSendChannel("CHANNEL", nil, row._cnum, row._cname)
        S.chanMgrOpen = false
        chanMgr:Hide()
        feedBox:Show()
        H.RefreshWhisperBar()
        UI.Toast("发言频道已切换至：" .. row._cnum .. ". " .. (row._cname or ""))
      end
    end, { fontSize = 14 })
    bUse:SetPoint("RIGHT", row, "RIGHT", -114, 0)

    local bLeave = UI.CreateButton(row, "退出频道", 96, 32, function()
      if row._cname and LeaveChannelByName then
        pcall(LeaveChannelByName, row._cname)
        UI.Toast("已退出频道：" .. row._cname, 1.0, 0.55, 0.40)
        H.RefreshChannelManager()
      end
    end, { fontSize = 14, danger = true })
    bLeave:SetPoint("RIGHT", row, "RIGHT", -10, 0)
    row:Hide()
    f.chanMgrRows[i] = row
  end
  chanMgr:Hide()
  f.chanMgr = chanMgr

  -- 常用战斗短语抽屉（点「常用短语」在发言栏正上方展开，免弹键盘 1 键瞬发）
  local phrasesBar = UI.CreateInsetBox(rightPane, false)
  phrasesBar:SetHeight(44)
  phrasesBar:SetPoint("BOTTOMLEFT", rightPane, "BOTTOMLEFT", 0, 102)
  phrasesBar:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", 0, 102)
  local pBtnW = 104
  for idx, text in ipairs(QUICK_PHRASES) do
    local qb = UI.CreateButton(phrasesBar, text, pBtnW, 34, function()
      H.SendText(text, true)
      S.phrasesOpen = false
      H.LayoutRightPane()
    end, { fontSize = 14 })
    qb:SetPoint("LEFT", phrasesBar, "LEFT", 8 + (idx - 1) * (pBtnW + 8), 0)
  end
  phrasesBar:Hide()
  f.phrasesBar = phrasesBar

  -- 底部双层输入底座（可随软键盘弹出整体上浮至屏幕上中部！）
  local dock = CreateFrame("Frame", "AnillaChatInputDock", rightPane)
  dock:SetPoint("BOTTOMLEFT", rightPane, "BOTTOMLEFT", 0, 0)
  dock:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", 0, 0)
  dock:SetHeight(98)
  local liftBg = CreateFrame("Frame", nil, dock)
  liftBg:SetPoint("TOPLEFT", dock, "TOPLEFT", -10, 8)
  liftBg:SetPoint("BOTTOMRIGHT", dock, "BOTTOMRIGHT", 10, -8)
  liftBg:SetBackdrop(UI.BACKDROP_WINDOW)
  liftBg:SetBackdropColor(0.08, 0.075, 0.07, 0.97)
  liftBg:SetBackdropBorderColor(0.84, 0.72, 0.42, 1)
  liftBg:SetFrameLevel(math.max(1, dock:GetFrameLevel() - 1))
  liftBg:Hide()
  dock.liftBg = liftBg
  f.dockHolder = dock

  -- 世界/综合/交易子频道上拉菜单
  local worldPicker = UI.CreateInsetBox(dock, false)
  worldPicker:SetFrameStrata("DIALOG")
  worldPicker:SetFrameLevel(110)
  worldPicker:SetBackdropColor(0.08, 0.075, 0.07, 0.98)
  worldPicker:SetBackdropBorderColor(0.84, 0.72, 0.42, 1)
  worldPicker:SetWidth(206)
  worldPicker:SetHeight(140)
  worldPicker:Hide()
  f.worldPicker = worldPicker
  f.worldPickerBtns = {}
  for i = 1, 6 do
    local cb = UI.CreateButton(worldPicker, "", 186, 32, function(self)
      if self._cnum then
        H.SetSendChannel("CHANNEL", nil, self._cnum, self._cname)
      end
      S.worldPickerOpen = false
      worldPicker:Hide()
    end, { fontSize = 14 })
    cb:SetPoint("TOP", worldPicker, "TOP", 0, -8 - (i - 1) * 38)
    cb:Hide()
    f.worldPickerBtns[i] = cb
  end

  -- 第一层：发言频道快切栏 + 常用短语按钮（高 40）
  f.sendBtns = {}
  local sendSpecs = {
    { key = "SAY",     text = "说",     w = 72,  r = 1.00, g = 1.00, b = 1.00 },
    { key = "PARTY",   text = "小队",   w = 82,  r = 0.67, g = 0.67, b = 1.00 },
    { key = "RAID",    text = "团队",   w = 82,  r = 1.00, g = 0.50, b = 0.00 },
    { key = "GUILD",   text = "公会",   w = 82,  r = 0.25, g = 1.00, b = 0.25 },
    { key = "WHISPER", text = "密语",   w = 104, r = 1.00, g = 0.50, b = 1.00 },
    { key = "CHANNEL", text = "世界 ▾", w = 108, r = 1.00, g = 0.75, b = 0.75 },
  }
  local sx = 0
  for _, sp in ipairs(sendSpecs) do
    local sb = H.CreateChannelPill(dock, sp.text, sp.w, 38, sp.r, sp.g, sp.b, function()
      local keepTyping = S.dockLifted
      if sp.key == "CHANNEL" then
        local chans = H.ListJoinedChannels()
        if #chans > 1 then
          S.worldPickerOpen = not S.worldPickerOpen
          H.RefreshWorldPicker()
        elseif #chans == 1 then
          H.SetSendChannel("CHANNEL", nil, chans[1].num, chans[1].name)
        else
          UI.Toast("尚未加入公共频道，请点左侧「频道管理」加入", 1.0, 0.82, 0.25)
        end
      else
        S.worldPickerOpen = false
        worldPicker:Hide()
        local ct, target, err = H.ResolveSendChannel(sp.key, false)
        if not ct then
          UI.Toast(err or "无法切换该频道", 1.0, 0.36, 0.30)
        else
          H.SetSendChannel(ct, target)
        end
      end
      if keepTyping and f.editBox then
        f.editBox:SetFocus()
      end
    end)
    sb:SetPoint("TOPLEFT", dock, "TOPLEFT", sx, -2)
    f.sendBtns[sp.key] = sb
    sx = sx + sp.w + 8
  end
  worldPicker:SetPoint("BOTTOMLEFT", f.sendBtns.CHANNEL, "TOPLEFT", 0, 6)

  local btnPhrases = UI.CreateButton(dock, "常用短语", 108, 38, function()
    S.phrasesOpen = not S.phrasesOpen
    S.worldPickerOpen = false
    worldPicker:Hide()
    H.LayoutRightPane()
  end, { fontSize = 14 })
  btnPhrases:SetPoint("TOPRIGHT", dock, "TOPRIGHT", 0, -2)

  -- 第二层：频道标牌 + 黑曜石输入框 + 发送 + 语音（高 48）
  local badgeBox = UI.CreateInsetBox(dock, false)
  badgeBox:SetBackdropColor(0.08, 0.075, 0.07, 0.96)
  badgeBox:SetSize(76, 44)
  badgeBox:SetPoint("BOTTOMLEFT", dock, "BOTTOMLEFT", 0, 2)
  local chanBadge = badgeBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(chanBadge, 15, "OUTLINE")
  chanBadge:SetPoint("CENTER", badgeBox, "CENTER", 0, 0)
  f.chanBadgeBox = badgeBox
  f.chanBadge = chanBadge

  local btnVoice = UI.CreateButton(dock, "语音", 92, 44, function()
    if f.editBox and f.editBox.ClearFocus then f.editBox:ClearFocus() end
    H.SetInputDockLifted(false)
    ANILLA_VOICE_INPUT_REQUESTED = true
    UI.Toast("正在启动语音识别...", 0.48, 0.96, 0.62)
  end, { fontSize = 15 })
  local vtex = btnVoice:GetNormalTexture()
  if vtex and vtex.SetVertexColor then vtex:SetVertexColor(0.28, 0.68, 0.38) end
  btnVoice:SetPoint("BOTTOMRIGHT", dock, "BOTTOMRIGHT", 0, 2)

  local btnSend = UI.CreateButton(dock, "发送", 96, 44, function()
    if not f.editBox then return end
    local txt = f.editBox:GetText() or ""
    if H.SendText(txt, false) then
      f.editBox:SetText("")
    end
    f.editBox:ClearFocus()
    H.SetInputDockLifted(false)
  end, { fontSize = 15 })
  btnSend:SetPoint("RIGHT", btnVoice, "LEFT", -8, 0)

  local editFrame = UI.CreateInsetBox(dock, false)
  editFrame:SetBackdropColor(0.04, 0.038, 0.035, 0.98)
  editFrame:SetBackdropBorderColor(0.56, 0.50, 0.42, 1)
  editFrame:SetHeight(44)
  editFrame:SetPoint("LEFT", badgeBox, "RIGHT", 8, 0)
  editFrame:SetPoint("RIGHT", btnSend, "LEFT", -8, 0)

  local eb = CreateFrame("EditBox", "AnillaChatInputBox", editFrame)
  eb:SetPoint("TOPLEFT", editFrame, "TOPLEFT", 10, -4)
  eb:SetPoint("BOTTOMRIGHT", editFrame, "BOTTOMRIGHT", -10, 4)
  eb:SetAutoFocus(false)
  eb:SetMaxLetters(255)
  UI.SetFont(eb, 16, "")
  eb:SetTextColor(1, 1, 1)
  if eb.SetTextInsets then pcall(eb.SetTextInsets, eb, 4, 4, 0, 0) end

  local placeholder = editFrame:CreateFontString(nil, "OVERLAY")
  UI.SetFont(placeholder, 15, "")
  placeholder:SetTextColor(0.52, 0.50, 0.46)
  placeholder:SetPoint("LEFT", editFrame, "LEFT", 14, 0)
  placeholder:SetText("点击输入聊天内容...")
  f.placeholder = placeholder

  local function syncPlaceholder()
    local cur = eb:GetText() or ""
    local focused = eb.HasFocus and eb:HasFocus()
    if cur == "" and not focused then
      placeholder:Show()
    else
      placeholder:Hide()
    end
  end
  eb:SetScript("OnTextChanged", syncPlaceholder)
  eb:SetScript("OnEditFocusGained", function()
    placeholder:Hide()
    S.worldPickerOpen = false
    worldPicker:Hide()
    H.SetInputDockLifted(true)
  end)
  eb:SetScript("OnEditFocusLost", function()
    syncPlaceholder()
    H.SetInputDockLifted(false)
  end)
  eb:SetScript("OnEnterPressed", function(self)
    local txt = self:GetText() or ""
    if H.SendText(txt, false) then
      self:SetText("")
    end
    self:ClearFocus()
    H.SetInputDockLifted(false)
    syncPlaceholder()
  end)
  eb:SetScript("OnEscapePressed", function(self)
    self:ClearFocus()
    H.SetInputDockLifted(false)
    syncPlaceholder()
  end)
  f.editBox = eb

  f:HookScript("OnShow", function()
    H.SyncTickerVisibility()
    H.LayoutRightPane()
    H.RefreshTabRail()
    H.RefreshWhisperBar()
    H.RefreshSendControls()
    H.RebuildFeed()
    syncPlaceholder()
  end)
  f:HookScript("OnHide", function()
    H.SetInputDockLifted(false)
    H.SyncTickerVisibility()
  end)

  f:Hide()
  S.panel = f
  return f
end

--------------------------------------------------------------------------------
-- 6. 游戏内快捷打字浮条（点击底中 HUD 💬 气泡时弹起于软键盘上方，附单行频道快切）
--------------------------------------------------------------------------------
function H.RefreshQuickBarControls()
  local qb = S.quickBar
  if not qb then return end
  local activeType = S.sendType or "SAY"
  if qb.chanBtns.RAID then
    qb.chanBtns.RAID.label:SetText(H.IsInBg() and "战场" or "团队")
  end
  if qb.chanBtns.WHISPER then
    qb.chanBtns.WHISPER.label:SetText(
      (S.whisperTarget and S.whisperTarget ~= "") and ("密:" .. H.ShortName(S.whisperTarget, 6)) or "密语"
    )
  end
  for k, b in pairs(qb.chanBtns) do
    local isSel = (activeType == k) or (k == "RAID" and activeType == "BATTLEGROUND")
    b:SetSelected(isSel)
  end
  local txt, r, g, b = H.GetSendBadge()
  qb.badge:SetText(txt)
  qb.badge:SetTextColor(r, g, b)
end

function H.EnsureQuickChatBar()
  if S.quickBar then return S.quickBar end
  local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
  local w = math.min(620, uiW - 96)
  local qb = CreateFrame("Frame", "AnillaQuickChatBar", UIParent)
  qb:SetFrameStrata("DIALOG")
  qb:SetFrameLevel(98)
  qb:SetSize(w, 96)
  qb:SetPoint("CENTER", UIParent, "CENTER", 0, 104)
  qb:SetBackdrop(UI.BACKDROP_WINDOW)
  qb:SetBackdropColor(0.08, 0.075, 0.07, 0.96)
  qb:SetBackdropBorderColor(0.84, 0.72, 0.42, 1)
  qb:EnableMouse(true)

  qb.chanBtns = {}
  local specs = {
    { key = "SAY",     text = "说",   w = 64, r = 1.00, g = 1.00, b = 1.00 },
    { key = "PARTY",   text = "小队", w = 74, r = 0.67, g = 0.67, b = 1.00 },
    { key = "RAID",    text = "团队", w = 74, r = 1.00, g = 0.50, b = 0.00 },
    { key = "GUILD",   text = "公会", w = 74, r = 0.25, g = 1.00, b = 0.25 },
    { key = "WHISPER", text = "密语", w = 92, r = 1.00, g = 0.50, b = 1.00 },
    { key = "CHANNEL", text = "世界", w = 80, r = 1.00, g = 0.75, b = 0.75 },
  }
  local qx = 12
  for _, sp in ipairs(specs) do
    local b = H.CreateChannelPill(qb, sp.text, sp.w, 32, sp.r, sp.g, sp.b, function()
      if sp.key == "CHANNEL" and S.sendType == "CHANNEL" then
        local chans = H.ListJoinedChannels()
        if #chans > 1 then
          local nextIdx = 1
          for idx, c in ipairs(chans) do
            if c.num == S.channelTargetNum then
              nextIdx = (idx % #chans) + 1
              break
            end
          end
          H.SetSendChannel("CHANNEL", nil, chans[nextIdx].num, chans[nextIdx].name)
          if qb.editBox then qb.editBox:SetFocus() end
          return
        end
      end
      local ct, target, err = H.ResolveSendChannel(sp.key, false)
      if not ct then
        UI.Toast(err or "无法切换该频道", 1.0, 0.36, 0.30)
      else
        H.SetSendChannel(ct, target)
      end
      if qb.editBox then qb.editBox:SetFocus() end
    end)
    b:SetPoint("TOPLEFT", qb, "TOPLEFT", qx, -10)
    qb.chanBtns[sp.key] = b
    qx = qx + sp.w + 6
  end

  local closeBtn = UI.CreateButton(qb, "×", 36, 32, function()
    if qb.editBox and qb.editBox.ClearFocus then qb.editBox:ClearFocus() end
    qb:Hide()
  end, { fontSize = 15 })
  closeBtn:SetPoint("TOPRIGHT", qb, "TOPRIGHT", -10, -10)

  local badge = qb:CreateFontString(nil, "OVERLAY")
  UI.SetFont(badge, 14, "OUTLINE")
  badge:SetPoint("BOTTOMLEFT", qb, "BOTTOMLEFT", 14, 18)
  qb.badge = badge

  local sendBtn = UI.CreateButton(qb, "发送", 84, 38, function()
    local txt = qb.editBox:GetText() or ""
    if H.SendText(txt, false) then
      qb.editBox:SetText("")
    end
    qb.editBox:ClearFocus()
    qb:Hide()
  end, { fontSize = 15 })
  sendBtn:SetPoint("BOTTOMRIGHT", qb, "BOTTOMRIGHT", -12, 10)

  local box = UI.CreateInsetBox(qb, false)
  box:SetBackdropColor(0.04, 0.038, 0.035, 0.98)
  box:SetHeight(38)
  box:SetPoint("BOTTOMLEFT", qb, "BOTTOMLEFT", 90, 10)
  box:SetPoint("RIGHT", sendBtn, "LEFT", -8, 0)

  local eb = CreateFrame("EditBox", "AnillaQuickChatEditBox", box)
  eb:SetPoint("TOPLEFT", box, "TOPLEFT", 8, -2)
  eb:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -8, 2)
  eb:SetAutoFocus(false)
  eb:SetMaxLetters(255)
  UI.SetFont(eb, 15, "")
  eb:SetTextColor(1, 1, 1)
  eb:SetScript("OnEnterPressed", function(self)
    local txt = self:GetText() or ""
    if H.SendText(txt, false) then
      self:SetText("")
    end
    self:ClearFocus()
    qb:Hide()
  end)
  eb:SetScript("OnEscapePressed", function(self)
    self:ClearFocus()
    qb:Hide()
  end)
  qb.editBox = eb

  qb:Hide()
  S.quickBar = qb
  return qb
end

--------------------------------------------------------------------------------
-- 7. 对外统一接口（供 mobile_hud.rs / 01_common.lua / 语音直发调用）
--------------------------------------------------------------------------------
function UI.ToggleChatPanel()
  local p = H.EnsureChatPanel()
  if S.quickBar and S.quickBar:IsShown() then
    if S.quickBar.editBox and S.quickBar.editBox.ClearFocus then S.quickBar.editBox:ClearFocus() end
    S.quickBar:Hide()
  end
  if p:IsShown() then
    H.CloseChatPanel()
  else
    p:Show()
  end
end

function UI.FocusQuickChat()
  if S.panel and S.panel:IsShown() and S.panel.editBox then
    S.panel.editBox:SetFocus()
    return true
  end
  local qb = H.EnsureQuickChatBar()
  H.RefreshQuickBarControls()
  qb:Show()
  qb.editBox:SetFocus()
  return true
end

function UI.OnSoftKeyboardHidden()
  if S.panel and S.panel:IsShown() then
    if S.panel.editBox and S.panel.editBox.ClearFocus then
      S.panel.editBox:ClearFocus()
    end
    H.SetInputDockLifted(false)
  end
  if S.quickBar and S.quickBar:IsShown() then
    if S.quickBar.editBox and S.quickBar.editBox.ClearFocus then
      S.quickBar.editBox:ClearFocus()
    end
    S.quickBar:Hide()
  end
end

function UI.InsertChatLinkIntoPanel(link)
  if type(link) ~= "string" or link == "" then return false end
  if S.panel and S.panel:IsShown() and S.panel.editBox then
    local cur = S.panel.editBox:GetText() or ""
    local sep = (cur ~= "" and string.sub(cur, -1) ~= " ") and " " or ""
    S.panel.editBox:SetText(cur .. sep .. link .. " ")
    S.panel.editBox:SetFocus()
    return true
  end
  local qb = H.EnsureQuickChatBar()
  H.RefreshQuickBarControls()
  qb:Show()
  local cur = qb.editBox:GetText() or ""
  local sep = (cur ~= "" and string.sub(cur, -1) ~= " ") and " " or ""
  qb.editBox:SetText(cur .. sep .. link .. " ")
  qb.editBox:SetFocus()
  return true
end

function UI.SendVoiceChat(msg)
  local txt = H.Trim(msg)
  if txt == "" then return end
  local ct, target = H.ResolveSendChannel(S.sendType, true)
  if SendChatMessage and ct then
    pcall(SendChatMessage, txt, ct, nil, target)
    local info = SEND_COLORS[ct] or SEND_COLORS.SAY
    UI.Toast("语音已发送至 [" .. info[4] .. "]：" .. H.ShortName(txt, 24), 0.48, 0.96, 0.62)
  end
end

-- 启动即刻执行一次原版聊天杂物隔离并创建纯文字滚动层
H.HideAllStockChatChrome()
H.EnsureHudTicker()
H.SyncTickerVisibility()
