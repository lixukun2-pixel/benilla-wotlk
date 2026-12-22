-- DRWOW Mobile UI P0 · 01 通用触控底座与原生魔兽 3.3.5a 风格控件库
-- 规则：纯原生 3.3.5a API（零插件依赖）、纯手机横屏触控、纯正暴雪 3.3.5a 原版石铁暗红视觉风格。

if ANILLA_P0_COMMON_BOOTED then return end
ANILLA_P0_COMMON_BOOTED = true

local UI = {}
_G.AnillaUI = UI

-- 默认：原生手游面板优先；若玩家显式设为 false 则在检测到 DragonUI 冲突模块时自动退让。
if ANILLA_MOBILE_UI_PREFER_NATIVE == nil then
  ANILLA_MOBILE_UI_PREFER_NATIVE = true
end
if ANILLA_CLOSE_PANELS_IN_COMBAT == nil then
  ANILLA_CLOSE_PANELS_IN_COMBAT = true
end
if ANILLA_DOUBLE_TAP_ACTION == nil then
  ANILLA_DOUBLE_TAP_ACTION = true
end

--------------------------------------------------------------------------------
-- 1. DragonUI 手机版统一冲突探测
--------------------------------------------------------------------------------
function UI.IsDuiActive(modKey, frameName)
  local dui = _G.DragonUI
  if not dui then return false end
  if dui.DRWOW_STRIPPED_MODULES and modKey and dui.DRWOW_STRIPPED_MODULES[modKey] then
    return false
  end
  if modKey and type(dui.IsModuleEnabled) == "function" then
    local ok, enabled = pcall(dui.IsModuleEnabled, dui, modKey)
    if ok then
      return enabled and true or false
    end
  end
  if frameName and _G[frameName] then
    return true
  end
  return false
end
_G.ANILLA_IS_DUI_MODULE_ACTIVE = UI.IsDuiActive

-- 策略 B 仲裁器（P0 核心面板）：返回 true 表示由原生手游面板接管；返回 false 表示退让给 DragonUI。
function UI.ShouldTakeOver(modKey, frameName)
  if not UI.IsDuiActive(modKey, frameName) then
    return true
  end
  if not ANILLA_MOBILE_UI_PREFER_NATIVE then
    return false
  end
  -- 若用户装了未裁剪旧版 DragonUI 且选择原生优先，尝试安全关闭其冲突模块避免双窗叠加。
  local dui = _G.DragonUI
  if dui and modKey and type(dui.SetModuleEnabled) == "function" then
    pcall(dui.SetModuleEnabled, dui, modKey, false)
  end
  return true
end

-- 策略 A 仲裁器（07 天赋 / 08 法术书与收藏 / 09 商业技能 / 10b 邮箱）：
-- 检测到启用巨龙 UI 对应模块时严格退让显示巨龙界面（返回 true），无巨龙 UI 时返回 false 启用原生手游界面。
function UI.YieldIfDuiActive(modKey, frameName)
  return UI.IsDuiActive(modKey, frameName)
end

--------------------------------------------------------------------------------
-- 2. 原版 3.3.5a 字体、色板与工具函数
--------------------------------------------------------------------------------
local cachedFont = nil
function UI.FontPath()
  if cachedFont then return cachedFont end
  if GameFontNormal and GameFontNormal.GetFont then
    local f = GameFontNormal:GetFont()
    if f and f ~= "" then cachedFont = f; return f end
  end
  if ChatFontNormal and ChatFontNormal.GetFont then
    local f = ChatFontNormal:GetFont()
    if f and f ~= "" then cachedFont = f; return f end
  end
  cachedFont = "Fonts\\ARKai_T.ttf"
  return cachedFont
end

function UI.SetFont(fs, size, flags)
  if not fs or not fs.SetFont then return end
  fs:SetFont(UI.FontPath(), size or 15, flags or "")
end

function UI.QualityColor(q)
  if q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q] then
    local c = ITEM_QUALITY_COLORS[q]
    return c.r or 1, c.g or 1, c.b or 1
  end
  if q == 0 then return 0.62, 0.62, 0.62 end
  if q == 2 then return 0.12, 1.00, 0.00 end
  if q == 3 then return 0.00, 0.44, 0.87 end
  if q == 4 then return 0.64, 0.21, 0.93 end
  if q == 5 then return 1.00, 0.50, 0.00 end
  if q == 6 or q == 7 then return 0.90, 0.80, 0.50 end
  return 1.00, 1.00, 1.00
end

