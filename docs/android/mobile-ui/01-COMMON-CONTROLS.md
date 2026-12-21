# 01 · 通用触控底座与基础控件规范

> **适用范围**：全局生效，为后续所有原生面板（02 ~ 13）提供统一的手势路由、滚动、防遮挡、详情/对比卡片、下拉菜单、弹窗与数量拆分能力。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame / 机制
- **Rust 触控路由**：`crates/anilla-core/src/gesture.rs`、`crates/anilla-core/src/layout.rs`、`crates/anilla-android/src/touch.rs`、`crates/benilla-app/src/mobile_hud.rs`（`StockUiProbe`）
- **通用滚动控件**：所有 `ScrollFrame` 及其派生模板（`FauxScrollFrameTemplate`、`UIPanelScrollFrameTemplate`、`HybridScrollFrameTemplate`、`ScrollingMessageFrame`）
- **下拉菜单**：`DropDownList1`、`DropDownList2`（`UIDropDownMenu` 体系，右键玩家/小队/物品菜单、拍卖筛选、专业过滤、聊天设置全依赖它）
- **确认与输入弹窗**：`StaticPopup1` ~ `StaticPopup4`
- **数量拆分框**：`StackSplitFrame`
- **提示与装备对比框**：`GameTooltip`、`ItemRefTooltip`、`ShoppingTooltip1`、`ShoppingTooltip2`
- **大面板遮罩与统一关闭**：所有由 `ShowUIPanel` 或手游面板框架打开的模态/半全屏窗口

### 2. 原生在手机上的核心痛点
1. **无法手指滑动滚动**：当前 `gesture.rs` 在 `over_ui == true` 时将任意 ≥ `6px` 手指移动转为 `MouseDown(Left) + MouseMove`，所有 `ScrollFrame` 只能去戳 `16px` 宽的细滚动条箭头。
2. **战斗 HUD 与打开的大面板打架**：打开背包/人物/任务/拍卖行时，左侧摇杆、底部聊天栏、右侧技能环仍悬浮在面板上遮挡操作按钮与列表。
3. **无悬停且误操作风险高**：没有悬停提示；下拉菜单行高仅 `16px`（极易误点踢出队伍/交易）；`StackSplitFrame` 只能点 `12px` 小箭头一个一个加减；`StaticPopup` 按钮偏小且偶发被屏幕边缘截断。

---

## 二、详细布局与尺寸规范

![01 通用触控基础控件设计图](./mockups/01-common-controls.jpg)

### 1. 全局大面板遮罩与战斗 HUD 自动退让区
```text
+------------------------------------------------------------------------+
| [顶部性能条 26px]                                                       |
|   +----------------------------------------------------------------+   |
|   |                  半透明压暗遮罩 (rgba 0,0,0,0.45)                |   |
|   |   +--------------------------------------------------------+   |   |
|   |   |                 居中手游大面板主体                        | [x]|
|   |   |      最大宽 min(uiW - 88, 1320)  最大高 716              |   |   |
|   |   +--------------------------------------------------------+   |   |
|   |                                                [贴边眼睛/菜单]  |   |
|   +----------------------------------------------------------------+   |
| [底部手势安全区 26px]                                                   |
+------------------------------------------------------------------------+
```
- **遮罩层 `AnillaModalBackdrop`**：当任意大面板打开时显示，层级位于 `HIGH` 之下、`MEDIUM` 面板之下，拦截穿透到 3D 世界的误触；**轻点面板外暗色遮罩空白处 = 关闭当前面板**（`StaticPopup` 打开时锁死遮罩点击，防止误关重要弹窗）。
- **战斗 HUD 自动退让规则**：
  - 打开大面板且 `!cursor_carrying`：自动隐藏/淡出左下摇杆、右侧技能大圆与弧形栏、3×2 栏、宠物环、底部聊天条；**仅保留右侧贴边「眼睛/菜单」快捷入口**（玩家若需一边开着小窗口一边移动，可点一下恢复浮层）。
  - **光标抓起物品/技能时（`cursor_carrying == true`）**：立即自动弹出右侧技能栏与 3×2 快捷栏（并将当前大面板透明度轻降至 `0.75` 或向左侧让出右侧落槽区），方便一指落槽放置技能/药水/饰品，放置完成瞬间恢复！
  - **进入战斗瞬间（`PLAYER_REGEN_DISABLED`）**：可选开关「进战自动收起非战斗面板」（默认开启，自动关闭背包/人物/商人/拍卖/专业等非战斗大窗，保留拾取/Roll点/团队框体，防止被怪偷袭时手忙脚乱）。

