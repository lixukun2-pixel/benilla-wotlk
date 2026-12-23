-- DRWOW Mobile UI P2 · 13 社交、好友、查询、公会与团队/副本进度管理
-- 纯原生 3.3.5a API（零插件依赖），经典暴雪石铁暗红风格 + 职业色彩大行。
-- 共存规则（策略 C）：DragonUI 无社交/公会/团队界面模块（autoaccept.lua 纯后台事件完全正交），双环境常驻启用。

if ANILLA_P2_SOCIAL_BOOTED then return end
ANILLA_P2_SOCIAL_BOOTED = true

local UI = _G.AnillaUI
if not UI then return end

local socf = nil
local sState = {
  tab = 1,          -- 1=好友/屏蔽, 2=查询Who, 3=公会, 4=团队/副本CD
  friendSub = "friends", -- "friends" | "ignore"
  onlyOnline = true,
  query = "",
  selEntry = nil,   -- 当前选中的人 { name, level, class, classToken, area, rank, note, online, idx, kind, subgroup }
  swapFrom = nil,   -- 团队免拖拽调组起点
}

local CLASS_RGB_FALLBACK = {
  WARRIOR = { 0.78, 0.61, 0.43 }, ["战士"] = { 0.78, 0.61, 0.43 },
  PALADIN = { 0.96, 0.55, 0.73 }, ["圣骑士"] = { 0.96, 0.55, 0.73 },
  HUNTER  = { 0.67, 0.83, 0.45 }, ["猎人"] = { 0.67, 0.83, 0.45 },
  ROGUE   = { 1.00, 0.96, 0.41 }, ["潜行者"] = { 1.00, 0.96, 0.41 },
  PRIEST  = { 1.00, 1.00, 1.00 }, ["牧师"] = { 1.00, 1.00, 1.00 },
  DEATHKNIGHT = { 0.77, 0.12, 0.23 }, ["死亡骑士"] = { 0.77, 0.12, 0.23 },
  SHAMAN  = { 0.00, 0.44, 0.87 }, ["萨满祭司"] = { 0.00, 0.44, 0.87 },
  MAGE    = { 0.41, 0.80, 0.94 }, ["法师"] = { 0.41, 0.80, 0.94 },
  WARLOCK = { 0.58, 0.51, 0.79 }, ["术士"] = { 0.58, 0.51, 0.79 },
  DRUID   = { 1.00, 0.49, 0.04 }, ["德鲁伊"] = { 1.00, 0.49, 0.04 },
}

local function classColor(token, className)
  if token and RAID_CLASS_COLORS and RAID_CLASS_COLORS[token] then
    local c = RAID_CLASS_COLORS[token]
    return c.r, c.g, c.b
  end
  local fb = (token and CLASS_RGB_FALLBACK[token]) or (className and CLASS_RGB_FALLBACK[className])
  if fb then return fb[1], fb[2], fb[3] end
  return 0.95, 0.92, 0.84
end

local function formatResetSec(sec)
  sec = math.floor(tonumber(sec) or 0)
  if sec <= 0 then return "即将重置" end
  local d = math.floor(sec / 86400)
  local h = math.floor((sec % 86400) / 3600)
  local m = math.floor((sec % 3600) / 60)
  if d > 0 then return string.format("%d天%d小时", d, h) end
  if h > 0 then return string.format("%d小时%d分", h, m) end
  return m .. "分钟"
end

