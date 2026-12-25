# 11 · 聊天系统整体重构规范（游戏内纯文字滚动 + 全新独立聊天面板）

> **当前状态**：📐 **设计评审中（独立重构方案）**
> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a《巫妖王之怒》原版石铁暗红视觉风格与频道色板**。
> **核心架构原则**：彻底解耦「游戏内底中 HUD 预览区」与「展开态完整聊天系统」——**绝不再把暴雪原版 `ChatFrame1` 连壳带标签塞进底中框体**，而是改为「原生事件管线静默采集 + 底中纯文字滚动层 + 按 `▲` 拉起全新独立聊天面板 `AnillaChatFrame`」。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame 与现有手游基座
- **原生聊天管线（退居后台，不再直接暴露于屏幕）**：
  - `ChatFrame1` ~ `ChatFrame10`（`ScrollingMessageFrame`，保留 `ChatFrame1` / `ChatFrame2` 逻辑存活以承接暴雪事件解析、`DEFAULT_CHAT_FRAME:AddMessage` 与第三方插件打印）
  - `GeneralDockManager`、`ChatFrame1Tab`（`综合`）、`ChatFrame2Tab`（`战斗记录`）~ `ChatFrame10Tab`
  - `ChatFrame1Background`、`ChatFrame1TopLeftTexture` ~ `BottomRightTexture`、`ChatFrame1ButtonFrame`、`ChatFrameMenuButton`、`FriendsMicroButton`、`ChatFrame1ResizeButton`
- **原生聊天输入与链接提示**：
  - `ChatFrame1EditBox` / `ChatFrameEditBox`（保留底层发送引擎与物品链接插入兼容）
  - `ItemRefTooltip`（已由 `01_common.lua` 增强 `40×40` 关闭键、`试穿外观`、`发到聊天`）
- **现有游戏内底中触控 HUD 聊天框（严格保留外观与位置）**：
  - `anilla-core::layout` 的 `HudGroup::ChatBar` / `chat_rect`（支持「编辑 HUD」自由拖拽与缩放）
  - `anilla-android::hud_art::make_chat_panel_image()` 绘制的经典古铜暗金细边半透明底框（紧贴底部经验条上方）
  - 框体右上角 3 颗现有圆形 HUD 按钮：`ChatExpand`（`▲` 展开箭头）、`ChatType`（💬 快速打字气泡）、`ChatVoice`（🔊 免软键盘语音直发）

### 2. 现有方案的核心痛点与本次重构目标
1. **游戏内底中框体被原版聊天框杂物污染**：此前直接把原版 `ChatFrame1` 与 `GeneralDockManager` 塞进 `chat_rect`，导致框体顶部露着难看且占空间的 `综合`、`战斗记录` 原版标签页，以及偶发回弹的原版半透明背景、边框和侧边按钮，挤压了本就紧凑的可读文字区。
   - **重构目标**：**游戏界面上完全保持现有古铜暗金底中框体与右上角 3 颗圆形按键不变；框体内部只保留「纯净的彩色文字滚动流」**，零标签页（无 `综合`/`战斗记录`）、零原生边框、零滚动箭头、零鼠标拦截。
2. **展开箭头仅把小框拉高，缺乏完整手机聊天体验**：此前按 `▲` 只是把底中 `chat_rect` 从 `142px` 拉高到 `300px`，依旧无法分频道浏览、无法看密语联系人、无法单手切换发言频道、无法用战斗常用短语。
   - **重构目标**：**按下 `▲` 展开箭头后，直接拉起全新设计的完整魔兽 3.3.5a 风格聊天面板 `AnillaChatFrame`**（左侧大频道分类栏 + 右侧大字体惯性滚动消息流 + 密语最近联系人条 + 底部一键切发言频道 + 战斗常用短语 + 软键盘防遮挡输入框 + 语音直发）。
3. **手机端切频道、回复密语、点人名极不顺手**：无需手敲 `/p` `/ra` `/g` `/w` `/2`，全部改为大尺寸魔兽原版频道色触控按钮。

---

## 二、详细布局与尺寸规范

### 状态 A · 游戏界面常驻态（保持现有底中框体 + 内部纯文字滚动）

![11a 游戏界面底中纯文字滚动聊天框设计图](./mockups/11a-chat-hud-ticker.jpg)

