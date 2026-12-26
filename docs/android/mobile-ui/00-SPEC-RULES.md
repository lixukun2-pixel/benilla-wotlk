# 00 · 手游化原生 UI 改造总则与冲突总览

> **定位**：本项目为 **纯手机横屏端（Android）** World of Warcraft 3.3.5a (build 12340) 客户端界面手游化改造总规范。**不考虑 PC 桌面端键鼠体验妥协**，所有布局、交互、热区与信息密度均以手机触屏横屏为唯一目标。

---

## 一、核心硬规则（所有面板强制遵守）

### 1. 纯原生零插件基线（Stock-First）
- 所有手游化界面改造均建立在 **暴雪 3.3.5a 原生 FrameXML（未安装 DragonUI 或任何第三方 UI 插件）** 之上，开箱即用。
- 严格遵循仓库边界：不修改玩家 MPQ 客户端原文件，所有改造通过客户端内置移动端适配层（Rust 触控引擎 `anilla-core` / `anilla-android` + 移动端 Lua 覆层 `benilla-app/src/mobile_hud.rs` 及其拆分模块）基于 **3.3.5a 标准原生 API** 实现。
- 严禁调用正式服（Retail / Dragonflight）专有 API（如 `C_Container.*`、`C_Spell.*`、`SortBags()` 等），所有 API 必须经本仓 `benilla-ui` / `benilla-app` 实测支持。

### 2. 纯手机版设计原则（零桌面妥协）
- **零悬停依赖**：手机没有鼠标悬停（Hover），任何需要“移上去看提示”的信息必须通过**轻点选中 → 详情卡展示**完成，禁止轻点直接触发不可逆高危操作（如误穿绑、误卖、误删、误点天赋）。
- **零右键/组合键依赖**：彻底消灭 `右键使用/出售/存取`、`Shift+左键拆分/发链接`、`Ctrl+左键试穿`、`Alt+点击` 等桌面键鼠习惯；所有次级动作全部具象为**大尺寸情境操作按钮**。
- **单指滑屏优先，拖放退居显式操作**：列表与物品网格内单指上下拖动永远优先执行**惯性滚动**；物品/技能跨槽拖放改由「操作按钮触发抓起」或「长按 ≥ 0.40s 显式抓起」完成，彻底杜绝滚动时误抓或拖出窗外误删。
- **战斗安全与防误触**：任何可能触发 `InCombatLockdown()` 保护的行为必须明确脱战/战中双态行为；摧毁高价值物品、放弃任务、重置天赋、大额消费一律保留二次确认。

### 3. 每面板必附《与巨龙 UI（DragonUI）冲突关系》
- 本项目虽以纯原生为基线，但部分手机玩家仍会加装由本仓脚本生成的 **DragonUI 手机精简版**（见 `scripts/android/dragonui-mobile/build-dragonui-mobile.ps1` 与 `mobile_shim.lua`），或自行放入未裁剪版 DragonUI。
- 因此**每份面板规范必须包含固定章节《与巨龙 UI 冲突关系与共存策略》**，精确列明：
  1. 冲突等级（无 / 极低 / 中 / 高 / 极高）；
  2. 冲突的 DragonUI 模块名、Frame 名与 Hook 点（以手机精简版为主，附未裁剪版兜底说明）；
  3. 明确采用哪种共存策略，保证装或不装 DragonUI 均不出现双窗口叠压、锚点争夺或 Lua 报错。

---

## 二、屏幕坐标系、安全区与触控尺寸基准

### 1. 逻辑坐标系（`UIParent` 虚拟坐标）
- 3.3.5a `UIParent` 逻辑高度恒定为 **`768`**，宽度随手机屏幕比例自适应：
  - `16:9` 手机/平板：`1365 × 768`
  - `18:9` 全面屏：`1536 × 768`
  - `19.5:9` 主流屏：`1664 × 768`
  - `20:9` 旗舰屏（如小米 14 `2670×1200`）：`1709 × 768`
