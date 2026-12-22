# 07 · 天赋树、雕文与双天赋切换手游化规范

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（石铁浮雕边框 + 左上职业徽章 + 经典专精背景图 + 暗绯红明黄字按钮 + 经典梯形金属页签 + 凹陷天赋节点）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **天赋主框体**：`PlayerTalentFrame`（`Blizzard_TalentUI` 按需加载）
  - 3 系专精天赋树（`GetNumTalentTabs() = 3`，每系最多 11 行 × 4 列网格节点 + 依赖前置箭头线）
  - 双天赋切换（`GetNumTalentGroups() = 2`：`主天赋` / `副天赋` 切换按钮 `PlayerSpecTab1~2`，5 秒施法读条）
  - 宠物天赋树（猎人宠物专属 `isPet = true`，`PlayerSpecTab` 宠物页）
  - 3.3.5a 原生「天赋预览模式」（`SetCVar("previewTalents", "1")` + `AddPreviewTalentPoints` + `LearnPreviewTalentPoints` + `ResetGroupPreviewTalentPoints`）
- **雕文面板**：`GlyphFrame`（`Blizzard_GlyphUI` 按需加载，3 个大雕文槽 + 3 个小雕文槽，`GetGlyphSocketInfo(1..6)`）

### 2. 原生在手机上的核心痛点
1. **点一下直接永久扣点，极易点废交几十金洗天赋**：原版默认点一次 `30×30` 小图标立即调用 `LearnTalent` 扣点不可撤回；手机没有悬停看说明，想看某天赋是什么效果一戳就直接学了！
2. **三系来回切、上下拉细滚动条费劲**：原生单树窄窗 `384×512`，底部三系页签小，节点只有 `32×32` 且没有当前点数配比总览（如 `54 / 17 / 0`）。
3. **雕文装卸极麻烦**：原版需要先开背包、右键使用雕文消耗品、再切回天赋里的雕文页去戳圆环上的小槽位，手机上几乎无法单手完成。
4. **双天赋切换藏在右侧小耳朵**：`PlayerSpecTab1/2` 贴在右框外缘且小，容易误点触发 5 秒换天赋清空蓝条。

---

## 二、详细布局与尺寸规范

![07 天赋树与雕文原生魔兽风格设计图](./mockups/07-talents-glyphs.jpg)

总尺寸：**`1140 × 676`**（居中显示），采用 **「左天赋树网格（`716px`）+ 右固定节点详情与预览加点操作栏（`388px`）」** 双栏结构；底部挂 4 个经典魔兽金属梯形大页签：**`系一 (54)` / `系二 (17)` / `系三 (0)` / `雕文 (6/6)`**（猎人额外显示 `宠物天赋`）。

```text
+-----------------------------------------------------------------------------------------+
| (职业) 天赋与雕文 · 剩余点数: 3   |  [主天赋:武器 ✓] [切换副天赋:防护]             [ × ] | <- 顶栏 54px
+--------------------------------------------------------+--------------------------------+
| 左侧：天赋树可滑屏网格区 (宽 716px，经典专精背景图)      | 右侧：选中天赋详情 & 预览加点区  |
|                                                        | (宽 388px)                     |
|   层1   [56]        [56]        [56]                   | +---+ 致死打击                 |
|         3/3         5/5         2/2                    | |52 | 当前等级: 0/1 · 瞬发技能  |
|                      │                                 | +---+                          |
|   层2   [56]        [▼]         [56]        [56]       | +----------------------------+ |
|         2/2         [56]        3/3         0/2        | | 黑底银边原生 GameTooltip    | |
|                     1/1                                | | 当前等级效果 / 下一级效果     | |
|   层3   [56]                    [56*]                  | | 前置需求与消耗说明          | |
|         3/3                    [亮黄选]                | | (单指上下滑动阅读)          | |
|         (单指上下丝滑滚动 11 层，每格 56×56)            | +----------------------------+ |
|         (高亮前置依赖连线箭头，预览态绿字标出 +N)       |                                |
|                                                        | 预览加点控制 (强制防误点！):    |
|                                                        | [   -1 撤回   ]  [  +1 加点  ]  |
|                                                        |                                |
|                                                        | 本次预览已分配: 3 点            |
|                                                        | [ 撤销全部预览 ] [  确认学习  ]  |
+--------------------------------------------------------+--------------------------------+
| [ 武器 (54) ]  [ 狂怒 (17) ]  [ 防护 (0) ]  [ 雕文 (6/6) ]  [ 宠物天赋 ]                  | <- 底部页签 44px
+-----------------------------------------------------------------------------------------+
```