```text
                       [游戏世界 3D 视野 · 完整无遮挡]

  (左下摇杆+2~5切条)  (3×2快捷栏)   ┌────────────────────────────────── [▲] [💬] [🔊] ┐  (右下动作弧)
                                    │ [团队] [战士-李一]: Boss 马上转阶段，开减伤！  │
                                    │ [公会] [法师-霜星]: 25ICC 缺一奶骑 [霜铸胸甲]  │
                                    │ [密语] [牧师-圣光]: 等我两分钟马上拉你         │
                                    │ [小队] [盗贼-影刃]: 门开了直接进               │
                                    └────────────────────────────────────────────────┘
  ══════════════════════════════════════ 底部经验条 ══════════════════════════════════════
```

#### 状态 A 精确规范（`UIParent` 坐标与像素对齐）
1. **外框与按钮（100% 沿用现有 HUD，不做破坏性变更）**：
   - 位置、尺寸、缩放、古铜暗金外框与「编辑 HUD」16 模块拖拽能力完全保持现有 `HudGroup::ChatBar`（默认高 `142 * chs`，宽 `(screen_w * 0.29).clamp(320*s, 520*s)`）；**不再因展开态改变 `chat_rect` 高度**。
   - 右上角 3 颗圆形徽章键位置与外观保持现有设计：
     - **`▲` (`ChatExpand`)**：轻点直接拉起状态 B 全新独立聊天面板 `AnillaChatFrame`；
     - **`💬` (`ChatType`)**：轻点在屏幕中上部弹起轻量快捷输入条（带单行快捷发言频道切换，不挡画面，适合战斗中速发一句话）；
     - **`🔊` (`ChatVoice`)**：轻点启动安卓原生语音识别，识别完成后直接发往当前已选发言频道（不再死锁 `SAY`）。
2. **内部纯文字滚动层 (`AnillaHudChatTicker`)**：
   - 独立新建的极简 `ScrollingMessageFrame`（无任何 Backdrop、无边框、无 Tab、无按钮、`EnableMouse(false)` 不抢世界触摸）。
   - 精确内嵌于 `chat_rect` 内部：
     - 左右内边距各 `8` UI 单位，底部内边距 `6` UI 单位；
     - 顶部避开右上角 3 颗 `36px` 圆形按键行（顶部内边距 `34 * chs` 折算 UI 单位），确保滚动文字永远不与按钮重叠，且左上角干净留空，**彻底清除原版 `综合`、`战斗记录` 页签与原生边框**。
   - 文字呈现：
     - 固定 `13.5 ~ 14 pt` 清晰字体 + `SetShadowOffset(1, -1)` 黑色微阴影（无厚重边框，通透易读）；
     - 严格保留暴雪 3.3.5a 原版频道色（说 `#FFFFFF`、喊 `#FF4040`、小队 `#AAAFF8`、团队 `#FF7F00`、公会 `#40FF40`、密语 `#FF80FF`、综合/交易/世界 `#FFC0C0`、系统 `#FFFF00`）；
     - 频道名自动精简为短前缀（如 `[团]`、`[队]`、`[会]`、`[密]`、`[世]`、`[交]`），在紧凑框宽内多展示 4~6 个有效汉字；
     - **默认自动过滤刷屏战斗记录（`COMBAT_LOG`）**，仅展示聊天、密语、系统与关键拾取信息（战斗记录可在展开面板的专属页签查看）；
     - 保留最近 `40` 条滚动缓冲，新消息自底向上平滑顶出（`SetInsertMode("BOTTOM")`），`SetTimeVisible(90)` 柔和渐隐，视觉干净清爽。
3. **原版 `ChatFrame1` / `ChatFrame2` / `GeneralDockManager` 彻底离屏隐藏**：
   - 将原版 `ChatFrame1`、`ChatFrame2`、`GeneralDockManager`、`ChatFrame1Tab`~`10Tab`、`ChatFrame1ButtonFrame`、`ChatFrameMenuButton`、`FriendsMicroButton` 统一设 `SetAlpha(0)`、`EnableMouse(false)` 并锚定到屏幕外（`-4000, -4000`），同时保持逻辑 `Shown` 状态以确保暴雪 `ChatFrame_MessageEventHandler` 与第三方插件 `DEFAULT_CHAT_FRAME:AddMessage` 100% 正常运转。

---

### 状态 B · 展开态全新完整聊天面板（`AnillaChatFrame`，按 `▲` 拉起）

