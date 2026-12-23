# 12 · 地下城查找器与 PvP 战场手游化规范（P2）

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（石铁浮雕边框 + 左上地下城绿眼/阵营盾圆徽章 + 暗绯红明黄字按钮 + 经典梯形页签 + 职责三圆徽标）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **地下城查找器（随机本 / 指定本 / 团队浏览器）**：
  - `LFDParentFrame`（`LFDQueueFrame`：3.3.5a 巫妖王之怒核心跨服随机地下城，原生窗口仅 `384×512`，职责勾选框极小、指定副本下拉树展开后极难在手机点选）
  - `LFGDungeonReadyDialog` / `LFGDungeonReadyStatus`（排本就绪弹窗：原生「进入地下城」与「离开队列」挨太近，手滑点错直接被踢出排队惩罚！）
  - `LFRParentFrame`（团队查找器浏览页）
- **PvP 与战场计分板**：
  - `PVPParentFrame`（`PVPFrame` 荣誉/竞技场点数/击杀统计 + `PVPBattlegroundFrame` 战场排队，原生同样是 `384×512` 窄竖窗，无法一眼看清所有战场与荣誉进度）
  - `WorldStateScoreFrame`（战场内按 Tab 或结算弹出的双方战绩计分板：原生列极窄密排、无法单指平滑滚动查看伤害/治疗/旗帜数）

### 2. 原生在手机上的核心痛点
1. **排本三职责（坦克/治疗/输出）按钮太小，极易误勾坦克进本被喷**：原生 `LFDQueueFrameRoleButtonTank/Healer/DPS` 复选框仅 `20×20`。
2. **指定地下城勾选项密集、随机本奖励不直观**：手机上想同时勾选「英雄本：乌特加德之巅 + 冠军的试炼」需要滚半天微缩列表。
3. **排本就绪弹窗按钮过小且紧挨**、**战场排队与荣誉总览割裂**、**战场结算计分板字小难滑**。

---

## 二、详细布局与尺寸规范

![12 地下城查找器与 PvP 战场原生魔兽风格设计图](./mockups/12-lfg-pvp.jpg)

### A. 地下城查找器宽窗（`AnillaLfdFrame`，`1140 × 672`）

```text
+---------------------------------------------------------------------------------------------------+
| (眼) 地下城查找器 · 随机巫妖王之怒英雄地下城                        [ 离开队列 / 当前状态 ]   [ × ] | 54px
+--------------------------------------------------+------------------------------------------------+
| 左侧：职责选择 & 副本类型/列表 (宽 560px)         | 右侧：奖励预览 & 排队状态卡 (宽 546px)          |
| ── 1. 选择你的职责 (三颗 96×96 经典职责大盾徽) ── | ╔════════════════════════════════════════════╗ |
|   [ 🛡 坦克 ]     [ ✚ 治疗 ]     [ ⚔ 输出 ✓ ]    | ║  随机巫妖王之怒英雄地下城                  ║ |
|                                                  | ║  · 每日首次奖励：                          ║ |
| ── 2. 选择排队模式 (顶部分段标签) ──             | ║    [48] 寒冰纹章 ×2    [48] 13金 23银      ║ |
|  [ 随机英雄本 ] [ 随机普通本 ] [ 指定地下城 ]    | ║  · 后续每次奖励：                          ║ |
|                                                  | ║    [48] 凯旋纹章 ×2                        ║ |
|  (若选「指定地下城」，下方单指滑屏 48px 大行):   | ╚════════════════════════════════════════════╝ |
|  ☑ 冠军的试炼 (英雄)               80级          |                                                |
|  ☑ 萨隆矿坑 (英雄)                 80级          | ── 队列实时状态盒 ──                           |
|  ☐ 映像大厅 (英雄)                 80级          |   状态：排队中 · 已等待 02:18（预计 04:00）    |
|  ☐ 魔环 (英雄)                     80级          |   已匹配：[🛡 1/1]  [✚ 1/1]  [⚔ 2/3]         |
|                                                  |                                                |
|                                                  | [   寻 找 队 伍 (单排/全队排)   ] (宽360×52)   |
+--------------------------------------------------+------------------------------------------------+
| 底部梯形页签: [ 地下城查找器 ]   [ 团队查找器 ]                                                   |
+---------------------------------------------------------------------------------------------------+
```

- **三颗超大职责切换卡（每颗 `160 × 84`，含原版 `UI-LFG-ROLEBUTTONS` 经典坦克盾/治疗十字/输出剑徽章 + 醒目黄框勾选态）**：根据当前职业可用职责（`GetAvailableRoles()`）自动灰化不可选职责（如法师仅可勾选输出），杜绝误勾；
- **排本模式快捷切换**：顶部三颗大页签一键直达 **`随机英雄本`** / **`随机普通本`** / **`指定地下城`**（调用 `LFDQueueFrame_SetType` 与 `SetLFGDungeonEnabled`，单指滑屏勾选项每行高 `46`）；
- **就绪弹窗 `LFGDungeonReadyDialog` 原位触控增强**：自动将原生就绪弹窗居中放大、「进入地下城」与「离开队列」拉开安全间距（间距 `48px`）并放大至 `160×48`，防手滑误点离开队列！

### B. PvP 战场与荣誉宽窗（`AnillaPvpFrame`，`1140 × 672`）