- **布局适配铁律**：所有大面板必须以 `UIParent` 中心锚点（`CENTER`）或安全区四边相对定位，**最大安全工作区宽度不超过 `min(uiW - 88, 1320)`、最大高度不超过 `716`**，保证 `16:9` 到 `21:9` 任意手机均完整居中、不顶边、不裁切。

### 2. 安全区留白（Safe Area）
- 对应 `anilla-core::layout::SafeInsets` 默认留白折算至 `UIParent` 单位：
  - 左 / 右边（避开挖孔/刘海/曲面屏手势返回区）：各留 **`44`** UI 单位；
  - 顶部（避开顶部性能监控条 `AnillaPerfBar`）：留 **`26`** UI 单位；
  - 底部（避开全面屏手势横条）：留 **`26`** UI 单位。
- 有效内容区高度：`768 - 26 - 26 = 716`。

### 3. 触控热区与视觉字号底线（`UIParent` 单位）

| 控件类型 | 最小尺寸（`UIParent` 单位） | 推荐尺寸 | 说明 |
| :--- | :---: | :---: | :--- |
| 物品 / 技能 / 装备图标格 | `48 × 48` | **`52 × 52` ~ `56 × 56`** | 槽间距 `6~8`，拇指单点零误触 |
| 主操作按钮（使用/装备/购买/交任务） | 宽 `110` × 高 `44` | **宽 `132` × 高 `46`** | 关键路径醒目金/绿/蓝态 |
| 次级操作按钮 / 标签页 Tab | 高 `40` | **高 `44`** | 顶部或左侧分栏切换 |
| 列表行（任务/配方/邮件/拍卖/下拉项） | 高 `40` | **高 `44` ~ `52`** | 含图标与双行摘要 |
| 面板关闭按钮 `×` | `44 × 44` | **`48 × 48`** | 固定面板右上角内侧（留边 `8`） |
| 正文字号（说明/属性/任务正文） | `14 pt` | **`15 ~ 16 pt`** | 手机 6.3" 屏清晰可读不眯眼 |
| 标题字号（面板名/物品名） | `16 pt` | **`18 ~ 20 pt`** | 配合品质色/暗金色高亮 |
| 角落角标（堆叠数/装等/冷却） | `12 pt` | **`13 ~ 14 pt` 粗描边** | `OUTLINE` 保证亮图标上清晰 |

### 4. 视觉风格与配色铁律（高度贴近 3.3.5a 魔兽世界原版风格）
- **核心审美原则**：**交互与热区全面手游化，但视觉材质、控件形态与配色 100% 贴近《魔兽世界 3.3.5a 巫妖王之怒》原生界面**——严禁“亮绿发光确认键”“现代磨砂玻璃卡片”“现代圆角胶囊”等浓重现代手游风，确保改造后的面板与游戏内原生头像、动作条、小地图视觉浑然一体。
- **零外置贴图，全量复用暴雪原生控件资产**（同时兼顾 MIT/Apache-2.0 规范与零额外显存占用）：
  - **主窗口边框**：暴雪经典做旧铁艺石质浮雕边（`Interface\DialogFrame\UI-DialogBox-Border` / `Interface\Tooltips\UI-Tooltip-Border`），窗口左上角保留经典**圆形徽章嵌槽**，右上角保留经典**暗红底银叉关闭键**（`UI-Panel-MinimizeButton-Up`，仅热区放大至 `44~48`）。
  - **主窗口底板**：经典深暖灰/黑石纹半透明背景（`Interface\DialogFrame\UI-DialogBox-Background-Dark`，`#141210` ~ `#1C1916`，非冷蓝现代手游风）；任务、对话、信件等阅读类正文区保留原版**做旧羊皮纸（Parchment `#E5D2A8` + 深棕墨字 `#2B1B0E`）**。
  - **按钮样式（魔兽辨识度核心）**：所有主/次操作按钮统一采用暴雪经典 **暗绯红底 + 银灰石质金属包边 + 魔兽明黄 `#FFD100` 字体** 的原生 `UIPanelButtonTemplate` 矩形浮雕按钮（高危按钮用更深暗红配警报图标；禁用态为经典暗铁灰底 + 灰字）。
  - **分类页签**：采用魔兽经典金属梯形/耳片页签（激活态与内容底融合、白/明黄字；未激活态深暗红/暗灰金属耳片），不使用现代发光圆角胶囊。
  - **物品/技能格槽**：采用魔兽原版经典凹陷石质方槽（`Interface\Buttons\UI-Quickslot2` / `UI-EmptySlot`），内嵌原版品质框色（`ITEM_QUALITY_COLORS`：灰 `#9D9D9D`、白 `#FFFFFF`、绿 `#1EFF00`、蓝 `#0070DD`、紫 `#A335EE`、橙 `#FF8000`），选中态使用原版亮黄勾选/高光边（`#FFD100`）。
  - **文字与提示框色板**：标题/主文字为魔兽明黄 `#FFD100`，正文纯白 `#FFFFFF` / 暖米白 `#E6DCC8`，装备绿字 `#1EFF00`，不可用红字 `#FF2020`；提示框沿用原版深黑底（`rgba(9,9,12,0.94)`）+ 细银灰金属描边（`UI-Tooltip-Border`）。