### 2. 移动端下拉菜单（`DropDownList1` / `DropDownList2`）
- 行高从原生 `16` 统一放大至 **`40`**，文字字号 **`15 pt`**，水平左右内边距各 `16`，勾选框/右侧展开箭头放大至 `22 × 22`。
- 宽度下限 **`220`**（随最长文本自动撑开至上限 `360`）。
- 高度超过 **`560`** 时自动包裹移动端可滑屏 `ScrollFrame`（例如长列表专业/拍卖分类），并强制 `ClampedToScreen(true)` + 自动贴近触发点上下安全翻转，绝不超出屏幕。
- 二级菜单 `DropDownList2` 不再要求“悬停展开”，**轻点带 `>` 箭头的父项即展开/切换二级菜单**，轻点外部空白关闭全部层。

### 3. 移动端确认与输入弹窗（`StaticPopup1~4`）
- 最小宽度 **`440`**（最长 `560`），圆角/暗金边框，居中锚定在 `UIParent` 略偏上位置（`CENTER, 0, +48`）——当含 `EditBox`（如输入 `DELETE` 删紫装、输金额、改公会备注）时，弹窗上移至 **`CENTER, 0, +135`**，避开安卓底部弹起的系统软键盘！
- 按钮高度统一 **`44`**、最小宽度 **`136`**、按钮间距 **`20`**。
- 破坏性确认（如 `DELETE_GOOD_ITEM` 需输入 `DELETE`）：在输入框旁增加一键辅助提示/快捷填充需用户主动勾选确认框（若遵循 3.3.5a 原生安全协议则直接大输入框自动聚焦弹软键盘，确保按钮和输入框完全不被键盘遮挡）。

### 4. 移动端数量拆分框（`StackSplitFrame`）
```text
+------------------------------------------+
|            拆分堆叠数量 (上限 20)          |
|                                          |
|   [ -10 ]  [ -1 ]  [  10  ]  [ +1 ] [+10]|
|                                          |
|   [ 1 ]  [ 5 ]  [ 一半(10) ]  [ 最大(19) ] |
|   |==========●=======================|   |
|                                          |
|        [   取消   ]    [   确定拆分   ]    |
+------------------------------------------+
```
- 整体尺寸 **`440 × 260`**，居中偏上。
- 保留原版 `StackSplitFrame` 内部提交回调（`SplitStack`），但将其视觉与交互替换为：
  - 中央可点击大数字框（点击可调起数字键盘直接输值）；
  - 两侧大按钮 `-10` / `-1` / `+1` / `+10`（均 `48 × 44`）；
  - 快捷预设行：`1`、`5`、`一半`、`最大-1`；
  - 横向粗滑条（轨道高 `10`，拇指滑块 `34 × 34`），单指左右拖动实时调数；
  - 底部 `取消` / `确定` 双大按钮（`150 × 46`）。

### 5. 全局统一提示卡（`GameTooltip` / `ItemRefTooltip` / 装备对比卡）
- **信息排版**：标题 `16 pt`，属性正文 `14 pt`，行间距 `+2`，背景深色不透明 `0.95`，最大宽度 `320`（超出自动换行）。
- **防遮挡智能锚定**：
  - 永远开启 `SetClampedToScreen(true)`；
  - 优先停靠在触发面板的**另一侧**或固定详情槽位，绝不压在手指按压的格位正上方；
  - 若物品为可穿戴装备，自动在主提示卡左侧/右侧并排展示 `ShoppingTooltip1`（及双戒指/双饰品/双持武器时的 `ShoppingTooltip2`），并高亮**属性差值**（绿 `+` / 红 `-`）；若屏幕横宽不足以容纳 3 张卡，主卡与对比卡采用「可切换对比页签」折叠展示。
- **聊天物品链接 `ItemRefTooltip`**：关闭按钮放大至 `44 × 44`，底部新增一行大操作按钮：**`试穿`**（调用 `DressUpItemLink`）、**`发送到聊天`**、**`关闭`**。

---

## 三、触控交互与状态机规范

### 1. 全局统一 UI 手势分工（Rust `TouchRouter` 升级）