if StaticPopupDialogs then
  StaticPopupDialogs["ANILLA_CONFIRM_DEL_FRIEND"] = {
    text = "确定将 [%s] 从好友列表移除吗？",
    button1 = "确认移除",
    button2 = "取消",
    OnAccept = function(self, name)
      if name and RemoveFriend then pcall(RemoveFriend, name) end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_CONFIRM_GUILD_KICK"] = {
    text = "确定将 [%s] 移出公会吗？",
    button1 = "确认移出",
    button2 = "取消",
    OnAccept = function(self, name)
      if name and GuildUninvite then pcall(GuildUninvite, name) end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_CONFIRM_LEAVE_GROUP"] = {
    text = "确定离开当前队伍/团队吗？",
    button1 = "确认离开",
    button2 = "取消",
    OnAccept = function()
      if LeaveParty then pcall(LeaveParty) end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_ADD_FRIEND_PROMPT"] = {
    text = "请输入要添加的好友角色名：",
    button1 = "添加好友",
    button2 = "取消",
    hasEditBox = true,
    OnAccept = function(self)
      local eb = self.editBox or _G[self:GetName() .. "EditBox"]
      local txt = eb and eb:GetText() or ""
      if txt ~= "" and AddFriend then pcall(AddFriend, txt) end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
  StaticPopupDialogs["ANILLA_GUILD_INVITE_PROMPT"] = {
    text = "请输入要邀请加入公会的角色名：",
    button1 = "发送邀请",
    button2 = "取消",
    hasEditBox = true,
    OnAccept = function(self)
      local eb = self.editBox or _G[self:GetName() .. "EditBox"]
      local txt = eb and eb:GetText() or ""
      if txt ~= "" and GuildInvite then pcall(GuildInvite, txt) end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
end

local function refreshMemberDetail()
  if not socf then return end
  local e = sState.selEntry
  if not e then
    socf.detTitle:SetText("请在左侧轻点选择角色")
    socf.detTitle:SetTextColor(0.76, 0.72, 0.65)
    socf.detBody:SetText("支持一键密语聊天、邀请组队、加好友及公会管理操作。")
    socf.btnWhisper:Disable()
    socf.btnInvite:Disable()
    socf.btnAddOrDel:Disable()
    socf.btnPromote:Hide()
    socf.btnDemote:Hide()
    socf.btnKick:Hide()
    return
  end

  local r, g, b = classColor(e.classToken, e.class)
  socf.detTitle:SetText(e.name .. (e.level and e.level > 0 and (" · " .. e.level .. "级 " .. (e.class or "")) or ""))
  socf.detTitle:SetTextColor(r, g, b)

  local lines = {}
  lines[#lines + 1] = "状态：" .. (e.online and "|cff44ff44在线|r" or "|cff888888离线|r")
  if e.area and e.area ~= "" then lines[#lines + 1] = "所在位置：" .. e.area end
  if e.rank and e.rank ~= "" then lines[#lines + 1] = "公会会阶：" .. e.rank end
  if e.note and e.note ~= "" then lines[#lines + 1] = "备注：" .. e.note end
  socf.detBody:SetText(table.concat(lines, "\n"))

  if e.kind == "ignore" then
    socf.btnWhisper:Disable()
    socf.btnInvite:Disable()
    socf.btnAddOrDel:SetText("取消屏蔽")
    socf.btnAddOrDel:Enable()
  else
    if e.online then socf.btnWhisper:Enable(); socf.btnInvite:Enable() else socf.btnWhisper:Disable(); socf.btnInvite:Disable() end
    if e.kind == "friend" then
      socf.btnAddOrDel:SetText("移除好友")
      socf.btnAddOrDel:Enable()
    else
      socf.btnAddOrDel:SetText("添加好友")
      socf.btnAddOrDel:Enable()
    end
  end

  if e.kind == "guild" then
    if CanGuildPromote and CanGuildPromote() then socf.btnPromote:Show() else socf.btnPromote:Hide() end
    if CanGuildDemote and CanGuildDemote() then socf.btnDemote:Show() else socf.btnDemote:Hide() end
    if CanGuildRemove and CanGuildRemove() then socf.btnKick:Show() else socf.btnKick:Hide() end
  else
    socf.btnPromote:Hide()
    socf.btnDemote:Hide()
    socf.btnKick:Hide()
  end
end

local function renderRosterRows(entries)
  local content = socf.rosterScroll.content
  local cw = (socf.rosterScroll:GetWidth() or 660) - 14
  local rowH = 54
  for k, e in ipairs(entries) do
    local row = socf.rowPool[k]
    if not row then
      row = CreateFrame("Button", nil, content)
      row:SetBackdrop(UI.BACKDROP_INSET)
      local nf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(nf, 15, "OUTLINE"); nf:SetJustifyH("LEFT")
      nf:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -7)
      nf:SetWidth(240)
      row.nameText = nf
      local mf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(mf, 13, ""); mf:SetJustifyH("LEFT")
      mf:SetPoint("LEFT", row, "LEFT", 256, 4)
      mf:SetPoint("RIGHT", row, "RIGHT", -110, 4)
      row.areaText = mf
      local rf = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(rf, 13, "OUTLINE"); rf:SetJustifyH("RIGHT")
      rf:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -8)
      row.rankText = rf
      local sub = row:CreateFontString(nil, "OVERLAY")
      UI.SetFont(sub, 12, ""); sub:SetJustifyH("LEFT")
      sub:SetTextColor(0.76, 0.72, 0.62)
      sub:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 12, 6)
      sub:SetPoint("RIGHT", row, "RIGHT", -12, 0)
      row.noteText = sub
      socf.rowPool[k] = row
    end
    row:SetSize(cw, rowH)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((k - 1) * (rowH + 4)))

    local isSel = (sState.selEntry and sState.selEntry.name == e.name and sState.selEntry.kind == e.kind)
    row:SetBackdropColor(isSel and 0.25 or 0.10, isSel and 0.19 or 0.09, isSel and 0.12 or 0.08, 0.96)
    row:SetBackdropBorderColor(isSel and 1.0 or 0.36, isSel and 0.84 or 0.33, isSel and 0.15 or 0.29, 1)

    local dot = e.online and "|cff44ff44● |r" or "|cff777777○ |r"
    local r, g, b = classColor(e.classToken, e.class)
    if not e.online then r, g, b = 0.56, 0.55, 0.52 end
    row.nameText:SetText(dot .. e.name .. (e.level and e.level > 0 and ("  " .. e.level .. " " .. (e.class or "")) or ""))
    row.nameText:SetTextColor(r, g, b)
    row.areaText:SetText(e.area or "")
    row.areaText:SetTextColor(e.online and 0.90 or 0.55, e.online and 0.86 or 0.53, e.online and 0.76 or 0.50)
    row.rankText:SetText(e.rank and e.rank ~= "" and ("[" .. e.rank .. "]") or "")
    row.rankText:SetTextColor(1.0, 0.84, 0.25)
    row.noteText:SetText((e.note and e.note ~= "") and ("备注：" .. e.note) or "")
    row:SetScript("OnClick", function()
      sState.selEntry = e
      renderRosterRows(entries)
      refreshMemberDetail()
    end)
    row:Show()
  end
  for k = #entries + 1, #socf.rowPool do socf.rowPool[k]:Hide() end
  socf.rosterScroll:SetContentHeight(#entries * (rowH + 4) + 10)
  if #entries == 0 then socf.rosterEmpty:Show() else socf.rosterEmpty:Hide() end
end

local function refreshRaidAndLockouts()
  if not socf then return end
  local nRaid = GetNumRaidMembers and GetNumRaidMembers() or 0
  local nParty = GetNumPartyMembers and GetNumPartyMembers() or 0
  local isLead = (IsRaidLeader and IsRaidLeader()) or (IsPartyLeader and IsPartyLeader())
  local isOfficer = isLead or (IsRaidOfficer and IsRaidOfficer())

  if nRaid > 0 then
    socf.raidSummary:SetText(string.format("当前团队人数：%d / 40   （点击成员后点目标队号即可免拖拽调组）", nRaid))
    socf.btnConvertRaid:Disable()
  elseif nParty > 0 then
    socf.raidSummary:SetText(string.format("当前小队人数：%d / 5   （队长可点击右侧一键转为团队）", nParty + 1))
    if isLead then socf.btnConvertRaid:Enable() else socf.btnConvertRaid:Disable() end
  else
    socf.raidSummary:SetText("当前未加入任何队伍或团队")
    socf.btnConvertRaid:Disable()
  end

  if isOfficer and (nRaid > 0 or nParty > 0) then socf.btnReadyCheck:Enable() else socf.btnReadyCheck:Disable() end
  if nRaid > 0 or nParty > 0 then socf.btnLeaveGrp:Enable() else socf.btnLeaveGrp:Disable() end

  -- 团队成员网格（最多 40 人）
  local rc = socf.raidScroll.content
  local rw = (socf.raidScroll:GetWidth() or 680) - 14
  local cols = 4
  local gap = 6
  local cardW = math.floor((rw - gap * (cols - 1)) / cols)
  local cardH = 44
  local count = 0
  for i = 1, nRaid do
    local name, _, subgrp, lvl, class, fileName, _, online = GetRaidRosterInfo(i)
    if name then
      count = count + 1
      local btn = socf.raidPool[count]
      if not btn then
        btn = CreateFrame("Button", nil, rc)
        btn:SetBackdrop(UI.BACKDROP_INSET)
        local nf = btn:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 13, "OUTLINE"); nf:SetJustifyH("LEFT")
        nf:SetPoint("TOPLEFT", btn, "TOPLEFT", 8, -5); nf:SetPoint("RIGHT", btn, "RIGHT", -8, 0)
        btn.nameText = nf
        local gf = btn:CreateFontString(nil, "OVERLAY")
        UI.SetFont(gf, 11, ""); gf:SetJustifyH("LEFT"); gf:SetTextColor(0.80, 0.76, 0.64)
        gf:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 8, 4)
        btn.subText = gf
        socf.raidPool[count] = btn
      end
      local c = (count - 1) % cols
      local r = math.floor((count - 1) / cols)
      btn:SetSize(cardW, cardH)
      btn:ClearAllPoints()
      btn:SetPoint("TOPLEFT", rc, "TOPLEFT", c * (cardW + gap), -(r * (cardH + gap)))
      local isSwap = (sState.swapFrom == i)
      btn:SetBackdropColor(isSwap and 0.28 or 0.11, isSwap and 0.22 or 0.10, isSwap and 0.12 or 0.09, 0.96)
      btn:SetBackdropBorderColor(isSwap and 1.0 or 0.40, isSwap and 0.85 or 0.36, isSwap and 0.15 or 0.30, 1)
      local cr, cg, cb = classColor(fileName, class)
      if not online then cr, cg, cb = 0.55, 0.55, 0.55 end
      btn.nameText:SetText(name)
      btn.nameText:SetTextColor(cr, cg, cb)
      btn.subText:SetText("第 " .. (subgrp or 1) .. " 队 · " .. (lvl or 80) .. "级")
      btn:SetScript("OnClick", function()
        if not isOfficer then
          UI.Toast("仅团长或助理可调整团队分组", 1.0, 0.72, 0.25)
          return
        end
        if sState.swapFrom and sState.swapFrom ~= i then
          if SwapRaidSubgroup then pcall(SwapRaidSubgroup, sState.swapFrom, i) end
          sState.swapFrom = nil
          UI.Toast("已互换两名团员所在小队", 0.35, 1.0, 0.35)
          refreshRaidAndLockouts()
        elseif sState.swapFrom == i then
          sState.swapFrom = nil
          refreshRaidAndLockouts()
        else
          sState.swapFrom = i
          UI.Toast("已选中 " .. name .. "，轻点另一名团员即可互换小队", 1.0, 0.85, 0.18)
          refreshRaidAndLockouts()
        end
      end)
      btn:Show()
    end
  end
  for k = count + 1, #socf.raidPool do socf.raidPool[k]:Hide() end
  socf.raidScroll:SetContentHeight(math.max(1, math.ceil(count / cols)) * (cardH + gap) + 8)

  -- 右侧个人副本进度 CD（GetNumSavedInstances）
  local nSaved = GetNumSavedInstances and GetNumSavedInstances() or 0
  local sc = socf.cdScroll.content
  local sw = (socf.cdScroll:GetWidth() or 380) - 14
  local srowH = 52
  local shown = 0
  for i = 1, nSaved do
    local name, id, reset, _, locked, extended, _, _, maxPlayers, diffName = GetSavedInstanceInfo(i)
    if name and (locked or extended) then
      shown = shown + 1
      local row = socf.cdPool[shown]
      if not row then
        row = CreateFrame("Button", nil, sc)
        row:SetBackdrop(UI.BACKDROP_INSET)
        row:SetBackdropColor(0.11, 0.10, 0.09, 0.96)
        row:SetBackdropBorderColor(0.45, 0.40, 0.32, 1)
        local nf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(nf, 14, "OUTLINE"); nf:SetTextColor(1.0, 0.86, 0.20); nf:SetJustifyH("LEFT")
        nf:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -6); nf:SetPoint("RIGHT", row, "RIGHT", -10, 0)
        row.nameText = nf
        local mf = row:CreateFontString(nil, "OVERLAY")
        UI.SetFont(mf, 12, ""); mf:SetTextColor(0.86, 0.82, 0.72); mf:SetJustifyH("LEFT")
        mf:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 10, 6)
        row.metaText = mf
        socf.cdPool[shown] = row
      end
      row:SetSize(sw, srowH)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", sc, "TOPLEFT", 0, -((shown - 1) * (srowH + 4)))
      row.nameText:SetText(string.format("%s (%s)", name, diffName or ((maxPlayers or 5) .. "人")))
      row.metaText:SetText(string.format("ID: %s · 剩余 %s%s", tostring(id or "--"), formatResetSec(reset), extended and " |cff44ff44[已延长]|r" or ""))
      row:SetScript("OnClick", function()
        if SetSavedInstanceExtend then
          pcall(SetSavedInstanceExtend, i, not extended)
          if RequestRaidInfo then pcall(RequestRaidInfo) end
          UI.Toast(extended and "已取消延长该副本进度" or "已延长该副本进度锁定", 0.55, 0.92, 1.0)
        end
      end)
      row:Show()
    end
  end
  for k = shown + 1, #socf.cdPool do socf.cdPool[k]:Hide() end
  socf.cdScroll:SetContentHeight(shown * (srowH + 4) + 8)
  if shown == 0 then socf.cdEmpty:Show() else socf.cdEmpty:Hide() end
