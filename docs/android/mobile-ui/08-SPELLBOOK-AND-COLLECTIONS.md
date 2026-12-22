# 08 · 法术书、宠物法术与坐骑/小宠物收藏手游化规范

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（石铁浮雕边框 + 左上法术书圆徽章 + 经典羊皮纸法术书页 + 暗绯红明黄字按钮 + 经典梯形页签）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **法术书主框体**：`SpellBookFrame`（包含 `综合 / 职业三系专精` 右侧小书签、底部 `法术 / 宠物` 页签、每页仅 12 格靠翻页箭头翻页）
- **坐骑与小宠物收藏**：3.3.5a 原版藏在 `CharacterFrame` 下的 `PetPaperDollFrameCompanionFrame`（宠物→同伴标签里，需要点 3 步才能找到，且每页只有 12 格 + 极小召唤按钮！）

### 2. 原生在手机上的核心痛点
1. **往动作条拖技能极其困难**：原生法术书开在左侧，要按住 `36×36` 小技能图标横跨半个屏幕拖到右下弧形动作条，手指稍一偏移就断拖，而且必须先记住每个技能在哪个专精的第几页。
2. **默认显示所有低等级法术，翻页翻到手软**：3.3.5a 原版法术书混着 1 级~12 级寒冰箭/治疗波（除非手动去戳右上角 16px 小勾「显示全部等级」），动辄 6~8 页，搜索也没有。
3. **坐骑与小宠物藏得太深**：原版里要进「角色 → 宠物 → 同伴 → 坐骑/宠物」才能找到自己的坐骑或拖一个飞行坐骑到 3×2 栏里。

---

## 二、详细布局与尺寸规范

![08 法术书与坐骑收藏原生魔兽风格设计图](./mockups/08-spellbook-collections.jpg)

总尺寸：**`1140 × 676`**（居中显示），把 **「职业法术 / 宠物技能 / 坐骑收藏 / 小宠物收藏」** 整合进统一的大书本窗口（底部 4 个经典魔兽梯形大页签），彻底告别翻 3 层菜单找坐骑！

```text
+-----------------------------------------------------------------------------------------+
| (书) 法术书与收藏   [ 🔍 搜索技能/坐骑名... ]   [☑ 只显最高等级]                   [ × ] | <- 顶栏 54px
+--------------------------------------------------------+--------------------------------+
| 左侧：分类页签 + 2列大卡片滑屏法术书 (宽 720px)          | 右侧：选中详情 & 一键放技能栏区 |
| [ 综合 ] [ 武器 ] [ 狂怒 ] [ 防护 ]                     | (宽 384px)                     |
|--------------------------------------------------------|--------------------------------|
| [ 经典做旧羊皮纸底板 · 单指上下滑屏，告别翻页箭头! ]    | +---+ 致死打击 (等级 8)        |
|                                                        | |52 | 瞬发 · 30点怒气 · 6秒CD  |
| +-------------------------+ +-------------------------+| +---+                          |
| | [52] 致死打击 (等级8)   | | [52] 旋风斩 (等级1)     || +----------------------------+ |
| |      瞬发 · 6秒冷却     | |      瞬发 · 8秒冷却     || | 黑底银边原生 GameTooltip    | |
| +-------------------------+ +-------------------------+| | 完整伤害数值/法力消耗/距离  | |
| +-------------------------+ +-------------------------+| | 触发效果与冷却时间          | |
| | [52] 斩杀 (等级9)       | | [52] 冲锋 (等级3)       || +----------------------------+ |
| |      近战 · 15怒气      | |      8-25码 · 15秒冷却  ||                                |
| +-------------------------+ +-------------------------+| 核心高频操作大按钮:             |
| +-------------------------+ +-------------------------+| [      放 入 技 能 栏      ]   |
| | [52] 盾墙 (被动灰边区分)| | [52] 战斗姿态           ||   (点完立即浮现右侧动作条，     |
| |      主动/被动清晰标识  | |      姿态技能           ||    直接点目标槽位一步落槽!)     |
| +-------------------------+ +-------------------------+|                                |
|                                                        | [   立即施放 / 召唤   ]        |
|                                                        | [  发到聊天  ] [ 设为自动施法*]|
+--------------------------------------------------------+--------------------------------+
| [ 职业法术 ]   [ 宠物技能 ]   [ 坐骑收藏 (28) ]   [ 小宠物收藏 (16) ]                     | <- 底部页签 44px
+-----------------------------------------------------------------------------------------+
```