---

## 三、单面板规范固定 6 章节模板

后续 `01` 起每份文档固定包含：
1. **改造目标与原生 Frame 清单**
2. **详细布局与尺寸规范**（线框图 + 区域尺寸表）
3. **触控交互与状态机规范**（手势矩阵 + 战斗锁定行为 + 与战斗 HUD 互斥关系）
4. **3.3.5a 原生 API 与 Rust/Lua 接缝**
5. **与巨龙 UI（DragonUI 手机版）冲突关系与共存策略**
6. **真机验收清单**

---

## 四、与巨龙 UI（DragonUI 手机版）冲突分级与共存机制

### 1. 冲突分级定义
- **无冲突**：DragonUI 无相关模块，或已在 `mobile_shim.lua` 裁剪列表 `STRIPPED_MODULES` 中永久禁用。
- **极低（仅暗黑着色）**：DragonUI 无专用模块，仅 `darkmode.lua` 可能对部分原生边框做暗色染色。
- **中（Hook / 信息追加）**：DragonUI 不替换主窗口，但 Hook 原生函数修改锚点或追加 Tooltip 文本行。
- **高（原位重绘改锚点）**：DragonUI 直接重排原生 Frame 子控件、替换底板贴图并覆盖布局函数。
- **极高（独立框体接管替换）**：DragonUI 隐藏暴雪原生 Frame 并自建独立窗口（如 `Bagster`、`DragonUI_SpellbookFrame`）。

### 2. 统一运行时探测与三种共存策略
在移动端 Lua 适配层建立统一检测函数 `ANILLA_IS_DUI_MODULE_ACTIVE(moduleKey, frameName)`：
- 检查 `_G.DragonUI` 是否加载，且 `DragonUI:IsModuleEnabled(moduleKey)` 为 `true`（或对应接管 Frame 已创建且生效）。
- 针对不同面板分别指定三种策略之一：
  - **策略 B — 原生手游优先 + 手机精简版同步裁剪（推荐用于核心重度改造面板）**：
    - 提供客户端设置项（默认开启「原生手游面板优先」）；
    - 未装 DragonUI：直接运行原生手游版；
    - 使用本仓 `build-dragonui-mobile.ps1` 构建的手机精简版 DragonUI：将该冲突模块追加进 `STRIPPED_MODULES` 裁剪，由原生手游版统一接管（同时保留 DragonUI 的头像/施法条/姓名板/小地图高颜值美化）；
    - 用户自行安装未裁剪版 DragonUI 时：若检测到对应接管模块启用，按用户开关决定「自动调用 `SetModuleEnabled(mod, false)` 让原生接管」或「自动退让给 DragonUI」。
  - **策略 A — 自动退让（Yield）**：
    - 仅用于用户明确偏爱 DragonUI 样式且触控改造差异不大的模块；检测到 DragonUI 启用时原生层只保留通用触控底座（滑屏、HUD 退让、Tooltip 防裁切），不重绘主窗。
  - **策略 C — 直接共存（Coexist）**：
    - DragonUI 未改造该面板，原生手游版直接生效；自建面板使用 `Anilla*` 独立命名空间，避免被 `darkmode.lua` 误扫描改色。

