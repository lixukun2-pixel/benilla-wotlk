# 16 · 成就、宏编辑器与系统设置手游化规范（P3）

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（成就沿用经典暖羊皮纸与金盾点数徽章；宏编辑器与系统设置沿用经典石铁暗红浮雕风格，输入区置顶防安卓软键盘遮挡）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **成就与统计**：`AchievementFrame`（`Blizzard_AchievementUI` 按需加载：原生左侧 10 余级分类树字小难滑、右侧成就卡片展开子条件后极易滚动卡顿、缺乏关键字搜索）
- **宏命令编辑器**：`MacroFrame`（`Blizzard_MacroUI` 按需加载：原生仅 `384×512`，宏正文输入框偏下被安卓软键盘盖住、选图标弹窗极其微小、无法一键把宏放进技能栏）
- **系统与界面设置**：`InterfaceOptionsFrame` / `VideoOptionsFrame` / `AudioOptionsFrame`（原生左侧分类行高仅 `18px`，手机点选项菜单非常吃力）

### 2. 原生在手机上的核心痛点
1. **3.3.5a 原生成就框没有搜索功能**：80 级巫妖王之怒有上千项成就，想找「奥杜尔的荣耀」或某个副本成就只能逐个分类翻半天。
2. **手机上写宏几乎不可能**：原生 `MacroFrameText` 在窗口最底部，软键盘一弹就把正在打的 `/cast` 代码完全盖死；且把宏拖到动作条极其费劲。
3. **系统界面设置左侧树太密**：想在「界面 → 战斗 / 姓名板 / 团队」里改个勾选项经常误点到别的分页。

---

## 二、详细布局与尺寸规范

![16 成就与宏编辑器原生魔兽风格设计图](./mockups/16-achievement-macro.jpg)

### A. 成就与统计双栏宽窗（`AnillaAchievementFrame`，`1200 × 676`）

```text
+---------------------------------------------------------------------------------------------------+
| (盾) 成就 · 总点数 4,820   [ 🔍 搜索成就名称/描述... × ]  [全部▼/已完成/未完成]             [ × ] | 54px
+-----------------------------+---------------------------------------------------------------------+
| 左侧：成就分类树 (宽 240px)  | 右侧：经典暖羊皮纸成就大卡片列表 (宽 926px，单指惯性滑屏)            |
| [ 总览 / 最近完成 ]          | +-----------------------------------------------------------------+ |
|  ▼ 综合                     | | [54] 冰冠堡垒的陷落 (25人)                          [🛡 25点]   | |
|  ▼ 任务                     | |      在25人模式下击败巫妖王。         完成于 2026/12/20         | |
|  ▼ 探索                     | |      [ 追踪此成就 ]   [ 发到聊天 ]                              | |
|  ▼ 玩家对战                 | +-----------------------------------------------------------------+ |
|  ▼ 地下城和团队              | +-----------------------------------------------------------------+ |
|    · 巫妖王之怒团队          | | [54] 冰冠团队荣耀 (25人)                            [🛡 25点]   | |
|  ▼ 专业 / 声望 / 世界事件    | |      完成下列冰冠堡垒团队成就。       进度: [======    ] 8/12   | |
|  ▼ 光辉事迹                 | |      (轻点展开查看 12 项子条件完成情况 ✓/○)                     | |
| (单指滑屏，每行高 42px)      | +-----------------------------------------------------------------+ |
+-----------------------------+---------------------------------------------------------------------+
| 底部梯形页签: [ 成 就 ]   [ 角色统计 ]                                                            |
+---------------------------------------------------------------------------------------------------+
```

- **全量实时搜索 + 完成态筛选**：支持按汉字模糊搜索当前分类或全部分类成就，一键筛选 **`全部 / 已完成 / 未完成`**；
- **展开子条件 + 一键追踪/发链接**：轻点成就卡片展开全部子条件（`GetAchievementNumCriteria` + `GetAchievementCriteriaInfo`，绿钩已完成 / 灰圈未完成）与进度条；卡片内置 **`追踪/取消追踪`**（`AddTrackedAchievement` / `RemoveTrackedAchievement`）与 **`发到聊天`**（`GetAchievementLink`）；
- **无缝兼容 DragonUI 任务追踪器跳转**：Hook `AchievementFrame_SelectAchievement(id)`，即使从 DragonUI `objectivetracker` 点击追踪中的成就，也能精准定位并展开对应成就！

### B. 宏编辑器双栏宽窗（`AnillaMacroFrame`，`1140 × 668`）

- **左栏（宽 `430`）**：
  - 顶部双页签 **`通用宏 (N/36)`** / **`角色专用宏 (N/18)`** + 醒目 **`新建宏`** 按钮；
  - `6 列 × 54×54` 大网格展示已有宏（图标 + 名称角标），单指滑屏不误触；