function UI.FormatMoney(copper)
  copper = math.floor(tonumber(copper) or 0)
  if copper < 0 then copper = 0 end
  if GetCoinTextureString then
    local ok, s = pcall(GetCoinTextureString, copper, 14)
    if ok and s and s ~= "" then return s end
  end
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  local parts = {}
  if g > 0 then parts[#parts + 1] = "|cffffd100" .. g .. "金|r" end
  if s > 0 or g > 0 then parts[#parts + 1] = "|cffd8dee6" .. s .. "银|r" end
  parts[#parts + 1] = "|cffe29558" .. c .. "铜|r"
  return table.concat(parts, " ")
end

function UI.SafeSize(maxW, maxH)
  local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
  local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
  local w = math.min(maxW, math.max(520, uiW - 88))
  local h = math.min(maxH, math.max(420, uiH - 52))
  return w, h, uiW, uiH
end

-- 轻提示条（屏幕中上方，3秒自动渐隐）
local toastFrame = nil
function UI.Toast(msg, r, g, b)
  if not msg or msg == "" then return end
  if not toastFrame then
    local f = CreateFrame("Frame", "AnillaMobileToast", UIParent)
    f:SetFrameStrata("TOOLTIP")
    f:SetSize(480, 40)
    f:SetPoint("TOP", UIParent, "TOP", 0, -54)
    f:SetBackdrop({
      bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0.06, 0.05, 0.05, 0.94)
    f:SetBackdropBorderColor(0.65, 0.58, 0.45, 1)
    local fs = f:CreateFontString(nil, "OVERLAY")
    UI.SetFont(fs, 15, "OUTLINE")
    fs:SetPoint("CENTER", f, "CENTER", 0, 0)
    f.text = fs
    f.elapsed = 0
    f:SetScript("OnUpdate", function(self, dt)
      self.elapsed = self.elapsed + dt
      if self.elapsed >= 2.8 then
        self:Hide()
      elseif self.elapsed >= 2.2 then
        self:SetAlpha(math.max(0, 1 - (self.elapsed - 2.2) / 0.6))
      end
    end)
    f:Hide()
    toastFrame = f
  end
  toastFrame.text:SetText(tostring(msg))
  toastFrame.text:SetTextColor(r or 1.0, g or 0.82, b or 0.0)
  local tw = (toastFrame.text.GetStringWidth and toastFrame.text:GetStringWidth() or 200) + 44
  toastFrame:SetWidth(math.max(240, math.min(680, tw)))
  toastFrame.elapsed = 0
  toastFrame:SetAlpha(1)
  toastFrame:Show()
end

--------------------------------------------------------------------------------
-- 3. 原版魔兽 3.3.5a 风格控件工厂（石铁边框 / 圆形徽章 / 暗红明黄按钮 / 梯形页签 / 凹陷槽）
--------------------------------------------------------------------------------
UI.BACKDROP_WINDOW = {
  bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
  edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
  tile = true, tileSize = 32, edgeSize = 24,
  insets = { left = 6, right = 6, top = 6, bottom = 6 },
}

UI.BACKDROP_INSET = {
  bgFile = "Interface\\Buttons\\WHITE8X8",
  edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
  tile = true, tileSize = 16, edgeSize = 14,
  insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

UI.BACKDROP_TOOLTIP = {
  bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
  edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
  tile = true, tileSize = 16, edgeSize = 14,
  insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

-- 通用：绑定任意容器点击空白处自动关闭装备对比浮卡（使用 HookScript，不覆盖原有 OnMouseDown）
function UI.BindDismissCompare(frame, enableMouse)
  if not frame or not frame.HookScript then return end
  if enableMouse and frame.EnableMouse then
    frame:EnableMouse(true)
  end
  if frame._anillaDismissCompareBound then return end
  frame._anillaDismissCompareBound = true
  frame:HookScript("OnMouseDown", function()
    if UI.IsCompareShown and UI.IsCompareShown() then
      UI.HideCompare()
    end
  end)
end

function UI.ApplyWindowStyle(frame, opts)
  opts = opts or {}
  frame:SetBackdrop(UI.BACKDROP_WINDOW)
  frame:SetBackdropColor(0.09, 0.08, 0.075, 0.96)
  frame:SetBackdropBorderColor(0.76, 0.72, 0.66, 1)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  frame:SetFrameStrata(opts.strata or "HIGH")
  UI.BindDismissCompare(frame, false)

  -- 顶栏暗石条
  local header = CreateFrame("Frame", nil, frame)
  header:SetHeight(opts.headerH or 52)
  header:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -8)
  header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)
  UI.BindDismissCompare(header, true)
  local hbg = header:CreateTexture(nil, "BACKGROUND")
  hbg:SetAllPoints(header)
  hbg:SetTexture("Interface\\Buttons\\WHITE8X8")
  hbg:SetVertexColor(0.16, 0.14, 0.12, 0.95)
  local hline = header:CreateTexture(nil, "BORDER")
  hline:SetHeight(2)
  hline:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 0, 0)
  hline:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
  hline:SetTexture("Interface\\Buttons\\WHITE8X8")
  hline:SetVertexColor(0.42, 0.38, 0.33, 1)
  frame.header = header

  -- 左上经典圆形徽章/头像嵌槽
  if opts.portrait ~= false then
    local badge = CreateFrame("Frame", nil, frame)
    badge:SetSize(56, 56)
    badge:SetPoint("TOPLEFT", frame, "TOPLEFT", -10, 10)
    badge:SetFrameLevel(frame:GetFrameLevel() + 6)
    local ptex = badge:CreateTexture(nil, "ARTWORK")
    ptex:SetSize(42, 42)
    ptex:SetPoint("CENTER", badge, "CENTER", 0, 0)
    if opts.portraitTex then
      if SetPortraitToTexture then
        pcall(SetPortraitToTexture, ptex, opts.portraitTex)
      else
        ptex:SetTexture(opts.portraitTex)
      end
    end
    local ring = badge:CreateTexture(nil, "OVERLAY")
    ring:SetSize(56, 56)
    ring:SetPoint("CENTER", badge, "CENTER", 0, 0)
    ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    -- 3.3.5a MiniMap-TrackingBorder 为 64x64 贴图，金属圆环位于左上 [1..36]×[1..36]，精准裁剪同心包裹徽章
    ring:SetTexCoord(0.015625, 0.5625, 0.015625, 0.5625)
    badge.icon = ptex
    frame.portraitBadge = badge
  end

  -- 标题文字（经典魔兽明黄 #FFD100）
  local title = header:CreateFontString(nil, "OVERLAY")
  UI.SetFont(title, 18, "OUTLINE")
  title:SetTextColor(1.0, 0.82, 0.0)
  title:SetPoint("LEFT", header, "LEFT", opts.portrait ~= false and 56 or 14, 0)
  title:SetText(opts.title or "")
  frame.titleText = title

  -- 右上经典暗红方圆大关闭键（44×44）
  if opts.noClose ~= true then
    local close = CreateFrame("Button", nil, header)
    close:SetSize(44, 44)
    close:SetPoint("RIGHT", header, "RIGHT", -4, 0)
    close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
    close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
    close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
    close:SetScript("OnClick", function()
      if opts.onClose then
        opts.onClose(frame)
      else
        frame:Hide()
      end
    end)
    frame.closeBtn = close
  end

  return frame
end

-- 经典暴雪暗绯红明黄字浮雕按钮（原生 UIPanelButtonTemplate）
function UI.CreateButton(parent, text, w, h, onClick, opts)
  opts = opts or {}
  local tmpl = opts.secure and "SecureActionButtonTemplate,UIPanelButtonTemplate" or "UIPanelButtonTemplate"
  local btn = CreateFrame("Button", opts.name, parent, tmpl)
  btn:SetSize(w or 120, h or 42)
  btn:SetText(text or "")
  local fs = btn:GetFontString()
  if fs then
    UI.SetFont(fs, opts.fontSize or 15, "OUTLINE")
    fs:SetTextColor(1.0, 0.82, 0.0)
  end
  if opts.danger then
    -- 警报暗红按钮（摧毁/放弃任务等高危操作，复用经典红底加暗调）
    local ntex = btn:GetNormalTexture()
    if ntex and ntex.SetVertexColor then ntex:SetVertexColor(0.85, 0.25, 0.25) end
  end
  if onClick then
    if opts.secure then
      btn:SetScript("PostClick", onClick)
    else
      btn:SetScript("OnClick", onClick)
    end
  end
  return btn
end

-- 经典魔兽金属梯形页签
function UI.CreateTab(parent, text, w, h, onClick)
  local tab = CreateFrame("Button", nil, parent)
  tab:SetSize(w or 92, h or 36)
  tab:SetBackdrop(UI.BACKDROP_INSET)
  tab:SetBackdropColor(0.32, 0.07, 0.07, 0.95)
  tab:SetBackdropBorderColor(0.55, 0.50, 0.44, 1)
  local fs = tab:CreateFontString(nil, "OVERLAY")
  UI.SetFont(fs, 14, "OUTLINE")
  fs:SetPoint("CENTER", tab, "CENTER", 0, 0)
  fs:SetText(text or "")
  fs:SetTextColor(0.88, 0.78, 0.55)
  tab.label = fs
  function tab:SetActive(active)
    self._active = active and true or false
    if self._active then
      self:SetBackdropColor(0.17, 0.15, 0.13, 1.0)
      self:SetBackdropBorderColor(0.82, 0.76, 0.64, 1)
      self.label:SetTextColor(1.0, 0.86, 0.15)
    else
      self:SetBackdropColor(0.30, 0.06, 0.06, 0.92)
      self:SetBackdropBorderColor(0.48, 0.44, 0.39, 1)
      self.label:SetTextColor(0.86, 0.76, 0.56)
    end
  end
  if onClick then tab:SetScript("OnClick", onClick) end
  return tab
end

-- 做旧发黄羊皮纸装饰渲染器（暴雪 3.3.5a 原生信纸底纹 + 焦黄旧边缘暗角 + 残缺撕裂边角 + 右下角翻卷一角）
local function applyAgedParchmentStyle(box)
  box:SetBackdropColor(0.76, 0.62, 0.39, 0.99)
  box:SetBackdropBorderColor(0.42, 0.28, 0.14, 1)

  -- 1. 暴雪 3.3.5a 原版羊皮纸信纸纤维双拼底纹（左 2/3 + 右 1/3 无缝拼接，染古旧暖黄）
  local texL = box:CreateTexture(nil, "BACKGROUND")
  texL:SetPoint("TOPLEFT", box, "TOPLEFT", 3, -3)
  texL:SetPoint("BOTTOMRIGHT", box, "BOTTOM", 68, 3)
  texL:SetTexture("Interface\\Stationery\\StationeryTest1")
  texL:SetTexCoord(0.02, 1.0, 0.02, 0.94)
  texL:SetVertexColor(0.86, 0.72, 0.45, 0.92)

  local texR = box:CreateTexture(nil, "BACKGROUND")
  texR:SetPoint("TOPLEFT", texL, "TOPRIGHT", 0, 0)
  texR:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 3)
  texR:SetTexture("Interface\\Stationery\\StationeryTest2")
  texR:SetTexCoord(0.0, 0.96, 0.02, 0.94)
  texR:SetVertexColor(0.86, 0.72, 0.45, 0.92)

  -- 2. 四边多层薄阶梯焦黄做旧暗角（避免单块渐变被压成硬色带，自然渐暗过渡）
  local bands = {
    { 4, 0.24 },
    { 9, 0.13 },
    { 15, 0.07 },
    { 22, 0.035 },
  }
  for _, b in ipairs(bands) do
    local sz, a = b[1], b[2]
    local topB = box:CreateTexture(nil, "BORDER")
    topB:SetTexture("Interface\\Buttons\\WHITE8X8")
    topB:SetVertexColor(0.28, 0.16, 0.05, a)
    topB:SetPoint("TOPLEFT", box, "TOPLEFT", 3, -3)
    topB:SetPoint("TOPRIGHT", box, "TOPRIGHT", -3, -3)
    topB:SetHeight(sz)

    local botB = box:CreateTexture(nil, "BORDER")
    botB:SetTexture("Interface\\Buttons\\WHITE8X8")
    botB:SetVertexColor(0.26, 0.14, 0.04, a * 1.15)
    botB:SetPoint("BOTTOMLEFT", box, "BOTTOMLEFT", 3, 3)
    botB:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 3)
    botB:SetHeight(sz + 2)

    local leftB = box:CreateTexture(nil, "BORDER")
    leftB:SetTexture("Interface\\Buttons\\WHITE8X8")
    leftB:SetVertexColor(0.28, 0.16, 0.05, a)
    leftB:SetPoint("TOPLEFT", box, "TOPLEFT", 3, -3)
    leftB:SetPoint("BOTTOMLEFT", box, "BOTTOMLEFT", 3, 3)
    leftB:SetWidth(sz)

    local rightB = box:CreateTexture(nil, "BORDER")
    rightB:SetTexture("Interface\\Buttons\\WHITE8X8")
    rightB:SetVertexColor(0.28, 0.16, 0.05, a)
    rightB:SetPoint("TOPRIGHT", box, "TOPRIGHT", -3, -3)
    rightB:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 3)
    rightB:SetWidth(sz)
  end

  -- 3. 极柔和古卷横折痕与茶渍老斑（不干扰正文清晰度）
  local creaseDark = box:CreateTexture(nil, "BORDER")
  creaseDark:SetTexture("Interface\\Buttons\\WHITE8X8")
  creaseDark:SetVertexColor(0.28, 0.16, 0.05, 0.11)
  creaseDark:SetPoint("LEFT", box, "LEFT", 14, 18)
  creaseDark:SetPoint("RIGHT", box, "RIGHT", -14, 18)
  creaseDark:SetHeight(2)

  local creaseLight = box:CreateTexture(nil, "BORDER")
  creaseLight:SetTexture("Interface\\Buttons\\WHITE8X8")
  creaseLight:SetVertexColor(0.98, 0.88, 0.64, 0.14)
  creaseLight:SetPoint("TOPLEFT", creaseDark, "BOTTOMLEFT", 0, 0)
  creaseLight:SetPoint("TOPRIGHT", creaseDark, "BOTTOMRIGHT", 0, 0)
  creaseLight:SetHeight(1)

  local stain1 = box:CreateTexture(nil, "BORDER")
  stain1:SetTexture("Interface\\Buttons\\WHITE8X8")
  stain1:SetVertexColor(0.38, 0.22, 0.08, 0.07)
  stain1:SetSize(74, 42)
  stain1:SetPoint("TOPLEFT", box, "TOPLEFT", 18, -14)

  local stain2 = box:CreateTexture(nil, "BORDER")
  stain2:SetTexture("Interface\\Buttons\\WHITE8X8")
  stain2:SetVertexColor(0.36, 0.20, 0.07, 0.065)
  stain2:SetSize(88, 48)
  stain2:SetPoint("BOTTOMLEFT", box, "BOTTOMLEFT", 28, 18)

  -- 4. 独立非交互边角做旧层（高于 ScrollFrame，不拦截点击）：模拟残缺磨损缺口 + 右下角立体翻卷一角
  local decor = CreateFrame("Frame", nil, box)
  decor:SetAllPoints(box)
  decor:SetFrameLevel(box:GetFrameLevel() + 4)

  local function addPatch(layer, _sub, r, g, b, a, w, h, pt, relPt, ox, oy)
    local t = decor:CreateTexture(nil, layer)
    t:SetTexture("Interface\\Buttons\\WHITE8X8")
    t:SetVertexColor(r, g, b, a)
    t:SetSize(w, h)
    t:SetPoint(pt, decor, relPt, ox, oy)
    return t
  end

  -- 4a. 右上角残缺磨损缺口（阶梯撕裂角 + 焦棕烧边）
  local trNotch = {
    { 18, 4, -3, -3 },
    { 13, 4, -3, -7 },
    { 9,  4, -3, -11 },
    { 5,  4, -3, -15 },
  }
  for _, n in ipairs(trNotch) do
    addPatch("ARTWORK", 1, 0.30, 0.17, 0.06, 0.82, n[1] + 2, n[2] + 2, "TOPRIGHT", "TOPRIGHT", n[3] - 1, n[4])
    addPatch("ARTWORK", 2, 0.09, 0.08, 0.072, 0.98, n[1], n[2], "TOPRIGHT", "TOPRIGHT", n[3], n[4])
  end

  -- 4b. 左下角轻微残缺破边
  local blNotch = {
    { 16, 4, 3, 3 },
    { 11, 4, 3, 7 },
    { 6,  4, 3, 11 },
  }
  for _, n in ipairs(blNotch) do
    addPatch("ARTWORK", 1, 0.30, 0.17, 0.06, 0.80, n[1] + 2, n[2] + 2, "BOTTOMLEFT", "BOTTOMLEFT", n[3], n[4])
    addPatch("ARTWORK", 2, 0.09, 0.08, 0.072, 0.98, n[1], n[2], "BOTTOMLEFT", "BOTTOMLEFT", n[3], n[4])
  end

  -- 4c. 顶边靠左小撕裂缺口（模拟纸边岁月裂缝）
  addPatch("ARTWORK", 1, 0.28, 0.16, 0.05, 0.85, 8, 5, "TOPLEFT", "TOPLEFT", 142, -3)
  addPatch("ARTWORK", 2, 0.09, 0.08, 0.072, 0.98, 6, 4, "TOPLEFT", "TOPLEFT", 143, -3)
  addPatch("ARTWORK", 1, 0.28, 0.16, 0.05, 0.75, 4, 6, "TOPLEFT", "TOPLEFT", 144, -7)
  addPatch("ARTWORK", 2, 0.09, 0.08, 0.072, 0.96, 2, 5, "TOPLEFT", "TOPLEFT", 145, -7)

  -- 4d. 右下角立体翻卷起来的羊皮纸一角（标准 45° 折纸几何：右下深石镂空三角 + 左上翻折纸背曲面 + 柔和折影）
  local curlSteps = 9
  local stepSz = 3
  local curlSpan = curlSteps * stepSz -- 27px
  -- 卷角顶边投射在纸面上的微暗阴影
  addPatch("ARTWORK", 2, 0.20, 0.11, 0.03, 0.34, curlSpan + 2, 3, "BOTTOMRIGHT", "BOTTOMRIGHT", -4, 3 + curlSpan)
  for s = 0, curlSteps - 1 do
    local holeW = (curlSteps - s) * stepSz -- s=0 时 27px，s=8 时 3px
    local yOff = 3 + s * stepSz
    -- 纸角掀起后露出的深石底板（右下三角，占 [-(3+holeW), -3]）
    addPatch("ARTWORK", 1, 0.085, 0.075, 0.068, 0.99, holeW, stepSz, "BOTTOMRIGHT", "BOTTOMRIGHT", -3, yOff)
    -- 翻卷到折痕线左上方的羊皮纸背面（左上三角，右缘贴在 -(3+holeW)，左缘对齐 -(3+curlSpan)）
    local flapW = s * stepSz
    if flapW > 0 then
      local ratio = s / (curlSteps - 1)
      local cr = 0.66 + ratio * 0.22
      local cg = 0.51 + ratio * 0.22
      local cb = 0.28 + ratio * 0.19
      local foldX = -(3 + holeW)
      -- 翻折纸背左侧投射到纸面的深棕投影
      addPatch("ARTWORK", 2, 0.18, 0.10, 0.03, 0.38, 3, stepSz, "BOTTOMRIGHT", "BOTTOMRIGHT", -(3 + curlSpan), yOff)
      -- 焦棕卷边轮廓
      addPatch("OVERLAY", 1, 0.34, 0.20, 0.08, 0.90, flapW + 1, stepSz + 1, "BOTTOMRIGHT", "BOTTOMRIGHT", foldX, yOff)
      -- 翻卷纸背暖黄曲面主体
      addPatch("OVERLAY", 2, cr, cg, cb, 0.97, flapW, stepSz, "BOTTOMRIGHT", "BOTTOMRIGHT", foldX, yOff)
      -- 贴近折痕线的纸张圆柱高光反光带
      local hiW = math.min(flapW, 5)
      addPatch("OVERLAY", 3, 0.94, 0.84, 0.58, 0.55, hiW, stepSz, "BOTTOMRIGHT", "BOTTOMRIGHT", foldX, yOff)
    end
  end
  box.parchmentDecor = decor