#### 1. 天赋树视图精确尺寸（`UIParent` 单位）
- **顶栏（高 `54`）**：
  - 左上经典职业圆徽章 + 标题 `天赋与雕文` + 醒目剩余天赋点徽标（有未分配点数时亮绿/金提示 `剩余点数: 3`）；
  - 中右 **双天赋切换区**（仅 `GetNumTalentGroups() > 1` 时显示）：经典暗红双按钮 `[主天赋 ✓]` / `[切换副天赋]`，点击切换另一套天赋前弹轻确认提示「切换天赋将读条 5 秒并清空法力/怒气/符能，确定切换？」防止误触！
  - 右上经典 `46×46` 红底银叉关闭键 `×`。
- **左侧天赋网格区（宽 `716`，单指上下顺滑滚动 11 层）**：
  - 每行 4 列，水平间距 `148`，垂直层间距 `76`，**每个天赋节点放大至 `56 × 56`**（比原生大 1.75 倍！）；
  - 节点右下角 `13 pt OUTLINE` 显示 `cur/max`（已满金字、预览新增翠绿 `+1`、可学绿字、未解锁灰暗）；
  - 节点间按 `GetTalentPrereqs(tab, index)` 绘制清晰亮金/暗灰依赖连接箭头线；
  - 选中节点亮黄外框高亮。
- **右侧固定详情与强制安全预览区（宽 `388`）**：
  - **强制启用 3.3.5a 原生预览机制（零误点铁律）**：
    - **轻点左侧任一天赋节点 = 仅选中并在右侧查看当前等级与下一等级的完整原生 Tooltip（绝不直接扣点！）**；
    - 玩家在右侧点击 **`+1 加点`**（`AddPreviewTalentPoints(tab, idx, 1)`）或 **`-1 撤回`**（`AddPreviewTalentPoints(tab, idx, -1)`）自由试配，支持跨三系随便点、随时反悔；
    - 确认方案满意后，点击底部醒目经典暗红大按钮 **`确认学习 (N点)`** → 弹出确认框调用 `LearnPreviewTalentPoints(false)` 一次性正式学习！点 **`撤销全部预览`** 一键回退 `ResetGroupPreviewTalentPoints(false)`。

#### 2. 雕文视图（切换到底部 `雕文 (6/6)` 页签，同窗原地切换）
- **左区（宽 `680`）**：分为清晰两行卡片槽，彻底取代原生难戳的六芒星圆环！
  - 上行 **`大型雕文（3 槽）`**：3 张宽 `206 × 126` 经典暗石槽位卡片（对应 `socket 1 / 4 / 6`，显示大图标 + 雕文名 + 简明效果）；
  - 下行 **`小型雕文（3 槽）`**：3 张宽 `206 × 126` 槽位卡片（对应 `socket 2 / 3 / 5`）；
  - 选中任意雕文槽亮黄框高亮。
- **右区（宽 `420`）——「一键背包雕文直装区」**：
  - 上半区：显示当前选中槽位的完整原生 `GameTooltip:SetGlyph(socket)` 属性与 **`清空槽位`** 按钮（需背包有消魔尘/按 3.3.5a 规则覆盖安装）；
  - 下半区：**自动扫描背包 `0..4` 中所有本职业匹配的雕文物品**（区分大/小雕文并过滤不匹配类型），以可滑屏大行列表展示（行高 `50`）——**轻点背包里的雕文看详情，点「镶嵌到此槽」自动调用 `UseContainerItem` + `PlaceGlyphInSocket(socket)` 一步装好**，彻底告别在背包和雕文窗之间来回切屏！

---

## 三、触控交互与状态机规范