![11b 展开态全新独立魔兽 3.3.5a 聊天面板设计图](./mockups/11b-chat-expanded-panel.jpg)

```text
+=======================================================================================+
| (💬)  聊 天 频 道                        [A-] [A+]  [时间戳]  [清空]   [收起 ▼]  [×]  | <- 顶栏 48px
+------------------+--------------------------------------------------------------------+
| ▎ 全部综合       | (仅密语页签显示) 最近联系人: [圣光牧师] [霜星] [影刃]              |
|                  | ------------------------------------------------------------------ |
|   小队 / 团队    | [18:22] [团队] [战士-李一]: Boss 马上转阶段，注意开减伤！          |
|                  | [18:22] [公会] [法师-霜星]: 25ICC 缺一奶骑，来个强力的             |
|   公 会          |         [霜铸征服者胸甲] (轻点物品弹增强 ItemRefTooltip)           |
|                  | [18:23] [密语] 来自 [牧师-圣光]: 等我 2 分钟马上飞过来             |
|   密 语    (2)   | [18:23] [世界] [猎人-逐风]: 达拉然传送门免费开，密我进组           |
|                  | [18:24] [系统] 你获得了 24 金 50 银。                              |
|   世界 / 交易    | [18:24] [小队] [盗贼-影刃]: 门开了直接进                           |
|                  |                                                                    |
|   系统 / 拾取    |                                          [ ▼ 回到底部 (3条新) ]    | <- 离底自动浮现
|                  +--------------------------------------------------------------------+
|   战斗记录       | 发言频道: [说] [小队] [●团队] [公会] [密:圣光] [世界▾] [常用短语⚡]| <- 快切栏 44px
|                  +--------------------------------------------------------------------+
| ──────────────── | [团队] │ 点击输入聊天内容...                    │ [发 送] [语音🎤] | <- 输入栏 50px
|  [⚙ 频道管理]   |                                                                    |
+------------------+--------------------------------------------------------------------+
   左侧导航 186px                      右侧消息流与操作区 930px
```

#### 状态 B 精确尺寸表（`UIParent` 单位，动态适配 `16:9` ~ `21:9`）

| 区域 | 尺寸（`UIParent`） | 视觉材质（纯正 3.3.5a） | 核心功能 |
| :--- | :---: | :--- | :--- |
| 主窗体 `AnillaChatFrame` | `UI.SafeSize(1140, 650)`，居中 | `UI-DialogBox-Border` 石铁浮雕边 + `#161412` 深暖炭底板 + 左上经典圆形徽章 | 纳入 `UI.RegisterModalFrame`，打开自动触发 `HudMode::PanelYield` 隐退战斗 HUD |
| 顶部标题栏 | 全宽 × 高 `48` | 暗金细分割线 + `#FFD100` 标题 | 左：徽章 + `聊天频道`；右：`A-`/`A+` 字号（`13/15/17pt`）、`时间戳` 开关、`清空`、`收起 ▼`（`94×36`）与经典暗红银叉 `×`（`44×44`） |
| 左侧频道导航栏 | 宽 `186` × 满高 | 深炭黑内凹边栏（`#100E0C`） | 7 颗大触控频道按钮（`170 × 48`），激活态带左侧魔兽明黄竖条 + 暗红高亮底；`密语` 与 `小队/团队` 带未读红点计数 `(N)`；底部 `频道管理`（查看/加入/退出 `/1`~`/10` 频道） |
| 右上最近密语栏（条件显） | 宽 `918` × 高 `40` | 仅切到「密语」页签时显现 | 横向列出最近 5 位密语对象大按钮，轻点直接锁定该对象为发送目标并过滤/高亮会话 |
| 右侧消息主视图 `AnillaChatFeed` | 宽 `918` × 高 `428`（密语态 `384`） | 深黑曜石内凹槽（`#0B0A09`）+ 细银灰金属描边 | 独立 `ScrollingMessageFrame`（每页签独立缓存 200 条消息），单指上下惯性滑屏，全超链接支持；未在底端时右下浮出 `▼ 回到底部` 暗红明黄按钮 |
| 玩家快捷操作浮条（条件显） | 宽 `580` × 高 `52` | 点击消息中 `[玩家名]` 后于主视图底部上方弹起 | 显示玩家名 + 5 颗大号暗红明黄键（`发送密语` / `邀请组队` / `加为好友` / `复制名字` / `屏蔽玩家`）+ `×` |
| 常用短语抽屉（条件显） | 宽 `918` × 高 `50` | 点击 `常用短语 ⚡` 在输入区上方展开 | 8 颗副本高频瞬发大按钮：`开怪`、`等回蓝`、`救我`、`111`、`拉我`、`谢谢`、`稍等`、`打断`（0.3 秒免弹键盘直发当前频道） |
| 发言频道快切栏 | 宽 `918` × 高 `44` | 经典 3.3.5a 暗石底按钮 + 原版频道色边框与文字 | `说`、`小队`、`团队/战场`、`公会`、`密语(目标名)`、`世界/综合/交易▾`；自动同步当前阅读页签，零 `/` 手敲 |
| 底部输入发送栏 | 宽 `918` × 高 `50` | 左侧彩色频道标牌 + 内凹暗黑输入框 + 暗红 `发送`（`104×44`）+ 翡翠/暗金 `语音🎤`（`96×44`） | **软键盘防遮挡自动上浮**：点击输入框弹起安卓软键盘时，自动将「快切栏 + 输入栏」整体抬升至屏幕上中部（`CENTER, y = +96`），确保上方能看最新消息、下方绝不被键盘遮挡！ |

