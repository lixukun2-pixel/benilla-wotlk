# 03 · 人物、观察目标与试衣间手游化规范

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（石铁浮雕边框 + 左上圆形角色头像徽章 + 暗绯红明黄字按钮 + 经典金属梯形页签 + 凹陷原版装备槽）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **人物主面板**：`CharacterFrame`
  - 装备与属性页：`PaperDollFrame`（19 格装备槽、`CharacterModelFrame`、属性下拉框 `PlayerStatFrameLeftDropDown` / `RightDropDown`、称号下拉 `PlayerTitleDropDown`、装备管理 `GearManagerDialog`）
  - 宠物属性页：`PetPaperDollFrame`（猎人/术士/死骑/法师宠物，含宠物模型、属性、快乐度、抗性）
  - 声望页：`ReputationFrame`（可折叠阵营分组 + 经验条 + 战争/追踪复选框）
  - 技能/专业熟炼度页：`SkillFrame`（武器熟练度/专业/护甲/语言进度条）
  - 货币/徽章页：`TokenFrame`（寒冰/凯旋纹章、荣誉/竞技场点数、石守卫碎片等）
- **观察他人面板**：`InspectFrame`（`Blizzard_InspectUI` 按需加载：装备 `InspectPaperDollFrame`、PvP 荣誉/竞技场 `InspectPVPFrame`、天赋 `InspectTalentFrame`）
- **试衣间**：`DressUpFrame`（`DressUpModel`，装备/幻化预览）

### 2. 原生在手机上的核心痛点
1. **严重竖长浪费横屏**：原生 `CharacterFrame` 为 `384 × 512` 窄竖窗，在 `16:9`~`20:9` 手机横屏下左右空出 70% 屏幕，而 19 格装备槽（`37×37`）、3D 模型与底部 2 个细长属性下拉框全挤成一团。
2. **装备更换极不顺手**：原生看装备属性需悬停，快速换装需按住 `Alt` 呼出 `EquipmentFlyout`（手机根本没 `Alt` 键！），查耐久度与宝石/附魔全靠瞎猜。
3. **底部 5 个子页签挤窄**：`角色 / 宠物 / 声望 / 技能 / 货币` 挤在 `384px` 底边，声望/技能/货币行高仅 `18~20px`，没有单指滑屏。
4. **3D 模型旋转困难**：只能点模型底部 `24px` 小左右箭头，不能直接手指左右划动旋转角色。

---

## 二、详细布局与尺寸规范

### A. 人物主面板（`AnillaCharacterFrame`，横屏三栏宽窗）

![03 人物面板原生魔兽风格设计图](./mockups/03-character-panel.jpg)

总尺寸：**`1140 × 680`**（居中显示，四周留安全区），底部挂载 5 个经典魔兽金属梯形大页签（宽 `136 × 42`）：`角色` / `宠物`（有宠物时显示）/ `声望` / `技能` / `货币`。

```text
+-----------------------------------------------------------------------------------------+
| (头像)  李一 · 80级 暗夜精灵 战士  |  平均装等 242  |  耐久 94%                     [ × ] | <- 顶栏 54px
+-------------------------------------------+-----------------------+---------------------+
| 左侧：装备与 3D 模型区 (宽 540px)           | 中栏：属性/称号/套装    | 右栏：槽位详情/换装  |
|                                           | (宽 276px，可滑屏)     | (宽 304px)          |
| [头]         +-----------------+     [手] | [属性][称号][套装]    | +---+ 选中装备名称   |
| [颈]         |                 |     [腰] | --------------------- | |52 | 装等/耐久/绑定 |
| [肩]         |   角色 3D 模型   |     [腿] |  ── 基础属性 ──        | +---+               |
| [背]         | (单指左右划旋转) |     [脚] |  力量          1842   |  完整原生 Tooltip   |
| [胸]         | (双指捏合缩放)   |    [戒1] |  敏捷           216   |  属性/附魔/宝石/套装 |
| [衬]         |                 |    [戒2] |  耐力          2410   |  (可单指上下滑动)   |
| [战]         | [重置视角][披/头]|    [饰1] |  护甲         14820   |                     |
| [腕]         +-----------------+    [饰2] |  ── 近战 / 物理 ──     | ── 背包同部位替换 ── |
|                                           |  攻击强度       5120  | [52][52][52][52]    |
|            [主手]  [副手]  [远程]          |  命中等级    264(8%)  | (轻点对比/双击换穿) |
|                                           |  爆击几率     41.2%   | [ 卸下 ]  [ 试穿 ]  |
|                                           |  精准/破甲/急速 ...    | [发到聊天][放技能栏] |
+-------------------------------------------+-----------------------+---------------------+
|  [  角色  ]   [  宠物  ]   [  声望  ]   [  技能  ]   [  货币  ]                           | <- 底部页签 44px
+-----------------------------------------------------------------------------------------+
```

