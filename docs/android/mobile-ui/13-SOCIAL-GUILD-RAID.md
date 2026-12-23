# 13 · 社交、公会与团队管理手游化规范（P2）

> **设计基线**：纯原生 3.3.5a（零插件）、纯手机横屏触控体验、**纯正暴雪 3.3.5a 原版视觉风格与配色**（石铁浮雕边框 + 左上社交圆徽章 + 职业配色大列表行 + 暗绯红明黄字操作按钮 + 经典梯形页签）。

---

## 一、改造目标与原生 Frame 清单

### 1. 涉及的原生 Frame
- **好友 / 屏蔽 / Who 查询**：`FriendsFrame`（`FriendsListFrame`、`IgnoreListFrame`、`WhoFrame`）
- **公会名册与公告**：`GuildFrame`（3.3.5a 中挂在 `FriendsFrame` 第 3 页签，含在线成员列表、今日信息 MOTD、公会说明与升降职）
- **团队管理与副本进度**：`RaidFrame`、`RaidInfoFrame`（8 队 40 人分组、团队转化、就位确认、分配方式、个人副本锁定进度 ID 与重置时间）

### 2. 原生在手机上的核心痛点
1. **好友/公会行高仅 16px，极难精确点中某个人**：想在 50 个在线公会成员里点中某个治疗密语或组队，几乎每次都点错相邻两行。
2. **所有社交动作藏在右键菜单里**：原生密语、组队邀请、观察、删除好友、公会升职/踢人全靠右键下拉菜单，手机端效率极低。
3. **团队 8 队调组靠鼠标拖拽，副本进度藏在深层小按钮里**：手机团长想做「就位确认」「切换队长分配/自由拾取」「把小队转为团队」或查看本周 ICC/TOC 副本 CD 极不顺手。

---

## 二、详细布局与尺寸规范

![13 社交公会与团队管理原生魔兽风格设计图](./mockups/13-social-guild-raid.jpg)

### 统一社交宽窗（`AnillaSocialFrame`，`1180 × 676`）

```text
+---------------------------------------------------------------------------------------------------+
| (社) 社交与公会 · 公会在线 (24 / 118)          [ 🔍 搜索角色/区域... ]  [☑ 仅看在线]        [ × ] | 54px
+--------------------------------------------------------+------------------------------------------+
| 左侧：成员大列表 (宽 720px，单指惯性滑屏，行高 54px)     | 右侧：选中成员详情 & 一键操作面板 (426px) |
| +----------------------------------------------------+ | ╔══════════════════════════════════════╗ |
| | 🟢 圣光之锤       80 圣骑士   冰冠冰川    [官员]   | | ║  圣光之锤 · 80级 圣骑士               ║ |
| |    备注：防骑 / 晚上8点开荒                        | | ║  位置：冰冠冰川 · 冰冠堡垒           ║ |
| +----------------------------------------------------+ | ║  会阶：官员 · 备注：防骑/8点开荒     ║ |
| +----------------------------------------------------+ | ╚══════════════════════════════════════╝ |
| | 🟢 暗影低语       80 牧师     达拉然      [团员]   | |                                          |
| |    备注：戒律牧                                    | |  ── 一键常用操作 (大热区 185×44) ──      |
| +----------------------------------------------------+ |  [  密 语 聊 天  ]    [  邀 请 组 队  ]  |
| +----------------------------------------------------+ |  [  添 加 好 友  ]    [  修 改 备 注  ]  |
| | ⚪ 冰风行者       80 法师     离线 3天    [团员]   | |                                          |
| +----------------------------------------------------+ |  ── 公会/管理区 (按权限动态显示) ──      |
|                                                        |  今日公告(MOTD)：今晚8点25H冰冠集合！    |
|                                                        |  [ 邀请入会 ]  [ 升职 ]  [ 降职 ] [ 移出 ]|
+--------------------------------------------------------+------------------------------------------+
| 底部 4 个经典梯形页签: [ 好 友 (8) ]   [ 查 询 Who ]   [ 公 会 (24) ]   [ 团 队 / 副本CD ]         |
+---------------------------------------------------------------------------------------------------+
```

- **页签 1 · 好友 & 屏蔽**：
  - 顶部快捷切换 `好友列表` / `屏蔽列表` + 大按钮 **`添加好友`**（`StaticPopup_Show("ADD_FRIEND")`）与 **`添加屏蔽`**；
  - 在线好友排顶部、职业颜色高亮、清晰显示等级/职业/当前地区与备注；右侧一键 **`密语`**（自动聚焦聊天框输入 `/w 名字 `）、**`组队邀请`**（`InviteUnit`）、**`编辑备注`**（`SetFriendNotes`）、**`删除好友`**（二次确认）。
- **页签 2 · 查询（Who）**：
  - 顶部大搜索框 + 快捷筛选预设胶囊（`当前地图` / `80级` / `坦克/治疗职业`）+ **`搜 索`**（`SendWho`）；
  - 结果每行高 `50`，选中后右侧一键密语、组队、加好友。
- **页签 3 · 公会（Guild）**：
  - 默认开启 **`仅看在线`**（一键切换看离线成员），支持按名字/职业/区域实时本地过滤；
  - 左侧行高 `54` 展示职业色姓名、等级、地区、会阶、公共备注；右侧展示公会今日公告（`GetGuildRosterMOTD()`）与官员备注，以及按 `CanGuildPromote()` / `CanGuildDemote()` / `CanGuildInvite()` / `CanGuildRemove()` 权限动态显隐的管理按钮（移出公会强制二次确认）。