| 触摸落点 | 手势动作 | 触发结果 | 防误触机制 |
| :--- | :--- | :--- | :--- |
| 位于 `ScrollFrame` / `OnMouseWheel` 区域内 | 单指纵向拖动 `≥ 10px` | **直接像素级平滑滚动 + 抬手惯性减速**（不发送 `MouseDown(Left)`） | 横向分量 > 纵向 × 1.5 时不锁滚动，允许横向翻页或滑条拖动 |
| 位于可拖拽按钮（物品/技能/装备）上 | 短按（`< 0.35s` 且位移 `< 10px`） | **发送左键点击**（在手游面板中 = 选中并打开详情/操作栏） | 抬手即清 hover 残留 |
| 位于可拖拽按钮上 | 连续双击（间隔 `≤ 0.32s`） | **快捷主动作**（由面板 Lua 决定：使用/穿戴/出售/存取；可在设置中开关） | 仅对安全可逆或非破坏动作生效；装备绑定的绑定装备双击仍弹原生确认框 |
| 位于可拖拽按钮上 | **原地长按 `≥ 0.40s`** | 触觉微震（可选）+ 触发原生左键抓起（`OnDragStart` / `Pickup*`），随后手指移动实时拖动落槽 | 位移超过 `10px` 发生在 `0.40s` 之前且位于滚动区 → 自动转**滚动**而非拖拽！ |
| 位于普通按钮 / Tab / 列表项上 | 单指轻点 | 正常左键点击 | 滚动中途手指路过按钮不触发 `OnClick` |
| 位于原生未改造面板的右键交互控件（如小地图、头像框） | 原地长按 `≥ 0.45s` | 保持现有长按转右键菜单机制（`MouseDown/Up(Right)`） | 弹出的 `DropDownList1` 已自动放大行高至 `40` |
| 面板外部暗色遮罩 | 单指轻点 | 关闭当前顶层手游面板 | `StaticPopup` 或光标抓起态下禁用遮罩点击关闭 |

### 2. 单指滑屏滚动状态机（解决 3.3.5a 无原生触控滚动的根因）
1. **`TouchPhase::Started`**：调用扩展后的 `StockUiProbe::probe_ui(x, y, win_h)`，同步返回三项零延迟元数据：
   - `over_ui: bool`（是否命中非 `WorldFrame` 框体）
   - `scrollable: bool`（命中帧或其祖先链上存在可见且可滚动的 `ScrollFrame` / `ScrollingMessageFrame` / 启用 `mouse_wheel` 的帧）
   - `slider_or_drag_handle: bool`（命中帧本身是 `Slider` 滑条或显式拖拽手柄，此时必须直通 `MouseDown(Left)` 拖动，禁止被滚动劫持）
2. **`TouchPhase::Moved`**：
   - 若 `scrollable && !slider_or_drag_handle && !long_pressed`：
     - 纵向位移 ≥ `10px` 且 `|dy| >= |dx|` → 进入 `Scrolling` 状态；
     - 按每 `24px` 逻辑像素折算 `1.0` 单位连续 `TouchAction::MouseWheel(delta)`（支持浮点细粒度，或由 `benilla-ui` 将连续偏移传给 `OnMouseWheel` / 直接调用 `ScrollFrame:SetVerticalScroll` 实现 60fps 像素级跟手）；
     - 同时记录最近 `80ms` 瞬时速度 `vy`；
   - 若到达 `0.40s` 仍未移动（原地按住）：进入 `LongPressDrag`（若在物品/技能格上）或 `LongPressRightClick`（若在头像/菜单目标上）。
3. **`TouchPhase::Ended`**：
   - 若处于 `Scrolling` 状态：完全不发出任何 `MouseDown`/`MouseUp(Left)`（防止抬手误点列表项！），并启动指数衰减惯性滚动（阻尼系数 `0.92 / 16ms`，速度低于阈值或再次触摸即停）。
   - 滚动到顶/底越界时零额外报错。

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

### 1. Rust 侧新增极窄接缝
- **`crates/benilla-app/src/mobile_hud.rs` (`StockUiProbe`)**：
  - 新增 `probe_ui(x, y, win_h) -> UiTouchProbe { over_ui, scrollable, is_slider_or_edit }`，直接复用 `benilla_ui::script::UiScript::hit_test_frame` 与 `clip.rs` 滚动祖先链，零额外 Lua 调用、0 帧延迟。
- **`crates/anilla-core/src/gesture.rs` (`ClientSnapshot` & `TouchRouter`)**：
  - `ClientSnapshot` 新增 `modal_panel_open: bool`（由 Lua 侧统一面板注册表回报给 `ANILLA_POLL_HUD`）、`ui_scrollable: bool`、`ui_is_slider: bool`。
  - `TouchRouter` 新增 `Scrolling` 指针态 + `scroll_inertia_vy: f32` 惯性衰减循环（在 `tick(now_secs)` 中每帧吐出 `TouchAction::MouseWheel`）。
  - `HudMode` 当 `modal_panel_open && !cursor_carrying && !edit_mode` 时自动切入轻量退让态（仅保留贴边眼睛/菜单键）。