---

## 三、触控交互与状态机规范

### 1. 双态切换状态机
```text
[状态 A：游戏内底中纯文字滚动]
   ├─ 轻点 HUD [▲] 按钮 ──────────► [状态 B：全屏安全区 AnillaChatFrame] (HudMode 自动切为 PanelYield)
   │                                   ├─ 轻点 [收起 ▼] / [×] / 返回键 ──► 回到 [状态 A] (HudMode 恢复 InWorld)
   │                                   ├─ 轻点输入框 ────────────────────► [状态 B-打字态] 输入区自动上浮至软键盘上方
   │                                   │     └─ 发送 / 收起键盘 ─────────► 回到 [状态 B] 输入区回落底部
   │                                   └─ 轻点 [语音🎤] ─────────────────► 唤起安卓语音直发当前所选频道
   ├─ 轻点 HUD [💬] 按钮 ─────────► 仅弹起屏幕中上部轻量悬浮输入条 + 单行频道快切（不遮挡游戏视野，发完即隐）
   └─ 轻点 HUD [🔊] 按钮 ─────────► 直接唤起安卓语音识别并按最近选中频道直发
```

### 2. 全手势交互矩阵

| 场景 | 区域 / 控件 | 手势 | 行为 |
| :--- | :--- | :--- | :--- |
| 状态 A（HUD） | 底中文字区内部 | 任意触摸 | `EnableMouse(false)` **完全穿透**，绝不误截走位、选目标或转动镜头 |
| 状态 A（HUD） | 右上 `▲` 键 | 轻点 | 拉起全新独立聊天面板 `AnillaChatFrame`（记忆上次停留页签；若有未读密语则优先高亮提示） |
| 状态 B（面板） | 左侧频道按钮 | 轻点 | 切换过滤后的独立消息缓冲并清空该频道未读红点；切至 `小队/团队`、`公会`、`密语` 时智能联动底部默认发言频道 |
| 状态 B（面板） | 消息流正文区 | 单指上下拖动 | 经 `01` 底座惯性滚动历史（`ScrollUp` / `ScrollDown`）；离底即浮出 `▼ 回到底部` |
| 状态 B（面板） | `[玩家名]` 超链接 | 轻点 | 弹出大号「玩家快捷操作浮条」（密语/邀请/加好友/复制/屏蔽），告别 PC 小右键菜单 |
| 状态 B（面板） | `[物品/法术/任务/成就]` 链接 | 轻点 | 弹出增强版 `ItemRefTooltip`（大关闭键 + `试穿外观` + `发到聊天`） |
| 状态 B（面板） | 发言频道快切键 | 轻点 | 瞬时切换 `sendChannel`（打字态切换**保持软键盘焦点不断开**）；点击 `世界▾` 可在已加入的 `/1 综合` `/2 交易` `/4 组队` `大脚世界` 间一键点选 |
| 状态 B（面板） | `常用短语 ⚡` 按钮 | 轻点 | 展开/收起 8 颗副本快捷短语，轻点任意短语直接 `SendChatMessage` 瞬发，**不弹软键盘** |
| 任意场景 | 背包/角色「发到聊天」 | 轻点 | 调用 `ANILLA_INSERT_CHAT_LINK(link)`：若 `AnillaChatFrame` 已打开则直接插入其输入框；否则拉起置顶快捷输入条并插入完整物品链接 |