end

local function refreshSocial()
  if not socf or not socf:IsShown() then return end

  local nFriends, onlineFriends = 0, 0
  if GetNumFriends then nFriends, onlineFriends = GetNumFriends() end
  local gTotal, gOnline = 0, 0
  if IsInGuild and IsInGuild() and GetNumGuildMembers then gTotal, gOnline = GetNumGuildMembers(true) end

  socf.tabs[1].label:SetText("好友 (" .. (onlineFriends or 0) .. ")")
  socf.tabs[2].label:SetText("查询 Who")
  socf.tabs[3].label:SetText("公会 (" .. (gOnline or 0) .. ")")
  socf.tabs[4].label:SetText("团队 / 副本CD")
  for i = 1, 4 do socf.tabs[i]:SetActive(sState.tab == i) end

  local isRaidTab = (sState.tab == 4)
  if isRaidTab then
    socf.rosterPane:Hide()
    socf.raidPane:Show()
    socf.searchBox:Hide()
    socf.btnOnlineOnly:Hide()
    socf.btnHeaderAction:Hide()
    socf.titleText:SetText("团队管理与副本进度")
    refreshRaidAndLockouts()
    return
  end

  socf.rosterPane:Show()
  socf.raidPane:Hide()
  socf.searchBox:Show()

  local qlow = string.lower(sState.query or "")
  local entries = {}

  if sState.tab == 1 then
    socf.btnOnlineOnly:Hide()
    socf.btnHeaderAction:SetText(sState.friendSub == "friends" and "添加好友" or "切换好友列表")
    socf.btnHeaderAction:Show()
    socf.motdBox:Hide()
    socf.friendSubBar:Show()
    socf.btnSubFriends:SetActive(sState.friendSub == "friends")
    socf.btnSubIgnore:SetActive(sState.friendSub == "ignore")
    socf.titleText:SetText(string.format("社交 · 好友在线 (%d / %d)", onlineFriends or 0, nFriends or 0))
    if sState.friendSub == "friends" then
      for i = 1, (nFriends or 0) do
        local name, lvl, class, area, connected, _, note = GetFriendInfo(i)
        if name and (qlow == "" or string.find(string.lower(name), qlow, 1, true) or string.find(string.lower(area or ""), qlow, 1, true)) then
          entries[#entries + 1] = {
            kind = "friend", idx = i, name = name, level = lvl or 0, class = class or "",
            area = connected and (area or "") or "离线", online = connected and true or false, note = note or "",
          }
        end
      end
    else
      local nIg = GetNumIgnores and GetNumIgnores() or 0
      for i = 1, nIg do
        local name = GetIgnoreName(i)
        if name and (qlow == "" or string.find(string.lower(name), qlow, 1, true)) then
          entries[#entries + 1] = { kind = "ignore", idx = i, name = name, area = "已屏蔽", online = false }
        end
      end
    end
  elseif sState.tab == 2 then
    socf.btnOnlineOnly:Hide()
    socf.btnHeaderAction:SetText("搜索 Who")
    socf.btnHeaderAction:Show()
    socf.motdBox:Hide()
    socf.friendSubBar:Hide()
    local nWho, totWho = 0, 0
    if GetNumWhoResults then nWho, totWho = GetNumWhoResults() end
    socf.titleText:SetText(string.format("玩家查询 · 共 %d 位在线玩家", totWho or nWho or 0))
    for i = 1, (nWho or 0) do
      local name, guild, lvl, _, class, zone, classToken = GetWhoInfo(i)
      if name then
        entries[#entries + 1] = {
          kind = "who", idx = i, name = name, level = lvl or 0, class = class or "",
          classToken = classToken, area = zone or "", rank = guild or "", online = true,
        }
      end
    end
  else
    socf.btnOnlineOnly:Show()
    socf.btnOnlineOnly:SetText(sState.onlyOnline and "仅看在线: 开" or "仅看在线: 关")
    if CanGuildInvite and CanGuildInvite() then
      socf.btnHeaderAction:SetText("邀请入会")
      socf.btnHeaderAction:Show()
    else
      socf.btnHeaderAction:Hide()
    end
    socf.friendSubBar:Hide()
    socf.motdBox:Show()
    local gName = (IsInGuild and IsInGuild() and GetGuildInfo and GetGuildInfo("player")) or nil
    if gName then
      socf.titleText:SetText(string.format("公会 · <%s> (%d / %d)", gName, gOnline or 0, gTotal or 0))
      local motd = (GetGuildRosterMOTD and GetGuildRosterMOTD()) or ""
      socf.motdText:SetText("今日公告：" .. (motd ~= "" and motd or "（暂无公告）"))
      for i = 1, (gTotal or 0) do
        local name, rank, _, lvl, class, zone, note, _, online, _, classToken = GetGuildRosterInfo(i)
        if name and (not sState.onlyOnline or online) then
          if qlow == "" or string.find(string.lower(name), qlow, 1, true) or string.find(string.lower(zone or ""), qlow, 1, true) or string.find(string.lower(class or ""), qlow, 1, true) then
            entries[#entries + 1] = {
              kind = "guild", idx = i, name = name, level = lvl or 0, class = class or "",
              classToken = classToken, area = online and (zone or "") or "离线",
              rank = rank or "", note = note or "", online = online and true or false,
            }
          end
        end
      end
    else
      socf.titleText:SetText("公会 · 当前尚未加入公会")
      socf.motdText:SetText("加入公会后可在此查看在线成员、公告与便捷组队。")
    end
  end

  if sState.selEntry then
    local found = false
    for _, e in ipairs(entries) do
      if e.name == sState.selEntry.name and e.kind == sState.selEntry.kind then
        sState.selEntry = e; found = true; break
      end
    end
    if not found then sState.selEntry = entries[1] end
  else
    sState.selEntry = entries[1]
  end

  renderRosterRows(entries)
  refreshMemberDetail()
end

local function ensureSocialFrame()
  if socf then return socf end
  local W, H = UI.SafeSize(1180, 672)
  local f = CreateFrame("Frame", "AnillaSocialFrame", UIParent)
  f:SetSize(W, H)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 12)
  UI.ApplyWindowStyle(f, {
    title = "社交与公会",
    portraitTex = "Interface\\Icons\\INV_Misc_GroupLooking",
    onClose = function(self) self:Hide() end,
  })

  -- 顶栏搜索框 + 仅看在线 + 情境大键（添加好友 / 搜索 Who / 邀请入会）
  local sb = CreateFrame("EditBox", "AnillaSocialSearchBox", f.header)
  sb:SetSize(210, 34)
  sb:SetPoint("RIGHT", f.closeBtn, "LEFT", -254, 0)
  sb:SetAutoFocus(false)
  sb:SetBackdrop(UI.BACKDROP_INSET)
  sb:SetBackdropColor(0.05, 0.045, 0.04, 0.96)
  sb:SetTextInsets(8, 8, 0, 0)
  UI.SetFont(sb, 14, ""); sb:SetTextColor(1, 1, 1)
  sb:SetScript("OnTextChanged", function(self)
    sState.query = self:GetText() or ""
    if sState.tab ~= 2 then refreshSocial() end
  end)
  sb:SetScript("OnEnterPressed", function(self)
    self:ClearFocus()
    if sState.tab == 2 and SendWho then pcall(SendWho, sState.query or "") end
  end)
  sb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  f.searchBox = sb

  f.btnOnlineOnly = UI.CreateButton(f.header, "仅看在线: 开", 116, 34, function()
    sState.onlyOnline = not sState.onlyOnline
    refreshSocial()
  end, { fontSize = 13 })
  f.btnOnlineOnly:SetPoint("LEFT", sb, "RIGHT", 8, 0)

  f.btnHeaderAction = UI.CreateButton(f.header, "添加好友", 114, 34, function()
    if sState.tab == 1 then
      if sState.friendSub == "ignore" then
        sState.friendSub = "friends"; refreshSocial()
      elseif StaticPopup_Show then
        StaticPopup_Show("ANILLA_ADD_FRIEND_PROMPT")
      end
    elseif sState.tab == 2 then
      sb:ClearFocus()
      if SendWho then pcall(SendWho, sState.query or "") end
    elseif sState.tab == 3 then
      if StaticPopup_Show then StaticPopup_Show("ANILLA_GUILD_INVITE_PROMPT") end
    end
  end, { fontSize = 13 })
  f.btnHeaderAction:SetPoint("RIGHT", f.closeBtn, "LEFT", -10, 0)

  -- 1. 左侧名册 + 右侧操作面板（页签 1/2/3 共享）
  local rp = CreateFrame("Frame", nil, f)
  rp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  rp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  f.rosterPane = rp

  local leftW = math.floor((W - 34) * 0.60)
  local rightW = W - 34 - leftW

  local subBar = CreateFrame("Frame", nil, rp)
  subBar:SetSize(leftW, 34)
  subBar:SetPoint("TOPLEFT", rp, "TOPLEFT", 0, 0)
  f.btnSubFriends = UI.CreateTab(subBar, "好友列表", 136, 32, function() sState.friendSub = "friends"; refreshSocial() end)
  f.btnSubFriends:SetPoint("LEFT", subBar, "LEFT", 0, 0)
  f.btnSubIgnore = UI.CreateTab(subBar, "屏蔽列表", 136, 32, function() sState.friendSub = "ignore"; refreshSocial() end)
  f.btnSubIgnore:SetPoint("LEFT", f.btnSubFriends, "RIGHT", 6, 0)
  f.friendSubBar = subBar

  local lBox = UI.CreateInsetBox(rp, false)
  lBox:SetPoint("TOPLEFT", rp, "TOPLEFT", 0, -38)
  lBox:SetPoint("BOTTOMLEFT", rp, "BOTTOMLEFT", 0, 0)
  lBox:SetWidth(leftW)
  f.rosterScroll = UI.CreateScrollBox(lBox, leftW - 14, H - 134)
  f.rosterScroll:SetPoint("TOPLEFT", lBox, "TOPLEFT", 7, -7)
  f.rosterScroll:SetPoint("BOTTOMRIGHT", lBox, "BOTTOMRIGHT", -7, 7)
  f.rowPool = {}

  local rEmpty = lBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(rEmpty, 15, ""); rEmpty:SetTextColor(0.72, 0.68, 0.60)
  rEmpty:SetPoint("CENTER", lBox, "CENTER", 0, 0)
  rEmpty:SetText("当前列表暂无成员")
  f.rosterEmpty = rEmpty

  -- 右侧详情 & 快捷按钮
  local rBox = UI.CreateInsetBox(rp, false)
  rBox:SetPoint("TOPLEFT", rp, "TOPLEFT", leftW + 10, 0)
  rBox:SetPoint("BOTTOMRIGHT", rp, "BOTTOMRIGHT", 0, 0)

  local card = UI.CreateInsetBox(rBox, false)
  card:SetPoint("TOPLEFT", rBox, "TOPLEFT", 10, -10)
  card:SetPoint("TOPRIGHT", rBox, "TOPRIGHT", -10, -10)
  card:SetHeight(148)

  f.detTitle = card:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detTitle, 18, "OUTLINE"); f.detTitle:SetJustifyH("LEFT")
  f.detTitle:SetPoint("TOPLEFT", card, "TOPLEFT", 14, -14)
  f.detTitle:SetPoint("RIGHT", card, "RIGHT", -14, 0)

  f.detBody = card:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.detBody, 14, ""); f.detBody:SetTextColor(0.90, 0.86, 0.76)
  f.detBody:SetJustifyH("LEFT"); f.detBody:SetWordWrap(true)
  f.detBody:SetPoint("TOPLEFT", f.detTitle, "BOTTOMLEFT", 0, -10)
  f.detBody:SetPoint("RIGHT", card, "RIGHT", -14, 0)

  local bw = math.floor((rightW - 30) / 2)
  f.btnWhisper = UI.CreateButton(rBox, "密语聊天", bw, 46, function()
    local e = sState.selEntry
    if not e or not e.name then return end
    f:Hide()
    if ChatFrame_SendTell then pcall(ChatFrame_SendTell, e.name) end
    if ANILLA_FOCUS_CHAT then ANILLA_FOCUS_CHAT() end
  end, { fontSize = 15 })
  f.btnWhisper:SetPoint("TOPLEFT", card, "BOTTOMLEFT", 0, -12)

  f.btnInvite = UI.CreateButton(rBox, "邀请组队", bw, 46, function()
    local e = sState.selEntry
    if e and e.name and InviteUnit then
      pcall(InviteUnit, e.name)
      UI.Toast("已向 " .. e.name .. " 发送组队邀请", 0.35, 1.0, 0.35)
    end
  end, { fontSize = 15 })
  f.btnInvite:SetPoint("LEFT", f.btnWhisper, "RIGHT", 10, 0)

  f.btnAddOrDel = UI.CreateButton(rBox, "添加好友", rightW - 20, 42, function()
    local e = sState.selEntry
    if not e or not e.name then return end
    if e.kind == "friend" then
      if StaticPopup_Show then StaticPopup_Show("ANILLA_CONFIRM_DEL_FRIEND", e.name, nil, e.name) end
    elseif e.kind == "ignore" then
      if DelIgnore then pcall(DelIgnore, e.name) end
    else
      if AddFriend then pcall(AddFriend, e.name); UI.Toast("已添加好友：" .. e.name, 0.35, 1.0, 0.35) end
    end
  end, { fontSize = 14 })
  f.btnAddOrDel:SetPoint("TOPLEFT", f.btnWhisper, "BOTTOMLEFT", 0, -10)

  -- 公会公告与升降职管理区
  local mBox = UI.CreateInsetBox(rBox, false)
  mBox:SetPoint("TOPLEFT", f.btnAddOrDel, "BOTTOMLEFT", 0, -14)
  mBox:SetPoint("BOTTOMRIGHT", rBox, "BOTTOMRIGHT", -10, 10)
  f.motdBox = mBox

  f.motdText = mBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.motdText, 14, ""); f.motdText:SetTextColor(0.95, 0.90, 0.72)
  f.motdText:SetJustifyH("LEFT"); f.motdText:SetWordWrap(true)
  f.motdText:SetPoint("TOPLEFT", mBox, "TOPLEFT", 12, -12)
  f.motdText:SetPoint("RIGHT", mBox, "RIGHT", -12, 0)

  local gw = math.floor((rightW - 56) / 3)
  f.btnPromote = UI.CreateButton(mBox, "升职", gw, 40, function()
    if sState.selEntry and GuildPromote then pcall(GuildPromote, sState.selEntry.name) end
  end, { fontSize = 14 })
  f.btnPromote:SetPoint("BOTTOMLEFT", mBox, "BOTTOMLEFT", 10, 10)

  f.btnDemote = UI.CreateButton(mBox, "降职", gw, 40, function()
    if sState.selEntry and GuildDemote then pcall(GuildDemote, sState.selEntry.name) end
  end, { fontSize = 14 })
  f.btnDemote:SetPoint("LEFT", f.btnPromote, "RIGHT", 8, 0)

  f.btnKick = UI.CreateButton(mBox, "移出公会", gw, 40, function()
    if sState.selEntry and StaticPopup_Show then
      StaticPopup_Show("ANILLA_CONFIRM_GUILD_KICK", sState.selEntry.name, nil, sState.selEntry.name)
    end
  end, { fontSize = 14, danger = true })
  f.btnKick:SetPoint("BOTTOMRIGHT", mBox, "BOTTOMRIGHT", -10, 10)

  -- 2. 团队与副本进度页容器（页签 4）
  local rdp = CreateFrame("Frame", nil, f)
  rdp:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
  rdp:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
  rdp:Hide()
  f.raidPane = rdp

  local rdLeftW = math.floor((W - 34) * 0.62)
  local rdRightW = W - 34 - rdLeftW

  local rdBox = UI.CreateInsetBox(rdp, false)
  rdBox:SetPoint("TOPLEFT", rdp, "TOPLEFT", 0, 0)
  rdBox:SetPoint("BOTTOMLEFT", rdp, "BOTTOMLEFT", 0, 0)
  rdBox:SetWidth(rdLeftW)

  f.raidSummary = rdBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(f.raidSummary, 14, "OUTLINE"); f.raidSummary:SetTextColor(1, 0.85, 0.20)
  f.raidSummary:SetPoint("TOPLEFT", rdBox, "TOPLEFT", 12, -10)

  f.raidScroll = UI.CreateScrollBox(rdBox, rdLeftW - 14, H - 178)
  f.raidScroll:SetPoint("TOPLEFT", rdBox, "TOPLEFT", 7, -36)
  f.raidScroll:SetPoint("BOTTOMRIGHT", rdBox, "BOTTOMRIGHT", -7, 62)
  f.raidPool = {}

  f.btnConvertRaid = UI.CreateButton(rdBox, "转为团队", 142, 42, function()
    if ConvertToRaid then pcall(ConvertToRaid); UI.Toast("已将小队转为团队", 0.35, 1.0, 0.35) end
  end, { fontSize = 14 })
  f.btnConvertRaid:SetPoint("BOTTOMLEFT", rdBox, "BOTTOMLEFT", 10, 10)

  f.btnReadyCheck = UI.CreateButton(rdBox, "就位确认", 142, 42, function()
    if DoReadyCheck then pcall(DoReadyCheck); UI.Toast("已发起团队就位确认", 0.35, 1.0, 0.35) end
  end, { fontSize = 14 })
  f.btnReadyCheck:SetPoint("LEFT", f.btnConvertRaid, "RIGHT", 10, 0)

  f.btnLeaveGrp = UI.CreateButton(rdBox, "离开队伍", 142, 42, function()
    if StaticPopup_Show then StaticPopup_Show("ANILLA_CONFIRM_LEAVE_GROUP") end
  end, { fontSize = 14, danger = true })
  f.btnLeaveGrp:SetPoint("BOTTOMRIGHT", rdBox, "BOTTOMRIGHT", -10, 10)

  local cdBox = UI.CreateInsetBox(rdp, false)
  cdBox:SetPoint("TOPLEFT", rdBox, "TOPRIGHT", 10, 0)
  cdBox:SetPoint("BOTTOMRIGHT", rdp, "BOTTOMRIGHT", 0, 0)

  local cdHdr = cdBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cdHdr, 15, "OUTLINE"); cdHdr:SetTextColor(1, 0.84, 0.15)
  cdHdr:SetPoint("TOPLEFT", cdBox, "TOPLEFT", 12, -10)
  cdHdr:SetText("我的副本进度 CD（点击可延长锁定）")

  f.cdScroll = UI.CreateScrollBox(cdBox, rdRightW - 14, H - 134)
  f.cdScroll:SetPoint("TOPLEFT", cdBox, "TOPLEFT", 7, -36)
  f.cdScroll:SetPoint("BOTTOMRIGHT", cdBox, "BOTTOMRIGHT", -7, 7)
  f.cdPool = {}

  local cEmpty = cdBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cEmpty, 14, ""); cEmpty:SetTextColor(0.70, 0.66, 0.58)
  cEmpty:SetPoint("CENTER", cdBox, "CENTER", 0, 0)
  cEmpty:SetText("本周暂无已锁定的副本进度")
  f.cdEmpty = cEmpty

  -- 底部 4 个梯形页签
  f.tabs = {}
  local tNames = { "好友 (0)", "查询 Who", "公会 (0)", "团队 / 副本CD" }
  for i = 1, 4 do
    local tb = UI.CreateTab(f, tNames[i], 152, 36, function()
      sState.tab = i
      sState.swapFrom = nil
      if i == 1 and ShowFriends then pcall(ShowFriends) end
      if i == 3 and GuildRoster then pcall(GuildRoster) end
      if i == 4 and RequestRaidInfo then pcall(RequestRaidInfo) end
      refreshSocial()
    end)
    tb:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 18 + (i - 1) * 158, 4)
    f.tabs[i] = tb
  end

  f:Hide()
  UI.RegisterModal(f, { exclusive = true, combatClose = true })
  socf = f
  return f