### 2. Lua 侧原生安全实现
- **面板互斥管理器 `AnillaMobileUI`**：统一登记所有手游化大面板（`RegisterPanel(frame, opts)`），负责：
  - 开关暗色遮罩与 `modal_panel_open` 标记；
  - 同一时刻最多显示 1 组互斥大面板（如开背包自动收人物，开商人时允许「商人 + 背包」并排联动组合）；
  - 响应 `ESC` 键（`UISpecialFrames`）逐层关闭。
- **`DropDownList` 放大补丁**：`hooksecurefunc("UIDropDownMenu_CreateFrames", ...)` 与 `hooksecurefunc("ToggleDropDownMenu", ...)`，在原生创建后动态拉高 `DropDownList1Button1..32` 高度至 `40` 并调整字体与坐标，**绝不覆写原生全局函数，零 taint**。
- **`StaticPopup` 与 `StackSplitFrame` 重排**：分别 `hooksecurefunc("StaticPopup_Show", ...)` 与 `OpenStackSplitFrame` 覆层增强，保持 `StaticPopupDialogs` 与原生 `SplitStack` 回调 100% 原样执行。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

| 涉及模块 | 手机精简版现状 | 冲突等级 | 具体冲突点 | 共存策略 |
| :--- | :---: | :---: | :--- | :--- |
| 单指滑屏滚动（Rust 底座） | 无对应模块 | **无冲突** | 纯引擎层手势转滚轮，反过来还能让 DragonUI 自身带滚轮的窗口也能单指滑屏 | **策略 C**：全局常驻生效 |
| 战斗 HUD 自动退让 | 无对应模块 | **无冲突** | 仅控制 DRWOW 原生触控摇杆/技能环；检测到大面板时一并将 `DragonUI_SpellbookFrame`、`DragonUI_BagsterFrame*` 等列入 `modal_panel_open` 白名单 | **策略 C**：直接兼容 DragonUI 面板 |
| `DropDownList1~2` / `StaticPopup1~4` / `StackSplitFrame` | 仅 `darkmode.lua` 保留 | **极低** | `darkmode.lua` 对原生边框做暗色染色，不改按钮尺寸与行高 | **策略 C**：直接共存；新增自建拆分滑条与底板归入 `Anilla*` 命名空间，不受 `darkmode` 干扰 |
| `GameTooltip` / `ItemRefTooltip` | **`tooltip.lua`、`equipmentcompare.lua`、`itemownership.lua` 均保留** | **中** | 1) `tooltip.lua` 会 Hook `GameTooltip_SetDefaultAnchor` 改写锚点与皮肤；2) `equipmentcompare.lua` 会自动弹出对比卡，若原生层也强行调 `GameTooltip_ShowCompareItem` 会重复触发 | **策略 A/C 混合**：<br>① 检测到 `DragonUI` 的 `tooltip` 模块启用时，跳过原生 Tooltip 皮肤重绘，仅在手游面板内对锚点做「屏幕安全区防裁切」；<br>② 检测到 `equipmentcompare` 模块启用时，复用 DragonUI 自动对比，不重复 Hook；未装 DragonUI 时由原生手游底座自动开启装备对比与物品归属行。 |

---

## 六、真机验收清单

- [ ] 任意原生滚动列表（任务日志、专业配方、法术书、聊天框、长下拉菜单）单指上下滑动 60fps 顺滑跟手，松手有自然惯性，**不会误点经过的条目**。
- [ ] 拖动 `Slider` 滑条（如设置面板音量/视距、数量拆分滑条）不被滑屏滚动劫持，可平滑拖到任意值。
- [ ] 在长按头像框弹出的 `DropDownList1` 中，每个选项行高清晰宽大（≥ 40），单手大拇指可精准点击「观察/交易/组队」且绝不超出屏幕底部。
- [ ] 打开 `StaticPopup` 输入框（如删除精良物品输入确认词）时，弹窗自动上移，安卓软键盘绝不遮挡输入框和「确定」按钮。
- [ ] 打开 `StackSplitFrame` 拆分药水/矿石时，可用 `-10 / -1 / +1 / +10`、预设按钮与滑条一秒拆出任意数量。
- [ ] 打开任意大面板时，战斗 HUD 自动退让不挡界面；抓起物品/技能准备放动作条时，右侧动作条自动浮现支持一指落槽；脱战/进战切换无 Lua 报错、无 taint。
- [ ] 分别在 **纯原生（零插件）** 与 **安装 DragonUI 手机精简版** 两种环境下测试 Tooltip、对比卡与弹窗，无双层叠压、无报错。