end

-- 经典内凹底板（暗石板或做旧发黄残缺卷角羊皮纸 Parchment）
function UI.CreateInsetBox(parent, isParchment)
  local box = CreateFrame("Frame", nil, parent)
  box:SetBackdrop(UI.BACKDROP_INSET)
  if isParchment then
    applyAgedParchmentStyle(box)
  else
    box:SetBackdropColor(0.075, 0.068, 0.062, 0.95)
    box:SetBackdropBorderColor(0.42, 0.38, 0.34, 1)
  end
  UI.BindDismissCompare(box, false)
  return box
end

-- 经典魔兽凹陷物品/装备格（52~56px 大触控热区）
function UI.CreateItemSlot(parent, size, opts)
  opts = opts or {}
  size = size or 54
  local btn = CreateFrame("Button", opts.name, parent)
  btn:SetSize(size, size)
  btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  btn:RegisterForDrag("LeftButton")

  local bg = btn:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(btn)
  bg:SetTexture("Interface\\Buttons\\UI-EmptySlot")
  bg:SetTexCoord(0.16, 0.84, 0.16, 0.84)
  btn.emptyBg = bg

  local icon = btn:CreateTexture(nil, "ARTWORK")
  icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 3, -3)
  icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -3, 3)
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  icon:Hide()
  btn.icon = icon

  -- 不可用红色暗蒙层
  local tint = btn:CreateTexture(nil, "ARTWORK")
  tint:SetAllPoints(icon)
  tint:SetTexture("Interface\\Buttons\\WHITE8X8")
  tint:SetVertexColor(0.85, 0.10, 0.10, 0.36)
  tint:Hide()
  btn.unusableTint = tint

  -- 品质细边框架（4条精准边框线，零外置贴图）
  local function makeEdge()
    local t = btn:CreateTexture(nil, "OVERLAY")
    t:SetTexture("Interface\\Buttons\\WHITE8X8")
    return t
  end
  local bTop, bBot, bLeft, bRight = makeEdge(), makeEdge(), makeEdge(), makeEdge()
  bTop:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0); bTop:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, 0); bTop:SetHeight(2)
  bBot:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 0); bBot:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0); bBot:SetHeight(2)
  bLeft:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0); bLeft:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 0); bLeft:SetWidth(2)
  bRight:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, 0); bRight:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0); bRight:SetWidth(2)
  btn._borders = { bTop, bBot, bLeft, bRight }

  function btn:SetBorderColor(r, g, b, a, thick)
    thick = thick or 2
    bTop:SetHeight(thick); bBot:SetHeight(thick)
    bLeft:SetWidth(thick); bRight:SetWidth(thick)
    for _, t in ipairs(self._borders) do
      t:SetVertexColor(r, g, b, a or 1)
    end
  end
  btn:SetBorderColor(0.38, 0.35, 0.31, 0.95, 2)

  -- 选中亮黄外框（4 条紧贴外沿的高亮边线，内部 100% 透明不遮挡物品图标中心）
  local function makeSelEdge()
    local t = btn:CreateTexture(nil, "OVERLAY")
    t:SetTexture("Interface\\Buttons\\WHITE8X8")
    t:SetVertexColor(1.0, 0.86, 0.14, 1.0)
    t:Hide()
    return t
  end
  local sTop, sBot, sLeft, sRight = makeSelEdge(), makeSelEdge(), makeSelEdge(), makeSelEdge()
  sTop:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0); sTop:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, 0); sTop:SetHeight(3)
  sBot:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 0); sBot:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0); sBot:SetHeight(3)
  sLeft:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0); sLeft:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 0); sLeft:SetWidth(3)
  sRight:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, 0); sRight:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0); sRight:SetWidth(3)
  local selEdges = { sTop, sBot, sLeft, sRight }
  btn.selGlow = {
    _shown = false,
    Show = function(self)
      self._shown = true
      for _, t in ipairs(selEdges) do t:Show() end
    end,
    Hide = function(self)
      self._shown = false
      for _, t in ipairs(selEdges) do t:Hide() end
    end,
    IsShown = function(self)
      return self._shown
    end,
  }

  -- 冷却转盘
  local cd = CreateFrame("Cooldown", nil, btn, "CooldownFrameTemplate")
  cd:SetAllPoints(icon)
  btn.cooldown = cd

  -- 左上装等 / 右下堆叠数
  local ilvl = btn:CreateFontString(nil, "OVERLAY")
  UI.SetFont(ilvl, 12, "OUTLINE")
  ilvl:SetPoint("TOPLEFT", btn, "TOPLEFT", 4, -3)
  ilvl:SetTextColor(1.0, 0.85, 0.15)
  btn.ilvlText = ilvl

  local cnt = btn:CreateFontString(nil, "OVERLAY")
  UI.SetFont(cnt, 13, "OUTLINE")
  cnt:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -4, 3)
  cnt:SetTextColor(1, 1, 1)
  btn.countText = cnt

  -- 任务感叹号徽标
  local qmark = btn:CreateFontString(nil, "OVERLAY")
  UI.SetFont(qmark, 16, "OUTLINE")
  qmark:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -3, -1)
  qmark:SetText("!")
  qmark:SetTextColor(1.0, 0.85, 0.0)
  qmark:Hide()
  btn.questMark = qmark

  local hi = btn:CreateTexture(nil, "HIGHLIGHT")
  hi:SetAllPoints(icon)
  hi:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
  hi:SetBlendMode("ADD")

  return btn