- **页签 4 · 团队与副本进度（Raid & RaidInfo）**：
  - 上半区：清晰展示当前团队 **8 支小队分组卡片**（点击成员可选中设为助理/主坦克/主助理或换组，无需拖拽！）；
  - 右侧团队指挥快捷栏：**`转为团队`**（`ConvertToRaid`）、**`就位确认`**（`DoReadyCheck`，一键全团确认！）、**`分配方式切换`**（队伍分配 / 自由拾取 / 队长分配）、**`离开队伍/团队`**（二次确认）；
  - 内嵌 **`我的副本进度 (CD)`** 列表（`GetNumSavedInstances()` / `GetSavedInstanceInfo(i)`），大字显示每个团队/英雄本名称、难度、进度 ID 与剩余重置时间，支持勾选延长锁定（`SetSavedInstanceExtend`）！

---

## 三、触控交互与状态机规范

| 场景 | 交互 | 行为 |
| :--- | :--- | :--- |
| 点击「密语聊天」 | 单击 | 自动收起社交面板并调用 `ChatFrame_SendTell(name)` + `ANILLA_FOCUS_CHAT()`，一步唤起软键盘直接打字 |
| 团队调换小队（团长/助理） | 点选成员 A → 点「调至第 N 队」或点选成员 B「互换位置」 | 调用 `SetRaidSubgroup(idx, grp)` / `SwapRaidSubgroup(i1, i2)`，**彻底免拖拽** |
| 删除好友 / 踢出公会 / 离队 | 单击 | 全部强制走 `StaticPopup` 二次确认防误触 |
| 战斗中开关 | `combatClose = true` | 进战自动收起避免遮挡视野，脱战随时秒开 |

---

## 四、3.3.5a 原生 API 与 Rust/Lua 接缝

- **好友/屏蔽/Who API**：`ShowFriends()`、`GetNumFriends()`、`GetFriendInfo(i)`、`AddFriend(name)`、`RemoveFriend(i)`、`SetFriendNotes(i, note)`、`GetNumIgnores()`、`GetIgnoreName(i)`、`AddIgnore(name)`、`DelIgnore(i)`、`SendWho(filter)`、`GetNumWhoResults()`、`GetWhoInfo(i)`、`InviteUnit(name)`、`ChatFrame_SendTell(name)`
- **公会 API**：`IsInGuild()`、`GuildRoster()`、`GetNumGuildMembers(showOffline)`、`GetGuildRosterInfo(i)`、`GetGuildRosterMOTD()`、`GetGuildInfo("player")`、`GuildInvite(name)`、`GuildPromote(name)`、`GuildDemote(name)`、`GuildUninvite(name)`、`CanGuildInvite()`、`CanGuildPromote()`、`CanGuildDemote()`、`CanGuildRemove()`、`GuildLeave()`
- **团队/副本 CD API**：`GetNumRaidMembers()`、`GetNumPartyMembers()`、`GetRaidRosterInfo(i)`、`IsRaidLeader()`、`IsRaidOfficer()`、`IsPartyLeader()`、`ConvertToRaid()`、`DoReadyCheck()`、`SetRaidSubgroup(i, g)`、`SwapRaidSubgroup(i1, i2)`、`SetLootMethod(method, master)`、`LeaveParty()`、`RequestRaidInfo()`、`GetNumSavedInstances()`、`GetSavedInstanceInfo(i)`、`SetSavedInstanceExtend(i, on)`
- **事件**：`FRIENDLIST_UPDATE`、`IGNORELIST_UPDATE`、`WHO_LIST_UPDATE`、`GUILD_ROSTER_UPDATE`、`GUILD_MOTD`、`RAID_ROSTER_UPDATE`、`PARTY_MEMBERS_CHANGED`、`UPDATE_INSTANCE_INFO`
- **接管方式**：圆形菜单 `idx=6`（`ToggleFriendsFrame`）统一接通 `AnillaUI.ToggleSocial(tab)`。

---

## 五、与巨龙 UI（DragonUI 手机版）冲突关系与共存策略

### 1. 精确冲突分析（已源码核查 `DragonUI/modules/`）
- **冲突等级**：**无 ~ 极低**
- **实查结果**：
  - DragonUI **无**好友、公会、查询、团队管理界面模块；
  - 仅包含 `autoaccept.lua`（后台监听 `PARTY_INVITE_REQUEST` 自动接受好友/公会组队邀请），纯后台事件处理，与 `AnillaSocialFrame` 100% 正交零冲突；
  - `darkmode.lua` 仅对第三方 `CompactRaidFrame` 染色，不触碰 `Anilla*` 独立框体。

### 2. 共存策略：**策略 C — 无冲突直接共存**
- `AnillaSocialFrame` 在有/无巨龙 UI 环境下均直接生效，且 `FriendsFrame` 视觉隐藏（仅在打开我们界面时关闭原版），零冲突。

---

## 六、真机验收清单

- [ ] 圆形菜单点「社交」：好友/屏蔽/查询/公会/团队四页签切换顺畅；好友与公会大行职业着色清晰，单指滑屏不误触。
- [ ] 选中任意在线好友/公会成员，点「密语」自动拉起聊天输入框填入目标名，点「邀请组队」正常发组队邀请。
- [ ] 公会页「仅看在线」与搜索过滤生效，今日公告（MOTD）完整展示；有权限时可安全执行邀请与升降职。
- [ ] 团队页支持小队转团队、一键「就位确认」、免拖拽调换小队，并准确显示当前角色全部副本进度 CD 与重置倒计时。