#### 1. 职业法术 & 宠物技能视图（左侧羊皮纸 2 列大卡片 + 右侧详情/放槽）
- **顶栏（高 `54`）**：左上法术书圆徽章 + 实时搜索框（输入“治疗”“冲锋”“传送”跨全部专精秒找！）+ **`只显最高等级`** 勾选按钮（默认开启，直接过滤低级垃圾技能，需要低级 1 级暴风雪/1 级治疗波的进阶玩家点一下即可展开全部等级！）。
- **左侧专精页签 + 羊皮纸滑屏卡片区（宽 `720`）**：
  - 顶部分类页签来自 `GetNumSpellTabs()` & `GetSpellTabInfo(i)`（如 `综合 / 武器 / 狂怒 / 防护`）；
  - 每张法术卡片 **`334 × 70`**（左 `52×52` 清晰图标 + 技能名与等级 + 简明消耗/冷却/被动标识）；
  - 被动技能自动带淡淡「被动」灰徽标并置灰「放入技能栏」，防止新手把被动拖满动作条；
  - 宠物技能页直接显示每个宠物技能的 **自动施法状态角标**（亮金框 = 已开自动施法）。
- **右侧固定详情与一键放动作条区（宽 `384`）**：
  - 完整原生 `GameTooltip:SetSpell(slot, bookType)` 详情；
  - **第一大核心按钮：`放 入 技 能 栏`**（`356 × 48`）：点击立即调用 `PickupSpell(slot, bookType)` → Rust 端 `cursor_carrying` 瞬间变 `true` → `HudMode::PanelYield` 自动切回 `HudMode::InWorld` 弹出右侧 12 格弧形动作条 + 3×2 栏 + 大圆槽 67，同时法术书自动半透明收至左侧或折叠成顶部小条「请点击目标动作槽放置 [致死打击]（点此取消）」，**彻底消除跨屏拖拽断拖痛点！**
  - 第二大按钮：**`立即施放`**（继承 `SecureActionButtonTemplate` 写入 `type="spell"` + `spell=name`，脱战可直接释放炉石/Buff/开门/复活，战中安全提示零 taint！）；
  - 宠物页底部附 **`开启/关闭自动施法`** 大按钮（`ToggleSpellAutocast(slot, BOOKTYPE_PET)`）。

#### 2. 坐骑收藏 & 小宠物收藏视图（切到底部 `坐骑收藏` / `小宠物收藏` 页签）
- **左侧（宽 `660`）**：搜索框 + 分类筛选（`全部 / 飞行坐骑 / 地面坐骑`）+ 2 列可滑屏坐骑/小宠物大卡片（每行高 `62`，图标 + 名称 + 已召唤绿标）；
- **右侧（宽 `440`）**：
  - 上半区：大尺寸 3D 坐骑/小宠物模型预览（`PlayerModel:SetCreature(creatureID)`，支持单指左右旋转欣赏无敌/凤凰/机械路霸！）；
  - 下半区：醒目三颗大按钮：**`召唤 / 解散`**（`CallCompanion("MOUNT"/"CRITTER", idx)` / `DismissCompanion`）、**`放入技能栏`**（`PickupCompanion("MOUNT"/"CRITTER", idx)`，一步放到 3×2 快捷栏！）、**`随机召唤坐骑`**（根据当前区域是否允许飞行 `IsFlyableArea()` 智能随机挑一只飞行或地面坐骑！）。

---

## 三、触控交互与状态机规范