- **底部 3 页签**：**`战场排队`** / **`荣誉与竞技场战绩`** / **`当前战场计分板`**（仅在战场内亮起，同步增强 `WorldStateScoreFrame`）；
- **战场排队页**：
  - 左侧：单指滑屏大卡片列举全部 3.3.5a 战场（战歌峡谷 / 阿拉希盆地 / 奥特兰克山谷 / 风暴之眼 / 远古海滩 / 征服之岛 / 随机战场），每行高 `56`，标明人数规模与今日节日双倍徽章；
  - 右侧：选中战场规则简介 + 荣誉/经验奖励 + 当前排队状态（支持同时看最多 2~3 个战场排队计时）+ 底部双大按钮 **`单人加入战场`**（`JoinBattlefield(0)`）与 **`小队加入`**（`JoinBattlefield(0, 1)`，队长可用）；
- **荣誉与竞技场战绩页**：大号数字卡片清晰展示「当前荣誉点数（`GetHonorCurrency()`）」「竞技场点数（`GetArenaCurrency()`）」「今日/昨日/总荣誉击杀」以及 `2v2 / 3v3 / 5v5` 竞技场战队等级与本周场次；
- **战场计分板增强（`AnillaBgScoreFrame`）**：双方阵营筛选标签（`全部 / 联盟 / 部落`）+ 单指滑屏大行表（玩家名职业着色 / 击杀 / 死亡 / 荣誉击杀 / 伤害 / 治疗 / 战场目标数）+ 底部大号「离开战场」安全确认键。

---

## 三、触控交互与状态机规范

| 场景 | 交互 | 行为 |
| :--- | :--- | :--- |
| 打开地下城 / PvP 面板 | 圆形菜单 `idx=8` / `idx=7` | 进入 `HudMode::PanelYield` 自动退让战斗 HUD；低等级未解锁（LFD `< 15级`、PvP `< 10级`）弹明确等级提示 |
| 排队中关闭面板 | 点 `×` 或空白遮罩 | **仅隐藏面板，绝不取消排队**；小地图绿眼正常保留，点绿眼或圆形菜单可随时重开查看进度 |
| 战斗中弹出就绪确认 | `LFG_PROPOSAL_SHOW` | 战斗中依然清晰可见、允许直接点击「进入地下城」，不触发 `combatClose` 误关 |
| 战场内查看战绩 | 点小地图战场徽章 / 快捷键 | 打开宽屏计分板，支持单指滚动与按阵营筛选，绝不卡顿掉帧 |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **LFD / LFR API**：`GetAvailableRoles()`、`GetLFGRoles()`、`SetLFGRoles(leader, tank, healer, dps)`、`GetNumRandomDungeons()`、`GetLFGRandomDungeonInfo(i)`、`GetLFGRandomDungeonRewards(id)`、`GetLFDChoiceInfo()`、`GetLFDChoiceEnabledState()`、`SetLFGDungeonEnabled(id, on)`、`ClearAllLFGDungeons()`、`JoinLFG(LE_LFG_CATEGORY_LFD)`、`LeaveLFG()`、`GetLFGMode()`、`GetLFGQueueStats()`、`GetLFGProposal()`、`AcceptProposal()`、`RejectProposal()`
- **PvP / 战场 API**：`GetNumBattlegroundTypes()`、`GetBattlegroundInfo(i)`、`RequestBattlegroundInstanceInfo(i)`、`JoinBattlefield(idx, asGroup)`、`GetBattlefieldStatus(i)`、`AcceptBattlefieldPort(i, accept)`、`GetHonorCurrency()`、`GetArenaCurrency()`、`GetPVPSessionStats()`、`GetPVPYesterdayStats()`、`GetPVPLifetimeStats()`、`GetArenaTeam(i)`、`GetNumBattlefieldScores()`、`GetBattlefieldScore(i)`、`SetBattlefieldScoreFaction(f)`、`LeaveBattlefield()`
- **事件**：`LFG_UPDATE`、`LFG_PROPOSAL_SHOW`、`LFG_PROPOSAL_UPDATE`、`LFG_QUEUE_STATUS_UPDATE`、`UPDATE_BATTLEFIELD_STATUS`、`UPDATE_BATTLEFIELD_SCORE`、`HONOR_CURRENCY_UPDATE`、`ARENA_TEAM_UPDATE`
- **接管方式**：圆形菜单 `idx=7`（`TogglePVPFrame`）与 `idx=8`（`ToggleLFDParentFrame`）统一接通 `AnillaUI.TogglePvp` / `AnillaUI.ToggleLfd`。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已源码核查 `DragonUI/modules/`）
- **冲突等级**：**无 ~ 极低**
- **实查结果**：DragonUI 全仓库**不存在** LFD、LFR、PvP 或战场计分板改造模块（`micromenu.lua` 已在精简版裁剪，仅 `darkmode.lua` 存在极轻度原生边框染色）。

### 2. 共存策略：**策略 C — 无冲突直接共存**
- `AnillaLfdFrame`、`AnillaPvpFrame` 与 `AnillaBgScoreFrame` 使用独立 `Anilla*` 命名空间，在**有/无巨龙 UI 环境下均直接启用**，零双窗冲突、零报错；
- `LFGDungeonReadyDialog` 仅做脱战安全尺寸放大与间距拉大，不改其安全属性。

---

## 六、真机验收清单

- [ ] 圆形菜单点「地下城查找器」：三职责大圆标按职业权限准确启停；随机英雄/普通本清晰显示每日纹章与金币奖励；指定本可单指流畅勾选多副本。
- [ ] 点击「寻找队伍」后正常入队、关闭面板不退队；排本成功弹出大按钮就绪确认框，不误点「离开队列」。
- [ ] 圆形菜单点「PvP」：可查看全部战场、单人/小队排战场、查看荣誉/竞技场点数与 2v2/3v3/5v5 战绩；战场内计分板支持单指滚动与阵营筛选。
- [ ] 加载 DragonUI 手机精简版测试全部入口：零冲突、零 Lua 报错。