#### 区域精确尺寸（`UIParent` 单位）
1. **顶栏（高 `54`）**：
   - 左上经典圆形玩家头像徽章（`SetPortraitTexture`）；
   - 标题栏（魔兽明黄 `#FFD100`）：角色名 + 等级 + 种族 + 职业 + 徽章化展示「平均装等」与「全身平均耐久%」（低于 30% 变红预警）；
   - 右上经典红底银叉关闭键 `×`（`46 × 46`）。
2. **左侧：装备与 3D 展示区（宽 `540`，深石板底板）**：
   - 左竖列 8 格（头/颈/肩/背/胸/衬衣/战袍/护腕）、右竖列 8 格（手/腰/腿/脚/戒1/戒2/饰1/饰2）、底部居中 3 格（主手/副手/远程/圣物）；
   - **每格统一 `52 × 52`，槽间距 `6`**（原版 `37×37` 放大 1.4 倍，8 格竖排总高 `8×52 + 7×6 = 458`，加上底部武器行 `52 + 12 = 522`，完美落入 `572` 内容高度内毫不拥挤！）；
   - 每格附带：原版凹陷石槽 + 品质边框 + 左上角装等 + 右下角低耐久百分比预警（≤ 40% 黄字，≤ 15% 红字）+ 选中亮黄外框；
   - **中央 3D 模型区（`388 × 440`）**：直接托管原生 `CharacterModelFrame`，**单指在模型上左右拖动直接旋转角色**，底部放置两个紧凑经典暗红小按钮：`重置视角`、`显示头/披风`（直连原生 `ShowHelm` / `ShowCloak` 快捷勾选，省去翻系统设置！）。
3. **中栏：全量可滑屏属性 / 称号 / 装备方案区（宽 `276`）**：
   - 顶部 3 个经典金属子页签：`属性` / `称号` / `套装`（高 `38`）；
   - **`属性`页**：彻底淘汰原版必须点两个小下拉框来回切才能看全的设计！改为**单指上下滑动的一体化属性列表**，按职业自动置顶核心分组（如战士置顶 `基础 / 近战 / 防御`，法师置顶 `基础 / 法术 / 基础抗性`），每行高 `30`，右对齐高亮数值，**轻点任一属性行**在右栏或浮窗显示原生精准说明（如命中率、免伤%换算）；
   - **`称号`页**：单指滑屏大列表（行高 `40`），列出全部已解锁称号 + 顶部「无称号」，轻点即调用 `SetCurrentTitle(id)` 实时生效并高亮当前称号；
   - **`套装`页（3.3.5a 原生装备管理器）**：列出 `GetEquipmentSetInfo(1..N)` 保存的套装卡片（行高 `52`，大图标 + 套装名 + 缺件提示），每行自带 `一键换装`（`UseEquipmentSet`）与 `更新/删除`，底部大按钮 `新建当前方案`（调用原生 `SaveEquipmentSet`）。
4. **右栏：选中槽位详情与免 Alt 一键换装区（宽 `304`）**：
   - **未选中槽位时**：展示全身抗性（奥/火/自然/冰/暗）与快速提示；
   - **轻点左侧任意装备槽后**：
     - 上半区：原生黑底细银边 `GameTooltip` 完整属性（含附魔、插槽宝石、套装件数、耐久）；
     - **中下区「同部位背包备选装」**：自动扫描背包 `0..4` 中所有匹配该槽位 `invType` 的装备（完美替代原版手机无法按住的 `Alt` 键 `EquipmentFlyout`！），横排 `52 × 52` 大槽位展示（带品质框与装等）；**轻点备选装**即在上方与当前装备对比绿 `+`/红 `-` 差值，**再点「替换穿戴」或双击备选装**直接调用 `EquipItemByName` / `PickupContainerItem + PickupInventoryItem` 一键换穿！
     - 底部经典暗红按钮：`卸下装备`、`试穿`、`发到聊天`、`放技能栏`（主动饰品/工程手套/武器可一键放到快捷栏！）。