### 3. 战斗锁定与 HUD 互斥关系
- **全程战斗安全**：聊天读取、分频道过滤、发送消息（`SendChatMessage`）、常用短语、语音直发、开关 `AnillaChatFrame` 均为非受保护操作，**战斗中 100% 可自由开合与发言，零 `InCombatLockdown` 报错**。
- **HUD 退让**：`AnillaChatFrame` 注册到 `UI.RegisterModalFrame`，打开时 Rust 侧 `HudMode` 自动切至 `PanelYield`（隐藏摇杆、技能弧与底部重复的 HUD 聊天框，仅留右上菜单与眼睛键）；关闭瞬间自动切回 `InWorld` 恢复纯文字滚动 HUD。
- **进战防误挡（可选）**：因玩家副本打 Boss 常需看团频指挥，**不随 `ANILLA_CLOSE_PANELS_IN_COMBAT` 强制关闭**，由玩家主动点 `收起 ▼` 或 `×` 收起。

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

### 1. 纯正 3.3.5a Lua 5.1.5 API（零正式服 API）
- **消息采集与渲染**：
  - 钩挂 `ChatFrame1.AddMessage` 与 `ChatFrame2.AddMessage`（或注册 `CHAT_MSG_*` 辅助上下文以精准识别频道归属、发信人与时间戳），同时向 `AnillaHudChatTicker`（纯文字滚动框）与 `AnillaChatFrame` 的 7 路内存环形缓冲（每路 200 条）分发。
  - `CreateFrame("ScrollingMessageFrame", ...)` 标准方法（均已在 `crates/benilla-ui/src/script/messageframe/scrolling.rs` 实测实现）：
    `AddMessage`、`Clear`、`SetFont`、`SetJustifyH`、`SetMaxLines`、`SetFading`、`SetTimeVisible`、`SetFadeDuration`、`SetInsertMode("BOTTOM")`、`SetHyperlinksEnabled(true)`、`EnableMouseWheel(true)`、`ScrollUp`、`ScrollDown`、`ScrollToBottom`、`AtBottom`、`OnHyperlinkClick`。
- **发送与频道管理**：
  - `SendChatMessage(msg, chatType, nil, target)`、`GetChannelList()`、`JoinChannelByName(name)`、`LeaveChannelByName(name)`、`GetNumPartyMembers()`、`GetNumRaidMembers()`、`IsInInstance()`、`IsInGuild()`、`InviteUnit(name)`、`AddFriend(name)`、`AddIgnore(name)`、`SetItemRef(link, text, button)`、`ChatTypeInfo`。
- **持久化 SavedVariables**（存于移动端配置全局变量）：
  - `ANILLA_CHAT_FONT_SIZE`（默认 `15`）、`ANILLA_CHAT_TIMESTAMPS`（默认 `true`）、`ANILLA_CHAT_LAST_TAB`、`ANILLA_CHAT_SEND_TYPE`。

