# 06 · NPC 对话、任务接交、任务日志与追踪手游化规范

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（石铁浮雕外框 + **经典做旧羊皮纸 Parchment `#E5D2A8` 与深棕墨字 `#2B1B0E`** + 暗绯红明黄字主按钮 + 原版黄/银叹号问号徽标）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **NPC 对话框**：`GossipFrame`（对话选项、多个可接/可交任务入口、飞行/银行/商人/训练师/旅店入口）
- **任务接交框**：`QuestFrame`（包含 `QuestFrameGreetingPanel`、`QuestFrameDetailPanel` 接任务、`QuestFrameProgressPanel` 进度确认、`QuestFrameRewardPanel` 交任务选奖励）
- **任务日志**：`QuestLogFrame`（原版 `384×512` 或扩展双栏 `685×491`，左侧任务列表行高仅 `16px`，右侧文字字号偏小且无滑屏，底部按钮拥挤）
- **屏幕任务追踪**：`WatchFrame`（已纳入 [mobile_hud.rs](file:///d:/anilla-wotlk/crates/benilla-app/src/mobile_hud.rs) 布局体系，需强化折叠按钮与任务物品快捷按钮热区）

### 2. 原生在手机上的核心痛点
1. **选项行太细极易点错**：`GossipFrame` 里的对话选项与任务列表行高只有 `16~20px`，密密麻麻挤在一起，想点「飞行路线」经常错点成「设定炉石」或「接受任务」。
2. **交任务选奖励看不了属性对比**：`QuestFrameRewardPanel` 中 2~4 件可选奖励装备必须悬停才能看属性，手机直接一戳选完想看一眼结果直接选中甚至误交！
3. **任务日志字小、难滑动、按钮小**：`QuestLogFrame` 里 25 个任务列表靠细滚动条拉动，任务正文看久了眼酸，「追踪 / 分享 / 放弃 / 在地图上显示」四个按钮缩成一小排。
4. **追踪栏里的任务道具太小**：`WatchFrame` 右侧附带的任务可用物品图标（如任务炸弹/信号枪）仅 `26×26`，战斗中几乎点不中。

---

## 二、详细布局与尺寸规范

### A. NPC 对话与任务接交（`AnillaGossipFrame` & `AnillaQuestFrame`）

![06a NPC对话与任务接交原生魔兽风格设计图](./mockups/06a-quest-gossip.jpg)

采用魔兽最经典的 **做旧羊皮纸（Parchment）+ 石铁浮雕边框**，尺寸放大并横向舒展为 **`760 × 620`**（居中显示，既保留原汁原味的艾泽拉斯读任务沉浸感，又让每一个选项和奖励触手可及）。

```text
+----------------------------------------------------------------------+
| (NPC头像)  大领主提里奥·弗丁 · 银色北伐军                         [ × ] | <- 顶栏 56px (石铁底)
+----------------------------------------------------------------------+
|  [ 经典做旧羊皮纸 Parchment 正文区 (可单指上下顺滑滚动) ]              |
|                                                                      |
|  ★ [80] 冰冠堡垒的号角                                                | <- 任务大标题 19pt 深棕粗体
|                                                                      |
|  “圣光指引着我们踏入巫妖王的领地，勇士。前往银色前哨站向               | <- 正文 16pt 深棕墨字
|   十字军指挥官报到，并肃清沿途的天灾哨兵……”                           |    行距舒适不费眼
|                                                                      |
|  ── 任务目标 ──                                                       |
|  • 击败天灾哨兵 (0/8)      • 向银色前哨站指挥官报到                    |
|                                                                      |
|  ── 任务奖励 (交任务时：轻点奖励看属性与对比，选定亮黄勾框) ──          |
|  +------------------------+  +------------------------+              |
|  | [50] 圣光庇护护手 (蓝)  |  | [50] 银色誓言长靴 (蓝)  |  <- 奖励大卡片|
|  |      板甲 · 装等200     |  |      锁甲 · 装等200     |    高 64px   |
|  +------------------------+  +------------------------+              |
|  固定奖励：经验 22,050  ·  💰 7金 40银  ·  [50] 寒冰纹章 ×2            |
+----------------------------------------------------------------------+
|        [   拒 绝 / 返 回   ]            [   接 受 任 务 / 完 成 任 务   ] | <- 底部双大按钮 64px
+----------------------------------------------------------------------+
```

- **NPC 对话模式（`GossipFrame`）**：
  - 上半羊皮纸区展示 NPC 问候语（可滑动，最多占 32% 高度）；
  - 下半区为**大按钮卡片式选项流**（每条选项高 **`48`**，宽 `100%`，左右留白 `16`，左侧大号原生图标 `28×28` 清晰区分 **黄问号（可交）> 黄叹号（可接）> 银问号（进行中）> 商人/飞行/旅店/训练师/对话气泡**，彻底杜绝误点！）。
- **交任务奖励防误选机制（`QuestFrameRewardPanel`）**：
  - 当有多个可选奖励（`GetNumQuestChoices() > 1`）时：
    - **轻点**任一奖励卡片 = 选中该奖励（亮黄边框 + 勾选角标）并**自动在卡片上方/右侧浮出原生黑底银边 Tooltip + 自身同部位装备对比**！
    - 确认无误后点击底部全宽大按钮 **`完成任务`**（未选定奖励前按钮呈灰态提示「请先选择一件奖励」），**绝不轻点图标直接交错装备**！
  - 可用任务/唯一奖励时，底部右侧大按钮直接高亮 **`接受任务`** / **`继续`** / **`完成任务`**（`220 × 48`），大拇指顺手一按即过。

### B. 双栏手游任务日志（`AnillaQuestLogFrame`，`1120 × 676`）

![06b 双栏任务日志原生魔兽风格设计图](./mockups/06b-quest-log.jpg)

```text
+-------------------------------------------------------------------------------------+
| (徽) 任务日志  (18 / 25)    [ 🔍 搜索任务名称... ]    [ 全部展开/收起 ]          [ × ] | <- 顶栏 54px
+---------------------------------------+---------------------------------------------+
| 左侧：地区与任务列表 (宽 420px，滑屏)  | 右侧：经典羊皮纸任务详情 (宽 676px，滑屏)    |
|                                       |                                             |
| ▼ 冰冠冰川 (5)                        |  ★ [80 团队] 冰冠堡垒的号角                  |
|  +----------------------------------+ |  地区：冰冠冰川 · 建议人数：10/25            |
|  | [80] 冰冠堡垒的号角      [✓追踪] | |                                             |
|  |      目标 1/2 · 团队             | |  ── 任务目标 ──                              |
|  +----------------------------------+ |  ✔ 向银色前哨站报到 (已完成)                 |
|  +----------------------------------+ |  • 击败天灾哨兵 (4/8)                        |
|  | [80] 暗影穹顶的召唤        [完成]| |                                             |
|  +----------------------------------+ |  ── 任务描述 ──                              |
| ▼ 龙骨荒野 (3)                        |  经典羊皮纸正文 15pt，单指顺滑滚动阅读……       |
|  +----------------------------------+ |                                             |
|  | [74] 龙眠神殿的危机      [✓追踪] | |  ── 任务奖励 ──                              |
|  +----------------------------------+ |  [50] 奖励卡片1   [50] 奖励卡片2  (轻点看对比)|
|                                       |  经验 22,050 · 7金 40银                      |
|                                       +---------------------------------------------+
|                                       | 底部操作大按钮栏 (高 56px):                   |
|                                       | [取消追踪] [分享任务] [地图查看]   [放弃任务] |
+---------------------------------------+---------------------------------------------+
```

- **左侧任务列表（宽 `420`，单指顺滑滚动）**：
  - 地区分组标题行高 `38`（点击折叠/展开）；
  - 单条任务行高 **`52`**，显示难度色等级徽标 `[80]`、任务名（`15 pt`）、类型标签（精英/地下城/团队/日常）、完成绿标 `[完成]`，右侧独立 **`44×44` 勾选追踪快捷按钮**（一键开关追踪不用翻右键或 `Shift+点击`！）。
- **右侧羊皮纸详情区（宽 `676`）**：
  - 完整呈现任务目标进度（已完成项绿勾高亮）、任务描述、奖励大卡片（支持轻点查看原版 Tooltip 与当前装备对比）、以及若有专属任务道具直接提供预览；
  - **底部 4 颗经典暗红大按钮（高 `44`）**：
    - **`追踪 / 取消追踪`**（`AddQuestWatch` / `RemoveQuestWatch`）
    - **`分享任务`**（`GetQuestLogPushable()` 为真且在队中时亮起 → `QuestLogPushQuest()`）
    - **`地图查看`**（直接切出窗口化 `WorldMapFrame` 并定位到该任务所在区域与 POI 标记！）
    - **`放弃任务`**（独立靠右暗红警示按钮，点击弹出原生 `ABANDON_QUEST` 二次确认弹窗，杜绝误放弃连环史诗任务！）。

### C. 屏幕右侧任务追踪栏（`WatchFrame` 触控增强）
- 保留现有 [mobile_hud.rs](file:///d:/anilla-wotlk/crates/benilla-app/src/mobile_hud.rs) 的位置拖动与独立缩放（HUD 编辑器模块之一）；
- **触控专项增强**：
  1. 顶部增加 **`36×36` 一键折叠/展开按钮**（进副本或打架时一秒收成一条小标题栏，不挡右侧视线）；
  2. 轻点追踪栏中任意任务标题 → 直接打开 `AnillaQuestLogFrame` 并选中该任务（不再要求 `Shift/Ctrl` 点击）；
  3. 任务附带可用物品按钮（`WatchFrameItem1..N`）热区从 `26×26` 放大至 **`44×44`**，并保留 `SecureActionButtonTemplate` 安全属性（支持战斗中一键扔任务炸弹/吹号角！）。

---

## 三、触控交互与状态机规范

| 面板 | 手势 | 行为 |
| :--- | :--- | :--- |
| `GossipFrame` / `QuestFrame` | 单指上下拖动羊皮纸 | 60fps 惯性滚动阅读长剧情或长对话选项列表 |
| `QuestFrameRewardPanel` | 轻点奖励卡片 | 选中并展示原生属性 + 装备对比（绝不直接完成任务）；点击底部「完成任务」才提交 |
| `QuestLogFrame` 左侧 | 轻点任务 / 点右侧追踪标 | 轻点左侧查看详情；点最右追踪图标直接开关屏幕追踪，免 `Shift+点击` |
| `QuestLogFrame` 底部 | 点「地图查看」 | 切换到窗口化大地图并自动 `SetMapByID` / 高亮目标任务区域 |
| `WatchFrame` 任务道具 | 轻点（含战斗中） | 安全调用原版 `WatchFrameItem` 安全按钮释放任务道具，零 taint |
| 快速交接偏好（可选） | 设置开关 | 保留选项「仅单个可接/可交任务时自动跳过 Gossip 直达 QuestFrame」（默认关，尊重经典读剧情体验，冲级玩家可一键开启） |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **NPC 对话**：`GetGossipText()`、`GetGossipAvailableQuests()`、`GetGossipActiveQuests()`、`GetGossipOptions()`、`SelectGossipAvailableQuest(i)`、`SelectGossipActiveQuest(i)`、`SelectGossipOption(i)`、`CloseGossip()`
- **任务接交**：`GetTitleText()`、`GetQuestText()`、`GetObjectiveText()`、`GetProgressText()`、`GetRewardText()`、`GetNumQuestChoices()`、`GetNumQuestRewards()`、`GetQuestItemInfo(type, i)`、`GetQuestItemLink(type, i)`、`GetRewardMoney()`、`GetRewardXP()`、`GetRewardHonor()`、`GetRewardTitle()`、`GetRewardSpell()`、`AcceptQuest()`、`DeclineQuest()`、`CompleteQuest()`、`GetQuestReward(choiceIndex)`、`IsQuestCompletable()`、`CloseQuest()`
- **任务日志**：`GetNumQuestLogEntries()`、`GetQuestLogTitle(i)`、`SelectQuestLogEntry(i)`、`GetQuestLogSelection()`、`GetQuestLogQuestText()`、`GetNumQuestLeaderBoards(i)`、`GetQuestLogLeaderBoard(j, i)`、`GetQuestLogRewardMoney()`、`GetQuestLogRewardXP()`、`GetNumQuestLogChoices()`、`GetNumQuestLogRewards()`、`GetQuestLogChoiceInfo(j)`、`GetQuestLogItemLink(type, j)`、`GetQuestLogPushable()`、`QuestLogPushQuest()`、`SetAbandonQuest()`、`AbandonQuest()`、`ExpandQuestHeader(i)`、`CollapseQuestHeader(i)`、`AddQuestWatch(i)`、`RemoveQuestWatch(i)`、`IsQuestWatched(i)`
- **事件**：`GOSSIP_SHOW`、`GOSSIP_CLOSED`、`QUEST_GREETING`、`QUEST_DETAIL`、`QUEST_PROGRESS`、`QUEST_COMPLETE`、`QUEST_FINISHED`、`QUEST_LOG_UPDATE`、`QUEST_WATCH_UPDATE`
- **接管注意**：监听 `GOSSIP_SHOW` / `QUEST_*` 隐藏原生框体视觉层（不调 `CloseGossip`/`CloseQuest` 保持会话），玩家点击关闭或遮罩时再调 `CloseGossip()` / `CloseQuest()` 正式结束 NPC 会话；`WatchFrameItem` 仅放大视觉尺寸（脱战 `SetSize(44, 44)`），**绝不破坏其原生安全按钮继承链**。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已核查 `NeticSoul/DragonUI` 源码）
- **冲突等级**：
  - `GossipFrame` / `QuestFrame`：**高**（`questdialog.lua` 完整重绘对话与接交框）
  - `WatchFrame`：**高**（`objectivetracker.lua` 静音原生 `WatchFrame` 并自绘追踪框）
  - `QuestLogFrame`：**极低**（手机精简版已裁剪 `worldmap`，`questdialog.lua` 不修改 `QuestLogFrame`，仅 `darkmode.lua` 可能轻度着色）
- **冲突模块清单（DRWOW 手机精简版当前保留）**：
  1. **`questdialog.lua`**（模块名 `"questdialog"`）：把 `QuestFrame` 与 `GossipFrame` 重排为 `338×496` 并替换 `questbg-parchment.blp` 贴图与滚动区几何。
  2. **`objectivetracker.lua`**（`addon.ObjectiveTracker`）：接管全部任务追踪展示，完全隐藏原生 `WatchFrame`。

### 2. 共存策略
- **`GossipFrame` / `QuestFrame`（策略 B — 原生手游优先 + 手机精简版裁剪）**：原生手游宽版羊皮纸（`760×620` + 48px 对话大按钮 + 奖励装备对比防误交）远胜 `338px` 桌面窄窗；落地验收后将 `questdialog.lua` 加入 `build-dragonui-mobile.ps1` 与 `mobile_shim.lua` 裁剪列表（未裁剪版则动态检测互斥）。
- **`QuestLogFrame`（策略 C — 直接共存）**：无 DragonUI 冲突模块，双栏任务日志直接生效。
- **`WatchFrame` 追踪栏（双轨兼容策略 A/C）**：
  - 纯原生环境：对原生 `WatchFrame` 应用折叠按钮 + `44×44` 任务道具大按钮增强；
  - 装了 DragonUI 手机精简版且启用 `objectivetracker` 时：保持现有双轨定位，不与 `objectivetracker` 争抢原生 `WatchFrame` 显隐，仅把 `objectivetracker` 任务道具热区同样同步放大至 `44×44`（可在 `mobile_shim.lua` 补丁实现）。

---

## 六、真机验收清单

- [ ] 纯原生零插件下对话多选项 NPC（旅店/飞行/多任务给予者）：羊皮纸大字清晰可读，每条选项高 `48px` 带醒目黄叹号/黄问号/服务图标，单指滑动流畅不误点。
- [ ] 接任务与交任务流程顺畅；多选奖励时轻点奖励先看原版属性与当前装备对比，未选定前「完成任务」置灰，选定后点大按钮一键交任务，绝不误选奖励。
- [ ] 打开 `AnillaQuestLogFrame`：左地区任务列表单指顺滑滚动，可一键切换追踪，右侧羊皮纸清晰展示进度与奖励对比，「分享任务」「地图查看」「放弃任务（二次确认）」全部正常。
- [ ] 屏幕右侧任务追踪栏可一键折叠/展开；任务附带可用道具按钮放大至 `44×44` 且**战斗中点击正常释放无 taint 报错**。
- [ ] 加载 DragonUI 手机精简版测试对话、接交任务、任务日志与追踪栏：无双羊皮纸叠压、无报错。