end

-- 单指滑屏友好 ScrollFrame（启用 OnMouseWheel + 右侧精简滚动指示条）
function UI.CreateScrollBox(parent, w, h)
  local sf = CreateFrame("ScrollFrame", nil, parent)
  sf:SetSize(w or 300, h or 300)
  sf:EnableMouseWheel(true)

  local child = CreateFrame("Frame", nil, sf)
  child:SetSize((w or 300) - 10, h or 300)
  sf:SetScrollChild(child)
  sf.content = child
  UI.BindDismissCompare(sf, false)
  UI.BindDismissCompare(child, false)

  -- 右侧经典石铁细轨 + 滑块指示器
  local track = CreateFrame("Frame", nil, sf)
  track:SetWidth(8)
  track:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -1, -2)
  track:SetPoint("BOTTOMRIGHT", sf, "BOTTOMRIGHT", -1, 2)
  local tbg = track:CreateTexture(nil, "BACKGROUND")
  tbg:SetAllPoints(track)
  tbg:SetTexture("Interface\\Buttons\\WHITE8X8")
  tbg:SetVertexColor(0.06, 0.05, 0.05, 0.8)
  local thumb = track:CreateTexture(nil, "ARTWORK")
  thumb:SetWidth(6)
  thumb:SetTexture("Interface\\Buttons\\WHITE8X8")
  thumb:SetVertexColor(0.62, 0.56, 0.46, 0.92)
  sf._track = track
  sf._thumb = thumb

  local function updateThumb()
    local range = sf:GetVerticalScrollRange() or 0
    if range <= 1 then
      track:Hide()
      return
    end
    track:Show()
    local cur = sf:GetVerticalScroll() or 0
    local vh = sf:GetHeight() or 200
    local th = math.max(28, math.min(vh - 8, (vh / (vh + range)) * (vh - 8)))
    local travel = math.max(1, (vh - 8) - th)
    local ratio = math.max(0, math.min(1, cur / range))
    thumb:SetHeight(th)
    thumb:ClearAllPoints()
    thumb:SetPoint("TOP", track, "TOP", 0, -(2 + ratio * travel))
  end

  function sf:SetContentHeight(ch)
    local vw = sf:GetWidth() or w or 300
    child:SetWidth(math.max(40, vw - 12))
    child:SetHeight(math.max(ch or 10, sf:GetHeight() or 100))
    local range = sf:GetVerticalScrollRange() or 0
    local cur = sf:GetVerticalScroll() or 0
    if cur > range then sf:SetVerticalScroll(range) end
    updateThumb()
  end

  sf:SetScript("OnMouseWheel", function(self, delta)
    local range = self:GetVerticalScrollRange() or 0
    if range <= 0 then return end
    local cur = self:GetVerticalScroll() or 0
    local nextVal = cur - (delta or 0) * 44
    if nextVal < 0 then nextVal = 0 end
    if nextVal > range then nextVal = range end
    self:SetVerticalScroll(nextVal)
    updateThumb()
  end)

  sf:SetScript("OnScrollRangeChanged", updateThumb)
  sf:SetScript("OnVerticalScroll", updateThumb)
  return sf