### 2. Rust ↔ Lua 极简接缝变更
| 层级 | 文件 | 变更内容（极小、高内聚） |
| :--- | :--- | :--- |
| `anilla-core` | `layout.rs` / `gesture.rs` | 新增 `TouchAction::ToggleChatPanel`；点击 `HudButtonId::ChatExpand` 改为派发 `ToggleChatPanel`（不再把 `chat_rect` 拉高为 300px，`chat_rect` 恒定保持底中紧凑框体） |
| `anilla-android` | `touch.rs` / `hud.rs` | `ToggleChatPanel` 转发至 `ui_queue.toggle_chat_panel()`；`ANILLA_POLL_HUD` 新增 `voiceReq` 标志位，使 `AnillaChatFrame` 内部 `语音🎤` 按钮可直接触发 `voice::trigger_voice_input()` |
| `benilla-app` | `mobile_hud.rs` | 1) 新增 `toggle_chat_panel()` 调度 Lua `ANILLA_TOGGLE_CHAT_PANEL()`；<br>2) `positionChatFrameFromCache` 在 `AnillaHudChatTicker` 就绪后，只将纯文字滚动框精准对齐到 `chat_rect` 内部并把原版 `ChatFrame1` / `GeneralDockManager` 静默离屏；<br>3) `ANILLA_SEND_VOICE_CHAT` 优先读取 `AnillaUI.GetActiveChatChannel()` 发往玩家所选频道；<br>4) `ANILLA_FOCUS_CHAT` / `ANILLA_INSERT_CHAT_LINK` / `ANILLA_BLUR_CHAT` 与新聊天面板无缝协同 |
| `benilla-app` | `mobile_ui/11_chat.lua` + `mod.rs` | 新增独立模块 `11_chat.lua` 实现 `AnillaHudChatTicker` 与 `AnillaChatFrame` 全部功能，并接入 `mobile_ui/mod.rs` 自动加载 |

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已核查 `build-dragonui-mobile.ps1` 与 `mobile_shim.lua`）
- **冲突等级**：**无冲突（DRWOW 手机精简版已永久裁剪 `chatmods.lua`）**
- **详细核查**：
  - 本仓 DRWOW 手机精简版 DragonUI（[build-dragonui-mobile.ps1](file:///d:/anilla-wotlk/scripts/android/dragonui-mobile/build-dragonui-mobile.ps1) / [mobile_shim.lua](file:///d:/anilla-wotlk/scripts/android/dragonui-mobile/mobile_shim.lua)）已在构建阶段永久移除 `DragonUI\modules\chatmods.lua` 与 `DragonUI_Options\panel\tab_chat.lua`，并在 `STRIPPED_MODULES.chatmods = true` 禁用。
  - 若玩家自行安装了**未裁剪原版 DragonUI**：运行时通过 `UI.IsDuiActive("chatmods")` 探测，若检测到启用则主动关闭其 `chatmods` 模块或将原版 `ChatFrame1` 离屏保护，确保 `AnillaHudChatTicker` 与 `AnillaChatFrame` 不被篡改边框或抢夺输入框锚点。
  - 独立新建的 `AnillaHudChatTicker` 与 `AnillaChatFrame` 使用 `Anilla*` 命名空间，不受 DragonUI `darkmode.lua` 扫描干扰。

### 2. 共存策略：**策略 C — 全环境直接共存（纯原生与手机版 DragonUI 100% 统一启用）**
- 无论玩家是否安装手机精简版 DragonUI，均统一启用「底中纯文字滚动 + 按 `▲` 拉起全新独立聊天面板 `AnillaChatFrame`」，保证体验一致、零双框叠压、零 Lua 报错。

---

## 六、真机验收清单

- [ ] **游戏内 HUD 框体零杂物**：底中框体外观、位置、右上角 3 键及「编辑 HUD」拖拽缩放与之前完全一致；框内**只有纯文字滚动**，彻底看不到原版 `综合`、`战斗记录` 页签、原版灰色边框、滚动小箭头或 `FriendsMicroButton`。
- [ ] **游戏内零误触穿透**：在底中纯文字滚动区滑动/点击可正常穿透至游戏世界操作（不吃镜头拖拽）；战斗记录不会刷屏占用底中预览区。
- [ ] **按下 `▲` 展开全新聊天面板**：点击 `ChatExpand` 立即打开 `AnillaChatFrame` 并自动隐退战斗 HUD；点击 `收起 ▼` 或 `×` 立即回到纯文字 HUD 态。
- [ ] **分频道浏览与未读提示**：7 个左侧频道页签（全部综合 / 小队·团队 / 公会 / 密语 / 世界·交易 / 系统·拾取 / 战斗记录）独立缓冲且实时过滤；收到新密语时 `密语 (N)` 显示红点，切入可见最近密语联系人快捷条。
- [ ] **单指惯性滑屏与超链接**：在消息流单指上下滑动顺滑翻看 200 条历史，离底自动浮现 `▼ 回到底部`；轻点玩家名弹出大号操作条，轻点物品链接弹出增强 `ItemRefTooltip`。
- [ ] **一键切发言频道 + 常用短语 + 软键盘不遮挡**：点击输入框弹起安卓软键盘时，发言频道快切栏与输入栏自动抬升至屏幕上中部绝不被遮挡；点击 `常用短语 ⚡` 免弹键盘瞬发；点击 `语音🎤` 识别结果自动发往当前所选频道。
- [ ] **双环境零报错**：在纯原生 3.3.5a 与 DRWOW 手机精简版 DragonUI 下均无任何 Lua 报错或锚点争夺。