### B. 人物面板其余 4 个底部页签（复用同一 `1140 × 680` 外框）
1. **宠物页（`PetPaperDollFrame`）**：左 3D 宠物模型 + 快乐度大徽标 + 名称/等级/经验条，右全量属性与抗性单指滑屏列表。
2. **声望页（`ReputationFrame`）**：
   - 左侧可滑屏阵营列表（行高 `44`）：阵营名 + 经典颜色声望进度条（仇恨→崇拜，条内大字显示 `崇敬 14,200 / 21,000`），分类标题支持大热区折叠/展开；
   - 右侧选中阵营详情卡：阵营简介 + 三个大号复选/操作按钮：**`在经验条上追踪`**（`SetWatchedFactionIndex`）、**`交战状态`**（`FactionToggleAtWar`）、**`移至未激活`**（`SetFactionInactive`）。
3. **技能页（`SkillFrame`）**：左可滑屏熟练度大进度条列表（武器/专业/护甲/语言，行高 `42`），右选中技能说明 + 遗忘专业按钮（二次确认）。
4. **货币页（`TokenFrame`）**：左大图标货币列表（行高 `46`，清晰数量与分类折叠），右详情卡 + 大按钮 **`显示在背包底栏`**（直连 `SetCurrencyBackpack`，上限 3 个实时反馈）与 **`设为未激活`**。

### C. 观察目标面板（`AnillaInspectFrame`）与试衣间（`AnillaDressUpFrame`）
- **观察他人（`InspectFrame`）**：直接复用人物三栏骨架（`1040 × 660`），顶部 3 个原版页签 `装备` / `PvP荣誉与竞技场` / `天赋`（按需加载 `InspectTalentFrame`），左侧 19 格大装备槽 + 3D 模型 + 自动计算对方平均装等，右侧显示选中装备的完整属性并与**玩家自己同部位装备自动对比**！
- **试衣间（`DressUpFrame`）**：居中宽窗 `680 × 620`，大尺寸 3D 预览区支持**单指拖动旋转 + 双指缩放**，底部经典暗红大按钮 `重置外观`、`脱光试穿`（可选预览）、`关闭`。

---

## 三、触控交互与状态机规范

| 区域 | 手势 | 行为 |
| :--- | :--- | :--- |
| 19 格装备槽 | 短按 | 选中该槽（明黄高亮）→ 右栏展示完整属性 + 背包中所有同部位可替换装备 |
| 右栏背包备选装备 | 短按 / 双击 | 短按显示与当前已穿装备的属性差值对比；双击或点「替换穿戴」立即换装 |
| 3D 角色模型区 | 单指左右拖动 / 双指捏合 | 实时调用 `Model:SetFacing` 旋转角色 / `Model:SetCamera` 推拉镜头 |
| 中栏属性/声望/技能/货币 | 单指上下拖动 | 60fps 惯性滚动，不误触发点击 |
| 主动饰品/手套槽 | 点「放技能栏」 | `PickupInventoryItem(slot)` 抓起 → 战斗动作条自动浮现支持一指落槽 |
| 战斗锁定态（`InCombatLockdown()`） | 换装保护 | 3.3.5a 中战斗中仅允许更换主手/副手/远程武器，其余防具/饰品槽点击「替换穿戴/卸下」时置灰并清晰提示「战斗中仅可更换武器」，绝不触发报错 |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **装备与属性**：`GetInventorySlotInfo`、`GetInventoryItemTexture`、`GetInventoryItemLink`、`GetInventoryItemQuality`、`GetInventoryItemDurability`、`PickupInventoryItem`、`EquipCursorItem`、`UnitStat`、`UnitAttackPower`、`UnitRangedAttackPower`、`GetSpellBonusDamage`、`GetSpellBonusHealing`、`GetCritChance`、`GetSpellCritChance`、`GetCombatRating`、`GetCombatRatingBonus`、`UnitArmor`、`UnitResistance`、`GetDodgeChance`、`GetParryChance`、`GetBlockChance`、`ShowHelm`、`ShowCloak`
- **称号与装备管理**：`GetNumTitles`、`IsTitleKnown`、`GetTitleName`、`GetCurrentTitle`、`SetCurrentTitle`、`GetNumEquipmentSets`、`GetEquipmentSetInfo`、`UseEquipmentSet`、`SaveEquipmentSet`、`DeleteEquipmentSet`
- **声望 / 技能 / 货币 / 观察 / 试衣间**：`GetNumFactions`、`GetFactionInfo`、`ExpandFactionHeader`、`CollapseFactionHeader`、`SetWatchedFactionIndex`、`FactionToggleAtWar`、`GetNumSkillLines`、`GetSkillLineInfo`、`GetCurrencyListSize`、`GetCurrencyListInfo`、`SetCurrencyBackpack`、`InspectUnit`、`NotifyInspect`、`DressUpItemLink`
- **接管方式**：拦截 `ToggleCharacter`、`InspectUnit`、`DressUpItemLink` 与圆形菜单第 0 项 `RadialChar`；监听 `UNIT_INVENTORY_CHANGED`、`PLAYER_EQUIPMENT_CHANGED`、`UPDATE_FACTION`、`SKILL_LINES_CHANGED`、`CURRENCY_DISPLAY_UPDATE`、`INSPECT_READY`，仅在面板可见时按单帧脏标记合并刷新。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已核查 `NeticSoul/DragonUI` 源码）
- **冲突等级**：**极高（深度重绘与锚点全改写）**
- **冲突模块清单（DRWOW 手机精简版当前均保留）**：
  1. **`characterpanel`**（`DragonUI/modules/characterpanel/`，20+ 个子脚本：`chrome.lua`、`tabs.lua`、`slots.lua`、`model.lua`、`sidebar.lua`、`titlespane.lua`、`equipmentpane.lua`、`gearscore.lua` 等）：直接改写原生 `CharacterFrame` 的尺寸、底板、19 个装备槽、3D 模型与右侧属性侧边栏。
  2. **`inspectframe.lua`**（模块名 `"inspectframe"`，依赖 `addon.CharacterPanel`）：改写 `InspectFrame` 边框与装备槽排布。
  3. **`dressupframe.lua`**（模块名 `"dressupframe"`，依赖 `addon.CharacterPanel`）：改写 `DressUpFrame` 尺寸与背景。
  4. **`itemquality.lua` / `itemlevel.lua`**：在原生角色/观察槽位上挂品质框与装等文本。