| 区域 | 手势 | 行为与防误触机制 |
| :--- | :--- | :--- |
| 左侧天赋网格 | 单指上下拖动 | 60fps 惯性顺滑浏览 11 层天赋，绝不误点节点 |
| 天赋节点 | 短按 | 选中节点并在右侧显示当前级/下一级完整说明（**永不直接永久扣点**） |
| 天赋节点 | 快捷双击（仅加到预览池） | 等同点一次 `+1 加点` 写入预览池，仍需点「确认学习」才正式生效，绝对安全 |
| 底部双天赋按钮 | 点击非当前天赋 | 弹出确认提示后调用 `SetActiveTalentGroup(group)`，进战置灰禁用 |
| 雕文槽 + 右侧背包雕文 | 轻点选槽 → 轻点雕文 → 点「镶嵌」 | 一步完成铭文镶嵌；覆盖已有雕文时走原生 `CONFIRM_GLYPH_PLACEMENT` 二次确认 |
| 战斗锁定态 | 只读浏览 | 战斗中允许打开查看天赋与雕文说明，但「确认学习」「切换双天赋」「镶嵌雕文」全部置灰提示「战斗中无法修改天赋/雕文」，零报错 |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **天赋查询与预览学习**：`GetNumTalentTabs(isInspect, isPet)`、`GetTalentTabInfo(tab, isInspect, isPet, group)`、`GetNumTalents(tab, isInspect, isPet)`、`GetTalentInfo(tab, idx, isInspect, isPet, group)`（`name, iconTexture, tier, column, rank, maxRank, isExceptional, meetsPrereq, previewRank, meetsPreviewPrereq`）、`GetTalentPrereqs(tab, idx, isInspect, isPet, group)`、`GetUnspentTalentPoints(isInspect, isPet, group)`、`GetActiveTalentGroup(isInspect, isPet)`、`GetNumTalentGroups(isInspect, isPet)`、`SetActiveTalentGroup(group)`、`AddPreviewTalentPoints(tab, idx, points, isPet, group)`、`LearnPreviewTalentPoints(isPet)`、`ResetGroupPreviewTalentPoints(isPet, group)`、`GetGroupPreviewTalentPointsSpent(isPet, group)`
- **雕文 API**：`GetNumGlyphSockets()`、`GetGlyphSocketInfo(socket, group)`（`enabled, glyphType, glyphSpell, icon`）、`PlaceGlyphInSocket(socket)`、`RemoveGlyphFromSocket(socket)`、`GlyphMatchesSocket(socket)`、`GetGlyphLink(socket, group)`
- **事件**：`CHARACTER_POINTS_CHANGED`、`PLAYER_TALENT_UPDATE`、`ACTIVE_TALENT_GROUP_CHANGED`、`PREVIEW_TALENT_POINTS_CHANGED`、`PREVIEW_PET_TALENT_POINTS_CHANGED`、`GLYPH_ADDED`、`GLYPH_REMOVED`、`GLYPH_UPDATED`
- **接管方式**：拦截 `ToggleTalentFrame` 与圆形菜单第 2 项 `RadialTalent`；首次打开时确保 `LoadAddOn("Blizzard_TalentUI")` / `LoadAddOn("Blizzard_GlyphUI")` 或直调底层 C API（本仓 `benilla-app/src/ui_talent.rs` 与 `ui_glyph.rs` 均已原生暴露上述全部 API）。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已实查 `DragonUI/modules/talents/talents.xml`）
- **冲突等级**：**极高（完全接管替换）**
- **冲突模块清单（DRWOW 手机精简版当前保留）**：
  - 模块注册名：**`"talents"`**（`DragonUI/modules/talents/` 共 14 个脚本：`window_shell.lua`、`tree_canvas.lua`、`glyph_page.lua`、`build_editor.lua`、`entry_points.lua` 等；[build-dragonui-mobile.ps1](file:///d:/anilla-wotlk/scripts/android/dragonui-mobile/build-dragonui-mobile.ps1#L322-L327) 之前还特意对 `entry_points.lua` 打过战斗锁定补丁）。
  - 冲突点：DragonUI `talents` 直接劫持 `ToggleTalentFrame` 与 `PlayerTalentFrame` 并接管雕文页，若双方并存会弹出双天赋窗或互相覆盖。

### 2. 共存策略：**策略 A — 自动退让（有巨龙 UI 显示巨龙界面，无巨龙 UI 启用原生手游界面）**
- **已锁定规则**：检测到启用了 DragonUI（`UI.IsDuiActive("talents")` 为真）时，**显示 DragonUI 原有的天赋与雕文界面**，原生 `AnillaTalentFrame` 自动完全退让、不劫持 `ToggleTalentFrame`，且 **不在 `build-dragonui-mobile.ps1` / `mobile_shim.lua` 中裁剪 `talents` 模块**（保留 `entry_points.lua` 战斗锁定补丁）。
- **无巨龙 UI（纯原生 3.3.5a）时**：自动启用我们的原生手游双栏天赋与雕文界面（含强制安全预览加点与背包雕文直装）。
- DragonUI 天赋窗体同时纳入 `ANILLA_HAS_MODAL_PANEL` 白名单，共享战斗 HUD 自动退让与单指滑屏底座。

---

## 六、真机验收清单

- [ ] 纯原生零插件下点击圆形菜单「天赋」：未满 10 级按原版提示等级要求；≥ 10 级打开 `1140×676` 原版魔兽风格双栏天赋窗。
- [ ] 单指在左侧天赋树上下顺滑浏览全部 11 层节点，前置连线清晰；**轻点节点仅选中看当前级/下一级说明，绝不直接扣点**。
- [ ] 右侧 `+1 加点` / `-1 撤回` / `撤销全部预览` 可跨三系任意试配；点「确认学习」二次确认后一次性生效并同步刷新剩余点数与法术书。
- [ ] 双天赋角色点击顶栏「切换副天赋」弹确认框并正常触发 5 秒切换读条；猎人可切入「宠物天赋」页正常加点。
- [ ] 切到「雕文」页清晰查看 3 大 3 小雕文槽；背包有本职业雕文时直接列在右侧，点击「镶嵌到此槽」一步装好无需切背包。
- [ ] 战斗中可只读浏览且操作按钮安全禁用零 taint；加载更新后的 DragonUI 手机精简版零双窗冲突与报错。