end

-- 原生隐藏扫描 Tooltip：100% 忠实读取 3.3.5a 属性/附魔/宝石/套装/绑定/冷却文本
local scanTT = CreateFrame("GameTooltip", "AnillaScanTooltip", UIParent, "GameTooltipTemplate")
scanTT:SetOwner(UIParent, "ANCHOR_NONE")

local compareScanTT = CreateFrame("GameTooltip", "AnillaCompareScanTooltip", UIParent, "GameTooltipTemplate")
compareScanTT:SetOwner(UIParent, "ANCHOR_NONE")

local function readTooltipLines(tt, prefix)
  local lines = {}
  local n = tt:NumLines() or 0
  for i = 1, n do
    local l = _G[prefix .. "TextLeft" .. i]
    local r = _G[prefix .. "TextRight" .. i]
    local lt = l and l:GetText() or nil
    local rt = r and r:GetText() or nil
    if (lt and lt ~= "") or (rt and rt ~= "") then
      local lr, lg, lb = 1, 1, 1
      if l and l.GetTextColor then lr, lg, lb = l:GetTextColor() end
      local rr, rg, rb = 1, 1, 1
      if r and r.GetTextColor then rr, rg, rb = r:GetTextColor() end
      lines[#lines + 1] = {
        left = lt or "", lr = lr, lg = lg, lb = lb,
        right = rt or "", rr = rr, rg = rg, rb = rb,
      }
    end
  end
  return lines
end

function UI.ScanTooltip(setterFn)
  scanTT:ClearLines()
  scanTT:SetOwner(UIParent, "ANCHOR_NONE")
  local ok = pcall(setterFn, scanTT)
  if not ok then return {} end
  local res = readTooltipLines(scanTT, "AnillaScanTooltip")
  scanTT:Hide()
  return res
end

-- 在固定详情面板内渲染扫描出来的原生 Tooltip 行（可单指上下滑屏，零溢出）
function UI.CreateTooltipViewer(parent, w, h)
  local box = CreateFrame("Frame", nil, parent)
  box:SetSize(w or 300, h or 240)
  box:SetBackdrop(UI.BACKDROP_TOOLTIP)
  box:SetBackdropColor(0.04, 0.04, 0.055, 0.96)
  box:SetBackdropBorderColor(0.56, 0.54, 0.50, 1)

  local sf = UI.CreateScrollBox(box, (w or 300) - 16, (h or 240) - 16)
  sf:SetPoint("TOPLEFT", box, "TOPLEFT", 8, -8)
  sf:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -8, 8)
  box.scroll = sf
  box.rows = {}
  UI.BindDismissCompare(box, false)

  function box:SetLines(lines)
    local content = sf.content
    local cw = math.max(120, (sf:GetWidth() or (w - 20)) - 14)
    local y = -2
    local count = lines and #lines or 0
    for i = 1, count do
      local info = lines[i]
      local row = self.rows[i]
      if not row then
        row = CreateFrame("Frame", nil, content)
        local lf = row:CreateFontString(nil, "OVERLAY")
        lf:SetJustifyH("LEFT")
        lf:SetWordWrap(true)
        local rf = row:CreateFontString(nil, "OVERLAY")
        rf:SetJustifyH("RIGHT")
        row.left = lf
        row.right = rf
        self.rows[i] = row
      end
      local fsz = (i == 1) and 16 or 14
      UI.SetFont(row.left, fsz, i == 1 and "OUTLINE" or "")
      UI.SetFont(row.right, 14, "")
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, y)
      row:SetWidth(cw)
      row.left:ClearAllPoints()
      row.left:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
      row.right:ClearAllPoints()
      row.right:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
      if info.right and info.right ~= "" then
        row.right:SetText(info.right)
        row.right:SetTextColor(info.rr, info.rg, info.rb)
        row.right:Show()
        local rw = (row.right.GetStringWidth and row.right:GetStringWidth() or 60) + 10
        row.left:SetWidth(math.max(60, cw - rw))
      else
        row.right:SetText("")
        row.right:Hide()
        row.left:SetWidth(cw)
      end
      row.left:SetText(info.left or "")
      row.left:SetTextColor(info.lr, info.lg, info.lb)
      local lh = (row.left.GetStringHeight and row.left:GetStringHeight()) or (fsz + 4)
      if lh < fsz + 4 then lh = fsz + 4 end
      row:SetHeight(lh + 3)
      row:Show()
      y = y - (lh + 4)
    end
    for i = count + 1, #self.rows do
      self.rows[i]:Hide()
    end
    sf:SetVerticalScroll(0)
    sf:SetContentHeight(-y + 8)
  end

  function box:Clear(placeholder)
    if placeholder and placeholder ~= "" then
      self:SetLines({ { left = placeholder, lr = 0.72, lg = 0.68, lb = 0.60, right = "" } })
    else
      self:SetLines({})
    end
  end

  return box
end

-- 轻量专用原生风装备对比浮卡（零插件 Hook 干扰、零 GameTooltip_ShowCompareItem 重入卡顿）
local compareCards = {}

local function ensureCompareCard(idx)
  if compareCards[idx] then return compareCards[idx] end
  local card = CreateFrame("Frame", "AnillaCompareCard" .. idx, UIParent)
  card:SetFrameStrata("TOOLTIP")
  card:SetFrameLevel(40 + idx)
  card:SetClampedToScreen(true)
  card:EnableMouse(true)
  card:SetBackdrop(UI.BACKDROP_TOOLTIP)
  card:SetBackdropColor(0.05, 0.045, 0.055, 0.97)
  card:SetBackdropBorderColor(0.76, 0.68, 0.48, 1)
  card:SetSize(304, 260)

  local hint = card:CreateFontString(nil, "OVERLAY")
  UI.SetFont(hint, 12, "")
  hint:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -10, 6)
  hint:SetText("轻点卡片或空白处关闭")
  hint:SetTextColor(0.65, 0.60, 0.50)

  card.rows = {}
  card:SetScript("OnMouseDown", function()
    UI.HideCompare()
  end)
  card:Hide()
  compareCards[idx] = card
  return card
end

local function layoutCompareCard(card, lines)
  local cardW = 304
  local cw = cardW - 22
  local y = -10
  local count = lines and #lines or 0
  for i = 1, count do
    local info = lines[i]
    local row = card.rows[i]
    if not row then
      row = CreateFrame("Frame", nil, card)
      local lf = row:CreateFontString(nil, "OVERLAY")
      lf:SetJustifyH("LEFT")
      lf:SetWordWrap(true)
      local rf = row:CreateFontString(nil, "OVERLAY")
      rf:SetJustifyH("RIGHT")
      row.left = lf
      row.right = rf
      card.rows[i] = row
    end
    local fsz = (i <= 2) and 15 or 13
    UI.SetFont(row.left, fsz, i <= 2 and "OUTLINE" or "")
    UI.SetFont(row.right, 13, "")
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", card, "TOPLEFT", 11, y)
    row:SetWidth(cw)
    row.left:ClearAllPoints()
    row.left:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    row.right:ClearAllPoints()
    row.right:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
    if info.right and info.right ~= "" then
      row.right:SetText(info.right)
      row.right:SetTextColor(info.rr, info.rg, info.rb)
      row.right:Show()
      local rw = (row.right.GetStringWidth and row.right:GetStringWidth() or 56) + 10
      row.left:SetWidth(math.max(60, cw - rw))
    else
      row.right:SetText("")
      row.right:Hide()
      row.left:SetWidth(cw)
    end
    row.left:SetText(info.left or "")
    row.left:SetTextColor(info.lr, info.lg, info.lb)
    local lh = (row.left.GetStringHeight and row.left:GetStringHeight()) or (fsz + 4)
    if lh < fsz + 4 then lh = fsz + 4 end
    row:SetHeight(lh + 2)
    row:Show()
    y = y - (lh + 4)
  end
  for i = count + 1, #card.rows do
    card.rows[i]:Hide()
  end
  local totalH = math.max(96, math.min(640, -y + 30))
  card:SetSize(cardW, totalH)
end

function UI.IsCompareShown()
  for i = 1, 3 do
    if compareCards[i] and compareCards[i]:IsShown() then
      return true
    end
  end
  return false
end