### 2. 共存策略：**策略 B — 原生手游人物面板优先 + 手机精简版同步裁剪**
- 原生三栏人物面板（`1140×680` + 52px 大装备槽 + 免 `Alt` 备选换装条 + 一体化滑屏声望/技能/货币）在手机横屏下的触控可用性远超桌面窄竖窗风格。
- **精简版同步裁剪**：原生人物面板落地验收后，将 `characterpanel`、`inspectframe`、`dressupframe` 并入 `scripts/android/dragonui-mobile/build-dragonui-mobile.ps1` 与 `mobile_shim.lua` 的 `STRIPPED_MODULES`。
- **运行时兜底**：初始化探测 `ANILLA_IS_DUI_MODULE_ACTIVE("characterpanel")` / `"inspectframe"` / `"dressupframe"`；若用户自行装了未裁剪版 DragonUI 且未开启「优先原生人物面板」，自动退让并将 `CharacterFrame` / `InspectFrame` 加入 `modal_panel_open` 白名单以享战斗 HUD 退让与滑屏。

---

## 六、真机验收清单

- [ ] 纯原生零插件下打开人物面板：居中 `1140×680` 原版魔兽石铁暗红风格，19 格装备槽清晰无重叠，单指在 3D 模型上可流畅 360° 旋转角色。
- [ ] 轻点任一装备槽，右栏立即展示完整原生属性与背包内所有同部位备选装；点击备选装弹出属性差值对比，点击「替换穿戴」正常换装；主动饰品可一键「放技能栏」。
- [ ] 中栏 `属性 / 称号 / 套装` 切换流畅：属性单指顺滑滚动无需反复点小下拉框；称号点击即时生效；3.3.5a 装备方案可一键换装/新建/保存。
- [ ] 底部 5 页签（角色/宠物/声望/技能/货币）均可正常单指滑屏与交互（含声望追踪、货币勾选显示在背包底栏）。
- [ ] 观察其他玩家能清晰查看对方 19 件装备、平均装等、PvP 与天赋，并自动与自身同部位对比；试衣间支持单指旋转与脱光预览。
- [ ] 战斗中尝试换武器正常成功，尝试换防具/饰品清晰提示且零 Lua/taint 报错；加载 DragonUI 手机精简版无双窗错位与报错。