---

## 五、全量面板规范规划索引与冲突总表

| 编号 | 规范文档 | 覆盖原生 Frame | 优先级 | 手机版 DragonUI 冲突等级 | 冲突模块（手机精简版保留项） | 拟定共存策略 |
| :---: | :--- | :--- | :---: | :---: | :--- | :---: |
| `00` | [00-SPEC-RULES.md](./00-SPEC-RULES.md) | 总则与基线 | — | — | 全局 `darkmode.lua` | 统一探测 |
| `01` | [01-COMMON-CONTROLS.md](./01-COMMON-CONTROLS.md) | `ScrollFrame` / `DropDownList1~2` / `StaticPopup1~4` / `StackSplitFrame` / `GameTooltip` / HUD 退让 | **P0** | 无~中 | `tooltip.lua`、`equipmentcompare.lua`、`itemownership.lua`、`darkmode.lua` | **策略 C + A/C（Tooltip）** |
| `02` | [02-BAGS-AND-BANK.md](./02-BAGS-AND-BANK.md) | `ContainerFrame1~13` / `BankFrame` / `GuildBankFrame` | **P0** | **极高** | `bagster`（含 `bagster_guild.lua`）、`bagsort.lua`、`bags_usability.lua`、`bags_newitems.lua`、`altmoney.lua`、`itemquality.lua`、`itemlevel.lua` | **策略 B**（原生优先，可切换退让） |
| `03` | `03-CHARACTER-AND-INSPECT.md` | `CharacterFrame`（装备/属性/宠物/声望/技能/货币）/ `InspectFrame` / `DressUpFrame` | **P0** | **极高** | `characterpanel`、`inspectframe.lua`、`dressupframe.lua`、`itemquality.lua`、`itemlevel.lua` | **策略 B** |
| `04` | `04-MERCHANT.md` | `MerchantFrame` | **P0** | **高** | `merchant` 模块 | **策略 B** |
| `05` | `05-LOOT-AND-ROLL.md` | `LootFrame` / `GroupLootFrame1~4` | **P0** | **高** | `loot_skin.lua`、`lootroll.lua` | **策略 B** |
| `06` | `06-QUEST-AND-GOSSIP.md` | `GossipFrame` / `QuestFrame` / `QuestLogFrame` / `WatchFrame` | **P0** | **高** | `worldmap`（任务侧栏）、`questdialog.lua`、`objectivetracker.lua` | **策略 A（任务日志：有巨龙统一弹巨龙任务面板，无巨龙弹原生）+ 策略 B（NPC对话/接交）** |
| `07` | [07-TALENTS-AND-GLYPHS.md](./07-TALENTS-AND-GLYPHS.md) | `PlayerTalentFrame` / `GlyphFrame` | **P1** | **极高** | `talents` 模块（精简版保留不裁） | **策略 A（有巨龙显巨龙，无巨龙用原生）** |
| `08` | [08-SPELLBOOK-AND-COLLECTIONS.md](./08-SPELLBOOK-AND-COLLECTIONS.md) | `SpellBookFrame` / `PetPaperDollFrameCompanionFrame` | **P1** | **极高** | `spellbook`（`book_secure_mobile.lua`）、`collections`（精简版保留不裁） | **策略 A（有巨龙显巨龙，无巨龙用原生）** |
| `09` | [09-PROFESSIONS-AND-TRAINER.md](./09-PROFESSIONS-AND-TRAINER.md) | `TradeSkillFrame` / `ClassTrainerFrame` | **P1** | 高（专业） / 极低（训练师） | `professions` 模块（精简版保留不裁） | **策略 A（专业有巨龙显巨龙）/ 策略 C（训练师）** |
| `10` | [10-AUCTION-AND-MAIL.md](./10-AUCTION-AND-MAIL.md) | `AuctionFrame` / `MailFrame` | **P1** | 极低（拍卖） / 高（邮箱） | `mail.lua`（精简版保留不裁） | **策略 C（拍卖）/ 策略 A（邮箱有巨龙显巨龙）** |
| `11` | [11-CHAT-ENHANCEMENT.md](./11-CHAT-ENHANCEMENT.md) | `ChatFrame1~10` / `GeneralDockManager` / `ChatFrameEditBox`（重构为 HUD 纯文字滚动 + 独立 `AnillaChatFrame`） | **独立重构** | **无**（精简版已裁 `chatmods`） | 仅未裁剪版含 `chatmods.lua` | **策略 C（双环境统一重构启用）** |
| `12` | [12-LFG-AND-PVP.md](./12-LFG-AND-PVP.md) | `LFDParentFrame` / `LFRParentFrame` / `LFGDungeonReadyDialog` / `PVPParentFrame` / `WorldStateScoreFrame` | **P2** | **无~极低** | 仅 `darkmode.lua` | **策略 C（双环境常驻）** |
| `13` | [13-SOCIAL-GUILD-RAID.md](./13-SOCIAL-GUILD-RAID.md) | `FriendsFrame`（好友/忽略/查询）/ `GuildFrame` / `RaidFrame` / `RaidInfoFrame` | **P2** | **无~极低** | `autoaccept.lua`（事件正交无冲突）、`darkmode.lua` | **策略 C（双环境常驻）** |
| `14` | [14-TRADE-AND-SOCKETING.md](./14-TRADE-AND-SOCKETING.md) | `TradeFrame` / `ItemSocketingFrame` | **P2** | **极低** | 仅 `itemlevel.lua`（轻量安全钩子）、`darkmode.lua` | **策略 C（双环境常驻）** |
| `15` | [15-TAXI-AND-WORLDMAP.md](./15-TAXI-AND-WORLDMAP.md) | `TaxiFrame` / `WorldMapFrame` | **P3** | **极高** | `worldmap`（`ec4715c` 已恢复保留）、`taxiframe.lua`（精简版保留 4x 高清图） | **策略 A（大地图与飞行：有巨龙显巨龙，无巨龙用原生增强）** |
| `16` | [16-ACHIEVEMENT-MACRO-OPTIONS.md](./16-ACHIEVEMENT-MACRO-OPTIONS.md) | `AchievementFrame` / `MacroFrame` / `InterfaceOptionsFrame` / `VideoOptionsFrame` / `AudioOptionsFrame` | **P3** | **无~极低** | 仅 `objectivetracker.lua`（兼容成就跳转）、`darkmode.lua` | **策略 C（双环境常驻）** |
| `17` | [17-ADDONS-ADAPTATION.md](./17-ADDONS-ADAPTATION.md) | 第三方插件纯手游化适配（零修饰键）：小地图收纳抽屉与语义操作卡 / 插件单指布局编辑与情境气泡 / `InterfaceOptions` & `AceGUI` 设置面板 | **P3** | 无~中 | `minimap`、`DragonUI_Options`、`darkmode.lua`（`addonmanager` & `editor_mode` 已裁） | **策略 C（白名单隔离 + 温和增强）** |
| `18` | [18-ADDON-CLEANBOT-BAR.md](./18-ADDON-CLEANBOT-BAR.md) | CleanBot 机器人指挥动作条纯手游化重构（`CleanBotActionBarFrame` → 4 核按住划选战术条 + 折叠状态球 + 战备快捷卡 + 3 步卡片招募器） | **专精适配** | **无** | 无（小地图按钮由 `18_addons_drawer` 统一收纳） | **策略 C（独立 `AnillaCleanBot*` 命名直接共存）** |