- **右栏（宽 `676`，核心优化：编辑区置顶避让安卓软键盘！）**：
  - **顶行**：宏图标大按钮（`52×52`，轻点打开大号 8 列图标选择器弹窗 `GetNumMacroIcons()`）+ **宏名称输入框** + **`保存`** + **`删除`**（二次确认）；
  - **中上区（高 `210`）**：超大字体 **宏命令多行编辑框**（置顶在屏幕上半区，拉起安卓软键盘时绝不遮挡正在编辑的 `/cast` `/use` `/target` 命令！）+ 实时字数 `128 / 255`；
  - **中下快捷语句插入行**：一键插入常用前缀胶囊 **`/cast `** / **`/use `** / **`/target `** / **`#showtooltip\n`** / **`[@focus] `** / **`/stopcasting\n`**，手机敲宏效率提升 5 倍！
  - **底栏主按钮**：醒目 **`放 入 技 能 栏`**（调用 `PickupMacro(idx)` 并联动 `08` 统一的「自动隐藏面板 → 露出动作条/快捷栏 → 落槽后自动恢复」控制器！）。

### C. 系统设置面板原位触控增强（无侵入，保持 100% 原生兼容性）

- 对 `InterfaceOptionsFrame`、`VideoOptionsFrame`、`AudioOptionsFrame` 做**零侵入原位触控放大**（`OnShow` Hook）：
  - 左侧分类列表按钮行高放大至 `34px`、字号放大至 `14pt`，底部「确定 / 取消 / 默认」按钮放大至 `120×40`；
  - 全屏居中防裁切、纳入 `ANILLA_HAS_MODAL_PANEL` 自动退让战斗 HUD；
  - 与 `mobile_hud.rs` 现有的 ESC 主菜单「编辑 HUD」「画质与性能」100% 和谐共存，不重复造轮子！

---

## 三、触控交互与状态机规范

| 面板 | 场景 | 行为 |
| :--- | :--- | :--- |
| 成就 | 展开多条件成就 | 仅展开当前选中成就的子条件清单，避免列表高度爆炸，支持单指顺滑滚动 |
| 宏编辑器 | 点「放入技能栏」或拖出图标 | 调用 `PickupMacro(idx)` 触发 `CURSOR_UPDATE` → 自动隐藏宏窗口露出动作条/快捷栏 → 落槽后自动恢复宏窗口！ |
| 宏编辑器 | 战斗中尝试新建/编辑/删除宏 | 3.3.5a `CreateMacro`/`EditMacro`/`DeleteMacro` 受战斗锁定保护，战中自动灰化并提示「请脱战后编辑宏」 |
| 系统设置 | 开关界面/视频/音频选项 | 仅放大热区与防裁切，所有原生 CVar 写入走暴雪原生逻辑，零 taint |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **成就 API**：`GetTotalAchievementPoints()`、`GetCategoryList()`、`GetCategoryInfo(catId)`、`GetCategoryNumAchievements(catId)`、`GetAchievementInfo(catId, i)` / `GetAchievementInfo(id)`、`GetAchievementNumCriteria(id)`、`GetAchievementCriteriaInfo(id, c)`、`GetAchievementLink(id)`、`AddTrackedAchievement(id)`、`RemoveTrackedAchievement(id)`、`IsTrackedAchievement(id)`、`GetLatestCompletedAchievements()`、`GetStatisticsCategoryList()`、`GetStatistic(id)`
- **宏 API**：`GetNumMacros()`、`GetMacroInfo(i)`、`CreateMacro(name, iconIdx, body, perChar)`、`EditMacro(i, name, iconIdx, body)`、`DeleteMacro(i)`、`PickupMacro(i)`、`GetNumMacroIcons()`、`GetMacroIconInfo(i)`
- **事件**：`ACHIEVEMENT_EARNED`、`CRITERIA_UPDATE`、`TRACKED_ACHIEVEMENT_UPDATE`、`UPDATE_MACROS`
- **接管方式**：圆形菜单 `idx=3`（`ToggleAchievementFrame`）接通 `AnillaUI.ToggleAchievements()`；ESC 菜单「宏命令设置」/ `/macro`（`ShowMacroFrame`）接通 `AnillaUI.ToggleMacros()`。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已源码核查 `DragonUI/modules/`）
- **冲突等级**：**无 ~ 极低**
- **实查结果**：
  - DragonUI **无**成就窗口、宏编辑器或暴雪界面设置改造模块（`gamemenu.lua` 也已在精简版裁剪）；
  - `objectivetracker.lua` 点击追踪成就时调用 `AchievementFrame_ToggleAchievementFrame()` + `AchievementFrame_SelectAchievement(id)`，我们在 `16` 中同步 Hook 该函数直接定位展开目标成就，做到无缝协同！

### 2. 共存策略：**策略 C — 无冲突直接共存**
- `AnillaAchievementFrame`、`AnillaMacroFrame` 以及系统设置原位触控增强在有/无巨龙 UI 环境下均直接启用，零双窗冲突。

---

## 六、真机验收清单

- [ ] 圆形菜单点「成就」：准确展示总点数与分类树，实时搜索关键字定位成就，轻点展开子条件，追踪与发聊天链接正常。
- [ ] 打开「宏命令设置」（`/macro` 或 ESC 菜单）：可新建/编辑/删除通用与角色宏，软键盘不遮挡编辑区，常用 `/cast` `/use` 胶囊可一键插入，点「放入技能栏」自动隐藏面板落槽后恢复。
- [ ] 打开 ESC → 界面设置 / 视频 / 音频设置：左侧分类与底部按钮热区清晰易点，原版全部设置项正常生效，与「画质与性能 / 编辑 HUD」无冲突。
- [ ] 加载 DragonUI 手机精简版测试全部 P3 面板：零冲突、零报错。