| 场景 | 交互 | 行为 |
| :--- | :--- | :--- |
| 左侧法术/坐骑卡片 | 单指上下拖动 | 60fps 惯性顺滑浏览，绝不误抓技能 |
| 左侧法术/坐骑卡片 | 短按 | 选中并在右侧看完整原生属性（或坐骑 3D 模型） |
| 右侧点「放入技能栏」 | 轻点 | 调用 `PickupSpell` / `PickupCompanion` → 法术书自动收起为顶部细提示条，战斗动作条全部亮出，**轻点任意动作槽即完成绑定**，绑定完毕自动恢复法术书方便连续配招！ |
| 卡片原地长按 `≥ 0.40s` | 长按拖放 | 同样兼容直接抓起拖到动作条 |
| 战斗锁定态 | 只读安全 | `SecureActionButtonTemplate` 脱战更新；战斗中禁止 `PickupSpell` 改写受保护动作属性或提示「请脱战后调整技能栏」，杜绝 taint |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **法术书 API**：`GetNumSpellTabs()`、`GetSpellTabInfo(i)`（`name, texture, offset, numSpells`）、`GetSpellName(slot, bookType)`（3.3.5a 返回 `spellName, spellRank`）、`GetSpellTexture(slot, bookType)`、`IsPassiveSpell(slot, bookType)`、`GetSpellCooldown(slot, bookType)`、`GetSpellAutocast(slot, bookType)`、`ToggleSpellAutocast(slot, bookType)`、`PickupSpell(slot, bookType)`、`HasPetSpells()`、`BOOKTYPE_SPELL` / `BOOKTYPE_PET`
- **坐骑与小宠物 API**：`GetNumCompanions("MOUNT"|"CRITTER")`、`GetCompanionInfo(type, i)`（`creatureID, creatureName, spellID, icon, active`）、`CallCompanion(type, i)`、`DismissCompanion(type)`、`PickupCompanion(type, i)`、`IsFlyableArea()`
- **事件**：`SPELLS_CHANGED`、`LEARNED_SPELL_IN_TAB`、`PET_BAR_UPDATE`、`COMPANION_UPDATE`、`COMPANION_LEARNED`
- **接管方式**：拦截 `ToggleSpellBook` 与圆形菜单第 1 项 `RadialSpell`；支持在 `AnillaBagFrame` / 圆形菜单里直达法术书或坐骑收藏。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已实查 `DragonUI/modules/spellbook/` 与 `collections/` 源码）
- **冲突等级**：**极高（完全接管替换）**
- **冲突模块清单（DRWOW 手机精简版当前均保留）**：
  1. **`"spellbook"`**（`DragonUI/modules/spellbook/` 共 13 个脚本，且我们在 [build-dragonui-mobile.ps1](file:///d:/anilla-wotlk/scripts/android/dragonui-mobile/build-dragonui-mobile.ps1#L283-L302) 中还专门维护了 [book_secure_mobile.lua](file:///d:/anilla-wotlk/scripts/android/dragonui-mobile/book_secure_mobile.lua) 补丁！它自建 `DragonUI_SpellbookFrame` 并通过 `Book.ReclaimBlizzardBook` 劫持原版 `SpellBookFrame`）。
  2. **`"collections"`**（`DragonUI/modules/collections/`，独立坐骑/宠物收藏窗）。
  3. **特别依赖警示（已源码核实！）**：DragonUI 的升级提示横幅模块 `levelupenhance` 会读取 **`DragonUI\modules\spellbook\trainerdata.lua`**（`addon.SpellbookTrainerData`）！因此未来裁剪 `spellbook` 模块时，**必须保留 `spellbook\trainerdata.lua` 单文件**（或只在 `modules.xml` 中保留 `trainerdata.lua` 而删掉其余 12 个 `book_*.lua`），绝不可连根删除整个 `spellbook\` 目录，否则升级横幅会报错！

### 2. 共存策略：**策略 A — 自动退让 + 统一拖放与防误施法补丁**
- **已锁定规则**：检测到启用了 DragonUI（`UI.IsDuiActive("spellbook", "DragonUI_SpellbookFrame")` 或 `UI.IsDuiActive("collections")`）时，**保留并显示 DragonUI 的法术书（`book_secure_mobile.lua`）与坐骑/宠物收藏界面**，原生 `AnillaSpellBookFrame` 自动完全退让，且 **不在 `build-dragonui-mobile.ps1` / `mobile_shim.lua` 中裁剪 `spellbook` 与 `collections`**（`trainerdata.lua` 也天然完好无损）。
- **无论有无巨龙 UI 均生效的移动端统一修正**：
  1. **禁止法术书内点按施法**：`book_secure_mobile.lua`、`08_spellbook_collections.lua`（运行时热补丁，兼容任意版本 DragonUI 与原生 `SpellBookFrame`）全面解除法术书技能格的点击施法行为，避免浏览或拖放时误触释放法术；
  2. **拖出自动隐藏、放好自动恢复**：无论使用原生手游法术书还是巨龙 UI 法术书，拖出任意技能/坐骑/小宠物瞬间自动隐藏面板并弹出顶部轻量引导条让出全部动作条与快捷栏，放到目标槽位（或取消）后自动恢复显示法术书面板；
  3. **触控引擎直通拖拽**：`benilla-ui` `touch_probe` 对法术书拖拽按钮（`DragonUI_SpellbookFrame` 槽位与卡片、原生 `SpellBookFrame` 槽位以及 `AnillaSpellDrag*` 图标热区）直通左键拖拽，禁止被滚轮翻页或滑屏劫持。
- **无巨龙 UI（纯原生 3.3.5a）时**：自动启用我们的原生手游法术书与坐骑/小宠物 3D 收藏界面（含实时搜索、默认最高等级、直接拖出图标与「放入技能栏」双入口）。
- `DragonUI_SpellbookFrame` 与 `DragonUICollectionsFrame` 纳入 `ANILLA_HAS_MODAL_PANEL` 白名单，共享战斗 HUD 自动退让底座。

---

## 六、真机验收清单

- [ ] 纯原生零插件下打开法术书：默认只显示最高等级技能，单指上下顺滑浏览全专精，无需翻页；搜索汉字即时跨系定位。
- [ ] 点选任意主动技能点击「放入技能栏」：法术书自动收缩让位，右侧动作条自动浮现，轻点目标槽位一步绑定完毕并自动恢复法术书，**零断拖、零 taint**。
- [ ] 被动技能清晰标注「被动」且不可错误放入动作条；宠物技能可清晰开关自动施法。
- [ ] 切换「坐骑收藏 / 小宠物收藏」页签：可单指旋转 3D 坐骑模型，点击「召唤」「放入技能栏」「随机召唤坐骑（按飞行区智能选坐骑）」全部正常。
- [ ] 加载更新后的 DragonUI 手机精简版测试法术书、坐骑收藏与人物升级横幅：零双窗冲突、零 `SpellbookTrainerData` 缺失报错。