end

function UI.ToggleSocial(tabIdx)
  local f = ensureSocialFrame()
  if f:IsShown() and (not tabIdx or sState.tab == tabIdx) then
    f:Hide()
    return
  end
  if tabIdx and tabIdx >= 1 and tabIdx <= 4 then
    sState.tab = tabIdx
  end
  if FriendsFrame and FriendsFrame:IsShown() then FriendsFrame:Hide() end
  if ShowFriends then pcall(ShowFriends) end
  if IsInGuild and IsInGuild() and GuildRoster then pcall(GuildRoster) end
  if RequestRaidInfo then pcall(RequestRaidInfo) end
  f:Show()
  refreshSocial()
end

_G.ToggleFriendsFrame = function(tab)
  UI.ToggleSocial(tab)
end

local sevt = CreateFrame("Frame")
sevt:RegisterEvent("FRIENDLIST_UPDATE")
sevt:RegisterEvent("IGNORELIST_UPDATE")
sevt:RegisterEvent("WHO_LIST_UPDATE")
sevt:RegisterEvent("GUILD_ROSTER_UPDATE")
sevt:RegisterEvent("GUILD_MOTD")
sevt:RegisterEvent("RAID_ROSTER_UPDATE")
sevt:RegisterEvent("PARTY_MEMBERS_CHANGED")
sevt:RegisterEvent("UPDATE_INSTANCE_INFO")
sevt:SetScript("OnEvent", function()
  if socf and socf:IsShown() then refreshSocial() end
end)