-- 一键显示/关闭原版装备对比浮卡（纯原生 SetHyperlinkCompareItem 扫描 + 专用轻量浮卡，零卡顿不失灵）
-- opts 可为 nil / link 字符串 / { link = ..., compareOnly = true, silent = true }
function UI.ShowCompare(anchor, setterFn, side, opts)
  UI.HideCompare()
  local linkHint, compareOnly, silent = nil, false, false
  if type(opts) == "table" then
    linkHint = opts.link
    compareOnly = opts.compareOnly and true or false
    silent = opts.silent and true or false
  elseif type(opts) == "string" then
    linkHint = opts
  end

  scanTT:ClearLines()
  scanTT:SetOwner(UIParent, "ANCHOR_NONE")
  local ok = pcall(setterFn, scanTT)
  if not ok then
    scanTT:Hide()
    return false
  end
  local mainLines = not compareOnly and readTooltipLines(scanTT, "AnillaScanTooltip") or nil
  local link = linkHint
  if (not link or link == "") and scanTT.GetItem then
    local _, l = scanTT:GetItem()
    link = l
  end

  local results = {}
  if not compareOnly and mainLines and #mainLines > 0 then
    results[#results + 1] = mainLines
  end
  if link and link ~= "" and compareScanTT.SetHyperlinkCompareItem then
    for offset = 1, 2 do
      compareScanTT:ClearLines()
      compareScanTT:SetOwner(UIParent, "ANCHOR_NONE")
      local cok, matched = pcall(compareScanTT.SetHyperlinkCompareItem, compareScanTT, link, offset, false, scanTT)
      if cok and matched then
        local lines = readTooltipLines(compareScanTT, "AnillaCompareScanTooltip")
        if #lines > 0 then
          results[#results + 1] = lines
        end
      end
      compareScanTT:Hide()
    end
  end
  scanTT:Hide()

  if #results == 0 then
    if not silent then
      if compareOnly then
        UI.Toast("当前部位未装备物品，无可对比", 0.92, 0.84, 0.58)
      else
        UI.Toast("无法读取该物品属性信息", 0.92, 0.80, 0.45)
      end
    end
    return false
  end

  local ref = anchor or UIParent
  for idx, lines in ipairs(results) do
    local card = ensureCompareCard(idx)
    layoutCompareCard(card, lines)
    card:ClearAllPoints()
    if side == "LEFT" then
      if idx == 1 then
        card:SetPoint("TOPRIGHT", ref, "TOPLEFT", -8, -4)
      else
        card:SetPoint("TOPRIGHT", compareCards[idx - 1], "TOPLEFT", -8, 0)
      end
    else
      if idx == 1 then
        card:SetPoint("TOPLEFT", ref, "TOPRIGHT", 8, -4)
      else
        card:SetPoint("TOPLEFT", compareCards[idx - 1], "TOPRIGHT", 8, 0)
      end
    end
    card:Show()
  end
  return true
end

function UI.HideCompare()
  for i = 1, 3 do
    if compareCards[i] and compareCards[i]:IsShown() then
      compareCards[i]:Hide()
    end
  end
  if GameTooltip and GameTooltip:IsShown() then GameTooltip:Hide() end
  if ShoppingTooltip1 and ShoppingTooltip1:IsShown() then ShoppingTooltip1:Hide() end
  if ShoppingTooltip2 and ShoppingTooltip2:IsShown() then ShoppingTooltip2:Hide() end
end

-- 统一发物品链接到聊天输入框（避免 ChatFrame_OpenChat 延迟覆写清空链接）
function UI.InsertChatLink(link)
  if not link or link == "" then return false end
  if ANILLA_INSERT_CHAT_LINK then
    return ANILLA_INSERT_CHAT_LINK(link)
  end
  if ANILLA_FOCUS_CHAT then ANILLA_FOCUS_CHAT() end
  if ChatEdit_InsertLink then
    return ChatEdit_InsertLink(link)
  end
  return false
end

--------------------------------------------------------------------------------
-- 4. 全局大面板遮罩、互斥管理器与战斗 HUD 自动退让桥接
--------------------------------------------------------------------------------
local modalRegistry = {} -- { frame = ..., exclusive = true, combatClose = true }
local backdrop = CreateFrame("Button", "AnillaModalBackdrop", UIParent)
backdrop:SetAllPoints(UIParent)
backdrop:SetFrameStrata("MEDIUM")
backdrop:SetFrameLevel(1)
backdrop:EnableMouse(true)
local btex = backdrop:CreateTexture(nil, "BACKGROUND")
btex:SetAllPoints(backdrop)
btex:SetTexture("Interface\\Buttons\\WHITE8X8")
btex:SetVertexColor(0, 0, 0, 0.44)
backdrop:Hide()

local function hasStaticPopupShown()
  for i = 1, 4 do
    local p = _G["StaticPopup" .. i]
    if p and p:IsShown() then return true end
  end
  return false
end

local function refreshBackdrop()
  local any = false
  for _, entry in ipairs(modalRegistry) do
    if entry.frame and entry.frame:IsShown() and entry.useBackdrop ~= false then
      any = true
      break
    end
  end
  if any then
    backdrop:Show()
  else
    backdrop:Hide()
  end
end

backdrop:SetScript("OnMouseDown", function(self)
  if hasStaticPopupShown() then return end
  if UI.IsCompareShown() then
    UI.HideCompare()
    self._dismissedCompareAt = GetTime and GetTime() or 0
  end
end)

backdrop:SetScript("OnClick", function(self)
  if hasStaticPopupShown() then return end
  local now = GetTime and GetTime() or 0
  if self._dismissedCompareAt and (now - self._dismissedCompareAt) < 0.35 then
    self._dismissedCompareAt = nil
    return
  end
  if UI.IsCompareShown() then
    UI.HideCompare()
    return
  end
  if (CursorHasItem and CursorHasItem()) or (CursorHasSpell and CursorHasSpell()) then return end
  for _, entry in ipairs(modalRegistry) do
    if entry.frame and entry.frame:IsShown() and entry.closeOnBackdrop ~= false then
      if entry.onClose then
        pcall(entry.onClose, entry.frame)
      else
        entry.frame:Hide()
      end
    end
  end
  UI.HideCompare()
  refreshBackdrop()
end)

-- 非阻塞浮窗（如拾取/Roll）弹出对比卡片时，轻点游戏世界空白处同样可关闭对比卡片
if WorldFrame and WorldFrame.HookScript then
  pcall(WorldFrame.HookScript, WorldFrame, "OnMouseDown", function()
    if UI.IsCompareShown() then
      UI.HideCompare()
    end
  end)
end

function UI.RegisterModal(frame, opts)
  opts = opts or {}
  local entry = {
    frame = frame,
    group = opts.group,
    exclusive = opts.exclusive ~= false,
    combatClose = opts.combatClose ~= false,
    useBackdrop = opts.useBackdrop ~= false,
    closeOnBackdrop = opts.closeOnBackdrop ~= false,
    onClose = opts.onClose,
  }
  modalRegistry[#modalRegistry + 1] = entry
  if frame.GetName and frame:GetName() and UISpecialFrames then
    local name = frame:GetName()
    local exists = false
    for _, n in ipairs(UISpecialFrames) do
      if n == name then exists = true; break end
    end
    if not exists then table.insert(UISpecialFrames, name) end
  end
  frame:HookScript("OnShow", function(self)
    if entry.exclusive then
      for _, other in ipairs(modalRegistry) do
        if other.frame ~= self and other.frame:IsShown() then
          if not (entry.group and other.group == entry.group) then
            if other.onClose then pcall(other.onClose, other.frame) else other.frame:Hide() end
          end
        end
      end
    end
    refreshBackdrop()
  end)
  frame:HookScript("OnHide", function()
    UI.HideCompare()
    refreshBackdrop()
  end)
end

-- 原版大窗与 DragonUI 大窗也纳入战斗 HUD 自动退让检测
local STOCK_MODAL_NAMES = {
  "CharacterFrame", "SpellBookFrame", "PlayerTalentFrame", "QuestLogFrame",
  "FriendsFrame", "LFDParentFrame", "LFRParentFrame", "PVPParentFrame",
  "TradeSkillFrame", "ClassTrainerFrame", "AuctionFrame", "MailFrame",
  "AchievementFrame", "InterfaceOptionsFrame", "VideoOptionsFrame", "AudioOptionsFrame",
  "WorldMapFrame", "MerchantFrame", "BankFrame", "GuildBankFrame",
  "GossipFrame", "QuestFrame", "InspectFrame", "DressUpFrame",
  "MacroFrame", "GameMenuFrame", "KeyBindingFrame",
  "DragonUI_SpellbookFrame", "DragonUI_BagsterFrame1", "DragonUI_BagsterFrame2",
  "DragonUICollectionsFrame", "DragonUI_TalentFrame", "DragonUI_ProfessionsFrame",
}

function _G.ANILLA_HAS_MODAL_PANEL()
  for _, entry in ipairs(modalRegistry) do
    if entry.frame and entry.frame:IsShown() then
      return true
    end
  end
  for _, name in ipairs(STOCK_MODAL_NAMES) do
    local f = _G[name]
    if f and f.IsShown and f:IsShown() and (not f.GetAlpha or f:GetAlpha() > 0.05) then
      return true
    end
  end
  return false
end

-- 进战自动收起非战斗大面板（背包/人物/商人/任务日志等），绝不关闭拾取/Roll 点浮窗
local combatGuard = CreateFrame("Frame")
combatGuard:RegisterEvent("PLAYER_REGEN_DISABLED")
combatGuard:SetScript("OnEvent", function()
  if not ANILLA_CLOSE_PANELS_IN_COMBAT then return end
  for _, entry in ipairs(modalRegistry) do
    if entry.combatClose and entry.frame and entry.frame:IsShown() then
      if entry.onClose then pcall(entry.onClose, entry.frame) else entry.frame:Hide() end
    end
  end
end)

--------------------------------------------------------------------------------
-- 5. 基础原生控件手游化：DropDownList1~2、StaticPopup1~4、StackSplitFrame、ItemRefTooltip
--------------------------------------------------------------------------------

-- 5a. DropDownList1~2 行高放大至 38px + 防裁切（零 taint hooksecurefunc）
local function enhanceDropDown(listIdx)
  local list = _G["DropDownList" .. listIdx]
  if not list or not list:IsShown() then return end
  list:SetClampedToScreen(true)
  local num = list.numButtons or 0
  if num <= 0 then return end
  local rowH = 38
  local maxW = 220
  for i = 1, num do
    local btn = _G["DropDownList" .. listIdx .. "Button" .. i]
    if btn and btn:IsShown() then
      btn:SetHeight(rowH)
      local nt = _G["DropDownList" .. listIdx .. "Button" .. i .. "NormalText"]
      if nt then
        UI.SetFont(nt, 15, "")
        local sw = (nt.GetStringWidth and nt:GetStringWidth() or 120) + 64
        if sw > maxW then maxW = math.min(360, sw) end
      end
      btn:ClearAllPoints()
      btn:SetPoint("TOPLEFT", list, "TOPLEFT", 12, -(12 + (i - 1) * rowH))
      -- 手机无悬停：点击带二级箭头的菜单项也能平滑展开 DropDownList2
      local arrow = _G["DropDownList" .. listIdx .. "Button" .. i .. "ExpandArrow"]
      if arrow and arrow:IsShown() then
        arrow:SetSize(24, 24)
      end
    end
  end
  for i = 1, num do
    local btn = _G["DropDownList" .. listIdx .. "Button" .. i]
    if btn and btn:IsShown() then
      btn:SetWidth(maxW - 24)
    end
  end
  list:SetWidth(maxW)
  list:SetHeight(math.min(620, num * rowH + 24))
end

if hooksecurefunc then
  pcall(hooksecurefunc, "ToggleDropDownMenu", function(level)
    enhanceDropDown(level or 1)
  end)
  pcall(hooksecurefunc, "UIDropDownMenu_CreateFrames", function(level)
    enhanceDropDown(level or 1)
  end)
end

-- 5b. StaticPopup1~4 厚实暗石底板 + 防按钮输入框重叠重排 + 避让安卓软键盘
local function enhanceStaticPopups()
  for i = 1, 4 do
    local p = _G["StaticPopup" .. i]
    if p and p:IsShown() then
      p:SetClampedToScreen(true)
      p:SetFrameStrata("FULLSCREEN_DIALOG")
      p:SetFrameLevel(90 + i)
      -- 强制铺实经典魔兽暗石底板，彻底修复原版透明底透出下方背包格的问题
      p:SetBackdrop(UI.BACKDROP_WINDOW)
      p:SetBackdropColor(0.08, 0.072, 0.065, 0.97)
      p:SetBackdropBorderColor(0.78, 0.73, 0.65, 1)

      local popW = math.max(460, p:GetWidth() or 460)
      p:SetWidth(popW)

      local alertIcon = _G["StaticPopup" .. i .. "AlertIcon"]
      local hasIcon = alertIcon and alertIcon:IsShown()
      if hasIcon then
        alertIcon:SetSize(36, 36)
        alertIcon:ClearAllPoints()
        alertIcon:SetPoint("TOPLEFT", p, "TOPLEFT", 22, -24)
      end

      local txt = _G["StaticPopup" .. i .. "Text"]
      local textH = 44
      if txt then
        UI.SetFont(txt, 15, "")
        txt:SetTextColor(1.0, 0.94, 0.80)
        local leftPad = hasIcon and 68 or 26
        local textW = math.max(260, popW - leftPad - 26)
        txt:SetWidth(textW)
        txt:ClearAllPoints()
        txt:SetPoint("TOP", p, "TOP", hasIcon and 16 or 0, -24)
        local sh = (txt.GetStringHeight and txt:GetStringHeight()) or 40
        textH = math.max(36, sh)
      end

      local visibleBtns = {}
      for bi = 1, 3 do
        local b = _G["StaticPopup" .. i .. "Button" .. bi]
        if b and b:IsShown() then
          visibleBtns[#visibleBtns + 1] = b
        end
      end
      local btnH = 40
      local btnW = (#visibleBtns >= 3) and 126 or 146
      local btnGap = 18
      local totalBtnW = #visibleBtns * btnW + math.max(0, #visibleBtns - 1) * btnGap
      local startX = -totalBtnW / 2 + btnW / 2
      for idx, b in ipairs(visibleBtns) do
        b:SetSize(btnW, btnH)
        b:ClearAllPoints()
        b:SetPoint("BOTTOM", p, "BOTTOM", startX + (idx - 1) * (btnW + btnGap), 20)
        local fs = b:GetFontString()
        if fs then
          UI.SetFont(fs, 15, "OUTLINE")
          fs:SetTextColor(1.0, 0.85, 0.15)
        end
      end

      local eb = _G["StaticPopup" .. i .. "EditBox"]
      local hasInput = eb and eb:IsShown()
      if hasInput then
        -- 隐藏原版三条灰色细边框贴图，换上清晰内凹暗框，避免遮挡文字或与按钮挤压
        for _, suf in ipairs({ "Left", "Right", "Mid" }) do
          local st = _G["StaticPopup" .. i .. "EditBox" .. suf]
          if st and st.Hide then st:Hide() end
        end
        eb:SetSize(268, 38)
        eb:SetBackdrop(UI.BACKDROP_INSET)
        eb:SetBackdropColor(0.04, 0.038, 0.035, 0.98)
        eb:SetBackdropBorderColor(0.68, 0.62, 0.50, 1)
        if eb.SetTextInsets then pcall(eb.SetTextInsets, eb, 12, 12, 0, 0) end
        UI.SetFont(eb, 16, "")
        eb:SetTextColor(1, 1, 1)
        eb:ClearAllPoints()
        eb:SetPoint("BOTTOM", p, "BOTTOM", 0, 76)
      end

      local moneyInput = _G["StaticPopup" .. i .. "MoneyInputFrame"]
      local hasMoney = moneyInput and moneyInput:IsShown()
      if hasMoney then
        moneyInput:ClearAllPoints()
        moneyInput:SetPoint("BOTTOM", p, "BOTTOM", 0, 76)
      end

      local extraH = (hasInput or hasMoney) and 142 or 92
      local targetH = math.max(hasInput and 206 or 154, 24 + textH + extraH)
      p:SetHeight(targetH)

      if hasInput or hasMoney then
        p:ClearAllPoints()
        p:SetPoint("CENTER", UIParent, "CENTER", 0, 150)
      elseif i == 1 then
        p:ClearAllPoints()
        p:SetPoint("CENTER", UIParent, "CENTER", 0, 48)
      end
    end
  end
end

if hooksecurefunc then
  pcall(hooksecurefunc, "StaticPopup_Show", enhanceStaticPopups)
  pcall(hooksecurefunc, "StaticPopup_Resize", enhanceStaticPopups)
end

-- 5c. 原版魔兽风格手游大号数量拆分弹窗（替代原生 12px 小箭头 StackSplitFrame）
local splitDlg = nil
local function ensureSplitDialog()
  if splitDlg then return splitDlg end
  local f = CreateFrame("Frame", "AnillaStackSplitFrame", UIParent)
  f:SetSize(440, 264)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 90)
  UI.ApplyWindowStyle(f, {
    title = "拆分堆叠数量",
    portrait = false,
    strata = "DIALOG",
    headerH = 48,
    onClose = function(self) self:Hide() end,
  })
  f:SetFrameLevel(80)

  -- 中央数值显示盒 + -10 / -1 / +1 / +10
  local numBox = UI.CreateInsetBox(f, false)
  numBox:SetSize(96, 44)
  numBox:SetPoint("TOP", f, "TOP", 0, -68)
  local numText = numBox:CreateFontString(nil, "OVERLAY")
  UI.SetFont(numText, 22, "OUTLINE")
  numText:SetPoint("CENTER", numBox, "CENTER", 0, 0)
  numText:SetTextColor(1, 1, 1)
  f.numText = numText

  local function clampVal(v)
    local mx = f.maxStack or 1
    v = math.floor(tonumber(v) or 1)
    if v < 1 then v = 1 end
    if v > mx then v = mx end
    return v
  end

  local slider = CreateFrame("Slider", "AnillaStackSplitSlider", f, "OptionsSliderTemplate")
  slider:SetSize(376, 22)
  slider:SetPoint("TOP", f, "TOP", 0, -172)
  slider:SetValueStep(1)
  if _G["AnillaStackSplitSliderLow"] then _G["AnillaStackSplitSliderLow"]:SetText("") end
  if _G["AnillaStackSplitSliderHigh"] then _G["AnillaStackSplitSliderHigh"]:SetText("") end
  if _G["AnillaStackSplitSliderText"] then _G["AnillaStackSplitSliderText"]:SetText("") end
  f.slider = slider

  local function setVal(v)
    v = clampVal(v)
    f.curVal = v
    f.numText:SetText(tostring(v))
    f._syncingSlider = true
    slider:SetValue(v)
    f._syncingSlider = false
  end
  f.SetSplitValue = setVal

  slider:SetScript("OnValueChanged", function(_, value)
    if f._syncingSlider then return end
    setVal(math.floor(value + 0.5))
  end)

  local bM10 = UI.CreateButton(f, "-10", 66, 42, function() setVal((f.curVal or 1) - 10) end)
  bM10:SetPoint("RIGHT", numBox, "LEFT", -76, 0)
  local bM1 = UI.CreateButton(f, "-1", 62, 42, function() setVal((f.curVal or 1) - 1) end)
  bM1:SetPoint("RIGHT", numBox, "LEFT", -8, 0)
  local bP1 = UI.CreateButton(f, "+1", 62, 42, function() setVal((f.curVal or 1) + 1) end)
  bP1:SetPoint("LEFT", numBox, "RIGHT", 8, 0)
  local bP10 = UI.CreateButton(f, "+10", 66, 42, function() setVal((f.curVal or 1) + 10) end)
  bP10:SetPoint("LEFT", numBox, "RIGHT", 76, 0)

  -- 快捷预设行：1 / 5 / 一半 / 最大
  local p1 = UI.CreateButton(f, "1", 82, 34, function() setVal(1) end, { fontSize = 14 })
  p1:SetPoint("TOPLEFT", f, "TOPLEFT", 32, -124)
  local p5 = UI.CreateButton(f, "5", 82, 34, function() setVal(5) end, { fontSize = 14 })
  p5:SetPoint("LEFT", p1, "RIGHT", 14, 0)
  local pHalf = UI.CreateButton(f, "一半", 92, 34, function() setVal(math.max(1, math.floor((f.maxStack or 2) / 2))) end, { fontSize = 14 })
  pHalf:SetPoint("LEFT", p5, "RIGHT", 14, 0)
  local pMax = UI.CreateButton(f, "最大", 92, 34, function() setVal(f.maxStack or 1) end, { fontSize = 14 })
  pMax:SetPoint("LEFT", pHalf, "RIGHT", 14, 0)
  f.pHalf = pHalf
  f.pMax = pMax

  -- 底部双大按钮：取消 / 确定拆分
  local btnCancel = UI.CreateButton(f, "取 消", 168, 44, function() f:Hide() end)
  btnCancel:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 32, 18)
  local btnOk = UI.CreateButton(f, "确定拆分", 168, 44, function()
    local cb = f.onConfirm
    local val = f.curVal or 1
    f:Hide()
    if cb then pcall(cb, val) end
  end)
  btnOk:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, 18)
  f.btnOk = btnOk

  f:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, "AnillaStackSplitFrame") end
  splitDlg = f
  return f
end

function UI.OpenSplit(maxStack, title, okText, onConfirm, defaultVal)
  maxStack = math.max(1, math.floor(tonumber(maxStack) or 1))
  local f = ensureSplitDialog()
  f.maxStack = maxStack
  f.onConfirm = onConfirm
  f.titleText:SetText((title or "拆分堆叠数量") .. " (上限 " .. maxStack .. ")")
  f.btnOk:SetText(okText or "确定拆分")
  local half = math.max(1, math.floor(maxStack / 2))
  f.pHalf:SetText("一半(" .. half .. ")")
  f.pMax:SetText("最大(" .. maxStack .. ")")
  f._syncingSlider = true
  f.slider:SetMinMaxValues(1, math.max(2, maxStack))
  f._syncingSlider = false
  f.SetSplitValue(defaultVal or half)
  f:Show()
end

-- Hook 原生 OpenStackSplitFrame 让任意调用原生拆分的界面都自动享手游大拆分框
if OpenStackSplitFrame and not ANILLA_STACKSPLIT_HOOKED then
  ANILLA_STACKSPLIT_HOOKED = true
  local origOpenSplit = OpenStackSplitFrame
  _G.OpenStackSplitFrame = function(maxStack, parent, anchor, anchorTo)
    if parent and type(parent.SplitStack) == "function" then
      if StackSplitFrame and StackSplitFrame:IsShown() then StackSplitFrame:Hide() end
      UI.OpenSplit(maxStack, "拆分堆叠数量", "确定拆分", function(qty)
        parent:SplitStack(qty)
      end, math.max(1, math.floor((maxStack or 2) / 2)))
      return
    end
    return origOpenSplit(maxStack, parent, anchor, anchorTo)
  end
end

-- 5d. ItemRefTooltip（聊天物品链接）放大关闭键并追加「试穿」「发到聊天」按钮
if ItemRefTooltip and not ItemRefTooltip.__anillaEnhanced then
  ItemRefTooltip.__anillaEnhanced = true
  ItemRefTooltip:SetClampedToScreen(true)
  if ItemRefCloseButton then
    ItemRefCloseButton:SetSize(40, 40)
  end
  local bar = CreateFrame("Frame", nil, ItemRefTooltip)
  bar:SetHeight(42)
  bar:SetPoint("TOPLEFT", ItemRefTooltip, "BOTTOMLEFT", 0, -2)
  bar:SetPoint("TOPRIGHT", ItemRefTooltip, "BOTTOMRIGHT", 0, -2)
  local bTry = UI.CreateButton(bar, "试穿外观", 110, 38, function()
    if ItemRefTooltip.GetItem then
      local _, link = ItemRefTooltip:GetItem()
      if link and DressUpItemLink then DressUpItemLink(link) end
    end
  end, { fontSize = 14 })
  bTry:SetPoint("LEFT", bar, "LEFT", 4, 0)
  local bLink = UI.CreateButton(bar, "发到聊天", 110, 38, function()
    if ItemRefTooltip.GetItem then
      local _, link = ItemRefTooltip:GetItem()
      if link then UI.InsertChatLink(link) end
    end
  end, { fontSize = 14 })
  bLink:SetPoint("LEFT", bTry, "RIGHT", 8, 0)
  ItemRefTooltip:HookScript("OnShow", function(self)
    local hasItem = self.GetItem and select(2, self:GetItem()) ~= nil
    if hasItem then bar:Show() else bar:Hide() end
  end)
end

-- 5e. GameTooltip 屏幕防裁切（与 DragonUI tooltip 共存）
if GameTooltip then
  GameTooltip:SetClampedToScreen(true)
end
