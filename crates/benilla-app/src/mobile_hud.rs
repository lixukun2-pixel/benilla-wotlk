//! 移动端触控 HUD 引擎接缝（只读快照 + Lua/交互命令队列）。
//!
//! - 桌面端不插入 [`MobileHudSnapshot`] / [`MobileUiQueue`] 资源时本模块全程零开销、零行为变更。
//! - 复用 [`crate::bindings::latch_and_dispatch`] 独占系统末尾执行，不新增任何 `Update` 系统，
//!   完整保持 `game_loop` 槽位审计与 3.3.5a 原版管线纯净。

use std::time::Instant;

use bevy::prelude::*;

use crate::net::{Guid, NetEntity, ObjectStore, SelfPlayer};
use crate::screen_layer::ScreenLayer;
use crate::target::cursor_mode::npc_flags;
use crate::target::{Interact, Selection};
use crate::ui_pass::{UiQuad, UiQuadAppend, UiQuads, UvRect};
use crate::ui_pet::PetBar;
use crate::ui_quest::QuestStatuses;
use crate::ui_script::CursorPayloadHeld;

/// 移动端常规触控 HUD 底层四边形（通过 `PlayerUiCamera` 的 `ScreenLayer::MobileHudBase` 绘制，
/// 位于 3D 世界之上、所有 3.3.5a 原版打开窗口之下）。
#[derive(Clone, Debug, PartialEq)]
pub struct MobileHudUnderlayQuad {
    /// 逻辑窗口像素矩形（y-down，左上为原点）。
    pub rect: bevy::math::Rect,
    /// 层内排序键（越大越靠前）。
    pub z_key: u64,
    pub texture: Handle<Image>,
    /// Straight-alpha sRGB 染色 `[r, g, b, a]`。
    pub color: [f32; 4],
}

/// 移动端每帧提交的常规 HUD 底层绘制列表（桌面端未注册时零开销）。
#[derive(Resource, Default)]
pub struct MobileHudUnderlay(pub Vec<MobileHudUnderlayQuad>);

/// 注册移动端 HUD 底层渲染钩子到 `PlayerUiCamera` 的 `UiQuadAppend` 集合中。
///
/// 由 `anilla-android` 在插件构建阶段调用；桌面端不调用，零影响。
pub fn register_mobile_hud_underlay(app: &mut App) {
    app.init_resource::<MobileHudUnderlay>()
        .add_systems(PostUpdate, append_mobile_hud_underlay.in_set(UiQuadAppend));
}

fn append_mobile_hud_underlay(
    underlay: Option<Res<MobileHudUnderlay>>,
    mut quads: ResMut<UiQuads>,
) {
    let Some(underlay) = underlay else {
        return;
    };
    for q in &underlay.0 {
        quads.overlays.push(UiQuad {
            rect: q.rect,
            layer: ScreenLayer::MobileHudBase,
            z_key: q.z_key,
            texture: Some(q.texture.clone()),
            uv: UvRect::FULL,
            color: q.color,
            ..default()
        });
    }
}

/// 零延迟原版 UI 面板命中探测器（供 `anilla-android` 在 `TouchPhase::Started` 同帧判定
/// 触摸点是否落在角色/法术书/背包/大地图/ESC 等打开的原版窗口上，消除 1 帧滞后）。
#[derive(bevy::ecs::system::SystemParam)]
pub struct StockUiProbe<'w> {
    script: Option<NonSend<'w, benilla_ui::script::UiScript>>,
}

impl StockUiProbe<'_> {
    /// 查询窗口逻辑坐标 `(x, y)`（y-down）是否命中除 `WorldFrame` 外的任意原版可见 UI 框体。
    pub fn hits_panel(&self, x: f32, y: f32, win_h: f32) -> bool {
        self.probe_touch(x, y, win_h).0
    }

    /// 零延迟移动端触控联合探测：返回 `(over_ui, scrollable, direct_drag, draggable)`。
    pub fn probe_touch(&self, x: f32, y: f32, win_h: f32) -> (bool, bool, bool, bool) {
        let Some(script) = self.script.as_deref() else {
            return (false, false, false, false);
        };
        if win_h <= 1.0 {
            return (false, false, false, false);
        }
        let seam = crate::ui_script::seam_scale(win_h);
        let (ux, uy) = (x / seam, (win_h - y) / seam);
        script.touch_probe(ux, uy)
    }
}

/// 移动端整合大圆（右下主按钮）自动识别的情境交互类型。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum MobileContextKind {
    #[default]
    Attack,
    Loot,
    Gear,
    Repair,
    Buy,
    Speak,
    Quest,
    QuestTurnIn,
    Trainer,
    Taxi,
    Innkeeper,
    Mail,
}

/// 单个动作条槽位只读状态（支持第 1~5 条 60 格 + 第 6 条前 6 格 = 共 66 格）。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct MobileActionSlot {
    pub texture: Option<String>,
    pub usable: bool,
    pub on_cooldown: bool,
    pub active: bool,
    pub count: u32,
    /// 轮询时刻剩余冷却秒数（含公共冷却；0 = 无冷却）。
    pub cd_remaining: f32,
    /// 本次冷却总时长（秒）。
    pub cd_duration: f32,
    /// 法力/怒气/能量不足（`IsUsableAction` 第二返回值）。
    pub no_mana: bool,
    /// 当前目标超出该技能射程（`IsActionInRange == 0`）。
    pub out_of_range: bool,
    /// 该槽位绑定的技能/物品是否属于地面位置指向性 AOE（支持按住直接滑动瞄准释放）。
    pub is_ground_aoe: bool,
}

/// 移动端可持久化设置（`benilla-config/mobile-settings.txt`，由 ESC 菜单修改）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MobileSettings {
    /// 右侧滑屏转视角水平灵敏度倍率（0.2~3.0）。
    pub cam_sens_x: f32,
    /// 右侧滑屏转视角垂直灵敏度倍率（0.2~3.0）。
    pub cam_sens_y: f32,
    /// 手指至少滑动多少像素才开始转视角（4~48）。
    pub cam_slop_px: f32,
    /// 上下滑动方向反转。
    pub cam_invert_y: bool,
    /// 屏幕顶部性能监控一行文字。
    pub perf_overlay: bool,
    /// 3D 世界渲染分辨率倍率（0.50~1.00，实时生效，UI 始终原生高清）。
    pub gfx_render_scale: f32,
    /// 世界视野距离（200~800 码，实时生效）。
    pub gfx_farclip: f32,
    /// 前台帧率上限（0 = 不限，或 30 / 45 / 60 FPS，实时生效）。
    pub gfx_fps_cap: u32,
    /// 粒子特效密度（0.2~1.0，实时生效）。
    pub gfx_particle_density: f32,
    /// 地表草丛/植被档位（0 = 关，1 = 中，2 = 高，实时生效）。
    pub gfx_clutter: u8,
    /// 动态阴影档位（0 = 脚底圆影/最省电，1 = 低，2 = 中，实时生效）。
    pub gfx_shadow: u8,
    /// 贴图起始 Mip（0 = 高清原档，1 = 降一档省显存，实时生效）。
    pub gfx_base_mip: u8,
    /// 贴图过滤（0 = 双线性，1 = 三线性，2 = 2x 各向异性，3 = 4x 各向异性，实时生效）。
    pub gfx_tex_filter: u8,
    /// 贴图最大边长上限（0 = 原画不限，或 1024 / 512 / 256，重启客户端后生效）。
    pub gfx_tex_max_dim: u32,
    /// 全屏辉光后处理 `ffxGlow`（false = 关/省 3 个模糊 GPU Pass，true = 开，实时生效）。
    pub gfx_glow: bool,
    /// 垂直同步与缓冲策略（0 = 三缓冲防掉半帧，1 = 关/解除垂直同步，2 = 标准双缓冲 VSync，实时生效）。
    pub gfx_vsync_mode: u8,
    /// 动态稳帧分辨率（开启后按实时帧耗在 0.50~设定上限之间自动微调 3D 渲染分辨率）。
    pub gfx_drs: bool,
    /// 背包界面是否启用「背包整合」（true=统一连续大网格，false=按行囊/包1~4分包独立展示）。
    pub bag_merge: bool,
    /// 移动端拾取浮窗记忆位置 X（相对 UIParent TOPLEFT 水平偏移，像素）。
    pub loot_x: f32,
    /// 移动端拾取浮窗记忆位置 Y（相对 UIParent TOPLEFT 垂直偏移，像素，负值向下）。
    pub loot_y: f32,
    /// 姓名板防穿墙遮挡（隐藏隔墙、隔山、副本隔房间的怪物血条，默认开启）。
    pub nameplate_los: bool,
    /// 阶段一画质增强预设（0 = 原版复古，1 = 均衡增强，2 = 电影光影，3 = 自定义）。
    pub gfx_enh_preset: u8,
    /// 清澈活水增强强度（0.0 = 原版水面，0.0..=1.0）。
    pub gfx_enh_water: f32,
    /// 水面写实实体倒影与水下折射强度（0.0 = 关/零额外 Pass，0.0..=1.0）。
    pub gfx_enh_water_refl: f32,
    /// 山谷高度雾浓度（0.0 = 关，0.0..=1.0）。
    pub gfx_enh_fog: f32,
    /// 雨天地面雾浓淡（0.0 = 关，0.0..=1.0，仅雨天/雷暴生效，下雪/沙尘自动停雾）。
    pub gfx_enh_rain_fog: f32,
    /// 雨天地面雾高度（0.0..=1.0，映射 1.5..=12.0 码贴地雾层高度）。
    pub gfx_enh_rain_fog_h: f32,
    /// 天体前向散射 / 日月光晕强度（0.0 = 关，0.0..=1.0）。
    pub gfx_enh_scatter: f32,
    /// 雨天湿润表面反光强度（0.0 = 关，0.0..=1.0）。
    pub gfx_enh_wet: f32,
    /// 深邃夜晚压暗强度（0.0 = 原版夜晚，0.0..=1.0）。
    pub gfx_enh_night: f32,
    /// 动态点光强度倍率（0.0 = 原版 3 盏顶点光；> 0.0 解锁 8 盏逐像素 + 室外 WMO 受光，最高 1.5）。
    pub gfx_enh_lights: f32,
    /// 电影级色调映射 ACES 强度（0.0 = 关，0.0..=1.0）。
    pub gfx_enh_tonemap: f32,
    /// 色彩鲜活度 Vibrance 强度（0.0 = 关，0.0..=1.0）。
    pub gfx_enh_vibrance: f32,
    /// 物理大气天穹与夜空星空银河强度（0.0 = 原版天空，0.0..=1.0）。
    pub gfx_enh_sky: f32,
    /// GPU 立体体积云、地面游移云影与省电水面流云倒影强度（0.0 = 原版平面云，0.0..=1.0）。
    pub gfx_enh_clouds: f32,
    /// 雷暴闪电、锯齿电弧与物理延迟雷声强度（0.0 = 关，0.0..=1.0）。
    pub gfx_enh_storm: f32,
    /// 活体植被与风吹草动强度（0.0 = 关，0.0..=1.0，草丛麦浪/踩草回弹/树冠微拂/逆光透叶）。
    pub gfx_enh_foliage: f32,
    /// 夜间窗户透光与立体补光强度（0.0 = 关，0.0..=1.0，玻璃透光炉火呼吸/窗外暖光/冷暖半球补光/角色轮廓光/柔化冷色阴影）。
    pub gfx_enh_window: f32,
    /// 轻量 FidelityFX CAS 对比度自适应锐化强度（0.0 = 关，0.0..=1.0，拯救移动端缩放/DRS 模糊）。
    pub gfx_enh_sharpen: f32,
    /// 轻量氛围微粒池强度（0.0 = 关，0.0..=1.0，晴昼阳光浮尘与深夜克制夜萤，单批次 ≤56 颗）。
    pub gfx_enh_motes: f32,
    /// 电影级丁达尔体积光束强度（0.0 = 关/零额外 Pass，0.0..=1.0 开启按需 1/4 分辨率径向光束）。
    pub gfx_enh_god_rays: f32,
}

impl Default for MobileSettings {
    fn default() -> Self {
        Self {
            cam_sens_x: 1.0,
            cam_sens_y: 1.0,
            cam_slop_px: 16.0,
            cam_invert_y: false,
            perf_overlay: false,
            gfx_render_scale: 0.75,
            gfx_farclip: 350.0,
            gfx_fps_cap: 60,
            gfx_particle_density: 0.7,
            gfx_clutter: 0,
            gfx_shadow: 0,
            gfx_base_mip: 0,
            gfx_tex_filter: 0,
            gfx_tex_max_dim: if cfg!(target_os = "android") { 512 } else { 0 },
            gfx_glow: false,
            gfx_vsync_mode: 0,
            gfx_drs: false,
            bag_merge: true,
            loot_x: 58.0,
            loot_y: -110.0,
            nameplate_los: true,
            // 默认保持原版 3.3.5a 复古视觉（全部增强为 0.0）。
            gfx_enh_preset: 0,
            gfx_enh_water: 0.0,
            gfx_enh_water_refl: 0.0,
            gfx_enh_fog: 0.0,
            gfx_enh_rain_fog: 0.0,
            gfx_enh_rain_fog_h: 0.0,
            gfx_enh_scatter: 0.0,
            gfx_enh_wet: 0.0,
            gfx_enh_night: 0.0,
            gfx_enh_lights: 0.0,
            gfx_enh_tonemap: 0.0,
            gfx_enh_vibrance: 0.0,
            gfx_enh_sky: 0.0,
            gfx_enh_clouds: 0.0,
            gfx_enh_storm: 0.0,
            gfx_enh_foliage: 0.0,
            gfx_enh_window: 0.0,
            gfx_enh_sharpen: 0.0,
            gfx_enh_motes: 0.0,
            gfx_enh_god_rays: 0.0,
        }
    }
}

impl MobileSettings {
    /// 将移动端 19 项自由滑块参数转换为渲染器消费的 [`benilla_world::lighting::VisualEnhancement`]。
    pub fn visual_enhancement(&self) -> benilla_world::lighting::VisualEnhancement {
        benilla_world::lighting::VisualEnhancement {
            water: self.gfx_enh_water,
            water_reflection: self.gfx_enh_water_refl,
            height_fog: self.gfx_enh_fog,
            rain_fog_density: self.gfx_enh_rain_fog,
            rain_fog_height: self.gfx_enh_rain_fog_h,
            scatter: self.gfx_enh_scatter,
            wet_strength: self.gfx_enh_wet,
            night_darken: self.gfx_enh_night,
            point_light_scale: self.gfx_enh_lights,
            tonemap: self.gfx_enh_tonemap,
            vibrance: self.gfx_enh_vibrance,
            sky_atmosphere: self.gfx_enh_sky,
            volumetric_clouds: self.gfx_enh_clouds,
            thunderstorm: self.gfx_enh_storm,
            foliage_wind: self.gfx_enh_foliage,
            window_light: self.gfx_enh_window,
            sharpen: self.gfx_enh_sharpen,
            ambient_motes: self.gfx_enh_motes,
            god_rays: self.gfx_enh_god_rays,
        }
        .sanitized()
    }

    fn matches_preset(&self, p: benilla_world::lighting::VisualEnhancement) -> bool {
        let eq = |a: f32, b: f32| (a - b).abs() < 0.015;
        eq(self.gfx_enh_water, p.water)
            && eq(self.gfx_enh_water_refl, p.water_reflection)
            && eq(self.gfx_enh_fog, p.height_fog)
            && eq(self.gfx_enh_rain_fog, p.rain_fog_density)
            && eq(self.gfx_enh_rain_fog_h, p.rain_fog_height)
            && eq(self.gfx_enh_scatter, p.scatter)
            && eq(self.gfx_enh_wet, p.wet_strength)
            && eq(self.gfx_enh_night, p.night_darken)
            && eq(self.gfx_enh_lights, p.point_light_scale)
            && eq(self.gfx_enh_tonemap, p.tonemap)
            && eq(self.gfx_enh_vibrance, p.vibrance)
            && eq(self.gfx_enh_sky, p.sky_atmosphere)
            && eq(self.gfx_enh_clouds, p.volumetric_clouds)
            && eq(self.gfx_enh_storm, p.thunderstorm)
            && eq(self.gfx_enh_foliage, p.foliage_wind)
            && eq(self.gfx_enh_window, p.window_light)
            && eq(self.gfx_enh_sharpen, p.sharpen)
            && eq(self.gfx_enh_motes, p.ambient_motes)
            && eq(self.gfx_enh_god_rays, p.god_rays)
    }

    fn infer_enh_preset(&self) -> u8 {
        use benilla_world::lighting::VisualEnhancement;
        if self.matches_preset(VisualEnhancement::VANILLA) {
            0
        } else if self.matches_preset(VisualEnhancement::POWER_SAVE) {
            1
        } else if self.matches_preset(VisualEnhancement::BALANCED) {
            2
        } else if self.matches_preset(VisualEnhancement::CINEMATIC) {
            3
        } else {
            4
        }
    }

    /// 以当前进程的 `WOW_*` 启动环境变量推导缺省画质基准，保证未写过 `gfx_*` 的旧配置
    /// 仍能准确反映 `android-env.txt` 中的覆盖值。
    fn default_from_env() -> Self {
        let mut s = Self::default();
        if let Ok(v) = std::env::var("WOW_RENDER_SCALE") {
            if let Ok(f) = v.trim().parse::<f32>() {
                s.gfx_render_scale = f;
            }
        }
        if let Ok(v) = std::env::var("WOW_FARCLIP") {
            if let Ok(f) = v.trim().parse::<f32>() {
                s.gfx_farclip = f;
            }
        }
        if let Ok(v) = std::env::var("WOW_CLUTTER_DENSITY") {
            if let Ok(f) = v.trim().parse::<f32>() {
                s.gfx_clutter = if f <= 0.01 {
                    0
                } else if f <= 2.5 {
                    1
                } else {
                    2
                };
            }
        }
        if let Ok(v) = std::env::var("WOW_EXT_SHADOW") {
            if let Ok(n) = v.trim().parse::<u8>() {
                s.gfx_shadow = n.min(2);
            }
        }
        if let Ok(v) = std::env::var("WOW_BASE_MIP") {
            if let Ok(n) = v.trim().parse::<u8>() {
                s.gfx_base_mip = n.min(1);
            }
        }
        if let Ok(v) = std::env::var("WOW_TEXTURE_FILTERING") {
            if let Ok(n) = v.trim().parse::<u8>() {
                s.gfx_tex_filter = n.min(3);
            }
        }
        if let Ok(v) = std::env::var("WOW_TEX_MAX_DIM") {
            if let Ok(n) = v.trim().parse::<u32>() {
                s.gfx_tex_max_dim = n;
            }
        }
        if std::env::var("WOW_NOVSYNC").as_deref() == Ok("1") {
            s.gfx_vsync_mode = 1;
        }
        if std::env::var_os("WOW_NO_FFX").is_some() {
            s.gfx_glow = false;
        }
        let env_enh = benilla_world::lighting::VisualEnhancement::from_env();
        if !env_enh.is_vanilla() {
            s.gfx_enh_water = env_enh.water;
            s.gfx_enh_water_refl = env_enh.water_reflection;
            s.gfx_enh_fog = env_enh.height_fog;
            s.gfx_enh_rain_fog = env_enh.rain_fog_density;
            s.gfx_enh_rain_fog_h = env_enh.rain_fog_height;
            s.gfx_enh_scatter = env_enh.scatter;
            s.gfx_enh_wet = env_enh.wet_strength;
            s.gfx_enh_night = env_enh.night_darken;
            s.gfx_enh_lights = env_enh.point_light_scale;
            s.gfx_enh_tonemap = env_enh.tonemap;
            s.gfx_enh_vibrance = env_enh.vibrance;
            s.gfx_enh_sky = env_enh.sky_atmosphere;
            s.gfx_enh_clouds = env_enh.volumetric_clouds;
            s.gfx_enh_storm = env_enh.thunderstorm;
            s.gfx_enh_foliage = env_enh.foliage_wind;
            s.gfx_enh_window = env_enh.window_light;
            s.gfx_enh_sharpen = env_enh.sharpen;
            s.gfx_enh_motes = env_enh.ambient_motes;
            s.gfx_enh_god_rays = env_enh.god_rays;
            s.gfx_enh_preset = s.infer_enh_preset();
        }
        s.clamped()
    }

    fn normalize_fps_cap(v: u32) -> u32 {
        match v {
            0 => 0,
            1..=37 => 30,
            38..=52 => 45,
            _ => 60,
        }
    }

    fn normalize_tex_max_dim(v: u32) -> u32 {
        match v {
            0 => 0,
            1..=384 => 256,
            385..=768 => 512,
            _ => 1024,
        }
    }

    fn clamped(mut self) -> Self {
        let fix =
            |v: f32, lo: f32, hi: f32, d: f32| if v.is_finite() { v.clamp(lo, hi) } else { d };
        let snap05 = |v: f32, hi: f32| (fix(v, 0.0, hi, 0.0) * 20.0).round() / 20.0;
        self.cam_sens_x = fix(self.cam_sens_x, 0.2, 3.0, 1.0);
        self.cam_sens_y = fix(self.cam_sens_y, 0.2, 3.0, 1.0);
        self.cam_slop_px = fix(self.cam_slop_px, 4.0, 48.0, 16.0);
        self.gfx_render_scale =
            (fix(self.gfx_render_scale, 0.50, 1.00, 0.75) * 20.0).round() / 20.0;
        self.gfx_farclip = (fix(self.gfx_farclip, 200.0, 800.0, 350.0) / 25.0).round() * 25.0;
        self.gfx_fps_cap = Self::normalize_fps_cap(self.gfx_fps_cap);
        self.gfx_particle_density =
            (fix(self.gfx_particle_density, 0.2, 1.0, 0.7) * 10.0).round() / 10.0;
        self.gfx_clutter = self.gfx_clutter.min(2);
        self.gfx_shadow = self.gfx_shadow.min(2);
        self.gfx_base_mip = self.gfx_base_mip.min(1);
        self.gfx_tex_filter = self.gfx_tex_filter.min(3);
        self.gfx_tex_max_dim = Self::normalize_tex_max_dim(self.gfx_tex_max_dim);
        self.gfx_vsync_mode = self.gfx_vsync_mode.min(2);
        self.loot_x = fix(self.loot_x, 0.0, 2400.0, 58.0).round();
        self.loot_y = fix(self.loot_y, -1600.0, 0.0, -110.0).round();
        self.gfx_enh_water = snap05(self.gfx_enh_water, 1.0);
        self.gfx_enh_water_refl = snap05(self.gfx_enh_water_refl, 1.0);
        self.gfx_enh_fog = snap05(self.gfx_enh_fog, 1.0);
        self.gfx_enh_rain_fog = snap05(self.gfx_enh_rain_fog, 1.0);
        self.gfx_enh_rain_fog_h = snap05(self.gfx_enh_rain_fog_h, 1.0);
        self.gfx_enh_scatter = snap05(self.gfx_enh_scatter, 1.0);
        self.gfx_enh_wet = snap05(self.gfx_enh_wet, 1.0);
        self.gfx_enh_night = snap05(self.gfx_enh_night, 1.0);
        self.gfx_enh_lights = snap05(self.gfx_enh_lights, 1.5);
        self.gfx_enh_tonemap = snap05(self.gfx_enh_tonemap, 1.0);
        self.gfx_enh_vibrance = snap05(self.gfx_enh_vibrance, 1.0);
        self.gfx_enh_sky = snap05(self.gfx_enh_sky, 1.0);
        self.gfx_enh_clouds = snap05(self.gfx_enh_clouds, 1.0);
        self.gfx_enh_storm = snap05(self.gfx_enh_storm, 1.0);
        self.gfx_enh_foliage = snap05(self.gfx_enh_foliage, 1.0);
        self.gfx_enh_window = snap05(self.gfx_enh_window, 1.0);
        self.gfx_enh_sharpen = snap05(self.gfx_enh_sharpen, 1.0);
        self.gfx_enh_motes = snap05(self.gfx_enh_motes, 1.0);
        self.gfx_enh_god_rays = snap05(self.gfx_enh_god_rays, 1.0);
        self.gfx_enh_preset = self.infer_enh_preset();
        self
    }

    fn graphics_changed(&self, other: &Self) -> bool {
        (self.gfx_render_scale - other.gfx_render_scale).abs() > 0.001
            || (self.gfx_farclip - other.gfx_farclip).abs() > 0.5
            || self.gfx_fps_cap != other.gfx_fps_cap
            || (self.gfx_particle_density - other.gfx_particle_density).abs() > 0.01
            || self.gfx_clutter != other.gfx_clutter
            || self.gfx_shadow != other.gfx_shadow
            || self.gfx_base_mip != other.gfx_base_mip
            || self.gfx_tex_filter != other.gfx_tex_filter
            || self.gfx_glow != other.gfx_glow
            || self.gfx_vsync_mode != other.gfx_vsync_mode
            || self.gfx_drs != other.gfx_drs
            || self.gfx_enh_preset != other.gfx_enh_preset
            || (self.gfx_enh_water - other.gfx_enh_water).abs() > 0.001
            || (self.gfx_enh_water_refl - other.gfx_enh_water_refl).abs() > 0.001
            || (self.gfx_enh_fog - other.gfx_enh_fog).abs() > 0.001
            || (self.gfx_enh_rain_fog - other.gfx_enh_rain_fog).abs() > 0.001
            || (self.gfx_enh_rain_fog_h - other.gfx_enh_rain_fog_h).abs() > 0.001
            || (self.gfx_enh_scatter - other.gfx_enh_scatter).abs() > 0.001
            || (self.gfx_enh_wet - other.gfx_enh_wet).abs() > 0.001
            || (self.gfx_enh_night - other.gfx_enh_night).abs() > 0.001
            || (self.gfx_enh_lights - other.gfx_enh_lights).abs() > 0.001
            || (self.gfx_enh_tonemap - other.gfx_enh_tonemap).abs() > 0.001
            || (self.gfx_enh_vibrance - other.gfx_enh_vibrance).abs() > 0.001
            || (self.gfx_enh_sky - other.gfx_enh_sky).abs() > 0.001
            || (self.gfx_enh_clouds - other.gfx_enh_clouds).abs() > 0.001
            || (self.gfx_enh_storm - other.gfx_enh_storm).abs() > 0.001
            || (self.gfx_enh_foliage - other.gfx_enh_foliage).abs() > 0.001
            || (self.gfx_enh_window - other.gfx_enh_window).abs() > 0.001
            || (self.gfx_enh_sharpen - other.gfx_enh_sharpen).abs() > 0.001
            || (self.gfx_enh_motes - other.gfx_enh_motes).abs() > 0.001
            || (self.gfx_enh_god_rays - other.gfx_enh_god_rays).abs() > 0.001
    }

    fn serialize(&self) -> String {
        format!(
            "cam_sens_x={:.2}\ncam_sens_y={:.2}\ncam_slop_px={:.0}\ncam_invert_y={}\nperf_overlay={}\n\
             gfx_render_scale={:.2}\ngfx_farclip={:.0}\ngfx_fps_cap={}\ngfx_particle_density={:.1}\n\
             gfx_clutter={}\ngfx_shadow={}\ngfx_base_mip={}\ngfx_tex_filter={}\ngfx_tex_max_dim={}\n\
             gfx_glow={}\ngfx_vsync_mode={}\ngfx_drs={}\nbag_merge={}\nloot_x={:.0}\nloot_y={:.0}\nnameplate_los={}\n\
             gfx_enh_preset={}\ngfx_enh_water={:.2}\ngfx_enh_water_refl={:.2}\ngfx_enh_fog={:.2}\ngfx_enh_scatter={:.2}\n\
             gfx_enh_wet={:.2}\ngfx_enh_night={:.2}\ngfx_enh_lights={:.2}\ngfx_enh_tonemap={:.2}\ngfx_enh_vibrance={:.2}\n\
             gfx_enh_sky={:.2}\ngfx_enh_clouds={:.2}\ngfx_enh_storm={:.2}\ngfx_enh_foliage={:.2}\n\
             gfx_enh_window={:.2}\ngfx_enh_sharpen={:.2}\ngfx_enh_motes={:.2}\ngfx_enh_god_rays={:.2}\n\
             gfx_enh_rain_fog={:.2}\ngfx_enh_rain_fog_h={:.2}\n",
            self.cam_sens_x,
            self.cam_sens_y,
            self.cam_slop_px,
            u8::from(self.cam_invert_y),
            u8::from(self.perf_overlay),
            self.gfx_render_scale,
            self.gfx_farclip,
            self.gfx_fps_cap,
            self.gfx_particle_density,
            self.gfx_clutter,
            self.gfx_shadow,
            self.gfx_base_mip,
            self.gfx_tex_filter,
            self.gfx_tex_max_dim,
            u8::from(self.gfx_glow),
            self.gfx_vsync_mode,
            u8::from(self.gfx_drs),
            u8::from(self.bag_merge),
            self.loot_x,
            self.loot_y,
            u8::from(self.nameplate_los),
            self.gfx_enh_preset,
            self.gfx_enh_water,
            self.gfx_enh_water_refl,
            self.gfx_enh_fog,
            self.gfx_enh_scatter,
            self.gfx_enh_wet,
            self.gfx_enh_night,
            self.gfx_enh_lights,
            self.gfx_enh_tonemap,
            self.gfx_enh_vibrance,
            self.gfx_enh_sky,
            self.gfx_enh_clouds,
            self.gfx_enh_storm,
            self.gfx_enh_foliage,
            self.gfx_enh_window,
            self.gfx_enh_sharpen,
            self.gfx_enh_motes,
            self.gfx_enh_god_rays,
            self.gfx_enh_rain_fog,
            self.gfx_enh_rain_fog_h,
        )
    }

    fn deserialize(text: &str) -> Self {
        let mut s = Self::default_from_env();
        let mut has_rain_fog = false;
        let mut has_rain_fog_h = false;
        for line in text.lines() {
            let Some((k, v)) = line.split_once('=') else {
                continue;
            };
            let v = v.trim();
            match k.trim() {
                "cam_sens_x" => s.cam_sens_x = v.parse().unwrap_or(s.cam_sens_x),
                "cam_sens_y" => s.cam_sens_y = v.parse().unwrap_or(s.cam_sens_y),
                "cam_slop_px" => s.cam_slop_px = v.parse().unwrap_or(s.cam_slop_px),
                "cam_invert_y" => s.cam_invert_y = v == "1",
                "perf_overlay" => s.perf_overlay = v == "1",
                "gfx_render_scale" => s.gfx_render_scale = v.parse().unwrap_or(s.gfx_render_scale),
                "gfx_farclip" => s.gfx_farclip = v.parse().unwrap_or(s.gfx_farclip),
                "gfx_fps_cap" => s.gfx_fps_cap = v.parse().unwrap_or(s.gfx_fps_cap),
                "gfx_particle_density" => {
                    s.gfx_particle_density = v.parse().unwrap_or(s.gfx_particle_density)
                }
                "gfx_clutter" => s.gfx_clutter = v.parse().unwrap_or(s.gfx_clutter),
                "gfx_shadow" => s.gfx_shadow = v.parse().unwrap_or(s.gfx_shadow),
                "gfx_base_mip" => s.gfx_base_mip = v.parse().unwrap_or(s.gfx_base_mip),
                "gfx_tex_filter" => s.gfx_tex_filter = v.parse().unwrap_or(s.gfx_tex_filter),
                "gfx_tex_max_dim" => s.gfx_tex_max_dim = v.parse().unwrap_or(s.gfx_tex_max_dim),
                "gfx_glow" => s.gfx_glow = v == "1",
                "gfx_vsync_mode" => s.gfx_vsync_mode = v.parse().unwrap_or(s.gfx_vsync_mode),
                "gfx_drs" => s.gfx_drs = v == "1",
                "bag_merge" => s.bag_merge = v != "0",
                "loot_x" => s.loot_x = v.parse().unwrap_or(s.loot_x),
                "loot_y" => s.loot_y = v.parse().unwrap_or(s.loot_y),
                "nameplate_los" => s.nameplate_los = v != "0",
                "gfx_enh_preset" => s.gfx_enh_preset = v.parse().unwrap_or(s.gfx_enh_preset),
                "gfx_enh_water" => s.gfx_enh_water = v.parse().unwrap_or(s.gfx_enh_water),
                "gfx_enh_water_refl" => {
                    s.gfx_enh_water_refl = v.parse().unwrap_or(s.gfx_enh_water_refl)
                }
                "gfx_enh_fog" => s.gfx_enh_fog = v.parse().unwrap_or(s.gfx_enh_fog),
                "gfx_enh_scatter" => s.gfx_enh_scatter = v.parse().unwrap_or(s.gfx_enh_scatter),
                "gfx_enh_wet" => s.gfx_enh_wet = v.parse().unwrap_or(s.gfx_enh_wet),
                "gfx_enh_night" => s.gfx_enh_night = v.parse().unwrap_or(s.gfx_enh_night),
                "gfx_enh_lights" => s.gfx_enh_lights = v.parse().unwrap_or(s.gfx_enh_lights),
                "gfx_enh_tonemap" => s.gfx_enh_tonemap = v.parse().unwrap_or(s.gfx_enh_tonemap),
                "gfx_enh_vibrance" => s.gfx_enh_vibrance = v.parse().unwrap_or(s.gfx_enh_vibrance),
                "gfx_enh_sky" => s.gfx_enh_sky = v.parse().unwrap_or(s.gfx_enh_sky),
                "gfx_enh_clouds" => s.gfx_enh_clouds = v.parse().unwrap_or(s.gfx_enh_clouds),
                "gfx_enh_storm" => s.gfx_enh_storm = v.parse().unwrap_or(s.gfx_enh_storm),
                "gfx_enh_foliage" => s.gfx_enh_foliage = v.parse().unwrap_or(s.gfx_enh_foliage),
                "gfx_enh_window" => s.gfx_enh_window = v.parse().unwrap_or(s.gfx_enh_window),
                "gfx_enh_sharpen" => s.gfx_enh_sharpen = v.parse().unwrap_or(s.gfx_enh_sharpen),
                "gfx_enh_motes" => s.gfx_enh_motes = v.parse().unwrap_or(s.gfx_enh_motes),
                "gfx_enh_god_rays" => s.gfx_enh_god_rays = v.parse().unwrap_or(s.gfx_enh_god_rays),
                "gfx_enh_rain_fog" => {
                    s.gfx_enh_rain_fog = v.parse().unwrap_or(s.gfx_enh_rain_fog);
                    has_rain_fog = true;
                }
                "gfx_enh_rain_fog_h" => {
                    s.gfx_enh_rain_fog_h = v.parse().unwrap_or(s.gfx_enh_rain_fog_h);
                    has_rain_fog_h = true;
                }
                // 向下兼容旧版合并键名（`gfx_enh_atmo`、`gfx_enh_lighting`）平滑迁移。
                "gfx_enh_atmo" if v == "1" => {
                    s.gfx_enh_fog = 0.75;
                    s.gfx_enh_scatter = 0.70;
                }
                "gfx_enh_lighting" => match v.parse::<u8>().unwrap_or(0) {
                    1 => {
                        s.gfx_enh_night = 0.45;
                        s.gfx_enh_lights = 1.0;
                    }
                    2.. => {
                        s.gfx_enh_night = 0.80;
                        s.gfx_enh_lights = 1.25;
                    }
                    _ => {}
                },
                _ => {}
            }
        }
        // 旧版存档首次升级：若原配置启用了画质增强预设但尚未写入雨雾字段，自动补齐对应档位默认雨雾。
        if !has_rain_fog && !has_rain_fog_h && (s.gfx_enh_fog > 0.01 || s.gfx_enh_wet > 0.01) {
            let (def_d, def_h) = match s.gfx_enh_preset {
                1 => (0.55, 0.45),
                3 => (0.85, 0.60),
                _ => (0.70, 0.50),
            };
            s.gfx_enh_rain_fog = def_d;
            s.gfx_enh_rain_fog_h = def_h;
        }
        s.clamped()
    }

    fn file() -> Option<std::path::PathBuf> {
        crate::config_dir().map(|d| d.join("mobile-settings.txt"))
    }

    fn load() -> Self {
        Self::file()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .map(|t| Self::deserialize(&t))
            .unwrap_or_else(Self::default_from_env)
    }

    fn save(&self) {
        if let Some(p) = Self::file() {
            if let Err(e) = std::fs::write(&p, self.serialize()) {
                warn!("mobile_hud: failed to save {}: {e}", p.display());
            }
        }
    }
}

/// 移动端插件通用底座配置路径（小地图收纳分配、插件框体位置/缩放与手势偏好，独立于玩家 `WTF/`）。
fn addon_prefs_file() -> Option<std::path::PathBuf> {
    crate::config_dir().map(|d| d.join("mobile-addons.txt"))
}

fn load_addon_prefs() -> String {
    addon_prefs_file()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_default()
}

fn save_addon_prefs(raw: &str) {
    if let Some(p) = addon_prefs_file() {
        if let Err(e) = std::fs::write(&p, raw) {
            warn!("mobile_hud: failed to save {}: {e}", p.display());
        }
    }
}

/// 单个宠物动作条槽位只读状态（3.3.5a 固定 10 格）。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct MobilePetSlot {
    pub texture: Option<String>,
    pub active: bool,
    pub autocast_allowed: bool,
    pub autocast_enabled: bool,
    pub usable: bool,
    pub on_cooldown: bool,
    /// 该宠物技能是否属于地面位置指向性 AOE（如水元素冰冻术）。
    pub is_ground_aoe: bool,
}

/// 单个 HUD 模块同步到 Lua 的屏幕逻辑像素矩形与缩放倍率。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct StockBoxInfo {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub scale: f32,
}

/// 同步原版/DragonUI/插件框体位置、缩放及编辑模式 15 模块中文占位标牌的参数包。
///
/// `boxes` 数组下标与 `anilla_core::HudGroup::index()` 一一对应（共 16 项）。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct StockFrameLayout {
    pub screen_w: f32,
    pub screen_h: f32,
    pub edit_mode: bool,
    pub selected_idx: Option<u8>,
    pub edit_snap: bool,
    pub boxes: [StockBoxInfo; 16],
}

/// 每帧/周期同步给 `anilla-android` 触控 HUD 的只读客户端快照。
#[derive(Resource, Clone, Debug)]
pub struct MobileHudSnapshot {
    pub has_target: bool,
    pub target_hostile_alive: bool,
    pub cursor_carrying: bool,
    pub has_pet: bool,
    pub modal_panel_open: bool,
    /// 当前是否打开了背包/银行/摧毁确认弹窗等不应因光标携物而弹出战斗 HUD 的面板。
    pub suppress_hud_carry: bool,
    /// 当前引擎是否正处于地面位置指向性 AOE 瞄准模式（`SpellTargeting` 含 `Location`）。
    pub ground_targeting_active: bool,
    /// 当前正在地面瞄准的法术 ID。
    pub ground_targeting_spell: Option<u32>,
    /// 当前 AOE 地面落点是否超出最大施法射程（`ReticleCell::OutOfRange`）。
    pub ground_targeting_out_of_range: bool,
    /// 移动端手指是否正在拖屏滑动瞄准 AOE（驱动穿透虚化 UI 射线与超距大红圈）。
    pub aoe_aim_dragging: bool,
    /// 移动端手指当前是否悬停在红色取消圆叉上（为 true 时立即隐藏 3D 地面法阵）。
    pub aoe_aim_cancel_hover: bool,
    /// 移动端当前手指换算防遮挡上移后的 3D 地形瞄准屏幕坐标（逻辑像素，y-down）。
    pub aoe_aim_screen_pos: Option<Vec2>,
    pub faction_horde: bool,
    pub edit_hud_requested: bool,
    pub voice_input_requested: bool,
    pub context_kind: MobileContextKind,
    pub context_entity: Option<Entity>,
    pub auto_attack_icon: Option<String>,
    pub xp_ratio: f32,
    pub xp_rested: bool,
    pub action_slots: Vec<MobileActionSlot>,
    pub pet_slots: Vec<MobilePetSlot>,
    pub pet_portrait_icon: Option<String>,
    /// 最近一次动作条轮询时刻（渲染层据此平滑插值冷却转圈与倒计时）。
    pub action_polled_at: Option<Instant>,
    /// 移动端持久化设置（进入世界时从文件载入，ESC 菜单修改后自动保存）。
    pub settings: MobileSettings,
    /// 性能监控前段（帧数）与后段（功耗/温度/GPU/CPU/内存）文字，由平台层填写。
    pub perf_head: String,
    pub perf_tail: String,
    /// 平台层写入新性能文字后置位，引擎推送到屏幕顶部后清零。
    pub perf_dirty: bool,
    /// HUD 可见数据版本号（每次动作条/目标/经验/交互状态真实变更时递增，供渲染层做差量缓存）。
    pub hud_revision: u64,
    /// 动态稳帧当前实际生效的 3D 渲染分辨率（关闭 DRS 时与 `settings.gfx_render_scale` 一致）。
    pub drs_active_scale: f32,
    settings_loaded: bool,
    initialized_vm: u64,
    initialized_glue_vm: u64,
    last_glue_host: String,
    last_lua_poll: Option<Instant>,
    last_glue_poll: Option<Instant>,
    last_world_scan: Option<Instant>,
    last_vsync_mode: Option<u8>,
    drs_ema_ms: f32,
    drs_last_frame: Option<Instant>,
    drs_last_adjust: Option<Instant>,
    drs_stable_streak: u8,
    last_env_ctrl_seq: u32,
    last_pushed_clock_min: Option<u32>,
}

/// 移动端「天空与天时」面板下发的实时天气与时间控制指令。
#[derive(Clone, Copy, Debug)]
struct MobileEnvControl {
    weather_mode: u8,
    time_follow: bool,
    manual_minute: u32,
    time_speed: f32,
}

impl Default for MobileHudSnapshot {
    fn default() -> Self {
        Self {
            has_target: false,
            target_hostile_alive: false,
            cursor_carrying: false,
            has_pet: false,
            modal_panel_open: false,
            suppress_hud_carry: false,
            ground_targeting_active: false,
            ground_targeting_spell: None,
            ground_targeting_out_of_range: false,
            aoe_aim_dragging: false,
            aoe_aim_cancel_hover: false,
            aoe_aim_screen_pos: None,
            faction_horde: false,
            edit_hud_requested: false,
            voice_input_requested: false,
            context_kind: MobileContextKind::Attack,
            context_entity: None,
            auto_attack_icon: None,
            xp_ratio: 0.0,
            xp_rested: false,
            action_slots: vec![MobileActionSlot::default(); 67],
            pet_slots: vec![MobilePetSlot::default(); 10],
            pet_portrait_icon: None,
            action_polled_at: None,
            settings: MobileSettings::default(),
            perf_head: String::new(),
            perf_tail: String::new(),
            perf_dirty: false,
            hud_revision: 1,
            drs_active_scale: 0.75,
            settings_loaded: false,
            initialized_vm: 0,
            initialized_glue_vm: 0,
            last_glue_host: String::new(),
            last_lua_poll: None,
            last_glue_poll: None,
            last_world_scan: None,
            last_vsync_mode: None,
            drs_ema_ms: 16.6,
            drs_last_frame: None,
            drs_last_adjust: None,
            drs_stable_streak: 0,
            last_env_ctrl_seq: 0,
            last_pushed_clock_min: None,
        }
    }
}

#[derive(Clone, Debug)]
enum MobileUiOp {
    UseAction(u8),
    PlaceAction(u8),
    PickupAction(u8),
    CastPet(u8),
    TogglePetAutocast(u8),
    SelectPet,
    TriggerContextMain,
    ToggleChatPanel,
    FocusChatInput,
    BlurChatInput,
    SendVoiceChat(String),
    NotifyVoiceStatus(u8, String),
    SkipCinematic,
    OpenRadialPanel(u8),
    SyncStockFrames(StockFrameLayout),
    SetEditModeVisual(bool),
    /// 移动端 AOE 滑动松手：射程内直接按当前 3D 落点施放；超距弹原版「超出范围」红字并退出瞄准。
    CommitGroundAoe,
    /// 移动端划入红叉松手或显式取消：调用 3.3.5a `SpellStopTargeting` 静默取消。
    CancelSpellTargeting,
    /// 更新移动端 AOE 高清中文提示胶囊（顶部射程/超距提示 + 红叉下方「划入取消/松手取消」）。
    UpdateAoeHint {
        mode: u8,
        cancel_x: f32,
        cancel_y: f32,
        cancel_r: f32,
        hover: bool,
        screen_w: f32,
        screen_h: f32,
    },
}

/// 移动端 HUD 发往引擎执行的操作队列（在 `bindings::latch_and_dispatch` 同帧排空）。
#[derive(Resource, Default)]
pub struct MobileUiQueue {
    ops: Vec<MobileUiOp>,
    last_stock_layout: Option<StockFrameLayout>,
}

impl MobileUiQueue {
    pub fn use_action_slot(&mut self, slot: u8) {
        self.ops.push(MobileUiOp::UseAction(slot));
    }

    pub fn place_action_slot(&mut self, slot: u8) {
        self.ops.push(MobileUiOp::PlaceAction(slot));
    }

    pub fn pickup_action_slot(&mut self, slot: u8) {
        self.ops.push(MobileUiOp::PickupAction(slot));
    }

    pub fn cast_pet_slot(&mut self, slot: u8) {
        self.ops.push(MobileUiOp::CastPet(slot));
    }

    pub fn toggle_pet_autocast(&mut self, slot: u8) {
        self.ops.push(MobileUiOp::TogglePetAutocast(slot));
    }

    pub fn select_pet(&mut self) {
        self.ops.push(MobileUiOp::SelectPet);
    }

    pub fn trigger_context_main(&mut self) {
        self.ops.push(MobileUiOp::TriggerContextMain);
    }

    pub fn toggle_chat_panel(&mut self) {
        self.ops.push(MobileUiOp::ToggleChatPanel);
    }

    pub fn focus_chat_input(&mut self) {
        self.ops.push(MobileUiOp::FocusChatInput);
    }

    pub fn blur_chat_input(&mut self) {
        self.ops.push(MobileUiOp::BlurChatInput);
    }

    pub fn send_voice_chat(&mut self, text: String) {
        if !text.trim().is_empty() {
            self.ops.push(MobileUiOp::SendVoiceChat(text));
        }
    }

    pub fn notify_voice_status(&mut self, kind: u8, message: String) {
        if !message.trim().is_empty() {
            self.ops.push(MobileUiOp::NotifyVoiceStatus(kind, message));
        }
    }

    /// 跳过正在播放的新建角色片头过场动画或全屏电影（调用原版 `StopCinematic` / `GameMovieFinished`）。
    pub fn skip_cinematic(&mut self) {
        self.ops.push(MobileUiOp::SkipCinematic);
    }

    /// 直接打开或切换圆形菜单对应的 3.3.5a 原生系统面板（0..=9，不依赖玩家改键）。
    pub fn open_radial_panel(&mut self, panel_idx: u8) {
        self.ops.push(MobileUiOp::OpenRadialPanel(panel_idx));
    }

    pub fn sync_stock_frames(&mut self, layout: StockFrameLayout) {
        self.last_stock_layout = Some(layout);
        self.ops.push(MobileUiOp::SyncStockFrames(layout));
    }

    pub fn set_edit_mode_visual(&mut self, editing: bool) {
        self.ops.push(MobileUiOp::SetEditModeVisual(editing));
    }

    pub fn commit_ground_aoe(&mut self) {
        self.ops.push(MobileUiOp::CommitGroundAoe);
    }

    pub fn cancel_spell_targeting(&mut self) {
        self.ops.push(MobileUiOp::CancelSpellTargeting);
    }

    #[allow(clippy::too_many_arguments)]
    pub fn update_aoe_hint(
        &mut self,
        mode: u8,
        cancel_x: f32,
        cancel_y: f32,
        cancel_r: f32,
        hover: bool,
        screen_w: f32,
        screen_h: f32,
    ) {
        self.ops.push(MobileUiOp::UpdateAoeHint {
            mode,
            cancel_x,
            cancel_y,
            cancel_r,
            hover,
            screen_w,
            screen_h,
        });
    }
}

/// 移动端初始化 Lua 补丁（进世界或 `/reload` 后每个新 VM 幂等执行一次）：
/// 1. 隐藏原版底部动作条 / 微型菜单 / 背包 / 狮鹫 / 原版宠物条 / 原版经验条；
/// 2. 去除大地图两边黑屏（隐藏 `BlackoutWorld`），居中叠在现有游戏画面上，并支持点小地图开关大地图；
/// 3. 在 ESC 主菜单 (`GameMenuFrame`) 新增一行「编辑 HUD」按钮；
/// 4. 提供原版框体偏移同步函数 `ANILLA_APPLY_STOCK_OFFSETS`、编辑态目标框显隐函数与无软键盘语音直发函数。
const MOBILE_INIT_LUA: &str = r#"
if not ANILLA_MOBILE_BOOTED then
  ANILLA_MOBILE_BOOTED = true
  ANILLA_EDIT_HUD_REQUESTED = false
  ANILLA_VOICE_INPUT_REQUESTED = false
  ANILLA_EDIT_MODE = false
  ANILLA_CAM_SENS_X = ANILLA_CAM_SENS_X or 1.0
  ANILLA_CAM_SENS_Y = ANILLA_CAM_SENS_Y or 1.0
  ANILLA_CAM_SLOP = ANILLA_CAM_SLOP or 16
  ANILLA_CAM_INVERT = ANILLA_CAM_INVERT or false
  ANILLA_PERF_ENABLED = ANILLA_PERF_ENABLED or false
  ANILLA_GFX_RENDER_SCALE = ANILLA_GFX_RENDER_SCALE or 0.75
  ANILLA_GFX_FARCLIP = ANILLA_GFX_FARCLIP or 350
  ANILLA_GFX_FPS_CAP = ANILLA_GFX_FPS_CAP or 60
  ANILLA_GFX_PARTICLE = ANILLA_GFX_PARTICLE or 0.7
  ANILLA_GFX_CLUTTER = ANILLA_GFX_CLUTTER or 0
  ANILLA_GFX_SHADOW = ANILLA_GFX_SHADOW or 0
  ANILLA_GFX_BASE_MIP = ANILLA_GFX_BASE_MIP or 0
  ANILLA_GFX_TEX_FILTER = ANILLA_GFX_TEX_FILTER or 0
  ANILLA_GFX_TEX_MAX_DIM = ANILLA_GFX_TEX_MAX_DIM or 0
  ANILLA_GFX_BOOT_TEX_MAX = ANILLA_GFX_BOOT_TEX_MAX or nil
  ANILLA_GFX_GLOW = ANILLA_GFX_GLOW or false
  ANILLA_GFX_VSYNC_MODE = ANILLA_GFX_VSYNC_MODE or 0
  ANILLA_GFX_DRS = ANILLA_GFX_DRS or false
  if ANILLA_BAG_MERGE == nil then ANILLA_BAG_MERGE = true end
  if ANILLA_LOOT_X == nil then ANILLA_LOOT_X = 58 end
  if ANILLA_LOOT_Y == nil then ANILLA_LOOT_Y = -110 end
  if ANILLA_NAMEPLATE_LOS == nil then ANILLA_NAMEPLATE_LOS = true end
  ANILLA_GFX_ACTIVE_TAB = ANILLA_GFX_ACTIVE_TAB or 1
  ANILLA_GFX_PEEK_LOCKED = ANILLA_GFX_PEEK_LOCKED or false
  ANILLA_GFX_ENH_PRESET = ANILLA_GFX_ENH_PRESET or 0
  ANILLA_GFX_ENH_WATER = ANILLA_GFX_ENH_WATER or 0.0
  ANILLA_GFX_ENH_WATER_REFL = ANILLA_GFX_ENH_WATER_REFL or 0.0
  ANILLA_GFX_ENH_FOG = ANILLA_GFX_ENH_FOG or 0.0
  ANILLA_GFX_ENH_SCATTER = ANILLA_GFX_ENH_SCATTER or 0.0
  ANILLA_GFX_ENH_WET = ANILLA_GFX_ENH_WET or 0.0
  ANILLA_GFX_ENH_NIGHT = ANILLA_GFX_ENH_NIGHT or 0.0
  ANILLA_GFX_ENH_LIGHTS = ANILLA_GFX_ENH_LIGHTS or 0.0
  ANILLA_GFX_ENH_TONEMAP = ANILLA_GFX_ENH_TONEMAP or 0.0
  ANILLA_GFX_ENH_VIBRANCE = ANILLA_GFX_ENH_VIBRANCE or 0.0
  ANILLA_GFX_ENH_SKY = ANILLA_GFX_ENH_SKY or 0.0
  ANILLA_GFX_ENH_CLOUDS = ANILLA_GFX_ENH_CLOUDS or 0.0
  ANILLA_GFX_ENH_STORM = ANILLA_GFX_ENH_STORM or 0.0
  ANILLA_GFX_ENH_FOLIAGE = ANILLA_GFX_ENH_FOLIAGE or 0.0
  ANILLA_GFX_ENH_WINDOW = ANILLA_GFX_ENH_WINDOW or 0.0
  ANILLA_GFX_ENH_SHARPEN = ANILLA_GFX_ENH_SHARPEN or 0.0
  ANILLA_GFX_ENH_MOTES = ANILLA_GFX_ENH_MOTES or 0.0
  ANILLA_GFX_ENH_GODRAYS = ANILLA_GFX_ENH_GODRAYS or 0.0
  ANILLA_GFX_ENH_RAIN_FOG = ANILLA_GFX_ENH_RAIN_FOG or 0.0
  ANILLA_GFX_ENH_RAIN_FOG_H = ANILLA_GFX_ENH_RAIN_FOG_H or 0.0
  -- 实时天气与时间流逝控制（仅当前游戏会话实时生效，点「按系统」立刻恢复服务器天气/时间）
  ANILLA_ENV_WEATHER_MODE = ANILLA_ENV_WEATHER_MODE or 0
  if ANILLA_ENV_TIME_FOLLOW == nil then ANILLA_ENV_TIME_FOLLOW = true end
  ANILLA_ENV_TIME_MINUTE = ANILLA_ENV_TIME_MINUTE or 720
  ANILLA_ENV_TIME_SPEED = ANILLA_ENV_TIME_SPEED or 0
  ANILLA_ENV_LIVE_CLOCK_MIN = ANILLA_ENV_LIVE_CLOCK_MIN or 720
  ANILLA_ENV_CTRL_SEQ = ANILLA_ENV_CTRL_SEQ or 0

  local function safeHide(f)
    if not f then return end
    pcall(function()
      f:Hide()
      f:SetAlpha(0)
      if f.EnableMouse then f:EnableMouse(false) end
      if not f.__anillaHiddenHook then
        f.__anillaHiddenHook = true
        if f.HookScript then
          f:HookScript("OnShow", function(self)
            self:Hide()
          end)
        end
      end
    end)
  end

  -- 1. 隐藏原版底部动作条、微型菜单、背包栏、狮鹫、原版宠物条与经验条
  local hideNames = {
    "MainMenuBar",
    "MainMenuBarArtFrame",
    "MainMenuBarLeftEndCap",
    "MainMenuBarRightEndCap",
    "MainMenuBarBackpackButton",
    "CharacterBag0Slot",
    "CharacterBag1Slot",
    "CharacterBag2Slot",
    "CharacterBag3Slot",
    "KeyRingButton",
    "MainMenuExpBar",
    "ReputationWatchBar",
    "ExhaustionTick",
    "PetActionBarFrame",
    "ShapeshiftBarFrame",
    "PossessBarFrame",
    "BonusActionBarFrame",
    "VehicleMenuBar",
    "MultiBarBottomLeft",
    "MultiBarBottomRight",
  }
  for _, name in ipairs(hideNames) do
    safeHide(_G[name])
  end

  -- 2. 大地图官方窗口化叠加模式（使用 3.3.5a 原生 miniWorldMap=1 + WorldMap_ToggleSizeDown，
  --    绝不隐藏 UIParent，绝不黑屏，完整叠加在现有游戏 3D 内容与界面之上；
  --    若已启用巨龙 UI 的大地图模块，则自动退让显示巨龙 UI 现代大地图，不强制改写其缩放与锚点）
  local function isDragonWorldMapActive()
    local dui = _G.DragonUI
    if not dui then return false end
    if dui.DRWOW_STRIPPED_MODULES and dui.DRWOW_STRIPPED_MODULES.worldmap then
      return false
    end
    if dui.WorldMap and type(dui.WorldMap.IsApplied) == "function" and dui.WorldMap.IsApplied() then
      return true
    end
    if type(dui.IsModuleEnabled) == "function" then
      local ok, enabled = pcall(dui.IsModuleEnabled, dui, "worldmap")
      if ok and enabled then return true end
    end
    return _G.DragonUIWorldMapBorder ~= nil
  end

  local function ensureWindowedWorldMap(preserveHidden)
    pcall(function()
      local wasShown = WorldMapFrame and WorldMapFrame:IsShown()
      if SetCVar then
        SetCVar("miniWorldMap", "1")
      end
      if WorldMap_ToggleSizeDown and WORLDMAP_SETTINGS and WORLDMAP_WINDOWED_SIZE then
        if WORLDMAP_SETTINGS.size ~= WORLDMAP_WINDOWED_SIZE then
          WorldMap_ToggleSizeDown()
        end
      end
      if BlackoutWorld then
        BlackoutWorld:Hide()
      end
      if preserveHidden and not wasShown and WorldMapFrame and WorldMapFrame:IsShown() then
        WorldMapFrame:Hide()
      end
    end)
  end
  ensureWindowedWorldMap(true)
  if WorldMapFrame and WorldMapFrame.HookScript and not WorldMapFrame.__anillaMapHook then
    WorldMapFrame.__anillaMapHook = true
    WorldMapFrame:HookScript("OnShow", function()
      local duiMap = isDragonWorldMapActive()
      if not duiMap then
        ensureWindowedWorldMap(false)
      end
      pcall(function()
        if UIParent and not UIParent:IsShown() then
          UIParent:Show()
        end
        if BlackoutWorld then
          BlackoutWorld:Hide()
        end
        if duiMap then
          -- 巨龙 UI 现代大地图尺寸由 15_taxi_worldmap.lua 自适应安全等比放大，此处不再强锁 1.0 压小窗口
          return
        end
        if WORLDMAP_SETTINGS and WORLDMAP_WINDOWED_SIZE
          and WORLDMAP_SETTINGS.size == WORLDMAP_WINDOWED_SIZE
        then
          -- 纯原生窗口化大地图按屏幕安全高度自适应放大（默认约 1.50x，由 15_taxi_worldmap.lua 复核对齐）
          local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
          local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
          local mw = (WorldMapFrame.GetWidth and WorldMapFrame:GetWidth()) or 610
          local mh = (WorldMapFrame.GetHeight and WorldMapFrame:GetHeight()) or 430
          local sc = math.min(1.62, math.max(1.42, math.min((uiH - 94) / math.max(300, mh), (uiW - 76) / math.max(400, mw))))
          if WorldMapFrame.SetScale then
            WorldMapFrame:SetScale(sc)
          end
          if not WorldMapFrame:IsUserPlaced() then
            WorldMapFrame:ClearAllPoints()
            WorldMapFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 18)
          end
        end
      end)
    end)
  end

  -- 点击小地图圆面直接走 3.3.5a 官方 ToggleFrame(WorldMapFrame) 开关大地图（有巨龙 UI 时直接展示巨龙大地图）
  if Minimap and Minimap.HookScript and not Minimap.__anillaMapClick then
    Minimap.__anillaMapClick = true
    Minimap:HookScript("OnMouseUp", function(_, btn)
      if ANILLA_EDIT_MODE then return end
      if btn and btn ~= "LeftButton" then return end
      pcall(function()
        if not isDragonWorldMapActive() then
          ensureWindowedWorldMap(true)
        end
        if ToggleFrame and WorldMapFrame then
          ToggleFrame(WorldMapFrame)
        elseif ToggleWorldMap then
          ToggleWorldMap()
        elseif WorldMapFrame then
          if WorldMapFrame:IsShown() then WorldMapFrame:Hide() else WorldMapFrame:Show() end
        end
      end)
    end)
  end

  -- 3. 屏幕顶上方单行性能监控条（帧数 / 延迟 / 功耗 / 温度 / GPU / CPU / 内存，不拦截触控）
  local function getHudFont()
    if GameFontNormal and GameFontNormal.GetFont then
      local f, sz, fl = GameFontNormal:GetFont()
      if f and f ~= "" then return f, sz or 12, fl or "" end
    end
    if ChatFontNormal and ChatFontNormal.GetFont then
      local f, sz, fl = ChatFontNormal:GetFont()
      if f and f ~= "" then return f, sz or 12, fl or "" end
    end
    return "Fonts\\ARKai_T.ttf", 12, ""
  end

  local function ensurePerfBar()
    if AnillaPerfBar then return AnillaPerfBar end
    local bar = CreateFrame("Frame", "AnillaPerfBar", UIParent)
    bar:SetFrameStrata("HIGH")
    bar:SetFrameLevel(90)
    bar:SetHeight(28)
    bar:SetWidth(520)
    bar:SetPoint("TOP", UIParent, "TOP", 0, -4)
    if bar.EnableMouse then bar:EnableMouse(false) end
    if bar.SetBackdrop then
      pcall(function()
        bar:SetBackdrop({
          bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 10,
          insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        bar:SetBackdropColor(0.03, 0.04, 0.06, 0.76)
        bar:SetBackdropBorderColor(0.75, 0.64, 0.39, 0.84)
      end)
    end
    local fs = bar:CreateFontString("AnillaPerfBarText", "OVERLAY")
    local fontPath, _, fontFlags = getHudFont()
    pcall(function() fs:SetFont(fontPath, 14, fontFlags) end)
    fs:SetPoint("CENTER", bar, "CENTER", 0, 0)
    fs:SetTextColor(0.98, 0.96, 0.88, 1.0)
    if fs.SetShadowOffset then fs:SetShadowOffset(1, -1) end
    if fs.SetShadowColor then fs:SetShadowColor(0, 0, 0, 1) end
    fs:SetText("FPS --  |  延迟 --ms  |  正在采集性能数据...")
    bar.text = fs
    bar:Hide()
    AnillaPerfBar = bar
    return bar
  end

  local function refreshPerfUi()
    pcall(function()
      local bar = ensurePerfBar()
      if ANILLA_PERF_ENABLED then
        bar:Show()
      else
        bar:Hide()
      end
      if GameMenuButtonPerfMonitor then
        if ANILLA_PERF_ENABLED then
          GameMenuButtonPerfMonitor:SetText("性能监控：开")
        else
          GameMenuButtonPerfMonitor:SetText("性能监控：关")
        end
      end
      if AnillaUI and AnillaUI.RefreshGameMenu then
        pcall(AnillaUI.RefreshGameMenu)
      end
    end)
  end

  function ANILLA_SET_PERF_TEXT(head, tail)
    pcall(function()
      local bar = ensurePerfBar()
      if not ANILLA_PERF_ENABLED then
        bar:Hide()
        return
      end
      local lat = 0
      if GetNetStats then
        local _, _, ms = GetNetStats()
        lat = math.floor((tonumber(ms) or 0) + 0.5)
      end
      local parts = {}
      if head and head ~= "" then
        parts[#parts + 1] = head
      end
      parts[#parts + 1] = string.format("延迟 %dms", lat)
      if tail and tail ~= "" then
        parts[#parts + 1] = tail
      end
      local line = table.concat(parts, "  |  ")
      bar.text:SetText(line)
      -- 稳定性能条宽度，避免每 0.65 秒因数字微小变化反复 SetWidth 触发 Backdrop 重建与布局重算
      local curW = bar.__anillaFixedW or 0
      if curW <= 0 then
        local maxW = (UIParent and UIParent.GetWidth and UIParent:GetWidth() or 1024) * 0.90
        local wantW = math.min(maxW, 560)
        bar.__anillaFixedW = wantW
        bar:SetWidth(wantW)
      end
      if not bar:IsShown() then
        bar:Show()
      end
    end)
  end

  -- 3b. 视角灵敏度与滑动触发距离设置窗口（ESC 菜单 -> 视角设置）
  local camWidgets = {}
  local function clampNum(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
  end

  local function refreshCameraDialog()
    if camWidgets.sensX then
      camWidgets.sensX.refresh(ANILLA_CAM_SENS_X)
    end
    if camWidgets.sensY then
      camWidgets.sensY.refresh(ANILLA_CAM_SENS_Y)
    end
    if camWidgets.slop then
      camWidgets.slop.refresh(ANILLA_CAM_SLOP)
    end
    if camWidgets.invert then
      camWidgets.invert:SetChecked(ANILLA_CAM_INVERT and 1 or nil)
    end
    if camWidgets.nameplateLos then
      camWidgets.nameplateLos:SetChecked((ANILLA_NAMEPLATE_LOS ~= false) and 1 or nil)
    end
  end

  local function ensureCameraSettingsDialog()
    if AnillaCameraSettingsFrame then
      refreshCameraDialog()
      return AnillaCameraSettingsFrame
    end
    local fontPath, _, fontFlags = getHudFont()
    local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
    local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
    local W = math.min(820, math.max(600, uiW - 96))
    local H = math.min(600, math.max(548, uiH - 56))
    local dlg = CreateFrame("Frame", "AnillaCameraSettingsFrame", UIParent)
    dlg:SetFrameStrata("DIALOG")
    dlg:SetFrameLevel(120)
    dlg:SetWidth(W)
    dlg:SetHeight(H)
    dlg:SetPoint("CENTER", UIParent, "CENTER", 0, 8)
    if dlg.EnableMouse then dlg:EnableMouse(true) end
    if dlg.SetBackdrop then
      pcall(function()
        dlg:SetBackdrop({
          bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
          edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
          tile = true, tileSize = 32, edgeSize = 24,
          insets = { left = 8, right = 8, top = 8, bottom = 8 },
        })
        dlg:SetBackdropColor(0.08, 0.075, 0.07, 0.97)
      end)
    end

    local closeBtn = CreateFrame("Button", "AnillaCamCloseBtn", dlg)
    closeBtn:SetSize(44, 44)
    closeBtn:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", -12, -10)
    closeBtn:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
    closeBtn:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
    closeBtn:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
    closeBtn:SetScript("OnClick", function() dlg:Hide() end)

    local title = dlg:CreateFontString(nil, "OVERLAY")
    pcall(function() title:SetFont(fontPath, 20, "OUTLINE") end)
    title:SetTextColor(1.0, 0.84, 0.12, 1.0)
    title:SetPoint("TOP", dlg, "TOP", 0, -20)
    title:SetText("视角与显示设置")

    local sub = dlg:CreateFontString(nil, "OVERLAY")
    pcall(function() sub:SetFont(fontPath, 14, fontFlags) end)
    sub:SetTextColor(0.84, 0.82, 0.76, 0.95)
    sub:SetPoint("TOP", title, "BOTTOM", 0, -6)
    sub:SetText("调整右侧滑屏转动视角的速度、防误触触发距离与上下方向")

    local function styleBigBtn(b, sz)
      local fs = b.GetFontString and b:GetFontString()
      if fs then
        pcall(fs.SetFont, fs, fontPath, sz or 17, "OUTLINE")
        fs:SetTextColor(1.0, 0.85, 0.14, 1.0)
      end
    end

    local function makeStepperRow(idPrefix, yOffset, label, minV, maxV, stepV, fmtFn, getFn, setFn)
      local lbl = dlg:CreateFontString(nil, "OVERLAY")
      pcall(function() lbl:SetFont(fontPath, 17, "OUTLINE") end)
      lbl:SetTextColor(0.98, 0.94, 0.84, 1.0)
      lbl:SetPoint("TOPLEFT", dlg, "TOPLEFT", 36, yOffset)
      lbl:SetText(label)

      local valFs = dlg:CreateFontString(nil, "OVERLAY")
      pcall(function() valFs:SetFont(fontPath, 18, "OUTLINE") end)
      valFs:SetTextColor(1.0, 0.86, 0.24, 1.0)
      valFs:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", -36, yOffset)

      local minusBtn = CreateFrame("Button", idPrefix .. "MinusBtn", dlg, "UIPanelButtonTemplate")
      minusBtn:SetWidth(58)
      minusBtn:SetHeight(44)
      minusBtn:SetPoint("TOPLEFT", dlg, "TOPLEFT", 36, yOffset - 28)
      minusBtn:SetText("-")
      styleBigBtn(minusBtn, 22)

      local plusBtn = CreateFrame("Button", idPrefix .. "PlusBtn", dlg, "UIPanelButtonTemplate")
      plusBtn:SetWidth(58)
      plusBtn:SetHeight(44)
      plusBtn:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", -36, yOffset - 28)
      plusBtn:SetText("+")
      styleBigBtn(plusBtn, 22)

      local track = CreateFrame("Button", idPrefix .. "TrackBtn", dlg)
      track:SetHeight(32)
      track:SetPoint("LEFT", minusBtn, "RIGHT", 14, 0)
      track:SetPoint("RIGHT", plusBtn, "LEFT", -14, 0)
      if track.SetBackdrop then
        pcall(function()
          track:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
          })
          track:SetBackdropColor(0.05, 0.05, 0.07, 0.95)
          track:SetBackdropBorderColor(0.78, 0.66, 0.40, 0.95)
        end)
      end

      local fill = track:CreateTexture(nil, "ARTWORK")
      fill:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")
      fill:SetVertexColor(0.88, 0.70, 0.26, 0.96)
      fill:SetPoint("TOPLEFT", track, "TOPLEFT", 4, -4)
      fill:SetPoint("BOTTOMLEFT", track, "BOTTOMLEFT", 4, 4)
      fill:SetWidth(60)

      local function refresh(v)
        local c = clampNum(v, minV, maxV)
        valFs:SetText(fmtFn(c))
        local ratio = (c - minV) / math.max(0.0001, maxV - minV)
        local tw = (track.GetWidth and track:GetWidth()) or (W - 216)
        if tw < 80 then tw = W - 216 end
        fill:SetWidth(math.max(6, (tw - 8) * ratio))
      end

      minusBtn:SetScript("OnClick", function()
        local nv = clampNum(getFn() - stepV, minV, maxV)
        setFn(nv)
        refresh(nv)
      end)
      plusBtn:SetScript("OnClick", function()
        local nv = clampNum(getFn() + stepV, minV, maxV)
        setFn(nv)
        refresh(nv)
      end)
      track:SetScript("OnClick", function(self)
        pcall(function()
          if not GetCursorPosition or not self.GetLeft or not self.GetWidth then return end
          local cx = GetCursorPosition()
          local sc = (self.GetEffectiveScale and self:GetEffectiveScale()) or 1
          local left = self:GetLeft()
          local width = self:GetWidth()
          if left and width and width > 1 then
            local ratio = clampNum(((cx / sc) - left) / width, 0, 1)
            local raw = minV + ratio * (maxV - minV)
            local snapped = minV + math.floor((raw - minV) / stepV + 0.5) * stepV
            local nv = clampNum(snapped, minV, maxV)
            setFn(nv)
            refresh(nv)
          end
        end)
      end)

      refresh(getFn())
      return { refresh = refresh }
    end

    camWidgets.sensX = makeStepperRow(
      "AnillaCamSensX",
      -80,
      "水平灵敏度（左右转向速度）",
      0.2, 3.0, 0.1,
      function(v) return string.format("%.1fx", v) end,
      function() return ANILLA_CAM_SENS_X end,
      function(v) ANILLA_CAM_SENS_X = math.floor(v * 10 + 0.5) / 10 end
    )
    camWidgets.sensY = makeStepperRow(
      "AnillaCamSensY",
      -170,
      "垂直灵敏度（上下俯仰速度）",
      0.2, 3.0, 0.1,
      function(v) return string.format("%.1fx", v) end,
      function() return ANILLA_CAM_SENS_Y end,
      function(v) ANILLA_CAM_SENS_Y = math.floor(v * 10 + 0.5) / 10 end
    )
    camWidgets.slop = makeStepperRow(
      "AnillaCamSlop",
      -260,
      "滑动触发距离（越小越跟手，越大防误触）",
      4, 48, 2,
      function(v) return string.format("%d px", math.floor(v + 0.5)) end,
      function() return ANILLA_CAM_SLOP end,
      function(v) ANILLA_CAM_SLOP = math.floor(v + 0.5) end
    )

    -- 整行大触控开关卡片（反转上下滑动方向）
    local invRow = CreateFrame("Button", "AnillaCamInvertRow", dlg)
    invRow:SetPoint("TOPLEFT", dlg, "TOPLEFT", 36, -356)
    invRow:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", -36, -356)
    invRow:SetHeight(50)
    if invRow.SetBackdrop then
      pcall(function()
        invRow:SetBackdrop({
          bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 12,
          insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        invRow:SetBackdropColor(0.09, 0.085, 0.08, 0.95)
        invRow:SetBackdropBorderColor(0.54, 0.48, 0.38, 0.95)
      end)
    end

    local invCheck = CreateFrame("CheckButton", "AnillaCamInvertCheck", invRow, "UICheckButtonTemplate")
    invCheck:SetSize(36, 36)
    invCheck:SetPoint("LEFT", invRow, "LEFT", 12, 0)
    invCheck:SetChecked(ANILLA_CAM_INVERT and 1 or nil)
    invCheck:SetScript("OnClick", function(self)
      ANILLA_CAM_INVERT = self:GetChecked() and true or false
    end)
    local invText = _G["AnillaCamInvertCheckText"]
    if invText then
      pcall(invText.SetFont, invText, fontPath, 16, "OUTLINE")
      invText:SetTextColor(0.98, 0.94, 0.84, 1.0)
      invText:SetText("  反转上下滑动视角方向")
    else
      local fs = invRow:CreateFontString(nil, "OVERLAY")
      pcall(function() fs:SetFont(fontPath, 16, "OUTLINE") end)
      fs:SetTextColor(0.98, 0.94, 0.84, 1.0)
      fs:SetPoint("LEFT", invCheck, "RIGHT", 10, 0)
      fs:SetText("反转上下滑动视角方向")
    end
    invRow:SetScript("OnClick", function()
      ANILLA_CAM_INVERT = not ANILLA_CAM_INVERT
      invCheck:SetChecked(ANILLA_CAM_INVERT and 1 or nil)
    end)
    camWidgets.invert = invCheck

    -- 整行大触控开关卡片（姓名板防穿墙遮挡）
    local losRow = CreateFrame("Button", "AnillaNameplateLosRow", dlg)
    losRow:SetPoint("TOPLEFT", dlg, "TOPLEFT", 36, -420)
    losRow:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", -36, -420)
    losRow:SetHeight(50)
    if losRow.SetBackdrop then
      pcall(function()
        losRow:SetBackdrop({
          bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 12,
          insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        losRow:SetBackdropColor(0.09, 0.085, 0.08, 0.95)
        losRow:SetBackdropBorderColor(0.54, 0.48, 0.38, 0.95)
      end)
    end

    local losCheck = CreateFrame("CheckButton", "AnillaNameplateLosCheck", losRow, "UICheckButtonTemplate")
    losCheck:SetSize(36, 36)
    losCheck:SetPoint("LEFT", losRow, "LEFT", 12, 0)
    losCheck:SetChecked((ANILLA_NAMEPLATE_LOS ~= false) and 1 or nil)
    losCheck:SetScript("OnClick", function(self)
      ANILLA_NAMEPLATE_LOS = self:GetChecked() and true or false
    end)
    local losText = _G["AnillaNameplateLosCheckText"]
    if losText then
      pcall(losText.SetFont, losText, fontPath, 16, "OUTLINE")
      losText:SetTextColor(0.98, 0.94, 0.84, 1.0)
      losText:SetText("  姓名板防穿墙遮挡（隐藏隔墙/隔山/隔房血条）")
    else
      local fs = losRow:CreateFontString(nil, "OVERLAY")
      pcall(function() fs:SetFont(fontPath, 16, "OUTLINE") end)
      fs:SetTextColor(0.98, 0.94, 0.84, 1.0)
      fs:SetPoint("LEFT", losCheck, "RIGHT", 10, 0)
      fs:SetText("姓名板防穿墙遮挡（隐藏隔墙/隔山/隔房血条）")
    end
    losRow:SetScript("OnClick", function()
      ANILLA_NAMEPLATE_LOS = not (ANILLA_NAMEPLATE_LOS ~= false)
      losCheck:SetChecked((ANILLA_NAMEPLATE_LOS ~= false) and 1 or nil)
    end)
    camWidgets.nameplateLos = losCheck

    local resetBtn = CreateFrame("Button", "AnillaCamResetBtn", dlg, "UIPanelButtonTemplate")
    resetBtn:SetWidth(240)
    resetBtn:SetHeight(48)
    resetBtn:SetPoint("BOTTOMRIGHT", dlg, "BOTTOM", -16, 22)
    resetBtn:SetText("恢 复 默 认")
    styleBigBtn(resetBtn, 17)
    resetBtn:SetScript("OnClick", function()
      ANILLA_CAM_SENS_X = 1.0
      ANILLA_CAM_SENS_Y = 1.0
      ANILLA_CAM_SLOP = 16
      ANILLA_CAM_INVERT = false
      ANILLA_NAMEPLATE_LOS = true
      refreshCameraDialog()
    end)

    local doneBtn = CreateFrame("Button", "AnillaCamDoneBtn", dlg, "UIPanelButtonTemplate")
    doneBtn:SetWidth(240)
    doneBtn:SetHeight(48)
    doneBtn:SetPoint("BOTTOMLEFT", dlg, "BOTTOM", 16, 22)
    doneBtn:SetText("完 成")
    styleBigBtn(doneBtn, 18)
    doneBtn:SetScript("OnClick", function()
      dlg:Hide()
    end)

    if UISpecialFrames then table.insert(UISpecialFrames, "AnillaCameraSettingsFrame") end
    dlg:Hide()
    AnillaCameraSettingsFrame = dlg
    return dlg
  end

  -- 3b2. 画质与性能设置窗口（纯移动端三页签 + 原生 Slider 零劫持直拖 + 拖拽自动半透视预览）
  local gfxWidgets = {}
  local gfxSuppressSlider = false

  local ENH_PRESETS = {
    [0] = { water = 0.00, waterRefl = 0.00, fog = 0.00, rainFog = 0.00, rainFogH = 0.00, scatter = 0.00, wet = 0.00, night = 0.00, lights = 0.00, tonemap = 0.00, vibrance = 0.00, sky = 0.00, clouds = 0.00, storm = 0.00, foliage = 0.00, window = 0.00, sharpen = 0.00, motes = 0.00, godRays = 0.00 },
    [1] = { water = 0.70, waterRefl = 0.00, fog = 0.60, rainFog = 0.55, rainFogH = 0.45, scatter = 0.55, wet = 0.55, night = 0.35, lights = 0.75, tonemap = 0.60, vibrance = 0.40, sky = 0.75, clouds = 0.50, storm = 0.65, foliage = 0.55, window = 0.70, sharpen = 0.55, motes = 0.00, godRays = 0.00 },
    [2] = { water = 0.85, waterRefl = 0.00, fog = 0.75, rainFog = 0.70, rainFogH = 0.50, scatter = 0.70, wet = 0.80, night = 0.45, lights = 1.00, tonemap = 0.70, vibrance = 0.50, sky = 0.85, clouds = 0.80, storm = 0.85, foliage = 0.85, window = 0.85, sharpen = 0.55, motes = 0.75, godRays = 0.00 },
    [3] = { water = 1.00, waterRefl = 1.00, fog = 1.00, rainFog = 0.85, rainFogH = 0.60, scatter = 1.00, wet = 1.00, night = 0.80, lights = 1.25, tonemap = 0.90, vibrance = 0.65, sky = 1.00, clouds = 1.00, storm = 1.00, foliage = 1.00, window = 1.00, sharpen = 0.70, motes = 1.00, godRays = 0.85 },
  }

  local function approxEq(a, b)
    return math.abs((tonumber(a) or 0) - (tonumber(b) or 0)) < 0.015
  end

  local function inferEnhPreset()
    for idx = 0, 3 do
      local p = ENH_PRESETS[idx]
      if approxEq(ANILLA_GFX_ENH_WATER, p.water)
        and approxEq(ANILLA_GFX_ENH_WATER_REFL, p.waterRefl)
        and approxEq(ANILLA_GFX_ENH_FOG, p.fog)
        and approxEq(ANILLA_GFX_ENH_RAIN_FOG, p.rainFog)
        and approxEq(ANILLA_GFX_ENH_RAIN_FOG_H, p.rainFogH)
        and approxEq(ANILLA_GFX_ENH_SCATTER, p.scatter)
        and approxEq(ANILLA_GFX_ENH_WET, p.wet)
        and approxEq(ANILLA_GFX_ENH_NIGHT, p.night)
        and approxEq(ANILLA_GFX_ENH_LIGHTS, p.lights)
        and approxEq(ANILLA_GFX_ENH_TONEMAP, p.tonemap)
        and approxEq(ANILLA_GFX_ENH_VIBRANCE, p.vibrance)
        and approxEq(ANILLA_GFX_ENH_SKY, p.sky)
        and approxEq(ANILLA_GFX_ENH_CLOUDS, p.clouds)
        and approxEq(ANILLA_GFX_ENH_STORM, p.storm)
        and approxEq(ANILLA_GFX_ENH_FOLIAGE, p.foliage)
        and approxEq(ANILLA_GFX_ENH_WINDOW, p.window)
        and approxEq(ANILLA_GFX_ENH_SHARPEN, p.sharpen)
        and approxEq(ANILLA_GFX_ENH_MOTES, p.motes)
        and approxEq(ANILLA_GFX_ENH_GODRAYS, p.godRays)
      then
        return idx
      end
    end
    return 4
  end

  local function inferPerfPreset()
    local rs = tonumber(ANILLA_GFX_RENDER_SCALE) or 0.75
    local fc = tonumber(ANILLA_GFX_FARCLIP) or 350
    local fps = tonumber(ANILLA_GFX_FPS_CAP) or 60
    local pt = tonumber(ANILLA_GFX_PARTICLE) or 0.7
    local cl = tonumber(ANILLA_GFX_CLUTTER) or 0
    local sh = tonumber(ANILLA_GFX_SHADOW) or 0
    local mip = tonumber(ANILLA_GFX_BASE_MIP) or 0
    local fl = tonumber(ANILLA_GFX_TEX_FILTER) or 0
    local vm = tonumber(ANILLA_GFX_VSYNC_MODE) or 0
    if approxEq(rs, 0.60) and math.abs(fc - 250) < 2 and fps == 45 and approxEq(pt, 0.4) and cl == 0 and sh == 0 and mip == 1 and fl == 0 and vm == 0 and ANILLA_GFX_DRS then
      return 0
    elseif approxEq(rs, 0.75) and math.abs(fc - 350) < 2 and fps == 60 and approxEq(pt, 0.7) and cl == 0 and sh == 0 and mip == 0 and fl == 0 and vm == 0 and not ANILLA_GFX_DRS then
      return 1
    elseif approxEq(rs, 0.85) and math.abs(fc - 500) < 2 and fps == 60 and approxEq(pt, 1.0) and cl == 1 and sh == 0 and mip == 0 and fl == 2 and vm == 1 and not ANILLA_GFX_DRS then
      return 2
    end
    return -1
  end

  local function fpsCapToIdx(cap)
    local c = tonumber(cap) or 60
    if c == 0 then return 3
    elseif c <= 37 then return 0
    elseif c <= 52 then return 1
    else return 2 end
  end

  local function idxToFpsCap(idx)
    local i = math.floor((tonumber(idx) or 2) + 0.5)
    if i <= 0 then return 30
    elseif i == 1 then return 45
    elseif i == 2 then return 60
    else return 0 end
  end

  local function stylePillBtn(btn, active)
    if not btn then return end
    if btn.SetBackdropColor then
      if active then
        btn:SetBackdropColor(0.32, 0.23, 0.08, 0.96)
        btn:SetBackdropBorderColor(0.98, 0.82, 0.34, 1.0)
      else
        btn:SetBackdropColor(0.09, 0.10, 0.14, 0.92)
        btn:SetBackdropBorderColor(0.42, 0.36, 0.24, 0.82)
      end
    end
    if btn.__labelFs then
      if active then
        btn.__labelFs:SetTextColor(1.0, 0.92, 0.56, 1.0)
      else
        btn.__labelFs:SetTextColor(0.84, 0.82, 0.76, 0.94)
      end
    end
  end

  local function updateGfxPeekVisual(draggingRow)
    local dlg = gfxWidgets.dlg
    if not dlg then return end
    local peek = (draggingRow ~= nil) or (ANILLA_GFX_PEEK_LOCKED and true or false)
    if dlg.SetBackdropColor then
      if peek then
        dlg:SetBackdropColor(0.04, 0.04, 0.06, 0.22)
        dlg:SetBackdropBorderColor(0.82, 0.68, 0.38, 0.36)
      else
        dlg:SetBackdropColor(0.05, 0.05, 0.08, 0.94)
        dlg:SetBackdropBorderColor(0.82, 0.68, 0.38, 0.96)
      end
    end
    if gfxWidgets.allSliderRows then
      for _, row in ipairs(gfxWidgets.allSliderRows) do
        if draggingRow ~= nil then
          row:SetAlpha(row == draggingRow and 1.0 or 0.34)
        elseif ANILLA_GFX_PEEK_LOCKED then
          row:SetAlpha(0.86)
        else
          row:SetAlpha(1.0)
        end
      end
    end
    if gfxWidgets.chromeParts then
      local a = (draggingRow ~= nil) and 0.32 or (ANILLA_GFX_PEEK_LOCKED and 0.72 or 1.0)
      for _, f in ipairs(gfxWidgets.chromeParts) do
        if f and f.SetAlpha then f:SetAlpha(a) end
      end
    end
    stylePillBtn(gfxWidgets.peekBtn, ANILLA_GFX_PEEK_LOCKED and true or false)
  end

  local function fmtClockMin(m)
    local mm = math.floor((tonumber(m) or 0) + 0.5) % 1440
    return string.format("%02d:%02d", math.floor(mm / 60), mm % 60)
  end

  local function refreshGraphicsDialog()
    ANILLA_GFX_ENH_PRESET = inferEnhPreset()
    local rawTab = tonumber(ANILLA_GFX_ACTIVE_TAB) or 1
    local activeTab = (rawTab == 2 and 2) or (rawTab == 3 and 3) or 1

    if gfxWidgets.tab1Pane then
      if activeTab == 1 then gfxWidgets.tab1Pane:Show() else gfxWidgets.tab1Pane:Hide() end
    end
    if gfxWidgets.tab2Pane then
      if activeTab == 2 then gfxWidgets.tab2Pane:Show() else gfxWidgets.tab2Pane:Hide() end
    end
    if gfxWidgets.tab3Pane then
      if activeTab == 3 then gfxWidgets.tab3Pane:Show() else gfxWidgets.tab3Pane:Hide() end
    end
    if gfxWidgets.tabBtns then
      for idx = 1, 3 do
        stylePillBtn(gfxWidgets.tabBtns[idx], activeTab == idx)
        if gfxWidgets.tabLines and gfxWidgets.tabLines[idx] then
          if activeTab == idx then gfxWidgets.tabLines[idx]:Show() else gfxWidgets.tabLines[idx]:Hide() end
        end
      end
    end

    -- Tab 1 预设高亮与状态徽章（4 档预设：原版复古 / 省电氛围 / 均衡电影 / 极致大片）
    if gfxWidgets.enhPresetBtns then
      for idx = 0, 3 do
        stylePillBtn(gfxWidgets.enhPresetBtns[idx], ANILLA_GFX_ENH_PRESET == idx)
      end
    end
    if gfxWidgets.enhBadgeFs then
      local ep = ANILLA_GFX_ENH_PRESET
      local lbl = (ep == 0 and "原版复古")
        or (ep == 1 and "省电氛围")
        or (ep == 2 and "均衡电影")
        or (ep == 3 and "极致大片")
        or "自定义"
      gfxWidgets.enhBadgeFs:SetText("当前：" .. lbl)
    end

    -- Tab 2 天气/时间/时间流逝按钮高亮
    local wMode = tonumber(ANILLA_ENV_WEATHER_MODE) or 0
    if gfxWidgets.weatherBtns then
      for idx = 0, 5 do
        stylePillBtn(gfxWidgets.weatherBtns[idx], wMode == idx)
      end
    end
    local tFollow = ANILLA_ENV_TIME_FOLLOW and true or false
    local tSpeed = tonumber(ANILLA_ENV_TIME_SPEED) or 0
    local showMin = (tFollow or tSpeed > 0) and (tonumber(ANILLA_ENV_LIVE_CLOCK_MIN) or 720) or (tonumber(ANILLA_ENV_TIME_MINUTE) or 720)
    if gfxWidgets.timePresetBtns then
      stylePillBtn(gfxWidgets.timePresetBtns.sys, tFollow)
      stylePillBtn(gfxWidgets.timePresetBtns.dawn, (not tFollow) and tSpeed == 0 and math.abs(showMin - 375) <= 15)
      stylePillBtn(gfxWidgets.timePresetBtns.noon, (not tFollow) and tSpeed == 0 and math.abs(showMin - 720) <= 15)
      stylePillBtn(gfxWidgets.timePresetBtns.dusk, (not tFollow) and tSpeed == 0 and math.abs(showMin - 1245) <= 15)
      stylePillBtn(gfxWidgets.timePresetBtns.night, (not tFollow) and tSpeed == 0 and (showMin <= 45 or showMin >= 1410))
    end
    if gfxWidgets.timeSpeedBtns then
      for _, def in ipairs(gfxWidgets.timeSpeedBtns) do
        local on = (def.speed == 0 and (tFollow or tSpeed < 0.5))
          or (def.speed > 0 and (not tFollow) and math.abs(tSpeed - def.speed) < 1)
        stylePillBtn(def.btn, on)
      end
    end

    -- Tab 3 性能预设高亮
    local perfP = inferPerfPreset()
    if gfxWidgets.perfPresetBtns then
      for idx = 0, 2 do
        stylePillBtn(gfxWidgets.perfPresetBtns[idx], perfP == idx)
      end
    end

    -- 刷新全部原生 Slider
    gfxSuppressSlider = true
    if gfxWidgets.enhWater then gfxWidgets.enhWater.refresh(ANILLA_GFX_ENH_WATER) end
    if gfxWidgets.enhWaterRefl then gfxWidgets.enhWaterRefl.refresh(ANILLA_GFX_ENH_WATER_REFL) end
    if gfxWidgets.enhFog then gfxWidgets.enhFog.refresh(ANILLA_GFX_ENH_FOG) end
    if gfxWidgets.enhScatter then gfxWidgets.enhScatter.refresh(ANILLA_GFX_ENH_SCATTER) end
    if gfxWidgets.enhWet then gfxWidgets.enhWet.refresh(ANILLA_GFX_ENH_WET) end
    if gfxWidgets.enhNight then gfxWidgets.enhNight.refresh(ANILLA_GFX_ENH_NIGHT) end
    if gfxWidgets.enhLights then gfxWidgets.enhLights.refresh(ANILLA_GFX_ENH_LIGHTS) end
    if gfxWidgets.enhTonemap then gfxWidgets.enhTonemap.refresh(ANILLA_GFX_ENH_TONEMAP) end
    if gfxWidgets.enhVibrance then gfxWidgets.enhVibrance.refresh(ANILLA_GFX_ENH_VIBRANCE) end
    if gfxWidgets.enhSky then gfxWidgets.enhSky.refresh(ANILLA_GFX_ENH_SKY) end
    if gfxWidgets.enhClouds then gfxWidgets.enhClouds.refresh(ANILLA_GFX_ENH_CLOUDS) end
    if gfxWidgets.enhStorm then gfxWidgets.enhStorm.refresh(ANILLA_GFX_ENH_STORM) end
    if gfxWidgets.enhFoliage then gfxWidgets.enhFoliage.refresh(ANILLA_GFX_ENH_FOLIAGE) end
    if gfxWidgets.enhWindow then gfxWidgets.enhWindow.refresh(ANILLA_GFX_ENH_WINDOW) end
    if gfxWidgets.enhSharpen then gfxWidgets.enhSharpen.refresh(ANILLA_GFX_ENH_SHARPEN) end
    if gfxWidgets.enhMotes then gfxWidgets.enhMotes.refresh(ANILLA_GFX_ENH_MOTES) end
    if gfxWidgets.enhGodRays then gfxWidgets.enhGodRays.refresh(ANILLA_GFX_ENH_GODRAYS) end
    if gfxWidgets.enhRainFog then gfxWidgets.enhRainFog.refresh(ANILLA_GFX_ENH_RAIN_FOG) end
    if gfxWidgets.enhRainFogH then gfxWidgets.enhRainFogH.refresh(ANILLA_GFX_ENH_RAIN_FOG_H) end
    if gfxWidgets.envClutterBtn then
      local c = tonumber(ANILLA_GFX_CLUTTER) or 0
      local txt = (c == 0 and "地表草丛：关") or (c == 1 and "地表草丛：中") or "地表草丛：高"
      gfxWidgets.envClutterBtn:SetText(txt)
      stylePillBtn(gfxWidgets.envClutterBtn, c > 0)
    end
    if gfxWidgets.envFootFs then
      local c = tonumber(ANILLA_GFX_CLUTTER) or 0
      if (tonumber(ANILLA_GFX_ENH_FOLIAGE) or 0) > 0.05 and c == 0 then
        gfxWidgets.envFootFs:SetTextColor(1.0, 0.86, 0.36, 0.96)
        gfxWidgets.envFootFs:SetText("当前地表草丛已关（仅树冠随风）；点右侧按钮一键开启草丛，体验麦浪与踩草回弹。")
      else
        gfxWidgets.envFootFs:SetTextColor(0.76, 0.78, 0.82, 0.92)
        gfxWidgets.envFootFs:SetText("提示：时间流逝与手动天气仅改变本地视觉与氛围音效，随时点「按系统」恢复。")
      end
    end
    if gfxWidgets.envTimeSlider then gfxWidgets.envTimeSlider.refresh(showMin) end
    if gfxWidgets.renderScale then gfxWidgets.renderScale.refresh(ANILLA_GFX_RENDER_SCALE) end
    if gfxWidgets.farclip then gfxWidgets.farclip.refresh(ANILLA_GFX_FARCLIP) end
    if gfxWidgets.particle then gfxWidgets.particle.refresh(ANILLA_GFX_PARTICLE) end
    if gfxWidgets.fpsSlider then gfxWidgets.fpsSlider.refresh(fpsCapToIdx(ANILLA_GFX_FPS_CAP)) end
    gfxSuppressSlider = false

    -- 刷新 Tab 3 下半区 8 个双行档位按钮
    if gfxWidgets.clutterBtn then
      local c = tonumber(ANILLA_GFX_CLUTTER) or 0
      gfxWidgets.clutterBtn.setVal((c == 0 and "关") or (c == 1 and "中") or "高", c > 0)
    end
    if gfxWidgets.shadowBtn then
      local sh = tonumber(ANILLA_GFX_SHADOW) or 0
      gfxWidgets.shadowBtn.setVal((sh == 0 and "关(省电)") or (sh == 1 and "低") or "中", sh > 0)
    end
    if gfxWidgets.mipBtn then
      local m = tonumber(ANILLA_GFX_BASE_MIP) or 0
      gfxWidgets.mipBtn.setVal(m == 1 and "省显存" or "高清", m == 0)
    end
    if gfxWidgets.filterBtn then
      local fl = tonumber(ANILLA_GFX_TEX_FILTER) or 0
      gfxWidgets.filterBtn.setVal((fl == 0 and "双线性") or (fl == 1 and "三线性") or (fl == 2 and "2x过滤") or "4x过滤", fl > 0)
    end
    if gfxWidgets.texMaxBtn then
      local td = tonumber(ANILLA_GFX_TEX_MAX_DIM) or 0
      gfxWidgets.texMaxBtn.setVal(td == 0 and "原画" or (td .. "px"), td == 0 or td >= 1024)
    end
    if gfxWidgets.glowBtn then
      gfxWidgets.glowBtn.setVal(ANILLA_GFX_GLOW and "开" or "关", ANILLA_GFX_GLOW and true or false)
    end
    if gfxWidgets.vsyncBtn then
      local vm = tonumber(ANILLA_GFX_VSYNC_MODE) or 0
      gfxWidgets.vsyncBtn.setVal((vm == 0 and "三缓冲") or (vm == 1 and "关(极速)") or "标准", vm ~= 2)
    end
    if gfxWidgets.drsBtn then
      gfxWidgets.drsBtn.setVal(ANILLA_GFX_DRS and "开" or "关", ANILLA_GFX_DRS and true or false)
    end

    if gfxWidgets.resetBtn then
      gfxWidgets.resetBtn:SetText(
        (activeTab == 1 and "重置画面增强")
        or (activeTab == 2 and "恢复系统天时")
        or "重置基础性能"
      )
    end

    if gfxWidgets.hintFs then
      local boot = ANILLA_GFX_BOOT_TEX_MAX
      if activeTab == 3 and boot ~= nil and boot ~= (tonumber(ANILLA_GFX_TEX_MAX_DIM) or 0) then
        gfxWidgets.hintFs:SetTextColor(1.0, 0.84, 0.28, 1.0)
        gfxWidgets.hintFs:SetText("* 贴图上限已保存，重启客户端后生效；其余项已立即生效")
      elseif activeTab == 2 then
        gfxWidgets.hintFs:SetTextColor(0.76, 0.78, 0.82, 0.92)
        gfxWidgets.hintFs:SetText("点击天气/时刻即刻生效 · 点「按系统」恢复世界原版节奏")
      elseif activeTab == 1 then
        gfxWidgets.hintFs:SetTextColor(0.76, 0.78, 0.82, 0.92)
        gfxWidgets.hintFs:SetText("按住滑块左右拖动实时预览 · 拖拽时面板自动半透明")
      else
        gfxWidgets.hintFs:SetTextColor(0.76, 0.78, 0.82, 0.92)
        gfxWidgets.hintFs:SetText("带 * 项重启客户端后生效，其余调节实时生效并自动保存")
      end
    end

    updateGfxPeekVisual(nil)
  end

  function ANILLA_SET_CLOCK_MINUTE(liveMin)
    local m = tonumber(liveMin)
    if not m then return end
    ANILLA_ENV_LIVE_CLOCK_MIN = math.floor(m) % 1440
    if AnillaGraphicsSettingsFrame and AnillaGraphicsSettingsFrame:IsShown()
      and tonumber(ANILLA_GFX_ACTIVE_TAB) == 2
      and (ANILLA_ENV_TIME_FOLLOW or (tonumber(ANILLA_ENV_TIME_SPEED) or 0) > 0)
      and gfxWidgets.envTimeSlider
    then
      gfxSuppressSlider = true
      gfxWidgets.envTimeSlider.refresh(ANILLA_ENV_LIVE_CLOCK_MIN)
      gfxSuppressSlider = false
    end
  end

  local function ensureGraphicsSettingsDialog()
    if AnillaGraphicsSettingsFrame then
      refreshGraphicsDialog()
      return AnillaGraphicsSettingsFrame
    end
    local fontPath, _, fontFlags = getHudFont()
    local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 1365
    local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 768
    local W = 1024
    local H = 664
    local dlg = CreateFrame("Frame", "AnillaGraphicsSettingsFrame", UIParent)
    dlg:SetFrameStrata("DIALOG")
    dlg:SetFrameLevel(122)
    dlg:SetWidth(W)
    dlg:SetHeight(H)
    dlg:SetPoint("CENTER", UIParent, "CENTER", 0, 2)
    if dlg.SetScale then
      local fitScale = math.min(1.0, (uiH - 36) / H, (uiW - 48) / W)
      if fitScale < 0.999 then
        dlg:SetScale(math.max(0.72, fitScale))
      end
    end
    if dlg.EnableMouse then dlg:EnableMouse(true) end
    if dlg.SetBackdrop then
      pcall(function()
        dlg:SetBackdrop({
          bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
          edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
          tile = true, tileSize = 32, edgeSize = 24,
          insets = { left = 8, right = 8, top = 8, bottom = 8 },
        })
        dlg:SetBackdropColor(0.05, 0.05, 0.08, 0.94)
        dlg:SetBackdropBorderColor(0.82, 0.68, 0.38, 0.96)
      end)
    end

    gfxWidgets.dlg = dlg
    gfxWidgets.allSliderRows = {}
    gfxWidgets.chromeParts = {}

    local function styleGfxStdBtn(b, sz)
      local fs = b.GetFontString and b:GetFontString()
      if fs then
        pcall(fs.SetFont, fs, fontPath, sz or 16, "OUTLINE")
        fs:SetTextColor(1.0, 0.86, 0.22, 1.0)
      end
    end

    local function makePillBtn(name, parent, w, h, label, onClick, fontSize)
      local b = CreateFrame("Button", name, parent)
      b:SetWidth(w)
      b:SetHeight(h)
      if b.EnableMouse then b:EnableMouse(true) end
      if b.SetBackdrop then
        pcall(function()
          b:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 10,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
          })
        end)
      end
      local fs = b:CreateFontString(nil, "OVERLAY")
      pcall(function() fs:SetFont(fontPath, fontSize or 15, fontFlags) end)
      fs:SetPoint("CENTER", b, "CENTER", 0, 0)
      fs:SetText(label)
      b.__labelFs = fs
      stylePillBtn(b, false)
      b:SetScript("OnClick", onClick)
      return b
    end

    -- 顶部标题栏 + 透视预览 + 关闭按钮
    local title = dlg:CreateFontString(nil, "OVERLAY")
    pcall(function() title:SetFont(fontPath, 20, "OUTLINE") end)
    title:SetTextColor(1.0, 0.85, 0.30, 1.0)
    title:SetPoint("TOP", dlg, "TOP", 0, -16)
    title:SetText("画质与性能")
    table.insert(gfxWidgets.chromeParts, title)

    local closeBtn = CreateFrame("Button", "AnillaGfxCloseBtn", dlg, "UIPanelButtonTemplate")
    closeBtn:SetWidth(38)
    closeBtn:SetHeight(38)
    closeBtn:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", -18, -12)
    closeBtn:SetText("×")
    styleGfxStdBtn(closeBtn, 19)
    closeBtn:SetScript("OnClick", function()
      ANILLA_GFX_PEEK_LOCKED = false
      dlg:Hide()
    end)

    local peekBtn = makePillBtn("AnillaGfxPeekBtn", dlg, 118, 38, "透视预览", function()
      ANILLA_GFX_PEEK_LOCKED = not ANILLA_GFX_PEEK_LOCKED
      updateGfxPeekVisual(nil)
    end, 15)
    peekBtn:SetPoint("RIGHT", closeBtn, "LEFT", -10, 0)
    gfxWidgets.peekBtn = peekBtn

    -- 三页签栏（记住上次停留页签：光影水体 / 天空与天时 / 性能与基础）
    local tabBar = CreateFrame("Frame", "AnillaGfxTabBar", dlg)
    tabBar:SetWidth(964)
    tabBar:SetHeight(44)
    tabBar:SetPoint("TOP", dlg, "TOP", 0, -56)
    table.insert(gfxWidgets.chromeParts, tabBar)

    gfxWidgets.tabBtns = {}
    gfxWidgets.tabLines = {}
    local tabDefs = {
      { idx = 1, name = "AnillaGfxTab1Btn", label = "光影与水体", x = 0 },
      { idx = 2, name = "AnillaGfxTab2Btn", label = "天空与天时", x = 326 },
      { idx = 3, name = "AnillaGfxTab3Btn", label = "性能与基础", x = 652 },
    }
    for _, td in ipairs(tabDefs) do
      local tb = makePillBtn(td.name, tabBar, 312, 40, td.label, function()
        ANILLA_GFX_ACTIVE_TAB = td.idx
        refreshGraphicsDialog()
      end, 16)
      tb:SetPoint("LEFT", tabBar, "LEFT", td.x, 0)
      local tl = tb:CreateTexture(nil, "OVERLAY")
      tl:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")
      tl:SetVertexColor(1.0, 0.84, 0.28, 1.0)
      tl:SetHeight(3)
      tl:SetPoint("BOTTOMLEFT", tb, "BOTTOMLEFT", 6, 2)
      tl:SetPoint("BOTTOMRIGHT", tb, "BOTTOMRIGHT", -6, 2)
      gfxWidgets.tabBtns[td.idx] = tb
      gfxWidgets.tabLines[td.idx] = tl
    end

    -- 通用原生 Slider 构造器：命中 `FrameKind::Slider` 触发 `ui_direct_drag` 零劫持左右直拖
    local function makeTouchSlider(parent, idPrefix, xOffset, yOffset, width, label, minV, maxV, stepV, fmtFn, getFn, setFn, onChanged, compact)
      local rowH = compact and 56 or 72
      local btnY = compact and -22 or -26
      local btnH = compact and 32 or 34
      local row = CreateFrame("Frame", idPrefix .. "Row", parent)
      row:SetWidth(width)
      row:SetHeight(rowH)
      row:SetPoint("TOPLEFT", parent, "TOPLEFT", xOffset, yOffset)
      table.insert(gfxWidgets.allSliderRows, row)

      local lbl = row:CreateFontString(nil, "OVERLAY")
      pcall(function() lbl:SetFont(fontPath, compact and 14 or 15, fontFlags) end)
      lbl:SetTextColor(0.96, 0.93, 0.84, 1.0)
      lbl:SetPoint("TOPLEFT", row, "TOPLEFT", 2, 0)
      lbl:SetText(label)

      local valFs = row:CreateFontString(nil, "OVERLAY")
      pcall(function() valFs:SetFont(fontPath, compact and 14 or 15, fontFlags) end)
      valFs:SetTextColor(1.0, 0.85, 0.30, 1.0)
      valFs:SetPoint("TOPRIGHT", row, "TOPRIGHT", -2, 0)

      local refresh

      local minusBtn = makePillBtn(idPrefix .. "MinusBtn", row, 38, btnH, "-", function()
        local raw = (tonumber(getFn()) or minV) - stepV
        local snapped = minV + math.floor((raw - minV) / stepV + 0.5) * stepV
        local nv = clampNum(snapped, minV, maxV)
        setFn(nv)
        if refresh then refresh(nv) end
        if onChanged then onChanged(nv) end
      end, 18)
      minusBtn:SetPoint("TOPLEFT", row, "TOPLEFT", 0, btnY)

      local plusBtn = makePillBtn(idPrefix .. "PlusBtn", row, 38, btnH, "+", function()
        local raw = (tonumber(getFn()) or minV) + stepV
        local snapped = minV + math.floor((raw - minV) / stepV + 0.5) * stepV
        local nv = clampNum(snapped, minV, maxV)
        setFn(nv)
        if refresh then refresh(nv) end
        if onChanged then onChanged(nv) end
      end, 18)
      plusBtn:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, btnY)

      local trackW = width - 92
      local trackBg = CreateFrame("Frame", idPrefix .. "TrackBg", row)
      trackBg:SetWidth(trackW)
      trackBg:SetHeight(18)
      trackBg:SetPoint("LEFT", minusBtn, "RIGHT", 8, 0)
      if trackBg.SetBackdrop then
        pcall(function()
          trackBg:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 10,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
          })
          trackBg:SetBackdropColor(0.05, 0.06, 0.09, 0.94)
          trackBg:SetBackdropBorderColor(0.55, 0.46, 0.30, 0.90)
        end)
      end

      local fill = trackBg:CreateTexture(nil, "ARTWORK")
      fill:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")
      fill:SetVertexColor(0.88, 0.70, 0.28, 0.96)
      fill:SetPoint("TOPLEFT", trackBg, "TOPLEFT", 3, -3)
      fill:SetPoint("BOTTOMLEFT", trackBg, "BOTTOMLEFT", 3, 3)
      fill:SetWidth(3)

      local sld = CreateFrame("Slider", idPrefix .. "Slider", row)
      sld:SetWidth(trackW)
      sld:SetHeight(36)
      sld:SetPoint("CENTER", trackBg, "CENTER", 0, 0)
      if sld.EnableMouse then sld:EnableMouse(true) end
      if sld.SetOrientation then sld:SetOrientation("HORIZONTAL") end
      if sld.SetMinMaxValues then sld:SetMinMaxValues(minV, maxV) end
      if sld.SetValueStep then sld:SetValueStep(stepV) end
      if sld.SetThumbTexture then
        sld:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
      end
      if sld.GetThumbTexture then
        local thumb = sld:GetThumbTexture()
        if thumb and thumb.SetWidth and thumb.SetHeight then
          thumb:SetWidth(32)
          thumb:SetHeight(32)
        end
      end

      local function updateVisual(v)
        local c = clampNum(v, minV, maxV)
        valFs:SetText(fmtFn(c))
        local ratio = (c - minV) / math.max(0.0001, maxV - minV)
        local innerW = math.max(6, trackW - 6)
        if ratio <= 0.001 then
          fill:Hide()
        else
          fill:Show()
          fill:SetWidth(math.max(4, innerW * ratio))
        end
      end

      refresh = function(v)
        local c = clampNum(v, minV, maxV)
        updateVisual(c)
        if sld.SetValue then
          local prev = gfxSuppressSlider
          gfxSuppressSlider = true
          sld:SetValue(c)
          gfxSuppressSlider = prev
        end
      end

      sld:SetScript("OnMouseDown", function()
        updateGfxPeekVisual(row)
      end)
      sld:SetScript("OnMouseUp", function()
        updateGfxPeekVisual(nil)
      end)
      sld:SetScript("OnValueChanged", function(_, value)
        if gfxSuppressSlider then return end
        local snapped = minV + math.floor((value - minV) / stepV + 0.5) * stepV
        local nv = clampNum(snapped, minV, maxV)
        setFn(nv)
        updateVisual(nv)
        if onChanged then onChanged(nv) end
      end)

      refresh(getFn())
      return { refresh = refresh, row = row }
    end

    -- ===================== Tab 1：画面增强 =====================
    local tab1Pane = CreateFrame("Frame", "AnillaGfxTab1Pane", dlg)
    tab1Pane:SetWidth(964)
    tab1Pane:SetHeight(484)
    tab1Pane:SetPoint("TOP", dlg, "TOP", 0, -108)
    gfxWidgets.tab1Pane = tab1Pane

    local function applyEnhPreset(idx)
      local p = ENH_PRESETS[idx]
      if not p then return end
      ANILLA_GFX_ENH_PRESET = idx
      ANILLA_GFX_ENH_WATER = p.water
      ANILLA_GFX_ENH_WATER_REFL = p.waterRefl
      ANILLA_GFX_ENH_FOG = p.fog
      ANILLA_GFX_ENH_RAIN_FOG = p.rainFog
      ANILLA_GFX_ENH_RAIN_FOG_H = p.rainFogH
      ANILLA_GFX_ENH_SCATTER = p.scatter
      ANILLA_GFX_ENH_WET = p.wet
      ANILLA_GFX_ENH_NIGHT = p.night
      ANILLA_GFX_ENH_LIGHTS = p.lights
      ANILLA_GFX_ENH_TONEMAP = p.tonemap
      ANILLA_GFX_ENH_VIBRANCE = p.vibrance
      ANILLA_GFX_ENH_SKY = p.sky
      ANILLA_GFX_ENH_CLOUDS = p.clouds
      ANILLA_GFX_ENH_STORM = p.storm
      ANILLA_GFX_ENH_FOLIAGE = p.foliage
      ANILLA_GFX_ENH_WINDOW = p.window
      ANILLA_GFX_ENH_SHARPEN = p.sharpen
      ANILLA_GFX_ENH_MOTES = p.motes
      ANILLA_GFX_ENH_GODRAYS = p.godRays
      refreshGraphicsDialog()
    end

    local enhPresetBar = CreateFrame("Frame", "AnillaGfxEnhPresetBar", tab1Pane)
    enhPresetBar:SetWidth(964)
    enhPresetBar:SetHeight(38)
    enhPresetBar:SetPoint("TOP", tab1Pane, "TOP", 0, 0)
    table.insert(gfxWidgets.chromeParts, enhPresetBar)

    gfxWidgets.enhPresetBtns = {}
    local enhPresetDefs = {
      { idx = 0, name = "AnillaGfxEnhPreset0", label = "原版复古", x = 0 },
      { idx = 1, name = "AnillaGfxEnhPreset1", label = "省电氛围", x = 186 },
      { idx = 2, name = "AnillaGfxEnhPreset2", label = "均衡电影", x = 372 },
      { idx = 3, name = "AnillaGfxEnhPreset3", label = "极致大片", x = 558 },
    }
    for _, p in ipairs(enhPresetDefs) do
      local pb = makePillBtn(p.name, enhPresetBar, 176, 36, p.label, function()
        applyEnhPreset(p.idx)
      end, 15)
      pb:SetPoint("LEFT", enhPresetBar, "LEFT", p.x, 0)
      gfxWidgets.enhPresetBtns[p.idx] = pb
    end

    local badge = CreateFrame("Frame", "AnillaGfxEnhBadge", enhPresetBar)
    badge:SetWidth(210)
    badge:SetHeight(34)
    badge:SetPoint("RIGHT", enhPresetBar, "RIGHT", 0, 0)
    if badge.SetBackdrop then
      pcall(function()
        badge:SetBackdrop({
          bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 10,
          insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        badge:SetBackdropColor(0.28, 0.21, 0.08, 0.88)
        badge:SetBackdropBorderColor(0.92, 0.76, 0.34, 0.90)
      end)
    end
    local badgeFs = badge:CreateFontString(nil, "OVERLAY")
    pcall(function() badgeFs:SetFont(fontPath, 14, fontFlags) end)
    badgeFs:SetTextColor(1.0, 0.90, 0.50, 1.0)
    badgeFs:SetPoint("CENTER", badge, "CENTER", 0, 0)
    gfxWidgets.enhBadgeFs = badgeFs

    -- 分组小标题：水体与大气 / 光影与色彩
    local leftHdr = tab1Pane:CreateFontString(nil, "OVERLAY")
    pcall(function() leftHdr:SetFont(fontPath, 13, fontFlags) end)
    leftHdr:SetTextColor(0.86, 0.74, 0.42, 0.96)
    leftHdr:SetPoint("TOPLEFT", tab1Pane, "TOPLEFT", 2, -44)
    leftHdr:SetText("水体与大气（★耗帧项按需触发，关闭零开销）")
    table.insert(gfxWidgets.chromeParts, leftHdr)

    local rightHdr = tab1Pane:CreateFontString(nil, "OVERLAY")
    pcall(function() rightHdr:SetFont(fontPath, 13, fontFlags) end)
    rightHdr:SetTextColor(0.86, 0.74, 0.42, 0.96)
    rightHdr:SetPoint("TOPLEFT", tab1Pane, "TOPLEFT", 500, -44)
    rightHdr:SetText("光影与色彩（全零额外 Pass）")
    table.insert(gfxWidgets.chromeParts, rightHdr)

    local function onEnhSliderMoved()
      ANILLA_GFX_ENH_PRESET = inferEnhPreset()
      if gfxWidgets.enhPresetBtns then
        for idx = 0, 3 do
          stylePillBtn(gfxWidgets.enhPresetBtns[idx], ANILLA_GFX_ENH_PRESET == idx)
        end
      end
      if gfxWidgets.enhBadgeFs then
        local ep = ANILLA_GFX_ENH_PRESET
        local lbl = (ep == 0 and "原版复古")
          or (ep == 1 and "省电氛围")
          or (ep == 2 and "均衡电影")
          or (ep == 3 and "极致大片")
          or "自定义"
        gfxWidgets.enhBadgeFs:SetText("当前：" .. lbl)
      end
    end

    local function fmtPct(v)
      return string.format("%d%%", math.floor(v * 100 + 0.5))
    end
    local function snap05(v)
      return math.floor(v * 20 + 0.5) / 20
    end

    gfxWidgets.enhWater = makeTouchSlider(
      tab1Pane, "AnillaEnhWater", 0, -64, 466, "清澈活水与水下焦散",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_WATER end,
      function(v) ANILLA_GFX_ENH_WATER = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhWaterRefl = makeTouchSlider(
      tab1Pane, "AnillaEnhWaterRefl", 0, -133, 466, "水面写实倒影 ★耗帧",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_WATER_REFL end,
      function(v) ANILLA_GFX_ENH_WATER_REFL = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhFog = makeTouchSlider(
      tab1Pane, "AnillaEnhFog", 0, -202, 466, "山谷高度雾与雨雾",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_FOG end,
      function(v) ANILLA_GFX_ENH_FOG = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhScatter = makeTouchSlider(
      tab1Pane, "AnillaEnhScatter", 0, -271, 466, "天体散射光晕",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_SCATTER end,
      function(v) ANILLA_GFX_ENH_SCATTER = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhWet = makeTouchSlider(
      tab1Pane, "AnillaEnhWet", 0, -340, 466, "雨天湿润反光",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_WET end,
      function(v) ANILLA_GFX_ENH_WET = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhGodRays = makeTouchSlider(
      tab1Pane, "AnillaEnhGodRays", 0, -409, 466, "丁达尔体积光束 ★耗帧",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_GODRAYS end,
      function(v) ANILLA_GFX_ENH_GODRAYS = snap05(v) end,
      onEnhSliderMoved
    )

    gfxWidgets.enhNight = makeTouchSlider(
      tab1Pane, "AnillaEnhNight", 498, -64, 466, "深邃夜晚",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_NIGHT end,
      function(v) ANILLA_GFX_ENH_NIGHT = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhLights = makeTouchSlider(
      tab1Pane, "AnillaEnhLights", 498, -133, 466, "动态点光强度",
      0.0, 1.5, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_LIGHTS end,
      function(v) ANILLA_GFX_ENH_LIGHTS = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhTonemap = makeTouchSlider(
      tab1Pane, "AnillaEnhTonemap", 498, -202, 466, "电影色调 ACES",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_TONEMAP end,
      function(v) ANILLA_GFX_ENH_TONEMAP = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhVibrance = makeTouchSlider(
      tab1Pane, "AnillaEnhVibrance", 498, -271, 466, "色彩鲜活度",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_VIBRANCE end,
      function(v) ANILLA_GFX_ENH_VIBRANCE = snap05(v) end,
      onEnhSliderMoved
    )
    gfxWidgets.enhSharpen = makeTouchSlider(
      tab1Pane, "AnillaEnhSharpen", 498, -340, 466, "清晰锐化 CAS",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_SHARPEN end,
      function(v) ANILLA_GFX_ENH_SHARPEN = snap05(v) end,
      onEnhSliderMoved
    )

    local perfTip = CreateFrame("Frame", "AnillaEnhPerfTip", tab1Pane)
    perfTip:SetWidth(466)
    perfTip:SetHeight(58)
    perfTip:SetPoint("TOPLEFT", tab1Pane, "TOPLEFT", 498, -412)
    if perfTip.SetBackdrop then
      pcall(function()
        perfTip:SetBackdrop({
          bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 10,
          insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        perfTip:SetBackdropColor(0.08, 0.09, 0.12, 0.78)
        perfTip:SetBackdropBorderColor(0.45, 0.38, 0.25, 0.72)
      end)
    end
    local perfTipFs = perfTip:CreateFontString(nil, "OVERLAY")
    pcall(function() perfTipFs:SetFont(fontPath, 13, fontFlags) end)
    perfTipFs:SetTextColor(0.84, 0.82, 0.76, 0.94)
    perfTipFs:SetPoint("TOPLEFT", perfTip, "TOPLEFT", 12, -8)
    perfTipFs:SetPoint("BOTTOMRIGHT", perfTip, "BOTTOMRIGHT", -12, 6)
    if perfTipFs.SetJustifyH then perfTipFs:SetJustifyH("LEFT") end
    if perfTipFs.SetJustifyV then perfTipFs:SetJustifyV("MIDDLE") end
    perfTipFs:SetText("★耗帧项仅在有水或面朝太阳/明月时按需执行；省电与均衡档默认关闭，其余均为零额外 Pass。")
    table.insert(gfxWidgets.chromeParts, perfTip)

    -- ===================== Tab 2：天空与天时（大气云影雷暴 + 植被/夜窗/浮尘 + 实时天气时间流逝） =====================
    local tab2Pane = CreateFrame("Frame", "AnillaGfxTab2Pane", dlg)
    tab2Pane:SetWidth(964)
    tab2Pane:SetHeight(484)
    tab2Pane:SetPoint("TOP", dlg, "TOP", 0, -108)
    gfxWidgets.tab2Pane = tab2Pane

    local skyHdr = tab2Pane:CreateFontString(nil, "OVERLAY")
    pcall(function() skyHdr:SetFont(fontPath, 13, fontFlags) end)
    skyHdr:SetTextColor(0.86, 0.74, 0.42, 0.96)
    skyHdr:SetPoint("TOPLEFT", tab2Pane, "TOPLEFT", 2, 0)
    skyHdr:SetText("天空、立体云影、雨天地面雾与氛围精修（全零额外 Pass；雪与沙暴自动停雾）")
    table.insert(gfxWidgets.chromeParts, skyHdr)

    gfxWidgets.enhSky = makeTouchSlider(
      tab2Pane, "AnillaEnhSky", 0, -18, 466, "物理大气与星空银河",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_SKY end,
      function(v) ANILLA_GFX_ENH_SKY = snap05(v) end,
      onEnhSliderMoved, true
    )
    gfxWidgets.enhClouds = makeTouchSlider(
      tab2Pane, "AnillaEnhClouds", 498, -18, 466, "立体体积云与云影",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_CLOUDS end,
      function(v) ANILLA_GFX_ENH_CLOUDS = snap05(v) end,
      onEnhSliderMoved, true
    )
    gfxWidgets.enhStorm = makeTouchSlider(
      tab2Pane, "AnillaEnhStorm", 0, -79, 466, "雷暴闪电与雷声",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_STORM end,
      function(v) ANILLA_GFX_ENH_STORM = snap05(v) end,
      onEnhSliderMoved, true
    )
    gfxWidgets.enhFoliage = makeTouchSlider(
      tab2Pane, "AnillaEnhFoliage", 498, -79, 466, "活体植被与风吹草动",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_FOLIAGE end,
      function(v) ANILLA_GFX_ENH_FOLIAGE = snap05(v) end,
      function()
        onEnhSliderMoved()
        if gfxWidgets.envFootFs then
          local c = tonumber(ANILLA_GFX_CLUTTER) or 0
          if (tonumber(ANILLA_GFX_ENH_FOLIAGE) or 0) > 0.05 and c == 0 then
            gfxWidgets.envFootFs:SetTextColor(1.0, 0.86, 0.36, 0.96)
            gfxWidgets.envFootFs:SetText("当前地表草丛已关（仅树冠随风）；点右侧按钮一键开启草丛，体验麦浪与踩草回弹。")
          else
            gfxWidgets.envFootFs:SetTextColor(0.76, 0.78, 0.82, 0.92)
            gfxWidgets.envFootFs:SetText("提示：时间流逝与手动天气仅改变本地视觉与氛围音效，随时点「按系统」恢复。")
          end
        end
      end, true
    )
    gfxWidgets.enhWindow = makeTouchSlider(
      tab2Pane, "AnillaEnhWindow", 0, -140, 466, "夜窗透光与立体补光",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_WINDOW end,
      function(v) ANILLA_GFX_ENH_WINDOW = snap05(v) end,
      onEnhSliderMoved, true
    )
    gfxWidgets.enhMotes = makeTouchSlider(
      tab2Pane, "AnillaEnhMotes", 498, -140, 466, "氛围浮尘与夜萤",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_MOTES end,
      function(v) ANILLA_GFX_ENH_MOTES = snap05(v) end,
      onEnhSliderMoved, true
    )
    gfxWidgets.enhRainFog = makeTouchSlider(
      tab2Pane, "AnillaEnhRainFog", 0, -201, 466, "雨天地面雾浓淡",
      0.0, 1.0, 0.05, fmtPct,
      function() return ANILLA_GFX_ENH_RAIN_FOG end,
      function(v) ANILLA_GFX_ENH_RAIN_FOG = snap05(v) end,
      onEnhSliderMoved, true
    )
    gfxWidgets.enhRainFogH = makeTouchSlider(
      tab2Pane, "AnillaEnhRainFogH", 498, -201, 466, "雨天地面雾高度",
      0.0, 1.0, 0.05,
      function(v)
        return string.format("%d%% (%.1f码)", math.floor(v * 100 + 0.5), 1.5 + v * 10.5)
      end,
      function() return ANILLA_GFX_ENH_RAIN_FOG_H end,
      function(v) ANILLA_GFX_ENH_RAIN_FOG_H = snap05(v) end,
      onEnhSliderMoved, true
    )

    -- 实时天气与时间流逝控制盒
    local envBox = CreateFrame("Frame", "AnillaEnvControlBox", tab2Pane)
    envBox:SetWidth(964)
    envBox:SetHeight(220)
    envBox:SetPoint("TOPLEFT", tab2Pane, "TOPLEFT", 0, -264)
    if envBox.SetBackdrop then
      pcall(function()
        envBox:SetBackdrop({
          bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 10,
          insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        envBox:SetBackdropColor(0.07, 0.08, 0.11, 0.86)
        envBox:SetBackdropBorderColor(0.55, 0.45, 0.28, 0.82)
      end)
    end
    table.insert(gfxWidgets.chromeParts, envBox)

    local function bumpEnvCtrl()
      ANILLA_ENV_CTRL_SEQ = (tonumber(ANILLA_ENV_CTRL_SEQ) or 0) + 1
    end

    -- 1. 天气实时控制栏
    local wLbl = envBox:CreateFontString(nil, "OVERLAY")
    pcall(function() wLbl:SetFont(fontPath, 15, fontFlags) end)
    wLbl:SetTextColor(0.96, 0.90, 0.74, 1.0)
    wLbl:SetPoint("TOPLEFT", envBox, "TOPLEFT", 18, -15)
    wLbl:SetText("世界天气")

    gfxWidgets.weatherBtns = {}
    local weatherDefs = {
      { idx = 0, name = "AnillaEnvW0", label = "按系统", w = 128 },
      { idx = 1, name = "AnillaEnvW1", label = "晴天", w = 128 },
      { idx = 2, name = "AnillaEnvW2", label = "小雨", w = 128 },
      { idx = 3, name = "AnillaEnvW3", label = "雷暴", w = 128 },
      { idx = 4, name = "AnillaEnvW4", label = "下雪", w = 128 },
      { idx = 5, name = "AnillaEnvW5", label = "沙尘", w = 128 },
    }
    for i, wd in ipairs(weatherDefs) do
      local bx = 122 + (i - 1) * 140
      local wb = makePillBtn(wd.name, envBox, wd.w, 32, wd.label, function()
        ANILLA_ENV_WEATHER_MODE = wd.idx
        -- 点「雷暴」且当前雷暴特效全关时，顺手启用 80% 以便立即可见闪电雷鸣。
        if wd.idx == 3 and (tonumber(ANILLA_GFX_ENH_STORM) or 0) < 0.05 then
          ANILLA_GFX_ENH_STORM = 0.80
        end
        bumpEnvCtrl()
        refreshGraphicsDialog()
      end, 15)
      wb:SetPoint("TOPLEFT", envBox, "TOPLEFT", bx, -8)
      gfxWidgets.weatherBtns[wd.idx] = wb
    end

    -- 2. 时间模式与快捷时刻
    local tLbl = envBox:CreateFontString(nil, "OVERLAY")
    pcall(function() tLbl:SetFont(fontPath, 15, fontFlags) end)
    tLbl:SetTextColor(0.96, 0.90, 0.74, 1.0)
    tLbl:SetPoint("TOPLEFT", envBox, "TOPLEFT", 18, -53)
    tLbl:SetText("世界时间")

    gfxWidgets.timePresetBtns = {}
    local timePresets = {
      { key = "sys", name = "AnillaEnvTSys", label = "按系统", follow = true, min = nil },
      { key = "dawn", name = "AnillaEnvTDawn", label = "黎明 06:15", follow = false, min = 375 },
      { key = "noon", name = "AnillaEnvTNoon", label = "正午 12:00", follow = false, min = 720 },
      { key = "dusk", name = "AnillaEnvTDusk", label = "黄昏 20:45", follow = false, min = 1245 },
      { key = "night", name = "AnillaEnvTNight", label = "午夜 00:30", follow = false, min = 30 },
    }
    for i, tp in ipairs(timePresets) do
      local bx = 122 + (i - 1) * 168
      local tb = makePillBtn(tp.name, envBox, 156, 32, tp.label, function()
        if tp.follow then
          ANILLA_ENV_TIME_FOLLOW = true
          ANILLA_ENV_TIME_SPEED = 0
        else
          ANILLA_ENV_TIME_FOLLOW = false
          ANILLA_ENV_TIME_MINUTE = tp.min
          ANILLA_ENV_LIVE_CLOCK_MIN = tp.min
          ANILLA_ENV_TIME_SPEED = 0
        end
        bumpEnvCtrl()
        refreshGraphicsDialog()
      end, 14)
      tb:SetPoint("TOPLEFT", envBox, "TOPLEFT", bx, -46)
      gfxWidgets.timePresetBtns[tp.key] = tb
    end

    -- 3. 连续 24 小时时刻直拖滑块（拖动自动透视预览）
    gfxWidgets.envTimeSlider = makeTouchSlider(
      envBox, "AnillaEnvTimeSlider", 18, -84, 928, "时刻微调（拖动即刻生效）",
      0, 1425, 15,
      function(v)
        local prefix = ANILLA_ENV_TIME_FOLLOW and "系统 " or ((tonumber(ANILLA_ENV_TIME_SPEED) or 0) > 0 and "流逝 " or "固定 ")
        return prefix .. fmtClockMin(v)
      end,
      function()
        if ANILLA_ENV_TIME_FOLLOW or (tonumber(ANILLA_ENV_TIME_SPEED) or 0) > 0 then
          return ANILLA_ENV_LIVE_CLOCK_MIN
        end
        return ANILLA_ENV_TIME_MINUTE
      end,
      function(v)
        ANILLA_ENV_TIME_FOLLOW = false
        ANILLA_ENV_TIME_MINUTE = math.floor(v + 0.5) % 1440
        ANILLA_ENV_LIVE_CLOCK_MIN = ANILLA_ENV_TIME_MINUTE
        bumpEnvCtrl()
      end,
      function()
        refreshGraphicsDialog()
      end, true
    )

    -- 4. 时间流逝（动态昼夜加速）控制栏
    local sLbl = envBox:CreateFontString(nil, "OVERLAY")
    pcall(function() sLbl:SetFont(fontPath, 15, fontFlags) end)
    sLbl:SetTextColor(0.96, 0.90, 0.74, 1.0)
    sLbl:SetPoint("TOPLEFT", envBox, "TOPLEFT", 18, -151)
    sLbl:SetText("时间流逝")

    gfxWidgets.timeSpeedBtns = {}
    local speedDefs = {
      { name = "AnillaEnvSpd0", label = "关闭", speed = 0 },
      { name = "AnillaEnvSpd10", label = "10x (2.4h)", speed = 10 },
      { name = "AnillaEnvSpd30", label = "30x (48m)", speed = 30 },
      { name = "AnillaEnvSpd60", label = "60x (24m)", speed = 60 },
      { name = "AnillaEnvSpd240", label = "240x (6m)", speed = 240 },
    }
    for i, sd in ipairs(speedDefs) do
      local bx = 122 + (i - 1) * 168
      local sb = makePillBtn(sd.name, envBox, 156, 32, sd.label, function()
        if sd.speed == 0 then
          ANILLA_ENV_TIME_SPEED = 0
        else
          if ANILLA_ENV_TIME_FOLLOW then
            ANILLA_ENV_TIME_MINUTE = tonumber(ANILLA_ENV_LIVE_CLOCK_MIN) or 720
          end
          ANILLA_ENV_TIME_FOLLOW = false
          ANILLA_ENV_TIME_SPEED = sd.speed
        end
        bumpEnvCtrl()
        refreshGraphicsDialog()
      end, 14)
      sb:SetPoint("TOPLEFT", envBox, "TOPLEFT", bx, -144)
      table.insert(gfxWidgets.timeSpeedBtns, { speed = sd.speed, btn = sb })
    end

    local envFootFs = envBox:CreateFontString(nil, "OVERLAY")
    pcall(function() envFootFs:SetFont(fontPath, 13, fontFlags) end)
    envFootFs:SetTextColor(0.76, 0.78, 0.82, 0.92)
    envFootFs:SetPoint("BOTTOMLEFT", envBox, "BOTTOMLEFT", 18, 12)
    envFootFs:SetText("提示：时间流逝与手动天气仅改变本地视觉与氛围音效，随时点「按系统」恢复。")
    gfxWidgets.envFootFs = envFootFs

    local envClutterBtn = makePillBtn("AnillaEnvClutterBtn", envBox, 180, 30, "地表草丛：关", function()
      ANILLA_GFX_CLUTTER = ((tonumber(ANILLA_GFX_CLUTTER) or 0) + 1) % 3
      refreshGraphicsDialog()
    end, 14)
    envClutterBtn:SetPoint("BOTTOMRIGHT", envBox, "BOTTOMRIGHT", -14, 8)
    gfxWidgets.envClutterBtn = envClutterBtn

    -- ===================== Tab 3：性能与基础 =====================
    local tab3Pane = CreateFrame("Frame", "AnillaGfxTab3Pane", dlg)
    tab3Pane:SetWidth(964)
    tab3Pane:SetHeight(484)
    tab3Pane:SetPoint("TOP", dlg, "TOP", 0, -108)
    gfxWidgets.tab3Pane = tab3Pane

    local function applyPerfPreset(rs, fc, fps, pt, cl, sh, mip, fl, td, gl, vm, drs)
      ANILLA_GFX_RENDER_SCALE = rs
      ANILLA_GFX_FARCLIP = fc
      ANILLA_GFX_FPS_CAP = fps
      ANILLA_GFX_PARTICLE = pt
      ANILLA_GFX_CLUTTER = cl
      ANILLA_GFX_SHADOW = sh
      ANILLA_GFX_BASE_MIP = mip
      ANILLA_GFX_TEX_FILTER = fl
      ANILLA_GFX_TEX_MAX_DIM = td
      ANILLA_GFX_GLOW = gl
      ANILLA_GFX_VSYNC_MODE = vm
      ANILLA_GFX_DRS = drs
      refreshGraphicsDialog()
    end

    local perfPresetBar = CreateFrame("Frame", "AnillaGfxPerfPresetBar", tab3Pane)
    perfPresetBar:SetWidth(964)
    perfPresetBar:SetHeight(40)
    perfPresetBar:SetPoint("TOP", tab3Pane, "TOP", 0, 0)
    table.insert(gfxWidgets.chromeParts, perfPresetBar)

    gfxWidgets.perfPresetBtns = {}
    local perfDefs = {
      { idx = 0, name = "AnillaGfxPresetLow", label = "省电流畅", x = 0, fn = function() applyPerfPreset(0.60, 250, 45, 0.4, 0, 0, 1, 0, 512, false, 0, true) end },
      { idx = 1, name = "AnillaGfxPresetMid", label = "均衡高帧", x = 327, fn = function() applyPerfPreset(0.75, 350, 60, 0.7, 0, 0, 0, 0, 512, false, 0, false) end },
      { idx = 2, name = "AnillaGfxPresetHigh", label = "旗舰高清", x = 654, fn = function() applyPerfPreset(0.85, 500, 60, 1.0, 1, 0, 0, 2, 0, false, 1, false) end },
    }
    for _, p in ipairs(perfDefs) do
      local pb = makePillBtn(p.name, perfPresetBar, 310, 36, p.label, p.fn, 15)
      pb:SetPoint("LEFT", perfPresetBar, "LEFT", p.x, 0)
      gfxWidgets.perfPresetBtns[p.idx] = pb
    end

    local function onPerfSliderMoved()
      local perfP = inferPerfPreset()
      if gfxWidgets.perfPresetBtns then
        for idx = 0, 2 do
          stylePillBtn(gfxWidgets.perfPresetBtns[idx], perfP == idx)
        end
      end
    end

    gfxWidgets.renderScale = makeTouchSlider(
      tab3Pane, "AnillaGfxScale", 0, -58, 466, "3D 渲染分辨率",
      0.50, 1.00, 0.05, fmtPct,
      function() return ANILLA_GFX_RENDER_SCALE end,
      function(v) ANILLA_GFX_RENDER_SCALE = snap05(v) end,
      onPerfSliderMoved
    )
    gfxWidgets.farclip = makeTouchSlider(
      tab3Pane, "AnillaGfxFarclip", 498, -58, 466, "视野距离",
      200, 800, 25,
      function(v) return string.format("%d 码", math.floor(v + 0.5)) end,
      function() return ANILLA_GFX_FARCLIP end,
      function(v) ANILLA_GFX_FARCLIP = math.floor(v / 25 + 0.5) * 25 end,
      onPerfSliderMoved
    )
    gfxWidgets.particle = makeTouchSlider(
      tab3Pane, "AnillaGfxParticle", 0, -146, 466, "粒子特效密度",
      0.2, 1.0, 0.1, fmtPct,
      function() return ANILLA_GFX_PARTICLE end,
      function(v) ANILLA_GFX_PARTICLE = math.floor(v * 10 + 0.5) / 10 end,
      onPerfSliderMoved
    )
    gfxWidgets.fpsSlider = makeTouchSlider(
      tab3Pane, "AnillaGfxFps", 498, -146, 466, "帧率上限",
      0, 3, 1,
      function(v)
        local cap = idxToFpsCap(v)
        return cap == 0 and "不限" or (cap .. " FPS")
      end,
      function() return fpsCapToIdx(ANILLA_GFX_FPS_CAP) end,
      function(v) ANILLA_GFX_FPS_CAP = idxToFpsCap(v) end,
      onPerfSliderMoved
    )

    -- 2×4 双行触屏开关格（每格上行柔和标题、下行亮金当前值）
    local function makeTileToggle(name, col, row, titleText, onClick)
      local btn = CreateFrame("Button", name, tab3Pane)
      btn:SetWidth(230)
      btn:SetHeight(74)
      local x = 1 + (col - 1) * 244
      local y = -250 - (row - 1) * 90
      btn:SetPoint("TOPLEFT", tab3Pane, "TOPLEFT", x, y)
      if btn.EnableMouse then btn:EnableMouse(true) end
      if btn.SetBackdrop then
        pcall(function()
          btn:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 10,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
          })
          btn:SetBackdropColor(0.08, 0.09, 0.13, 0.92)
          btn:SetBackdropBorderColor(0.45, 0.38, 0.25, 0.85)
        end)
      end
      local topFs = btn:CreateFontString(nil, "OVERLAY")
      pcall(function() topFs:SetFont(fontPath, 14, fontFlags) end)
      topFs:SetTextColor(0.78, 0.78, 0.80, 0.94)
      topFs:SetPoint("TOP", btn, "TOP", 0, -11)
      topFs:SetText(titleText)

      local valFs = btn:CreateFontString(nil, "OVERLAY")
      pcall(function() valFs:SetFont(fontPath, 16, fontFlags) end)
      valFs:SetPoint("BOTTOM", btn, "BOTTOM", 0, 11)

      btn:SetScript("OnClick", function()
        onClick()
        refreshGraphicsDialog()
      end)
      table.insert(gfxWidgets.chromeParts, btn)
      return {
        btn = btn,
        setVal = function(text, hi)
          valFs:SetText(text)
          if hi then
            valFs:SetTextColor(1.0, 0.86, 0.34, 1.0)
            if btn.SetBackdropBorderColor then btn:SetBackdropBorderColor(0.78, 0.64, 0.34, 0.95) end
          else
            valFs:SetTextColor(0.88, 0.86, 0.80, 0.95)
            if btn.SetBackdropBorderColor then btn:SetBackdropBorderColor(0.42, 0.36, 0.24, 0.82) end
          end
        end,
      }
    end

    gfxWidgets.clutterBtn = makeTileToggle("AnillaGfxClutterBtn", 1, 1, "地表植被", function()
      ANILLA_GFX_CLUTTER = ((tonumber(ANILLA_GFX_CLUTTER) or 0) + 1) % 3
    end)
    gfxWidgets.shadowBtn = makeTileToggle("AnillaGfxShadowBtn", 2, 1, "动态阴影", function()
      ANILLA_GFX_SHADOW = ((tonumber(ANILLA_GFX_SHADOW) or 0) + 1) % 3
    end)
    gfxWidgets.mipBtn = makeTileToggle("AnillaGfxMipBtn", 3, 1, "贴图采样", function()
      ANILLA_GFX_BASE_MIP = ((tonumber(ANILLA_GFX_BASE_MIP) or 0) + 1) % 2
    end)
    gfxWidgets.filterBtn = makeTileToggle("AnillaGfxFilterBtn", 4, 1, "贴图过滤", function()
      ANILLA_GFX_TEX_FILTER = ((tonumber(ANILLA_GFX_TEX_FILTER) or 0) + 1) % 4
    end)
    gfxWidgets.texMaxBtn = makeTileToggle("AnillaGfxTexMaxBtn", 1, 2, "贴图上限*", function()
      local cur = tonumber(ANILLA_GFX_TEX_MAX_DIM) or 0
      if cur == 0 then ANILLA_GFX_TEX_MAX_DIM = 1024
      elseif cur == 1024 then ANILLA_GFX_TEX_MAX_DIM = 512
      elseif cur == 512 then ANILLA_GFX_TEX_MAX_DIM = 256
      else ANILLA_GFX_TEX_MAX_DIM = 0 end
    end)
    gfxWidgets.glowBtn = makeTileToggle("AnillaGfxGlowBtn", 2, 2, "全屏辉光", function()
      ANILLA_GFX_GLOW = not ANILLA_GFX_GLOW
    end)
    gfxWidgets.vsyncBtn = makeTileToggle("AnillaGfxVsyncBtn", 3, 2, "垂直同步", function()
      ANILLA_GFX_VSYNC_MODE = ((tonumber(ANILLA_GFX_VSYNC_MODE) or 0) + 1) % 3
    end)
    gfxWidgets.drsBtn = makeTileToggle("AnillaGfxDrsBtn", 4, 2, "动态稳帧", function()
      ANILLA_GFX_DRS = not ANILLA_GFX_DRS
    end)

    -- 底部操作栏（左侧说明 + 右侧「只重置当前页」与「完成」）
    local hintFs = dlg:CreateFontString(nil, "OVERLAY")
    pcall(function() hintFs:SetFont(fontPath, 14, fontFlags) end)
    hintFs:SetPoint("BOTTOMLEFT", dlg, "BOTTOMLEFT", 30, 26)
    gfxWidgets.hintFs = hintFs
    table.insert(gfxWidgets.chromeParts, hintFs)

    local doneBtn = CreateFrame("Button", "AnillaGfxDoneBtn", dlg, "UIPanelButtonTemplate")
    doneBtn:SetWidth(140)
    doneBtn:SetHeight(42)
    doneBtn:SetPoint("BOTTOMRIGHT", dlg, "BOTTOMRIGHT", -30, 16)
    doneBtn:SetText("完 成")
    styleGfxStdBtn(doneBtn, 16)
    doneBtn:SetScript("OnClick", function()
      ANILLA_GFX_PEEK_LOCKED = false
      dlg:Hide()
    end)

    local resetBtn = CreateFrame("Button", "AnillaGfxResetBtn", dlg, "UIPanelButtonTemplate")
    resetBtn:SetWidth(176)
    resetBtn:SetHeight(42)
    resetBtn:SetPoint("RIGHT", doneBtn, "LEFT", -14, 0)
    resetBtn:SetText("重置画面增强")
    styleGfxStdBtn(resetBtn, 15)
    resetBtn:SetScript("OnClick", function()
      local t = tonumber(ANILLA_GFX_ACTIVE_TAB) or 1
      if t == 3 then
        applyPerfPreset(0.75, 350, 60, 0.7, 0, 0, 0, 0, 512, false, 0, false)
      elseif t == 2 then
        ANILLA_ENV_WEATHER_MODE = 0
        ANILLA_ENV_TIME_FOLLOW = true
        ANILLA_ENV_TIME_SPEED = 0
        bumpEnvCtrl()
        refreshGraphicsDialog()
      else
        applyEnhPreset(0)
      end
    end)
    gfxWidgets.resetBtn = resetBtn

    dlg:SetScript("OnHide", function()
      ANILLA_GFX_PEEK_LOCKED = false
      updateGfxPeekVisual(nil)
    end)

    refreshGraphicsDialog()
    if UISpecialFrames then table.insert(UISpecialFrames, "AnillaGraphicsSettingsFrame") end
    dlg:Hide()
    AnillaGraphicsSettingsFrame = dlg
    return dlg
  end

  function ANILLA_OPEN_CAMERA_SETTINGS()
    pcall(function()
      if AnillaGraphicsSettingsFrame then AnillaGraphicsSettingsFrame:Hide() end
      local dlg = ensureCameraSettingsDialog()
      if dlg then
        refreshCameraDialog()
        dlg:Show()
      end
    end)
  end

  function ANILLA_OPEN_GRAPHICS_SETTINGS()
    pcall(function()
      if AnillaCameraSettingsFrame then AnillaCameraSettingsFrame:Hide() end
      local dlg = ensureGraphicsSettingsDialog()
      if dlg then
        refreshGraphicsDialog()
        dlg:Show()
      end
    end)
  end

  function ANILLA_TOGGLE_PERF_MONITOR()
    ANILLA_PERF_ENABLED = not ANILLA_PERF_ENABLED
    refreshPerfUi()
  end

  function ANILLA_SYNC_SETTINGS(sx, sy, slop, inv, perf, rs, fc, fps, pt, cl, sh, mip, fl, td, gl, vm, drs, bm, lx, ly, nlos, ep, ew, ef, es, ewet, en, el, etm, evib, ewrefl, esky, ecld, estorm, efoliage, ewin, esharp, emotes, egodrays, erainfog, erainfogh)
    ANILLA_CAM_SENS_X = tonumber(sx) or 1.0
    ANILLA_CAM_SENS_Y = tonumber(sy) or 1.0
    ANILLA_CAM_SLOP = tonumber(slop) or 16
    ANILLA_CAM_INVERT = (inv == 1 or inv == true)
    ANILLA_PERF_ENABLED = (perf == 1 or perf == true)
    if rs ~= nil then ANILLA_GFX_RENDER_SCALE = tonumber(rs) or 0.75 end
    if fc ~= nil then ANILLA_GFX_FARCLIP = tonumber(fc) or 350 end
    if fps ~= nil then ANILLA_GFX_FPS_CAP = tonumber(fps) or 60 end
    if pt ~= nil then ANILLA_GFX_PARTICLE = tonumber(pt) or 0.7 end
    if cl ~= nil then ANILLA_GFX_CLUTTER = tonumber(cl) or 0 end
    if sh ~= nil then ANILLA_GFX_SHADOW = tonumber(sh) or 0 end
    if mip ~= nil then ANILLA_GFX_BASE_MIP = tonumber(mip) or 0 end
    if fl ~= nil then ANILLA_GFX_TEX_FILTER = tonumber(fl) or 0 end
    if td ~= nil then
      ANILLA_GFX_TEX_MAX_DIM = tonumber(td) or 0
      if ANILLA_GFX_BOOT_TEX_MAX == nil then
        ANILLA_GFX_BOOT_TEX_MAX = ANILLA_GFX_TEX_MAX_DIM
      end
    end
    if gl ~= nil then ANILLA_GFX_GLOW = (gl == 1 or gl == true) end
    if vm ~= nil then ANILLA_GFX_VSYNC_MODE = tonumber(vm) or 0 end
    if drs ~= nil then ANILLA_GFX_DRS = (drs == 1 or drs == true) end
    if bm ~= nil then ANILLA_BAG_MERGE = (bm == 1 or bm == true) end
    if lx ~= nil then ANILLA_LOOT_X = tonumber(lx) or 58 end
    if ly ~= nil then ANILLA_LOOT_Y = tonumber(ly) or -110 end
    if nlos ~= nil then ANILLA_NAMEPLATE_LOS = (nlos == 1 or nlos == true) end
    if ep ~= nil then ANILLA_GFX_ENH_PRESET = tonumber(ep) or 0 end
    if ew ~= nil then ANILLA_GFX_ENH_WATER = tonumber(ew) or 0.0 end
    if ef ~= nil then ANILLA_GFX_ENH_FOG = tonumber(ef) or 0.0 end
    if es ~= nil then ANILLA_GFX_ENH_SCATTER = tonumber(es) or 0.0 end
    if ewet ~= nil then ANILLA_GFX_ENH_WET = tonumber(ewet) or 0.0 end
    if en ~= nil then ANILLA_GFX_ENH_NIGHT = tonumber(en) or 0.0 end
    if el ~= nil then ANILLA_GFX_ENH_LIGHTS = tonumber(el) or 0.0 end
    if etm ~= nil then ANILLA_GFX_ENH_TONEMAP = tonumber(etm) or 0.0 end
    if evib ~= nil then ANILLA_GFX_ENH_VIBRANCE = tonumber(evib) or 0.0 end
    if ewrefl ~= nil then ANILLA_GFX_ENH_WATER_REFL = tonumber(ewrefl) or 0.0 end
    if esky ~= nil then ANILLA_GFX_ENH_SKY = tonumber(esky) or 0.0 end
    if ecld ~= nil then ANILLA_GFX_ENH_CLOUDS = tonumber(ecld) or 0.0 end
    if estorm ~= nil then ANILLA_GFX_ENH_STORM = tonumber(estorm) or 0.0 end
    if efoliage ~= nil then ANILLA_GFX_ENH_FOLIAGE = tonumber(efoliage) or 0.0 end
    if ewin ~= nil then ANILLA_GFX_ENH_WINDOW = tonumber(ewin) or 0.0 end
    if esharp ~= nil then ANILLA_GFX_ENH_SHARPEN = tonumber(esharp) or 0.0 end
    if emotes ~= nil then ANILLA_GFX_ENH_MOTES = tonumber(emotes) or 0.0 end
    if egodrays ~= nil then ANILLA_GFX_ENH_GODRAYS = tonumber(egodrays) or 0.0 end
    if erainfog ~= nil then ANILLA_GFX_ENH_RAIN_FOG = tonumber(erainfog) or 0.0 end
    if erainfogh ~= nil then ANILLA_GFX_ENH_RAIN_FOG_H = tonumber(erainfogh) or 0.0 end
    refreshPerfUi()
    refreshCameraDialog()
    refreshGraphicsDialog()
    if AnillaUI and AnillaUI.RefreshBags then pcall(AnillaUI.RefreshBags) end
    if AnillaUI and AnillaUI.ApplyLootPos then pcall(AnillaUI.ApplyLootPos) end
  end

  -- 3c. 在 ESC 菜单 (GameMenuFrame) 中插入四项移动端功能：「编辑 HUD」「视角设置」「画质与性能」「性能监控」
  pcall(function()
    if GameMenuFrame and not GameMenuButtonEditHud then
      local btnEdit = CreateFrame("Button", "GameMenuButtonEditHud", GameMenuFrame, "GameMenuButtonTemplate")
      btnEdit:SetText("编辑 HUD")
      btnEdit:SetScript("OnClick", function()
        ANILLA_EDIT_HUD_REQUESTED = true
        if HideUIPanel then
          HideUIPanel(GameMenuFrame)
        else
          GameMenuFrame:Hide()
        end
      end)

      local btnCam = CreateFrame("Button", "GameMenuButtonCameraSettings", GameMenuFrame, "GameMenuButtonTemplate")
      btnCam:SetText("视角与显示")
      btnCam:SetScript("OnClick", function()
        if HideUIPanel then
          HideUIPanel(GameMenuFrame)
        else
          GameMenuFrame:Hide()
        end
        pcall(function()
          if AnillaGraphicsSettingsFrame then AnillaGraphicsSettingsFrame:Hide() end
          local dlg = ensureCameraSettingsDialog()
          if dlg then
            refreshCameraDialog()
            dlg:Show()
          end
        end)
      end)

      local btnGfx = CreateFrame("Button", "GameMenuButtonGraphicsSettings", GameMenuFrame, "GameMenuButtonTemplate")
      btnGfx:SetText("画质与性能")
      btnGfx:SetScript("OnClick", function()
        if HideUIPanel then
          HideUIPanel(GameMenuFrame)
        else
          GameMenuFrame:Hide()
        end
        pcall(function()
          if AnillaCameraSettingsFrame then AnillaCameraSettingsFrame:Hide() end
          local dlg = ensureGraphicsSettingsDialog()
          if dlg then
            refreshGraphicsDialog()
            dlg:Show()
          end
        end)
      end)

      local btnPerf = CreateFrame("Button", "GameMenuButtonPerfMonitor", GameMenuFrame, "GameMenuButtonTemplate")
      btnPerf:SetText(ANILLA_PERF_ENABLED and "性能监控：开" or "性能监控：关")
      btnPerf:SetScript("OnClick", function()
        ANILLA_PERF_ENABLED = not ANILLA_PERF_ENABLED
        refreshPerfUi()
      end)

      local btnAddons = CreateFrame("Button", "GameMenuButtonAddons", GameMenuFrame, "GameMenuButtonTemplate")
      btnAddons:SetText("插件管理与设置")
      btnAddons:SetScript("OnClick", function()
        if HideUIPanel then
          HideUIPanel(GameMenuFrame)
        else
          GameMenuFrame:Hide()
        end
        pcall(function()
          if AnillaUI and AnillaUI.OpenAddonHub then
            AnillaUI.OpenAddonHub("settings")
          end
        end)
      end)

      local btnDui = nil
      if _G.DragonUI and _G.DragonUI.ToggleOptionsUI then
        btnDui = CreateFrame("Button", "GameMenuButtonDragonUi", GameMenuFrame, "GameMenuButtonTemplate")
        btnDui:SetText("DragonUI 设置")
        btnDui:SetScript("OnClick", function()
          if HideUIPanel then
            HideUIPanel(GameMenuFrame)
          else
            GameMenuFrame:Hide()
          end
          pcall(function()
            if _G.DragonUI and _G.DragonUI.ToggleOptionsUI then
              _G.DragonUI:ToggleOptionsUI()
            end
          end)
        end)
      end

      local lastBtn = btnDui or btnAddons
      local extraH = btnDui and 146 or 122
      local anchor = GameMenuButtonKeybindings or GameMenuButtonUIOptions or GameMenuButtonOptions
      if anchor then
        local pt, rel, relPt, ox, oy = anchor:GetPoint(1)
        if pt then
          btnEdit:SetPoint(pt, rel, relPt, ox or 0, oy or 0)
          btnCam:SetPoint("TOP", btnEdit, "BOTTOM", 0, -2)
          btnGfx:SetPoint("TOP", btnCam, "BOTTOM", 0, -2)
          btnPerf:SetPoint("TOP", btnGfx, "BOTTOM", 0, -2)
          btnAddons:SetPoint("TOP", btnPerf, "BOTTOM", 0, -2)
          if btnDui then
            btnDui:SetPoint("TOP", btnAddons, "BOTTOM", 0, -2)
          end
          anchor:ClearAllPoints()
          anchor:SetPoint("TOP", lastBtn, "BOTTOM", 0, -2)
          local h = GameMenuFrame:GetHeight()
          if h and h > 0 then
            GameMenuFrame:SetHeight(h + extraH)
          end
        else
          btnEdit:SetPoint("TOP", GameMenuFrame, "TOP", 0, -130)
          btnCam:SetPoint("TOP", btnEdit, "BOTTOM", 0, -2)
          btnGfx:SetPoint("TOP", btnCam, "BOTTOM", 0, -2)
          btnPerf:SetPoint("TOP", btnGfx, "BOTTOM", 0, -2)
          btnAddons:SetPoint("TOP", btnPerf, "BOTTOM", 0, -2)
          if btnDui then
            btnDui:SetPoint("TOP", btnAddons, "BOTTOM", 0, -2)
          end
        end
      else
        btnEdit:SetPoint("TOP", GameMenuFrame, "TOP", 0, -130)
        btnCam:SetPoint("TOP", btnEdit, "BOTTOM", 0, -2)
        btnGfx:SetPoint("TOP", btnCam, "BOTTOM", 0, -2)
        btnPerf:SetPoint("TOP", btnGfx, "BOTTOM", 0, -2)
        btnAddons:SetPoint("TOP", btnPerf, "BOTTOM", 0, -2)
        if btnDui then
          btnDui:SetPoint("TOP", btnAddons, "BOTTOM", 0, -2)
        end
      end

      if GameMenuFrame.HookScript and not GameMenuFrame.__anillaPerfHook then
        GameMenuFrame.__anillaPerfHook = true
        GameMenuFrame:HookScript("OnShow", function()
          refreshPerfUi()
        end)
      end
    end
  end)
  refreshPerfUi()

  -- 4. 原版框体偏移、底中聊天区强锁定、古铜风格聊天输入栏与右侧任务栏避让
  --    全部采用差量检测（ensurePoint / 尺寸缓存），未偏移时零 ClearAllPoints/SetPoint 写入，彻底消除 UI 全量重建掉帧。
  local lastStockLayout = nil
  local applyingStock = false
  local lastAlignCheckAt = 0
  local chatChromeCleaned = false

  local function readUiSize()
    if not UIParent then return 1024, 768 end
    return UIParent:GetWidth() or 1024, UIParent:GetHeight() or 768
  end

  local function pinUserPlaced(frame)
    if not frame or frame.__anillaUserPlaced then return end
    pcall(function()
      -- benilla-ui 的 SetUserPlaced(true) 要求框体先设置 movable=true，否则会报错中断（TargetFrame / MinimapCluster 默认未设 movable）
      if frame.SetMovable then frame:SetMovable(true) end
      if frame.SetUserPlaced then frame:SetUserPlaced(true) end
      frame.__anillaUserPlaced = true
    end)
  end

  local function ensurePoint(frame, pt, rel, relPt, x, y)
    if not frame then return false end
    local n = frame.GetNumPoints and frame:GetNumPoints() or 0
    if n == 1 and frame.GetPoint then
      local cp, cr, crp, cx, cy = frame:GetPoint(1)
      if cp == pt and cr == rel and crp == relPt
        and math.abs((cx or 0) - x) < 0.75
        and math.abs((cy or 0) - y) < 0.75
      then
        return false
      end
    end
    frame:ClearAllPoints()
    frame:SetPoint(pt, rel, relPt, x, y)
    return true
  end

  local function ensureCachedSize(frame, w, h, force)
    if not frame then return false end
    local changed = false
    if w and frame.SetWidth then
      if force or not frame.__anillaW or math.abs(frame.__anillaW - w) >= 0.75 then
        frame:SetWidth(w)
        frame.__anillaW = w
        changed = true
      end
    end
    if h and frame.SetHeight then
      if force or not frame.__anillaH or math.abs(frame.__anillaH - h) >= 0.75 then
        frame:SetHeight(h)
        frame.__anillaH = h
        changed = true
      end
    end
    return changed
  end

  ANILLA_HUD_SCALES = ANILLA_HUD_SCALES or {
    player = 1.0, target = 1.0, minimap = 1.0,
    party = 1.0, raid = 1.0, castbar = 1.0, buffs = 1.0, debuffs = 1.0,
  }

  local function getBaseScale(frame)
    if not frame then return 1.0 end
    if not frame.__anillaBaseScale then
      local cur = frame.GetScale and frame:GetScale() or 1.0
      if not cur or cur < 0.1 then cur = 1.0 end
      frame.__anillaBaseScale = cur
    end
    return frame.__anillaBaseScale
  end

  local function ensureScale(frame, targetScale)
    if not frame or not frame.SetScale or not targetScale or targetScale < 0.1 then return false end
    local cur = frame.GetScale and frame:GetScale() or 1.0
    if math.abs(cur - targetScale) < 0.005 then return false end
    frame:SetScale(targetScale)
    return true
  end

  local function clampHudScale(v)
    v = tonumber(v) or 1.0
    if v < 0.60 then return 0.60 end
    if v > 1.60 then return 1.60 end
    return v
  end

  local function ensureDebuffAnchor()
    if ANILLA_DEBUFF_ANCHOR then return ANILLA_DEBUFF_ANCHOR end
    local f = CreateFrame("Frame", "ANILLA_DEBUFF_ANCHOR", UIParent)
    f:SetSize(32, 32)
    f:EnableMouse(false)
    f:Show()
    ANILLA_DEBUFF_ANCHOR = f
    return f
  end

  local function positionStockDebuffs(scale)
    if DragonUI_Debuffs then return end
    local anchor = ANILLA_DEBUFF_ANCHOR
    if not anchor then return end
    local eff = clampHudScale(scale)
    for i = 1, 16 do
      local db = _G["DebuffButton" .. i]
      if db then
        ensureScale(db, getBaseScale(db) * eff)
        if i == 1 then
          ensurePoint(db, "TOPRIGHT", anchor, "TOPRIGHT", 0, 0)
        elseif i == 9 then
          local ref = _G["DebuffButton1"]
          if ref then ensurePoint(db, "TOPRIGHT", ref, "BOTTOMRIGHT", 0, -14) end
        else
          local prev = _G["DebuffButton" .. (i - 1)]
          if prev then ensurePoint(db, "RIGHT", prev, "LEFT", -6, 0) end
        end
      end
    end
  end

  local function isDragonUiTrackerActive()
    if DragonUIObjectiveTracker and DragonUIObjectiveTracker:IsShown() then
      return true
    end
    if _G.DragonUI and type(_G.DragonUI.IsModuleEnabled) == "function" then
      local ok, en = pcall(_G.DragonUI.IsModuleEnabled, _G.DragonUI, "questtracker")
      if ok and en then return true end
    end
    return false
  end

  local function positionWatchFrame()
    pcall(function()
      if not WatchFrame then return end
      -- DragonUI 的 DragonUIObjectiveTracker 接管任务追踪时，强制把暴雪原版 WatchFrame
      -- 及其后续新建的 WatchFrameLine 子帧压回 alpha=0 并移出可视区（不 Hide 以免破坏 POI/任务道具借用），
      -- 彻底消除屏幕右侧同时出现两个重叠任务追踪栏的问题。
      if isDragonUiTrackerActive() then
        if WatchFrame.SetAlpha then WatchFrame:SetAlpha(0) end
        if WatchFrameLines and WatchFrameLines.SetAlpha then WatchFrameLines:SetAlpha(0) end
        if WatchFrame.EnableMouse then WatchFrame:EnableMouse(false) end
        ensurePoint(WatchFrame, "TOPLEFT", UIParent, "TOPLEFT", -2600, 2600)
        return
      end
      if MinimapCluster then
        ensurePoint(WatchFrame, "TOPRIGHT", MinimapCluster, "BOTTOMRIGHT", -56, -8)
      end
    end)
  end

  local function positionUnitFramesFromCache(uiW, uiH)
    if not lastStockLayout or not UIParent then return end
    local sw = lastStockLayout.sw
    local sh = lastStockLayout.sh
    local boxes = lastStockLayout.boxes
    if not sh or sh <= 1 or not boxes then return end
    if not uiW or not uiH then
      uiW, uiH = readUiSize()
    end
    local sx = uiW / sw
    local sy = uiH / sh

    -- 索引映射（1-based）：7=玩家 8=目标 9=小地图 11=队伍 12=团队 13=施法条 14=增益 15=减益
    -- 7. 玩家框体
    local bp = boxes[7]
    if bp then
      local sc = clampHudScale(bp[5])
      ANILLA_HUD_SCALES.player = sc
      pcall(function()
        if PlayerFrame then
          pinUserPlaced(PlayerFrame)
          local eff = getBaseScale(PlayerFrame) * sc
          ensureScale(PlayerFrame, eff)
          ensurePoint(PlayerFrame, "TOPLEFT", UIParent, "TOPLEFT", (bp[1] * sx) / eff - 16, (-bp[2] * sy) / eff + 8)
        end
      end)
    end

    -- 8. 目标框体
    local bt = boxes[8]
    if bt then
      local sc = clampHudScale(bt[5])
      ANILLA_HUD_SCALES.target = sc
      pcall(function()
        if TargetFrame then
          pinUserPlaced(TargetFrame)
          local eff = getBaseScale(TargetFrame) * sc
          ensureScale(TargetFrame, eff)
          ensurePoint(TargetFrame, "TOPLEFT", UIParent, "TOPLEFT", (bt[1] * sx) / eff - 6, (-bt[2] * sy) / eff + 8)
        end
      end)
    end

    -- 9. 小地图（已与菜单/眼睛独立，支持独立移动与缩放）
    local bm = boxes[9]
    if bm then
      local sc = clampHudScale(bm[5])
      ANILLA_HUD_SCALES.minimap = sc
      pcall(function()
        if MinimapCluster then
          pinUserPlaced(MinimapCluster)
          local eff = getBaseScale(MinimapCluster) * sc
          ensureScale(MinimapCluster, eff)
          local rxUi = (bm[1] + bm[3] - sw) * sx
          local ryUi = -bm[2] * sy
          ensurePoint(MinimapCluster, "TOPRIGHT", UIParent, "TOPRIGHT", rxUi / eff, ryUi / eff)
        end
      end)
    end

    -- 11. 队伍框体（兼容 DragonUI_PartyFrames 与原版 PartyMemberFrame1~4）
    local bparty = boxes[11]
    if bparty then
      local sc = clampHudScale(bparty[5])
      ANILLA_HUD_SCALES.party = sc
      pcall(function()
        local ux = bparty[1] * sx
        local uy = -bparty[2] * sy
        if DragonUI_PartyFrames then
          pinUserPlaced(DragonUI_PartyFrames)
          local asc = DragonUI_PartyFrames.GetScale and DragonUI_PartyFrames:GetScale() or 1.0
          if asc < 0.1 then asc = 1.0 end
          ensurePoint(DragonUI_PartyFrames, "TOPLEFT", UIParent, "TOPLEFT", ux / asc, uy / asc)
          for i = 1, 4 do
            local pm = _G["PartyMemberFrame" .. i]
            if pm then
              local eff = getBaseScale(pm) * sc
              ensureScale(pm, eff)
            end
          end
          if DragonUI_OnMobilePartyLayout then pcall(DragonUI_OnMobilePartyLayout, sc) end
        else
          local pm1 = _G["PartyMemberFrame1"]
          if pm1 then
            pinUserPlaced(pm1)
            local eff = getBaseScale(pm1) * sc
            ensureScale(pm1, eff)
            ensurePoint(pm1, "TOPLEFT", UIParent, "TOPLEFT", ux / eff, uy / eff)
          end
          for i = 2, 4 do
            local pm = _G["PartyMemberFrame" .. i]
            if pm then
              ensureScale(pm, getBaseScale(pm) * sc)
            end
          end
        end
      end)
    end

    -- 12. 团队框体（优先智能接管 GridLayoutFrame，其次 CompactRaidFrameContainer / 原版 RaidPullout1）
    local braid = boxes[12]
    if braid then
      local sc = clampHudScale(braid[5])
      ANILLA_HUD_SCALES.raid = sc
      pcall(function()
        local ux = braid[1] * sx
        local uy = -braid[2] * sy
        local rf = GridLayoutFrame or CompactRaidFrameContainer or RaidPullout1
        if rf then
          pinUserPlaced(rf)
          local eff = getBaseScale(rf) * sc
          ensureScale(rf, eff)
          ensurePoint(rf, "TOPLEFT", UIParent, "TOPLEFT", ux / eff, uy / eff)
        end
      end)
    end

    -- 13. 施法条（兼容 DragonUI 玩家施法条与原版 CastingBarFrame）
    local bcast = boxes[13]
    if bcast then
      local sc = clampHudScale(bcast[5])
      ANILLA_HUD_SCALES.castbar = sc
      pcall(function()
        local cxUi = (bcast[1] + bcast[3] * 0.5) * sx
        local cyUi = -(bcast[2] + bcast[4] * 0.5) * sy
        if DragonUI_PlayerCastbar then
          pinUserPlaced(DragonUI_PlayerCastbar)
          local asc = DragonUI_PlayerCastbar.GetScale and DragonUI_PlayerCastbar:GetScale() or 1.0
          if asc < 0.1 then asc = 1.0 end
          ensurePoint(DragonUI_PlayerCastbar, "CENTER", UIParent, "TOPLEFT", cxUi / asc, cyUi / asc)
          if DragonUIPlayerCastbarContainer then
            local eff = getBaseScale(DragonUIPlayerCastbarContainer) * sc
            ensureScale(DragonUIPlayerCastbarContainer, eff)
            ensurePoint(DragonUIPlayerCastbarContainer, "CENTER", DragonUI_PlayerCastbar, "CENTER", 0, 0)
          end
        elseif CastingBarFrame then
          pinUserPlaced(CastingBarFrame)
          local eff = getBaseScale(CastingBarFrame) * sc
          ensureScale(CastingBarFrame, eff)
          ensurePoint(CastingBarFrame, "CENTER", UIParent, "TOPLEFT", cxUi / eff, cyUi / eff)
        end
      end)
    end

    -- 14. 增益 Buff（兼容 DragonUI_Buff 与原版 BuffFrame）
    local bbuff = boxes[14]
    if bbuff then
      local sc = clampHudScale(bbuff[5])
      ANILLA_HUD_SCALES.buffs = sc
      pcall(function()
        local rxUi = (bbuff[1] + bbuff[3] - sw) * sx
        local ryUi = -bbuff[2] * sy
        if DragonUI_Buff then
          pinUserPlaced(DragonUI_Buff)
          local asc = DragonUI_Buff.GetScale and DragonUI_Buff:GetScale() or 1.0
          if asc < 0.1 then asc = 1.0 end
          ensurePoint(DragonUI_Buff, "TOPRIGHT", UIParent, "TOPRIGHT", rxUi / asc, ryUi / asc)
          if DragonUI_OnMobileBuffLayout then
            pcall(DragonUI_OnMobileBuffLayout, sc)
          elseif BuffFrame then
            ensureScale(BuffFrame, getBaseScale(BuffFrame) * sc)
          end
        elseif BuffFrame then
          pinUserPlaced(BuffFrame)
          local eff = getBaseScale(BuffFrame) * sc
          ensureScale(BuffFrame, eff)
          ensurePoint(BuffFrame, "TOPRIGHT", UIParent, "TOPRIGHT", rxUi / eff, ryUi / eff)
        end
      end)
    end

    -- 15. 减益 Debuff（兼容 DragonUI_Debuffs 与原版独立 DebuffButton 锚点）
    local bdeb = boxes[15]
    if bdeb then
      local sc = clampHudScale(bdeb[5])
      ANILLA_HUD_SCALES.debuffs = sc
      pcall(function()
        local rxUi = (bdeb[1] + bdeb[3] - sw) * sx
        local ryUi = -bdeb[2] * sy
        if DragonUI_Debuffs then
          pinUserPlaced(DragonUI_Debuffs)
          local asc = DragonUI_Debuffs.GetScale and DragonUI_Debuffs:GetScale() or 1.0
          if asc < 0.1 then asc = 1.0 end
          ensurePoint(DragonUI_Debuffs, "TOPRIGHT", UIParent, "TOPRIGHT", rxUi / asc, ryUi / asc)
          if DragonUI_OnMobileDebuffLayout then
            pcall(DragonUI_OnMobileDebuffLayout, sc)
          else
            for i = 1, 16 do
              local db = _G["DebuffButton" .. i]
              if db then
                ensureScale(db, getBaseScale(db) * sc)
              end
            end
          end
        else
          local anc = ensureDebuffAnchor()
          ensurePoint(anc, "TOPRIGHT", UIParent, "TOPRIGHT", rxUi, ryUi)
          positionStockDebuffs(sc)
        end
      end)
    end
  end

  -- 彻底隐藏 3.3.5a 原版灰色聊天输入框边框贴图与 [英] 语言切换按钮，避免弹出原生丑灰条或遮挡发送键
  local function stripStockEditBoxArt(eb)
    if not eb then return end
    pcall(function()
      local name = eb.GetName and eb:GetName() or "ChatFrame1EditBox"
      local suffixes = {
        "Left", "Mid", "Right",
        "FocusLeft", "FocusMid", "FocusRight",
      }
      for _, suf in ipairs(suffixes) do
        local tex = _G[name .. suf]
        if tex then
          if tex.SetAlpha then tex:SetAlpha(0) end
          if tex.Hide then tex:Hide() end
        end
      end
      for _, key in ipairs({ "left", "mid", "right", "focusLeft", "focusMid", "focusRight" }) do
        local tex = eb[key]
        if tex then
          if tex.SetAlpha then tex:SetAlpha(0) end
          if tex.Hide then tex:Hide() end
        end
      end
      if eb.GetRegions then
        local regs = { eb:GetRegions() }
        for _, r in ipairs(regs) do
          if r and r.GetObjectType and r:GetObjectType() == "Texture" then
            if r.SetAlpha then r:SetAlpha(0) end
            if r.Hide then r:Hide() end
          end
        end
      end
      local lang = _G[name .. "Language"] or ChatFrame1EditBoxLanguage
      if lang then
        if lang.SetAlpha then lang:SetAlpha(0) end
        if lang.EnableMouse then lang:EnableMouse(false) end
        if lang.Hide then lang:Hide() end
        if lang.HookScript and not lang.__anillaLangHideHook then
          lang.__anillaLangHideHook = true
          lang:HookScript("OnShow", function(self)
            self:Hide()
          end)
        end
      end
    end)
  end

  local function configureChatEditBox(eb, uiW, force)
    if not eb then return end
    local boxW = math.min(440, uiW * 0.46)
    ensurePoint(eb, "CENTER", UIParent, "CENTER", -34, 96)
    ensureCachedSize(eb, boxW, 30, force)
    if eb.SetAutoFocus and not eb.__anillaAutoFocusOff then
      eb.__anillaAutoFocusOff = true
      eb:SetAutoFocus(false)
    end
    if eb.SetTextInsets and not eb.__anillaInsetsSet then
      eb.__anillaInsetsSet = true
      pcall(function() eb:SetTextInsets(4, 6, 0, 0) end)
    end

    -- 确保聊天输入条与发送按钮始终位于 DIALOG 层（高过背包/人物等 HIGH 面板），发物品链接时清晰可见
    if eb.SetFrameStrata then pcall(eb.SetFrameStrata, eb, "DIALOG") end
    if eb.SetFrameLevel then pcall(eb.SetFrameLevel, eb, 90) end
    local curLvl = eb.GetFrameLevel and eb:GetFrameLevel() or 90
    if curLvl < 10 and eb.SetFrameLevel then
      eb:SetFrameLevel(90)
      curLvl = 90
    end

    -- 为聊天输入条套上与全套移动端 HUD 风格一致的古铜暗金细框底板（作为 eb 子框体随显随隐，平时完全消失）
    if not AnillaChatInputBg then
      local ok, bg = pcall(CreateFrame, "Frame", "AnillaChatInputBg", eb)
      if ok and bg then
        bg:SetFrameStrata("DIALOG")
        bg:SetFrameLevel(curLvl - 1)
        if bg.EnableMouse then bg:EnableMouse(false) end
        bg:SetPoint("TOPLEFT", eb, "TOPLEFT", -10, 4)
        bg:SetPoint("BOTTOMRIGHT", eb, "BOTTOMRIGHT", 76, -4)
        if bg.SetBackdrop then
          pcall(function()
            bg:SetBackdrop({
              bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
              edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
              tile = true, tileSize = 16, edgeSize = 12,
              insets = { left = 3, right = 3, top = 3, bottom = 3 },
            })
            bg:SetBackdropColor(0.03, 0.04, 0.07, 0.90)
            bg:SetBackdropBorderColor(0.75, 0.64, 0.39, 0.95)
          end)
        end
        AnillaChatInputBg = bg
      end
    else
      if AnillaChatInputBg.SetFrameStrata then pcall(AnillaChatInputBg.SetFrameStrata, AnillaChatInputBg, "DIALOG") end
      if AnillaChatInputBg.SetFrameLevel then pcall(AnillaChatInputBg.SetFrameLevel, AnillaChatInputBg, curLvl - 1) end
    end

    -- 在输入条右侧干净放置一颗同风格古铜「发送」按钮（完全不与原版图标重叠），配合软键盘回车双保险发消息
    if not AnillaChatSendBtn then
      local ok, sendBtn = pcall(CreateFrame, "Button", "AnillaChatSendBtn", eb)
      if ok and sendBtn then
        sendBtn:SetFrameStrata("DIALOG")
        sendBtn:SetFrameLevel(curLvl + 2)
        sendBtn:SetWidth(64)
        sendBtn:SetHeight(26)
        sendBtn:SetPoint("LEFT", eb, "RIGHT", 6, 0)
        if sendBtn.SetBackdrop then
          pcall(function()
            sendBtn:SetBackdrop({
              bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
              edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
              tile = true, tileSize = 16, edgeSize = 10,
              insets = { left = 2, right = 2, top = 2, bottom = 2 },
            })
            sendBtn:SetBackdropColor(0.24, 0.16, 0.08, 0.94)
            sendBtn:SetBackdropBorderColor(0.84, 0.72, 0.44, 0.96)
          end)
        end
        local lbl = sendBtn:CreateFontString(nil, "OVERLAY")
        local fontPath, _, fontFlags = getHudFont()
        pcall(function() lbl:SetFont(fontPath, 13, fontFlags) end)
        lbl:SetPoint("CENTER", sendBtn, "CENTER", 0, 0)
        lbl:SetTextColor(1.0, 0.94, 0.76, 1.0)
        lbl:SetText("发送")
        sendBtn:SetScript("OnClick", function()
          pcall(function()
            if ChatEdit_OnEnterPressed then
              ChatEdit_OnEnterPressed(eb)
            elseif eb.GetScript then
              local fn = eb:GetScript("OnEnterPressed")
              if fn then fn(eb) end
            end
            if eb.ClearFocus then eb:ClearFocus() end
            eb:Hide()
          end)
        end)
        AnillaChatSendBtn = sendBtn
      end
    else
      if AnillaChatSendBtn.SetFrameStrata then pcall(AnillaChatSendBtn.SetFrameStrata, AnillaChatSendBtn, "DIALOG") end
      if AnillaChatSendBtn.SetFrameLevel then pcall(AnillaChatSendBtn.SetFrameLevel, AnillaChatSendBtn, curLvl + 2) end
    end

    if eb.HookScript and not eb.__anillaEditHideHook then
      eb.__anillaEditHideHook = true
      eb:HookScript("OnShow", function(self)
        stripStockEditBoxArt(self)
      end)
      eb:HookScript("OnEditFocusLost", function(self)
        self:Hide()
      end)
      eb:HookScript("OnEscapePressed", function(self)
        if self.ClearFocus then self:ClearFocus() end
        self:Hide()
      end)
      eb:HookScript("OnEnterPressed", function(self)
        if self.HasFocus and not self:HasFocus() then
          self:Hide()
        end
      end)
    end

    if not eb.__anillaArtStripped then
      eb.__anillaArtStripped = true
      stripStockEditBoxArt(eb)
    end

    local focused = eb.HasFocus and eb:HasFocus()
    if not focused and eb:IsShown() then
      eb:Hide()
    end
  end

  local function positionChatFrameFromCache(uiW, uiH, force)
    if not lastStockLayout or not lastStockLayout.boxes or not UIParent then return end
    local sw, sh = lastStockLayout.sw, lastStockLayout.sh
    local bc = lastStockLayout.boxes[5]
    if not bc then return end
    local cx, cy, cw, ch = bc[1], bc[2], bc[3], bc[4]
    if not sh or sh <= 1 then return end
    if not uiW or not uiH then
      uiW, uiH = readUiSize()
    end
    -- 新版聊天系统（11_chat.lua）接管底中纯文字滚动层，彻底清除原版 ChatFrame1 边框与综合/战斗记录标签。
    if AnillaUI and AnillaUI.PositionHudChatTicker then
      pcall(AnillaUI.PositionHudChatTicker, cx, cy, cw, ch, sw, sh, uiW, uiH, force)
      configureChatEditBox(ChatFrame1EditBox or ChatFrameEditBox, uiW, force)
      return
    end
    pcall(function()
      local sx = uiW / sw
      local sy = uiH / sh

      if ChatFrame1 then
        pinUserPlaced(ChatFrame1)
        if not chatChromeCleaned or force then
          if ChatFrame1.SetClampedToScreen then ChatFrame1:SetClampedToScreen(true) end
          if FCF_SetLocked then pcall(FCF_SetLocked, ChatFrame1, 1) end
          if CHAT_FRAME_TEXTURES then
            for _, suffix in ipairs(CHAT_FRAME_TEXTURES) do
              local tex1 = _G["ChatFrame1" .. suffix]
              if tex1 and tex1.SetAlpha then tex1:SetAlpha(0) end
              local tex2 = _G["ChatFrame2" .. suffix]
              if tex2 and tex2.SetAlpha then tex2:SetAlpha(0) end
            end
          end
          if ChatFrame1Background then
            ChatFrame1Background:SetAlpha(0)
          end
          chatChromeCleaned = true
        end
        -- 原生聊天框紧贴绘制古铜外框的左内边与下内边（彻底消除左侧空白缩进）
        local leftUi = (cx + 4) * sx
        local bottomUi = (sh - (cy + ch) + 4) * sy
        local wUi = math.max(180, (cw - 8) * sx)
        local hUi = math.max(50, (ch - 36) * sy)
        ensurePoint(ChatFrame1, "BOTTOMLEFT", UIParent, "BOTTOMLEFT", leftUi, bottomUi)
        ensureCachedSize(ChatFrame1, wUi, hUi, force)

        -- 仅当原版侧边聊天按钮被重新拉出时才补隐藏，避免每次巡检做无用写入
        if (ChatFrame1ButtonFrame and ChatFrame1ButtonFrame:IsShown())
          or (FriendsMicroButton and FriendsMicroButton:IsShown())
          or (ChatFrameMenuButton and ChatFrameMenuButton:IsShown())
          or force
        then
          safeHide(ChatFrame1ButtonFrame)
          safeHide(ChatFrame2ButtonFrame)
          safeHide(ChatFrame1ButtonFrameUpButton)
          safeHide(ChatFrame1ButtonFrameDownButton)
          safeHide(ChatFrame1ButtonFrameBottomButton)
          safeHide(ChatFrame1ResizeButton)
          safeHide(FriendsMicroButton)
          safeHide(ChatFrameMenuButton)
          safeHide(ChatFrame1UpButton)
          safeHide(ChatFrame1DownButton)
          safeHide(ChatFrame1BottomButton)
        end
        if GeneralDockManager then
          ensurePoint(GeneralDockManager, "BOTTOMLEFT", ChatFrame1, "TOPLEFT", -4, 2)
          ensureCachedSize(GeneralDockManager, math.max(110, wUi - 96 * sx), nil, force)
        end
      end
      configureChatEditBox(ChatFrame1EditBox or ChatFrameEditBox, uiW, force)
    end)
  end

  -- 聊天区与全部 16 模块编辑态中文名称占位层
  local HUD_GROUP_NAMES = {
    "摇杆与切条",
    "快捷栏 3×2",
    "右侧动作区",
    "宠物动作条",
    "聊天区",
    "底边经验条",
    "玩家框体",
    "目标框体",
    "小地图",
    "菜单与眼睛",
    "队伍框体",
    "团队框体",
    "施法条",
    "增益 Buff",
    "减益 Debuff",
    "AOE 取消",
  }

  local function isHudGroupPresent(idx)
    if idx == 4 then
      return (HasPetUI and HasPetUI()) and true or false
    elseif idx == 8 then
      return (UnitExists and UnitExists("target")) and true or false
    elseif idx == 11 then
      return (GetNumPartyMembers and GetNumPartyMembers() > 0) and true or false
    elseif idx == 12 then
      return ((GetNumRaidMembers and GetNumRaidMembers() > 0)
        or (GridLayoutFrame and GridLayoutFrame:IsShown())
        or (CompactRaidFrameContainer and CompactRaidFrameContainer:IsShown())
        or (RaidPullout1 and RaidPullout1:IsShown())) and true or false
    elseif idx == 13 then
      return ((UnitCastingInfo and UnitCastingInfo("player"))
        or (UnitChannelInfo and UnitChannelInfo("player"))
        or (DragonUIPlayerCastbarContainer and DragonUIPlayerCastbarContainer:IsShown())
        or (CastingBarFrame and CastingBarFrame:IsShown())) and true or false
    elseif idx == 14 then
      return ((BuffButton1 and BuffButton1:IsShown())
        or (TempEnchant1 and TempEnchant1:IsShown())) and true or false
    elseif idx == 15 then
      return (DebuffButton1 and DebuffButton1:IsShown()) and true or false
    elseif idx == 16 then
      return false
    end
    return true
  end

  local editOverlay = nil
  local function ensureEditOverlay()
    if editOverlay then return editOverlay end
    local ov = CreateFrame("Frame", "ANILLA_EDIT_OVERLAY", UIParent)
    ov:SetAllPoints(UIParent)
    ov:SetFrameStrata("FULLSCREEN_DIALOG")
    ov:SetFrameLevel(40)
    ov:EnableMouse(false)

    local banner = CreateFrame("Frame", nil, ov)
    banner:SetSize(460, 26)
    banner:EnableMouse(false)
    local bbg = banner:CreateTexture(nil, "BACKGROUND")
    bbg:SetAllPoints(banner)
    bbg:SetTexture(0.05, 0.08, 0.14, 0.88)
    local fontPath = getHudFont()
    local btxt = banner:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    pcall(function() btxt:SetFont(fontPath, 13, "OUTLINE") end)
    btxt:SetPoint("CENTER", banner, "CENTER", 0, 0)
    btxt:SetJustifyH("CENTER")
    banner.text = btxt
    ov.banner = banner

    ov.items = {}
    for i = 1, 16 do
      local item = CreateFrame("Frame", nil, ov)
      item:EnableMouse(false)
      local bg = item:CreateTexture(nil, "BACKGROUND")
      bg:SetAllPoints(item)
      bg:SetTexture(0.08, 0.07, 0.16, 0.68)
      item.bg = bg

      local centerTitle = item:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
      pcall(function() centerTitle:SetFont(fontPath, 15, "OUTLINE") end)
      centerTitle:SetPoint("CENTER", item, "CENTER", 0, 5)
      centerTitle:SetJustifyH("CENTER")
      item.centerTitle = centerTitle

      local centerSub = item:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      pcall(function() centerSub:SetFont(fontPath, 11, "OUTLINE") end)
      centerSub:SetPoint("TOP", centerTitle, "BOTTOM", 0, -2)
      centerSub:SetJustifyH("CENTER")
      item.centerSub = centerSub

      local tagBg = item:CreateTexture(nil, "ARTWORK")
      tagBg:SetPoint("TOPLEFT", item, "TOPLEFT", 2, -2)
      tagBg:SetSize(110, 16)
      tagBg:SetTexture(0.04, 0.06, 0.10, 0.80)
      item.tagBg = tagBg

      local tagText = item:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      pcall(function() tagText:SetFont(fontPath, 11, "OUTLINE") end)
      tagText:SetPoint("LEFT", tagBg, "LEFT", 4, 0)
      tagText:SetJustifyH("LEFT")
      item.tagText = tagText

      ov.items[i] = item
    end

    ov:Hide()
    editOverlay = ov
    return ov
  end

  local function updateEditOverlay(uiW, uiH)
    if not lastStockLayout or not lastStockLayout.editMode then
      if editOverlay then editOverlay:Hide() end
      return
    end
    pcall(function()
      local ov = ensureEditOverlay()
      ov:Show()
      local sw = lastStockLayout.sw
      local sh = lastStockLayout.sh
      local boxes = lastStockLayout.boxes
      local sel = lastStockLayout.selIdx or 0
      local snapOn = lastStockLayout.snapOn and true or false
      if not sh or sh <= 1 or not boxes then return end
      local sx = uiW / sw
      local sy = uiH / sh
      local hudS = math.max(0.55, math.min(1.65, sh / 900.0))

      -- 顶部工具栏正下方状态胶囊（清晰显示当前选中模块、缩放百分比与吸附开关）
      local selName = HUD_GROUP_NAMES[sel] or "未选中"
      local selPct = (sel >= 1 and sel <= 16 and boxes[sel]) and math.floor(clampHudScale(boxes[sel][5]) * 100 + 0.5) or 100
      ov.banner:ClearAllPoints()
      ov.banner:SetPoint("TOP", UIParent, "TOP", 0, -(74.0 * hudS * sy))
      ov.banner.text:SetText(string.format(
        "|cffffd24d选中：%s (%d%%)|r   |cff94d2ff吸附：%s|r   |cffd6d6d6拖动移位 · 点-/+或拉右下角缩放|r",
        selName, selPct, snapOn and "开" or "关"
      ))
      local bw = math.max(360, (ov.banner.text:GetStringWidth() or 360) + 28)
      ov.banner:SetWidth(bw)

      for i = 1, 16 do
        local b = boxes[i]
        local item = ov.items[i]
        if b and item then
          local wUi = math.max(24, b[3] * sx)
          local hUi = math.max(18, b[4] * sy)
          item:ClearAllPoints()
          item:SetPoint("TOPLEFT", UIParent, "TOPLEFT", b[1] * sx, -b[2] * sy)
          item:SetSize(wUi, hUi)
          item:Show()

          local name = HUD_GROUP_NAMES[i] or ("HUD " .. i)
          local pct = math.floor(clampHudScale(b[5]) * 100 + 0.5)
          local isSel = (i == sel)
          local present = isHudGroupPresent(i)

          if not present then
            -- 游戏当前未出现该 HUD：半透明占位底 + 居中写入大号中文名称
            if isSel then
              item.bg:SetTexture(0.24, 0.17, 0.05, 0.72)
              item.centerTitle:SetTextColor(1.0, 0.88, 0.36, 1.0)
            else
              item.bg:SetTexture(0.08, 0.07, 0.16, 0.72)
              item.centerTitle:SetTextColor(0.95, 0.88, 0.62, 1.0)
            end
            item.bg:Show()
            item.tagBg:Hide()
            item.tagText:Hide()
            item.centerTitle:Show()
            item.centerTitle:ClearAllPoints()
            if hUi >= 42 then
              item.centerTitle:SetPoint("CENTER", item, "CENTER", 0, 7)
              item.centerTitle:SetText(name)
              item.centerSub:SetText(string.format("未显示 · %d%%", pct))
              item.centerSub:SetTextColor(0.75, 0.82, 0.94, 0.95)
              item.centerSub:Show()
            else
              item.centerTitle:SetPoint("CENTER", item, "CENTER", 0, 0)
              item.centerTitle:SetText(string.format("%s (%d%%)", name, pct))
              item.centerSub:Hide()
            end
          else
            -- 游戏当前已显示该 HUD：不遮挡真实界面，左上角贴小标牌
            item.bg:Hide()
            item.centerTitle:Hide()
            item.centerSub:Hide()
            item.tagBg:Show()
            item.tagText:Show()
            item.tagText:SetText(string.format("%s %d%%", name, pct))
            if isSel then
              item.tagText:SetTextColor(1.0, 0.86, 0.32, 1.0)
              item.tagBg:SetTexture(0.22, 0.15, 0.04, 0.86)
            else
              item.tagText:SetTextColor(0.78, 0.92, 1.0, 0.96)
              item.tagBg:SetTexture(0.04, 0.06, 0.10, 0.80)
            end
            local tw = math.min(wUi - 4, math.max(52, (item.tagText:GetStringWidth() or 60) + 10))
            item.tagBg:SetWidth(math.max(20, tw))
          end
        end
      end
    end)
  end

  function ANILLA_APPLY_STOCK_LAYOUT(sw, sh, editMode, selIdx, snapOn, boxes)
    if applyingStock then return end
    applyingStock = true
    ANILLA_EDIT_MODE = editMode and true or false
    lastStockLayout = {
      sw = sw,
      sh = sh,
      editMode = ANILLA_EDIT_MODE,
      selIdx = selIdx or 0,
      snapOn = snapOn and true or false,
      boxes = boxes,
    }
    -- 仅在全部修改之前读取一次 UIParent 尺寸，避免中途触发同步 settle(lua) 布局求解
    local uiW, uiH = readUiSize()
    positionUnitFramesFromCache(uiW, uiH)
    positionWatchFrame()
    positionChatFrameFromCache(uiW, uiH, true)
    updateEditOverlay(uiW, uiH)
    applyingStock = false
  end

  -- 挂钩原版布局重算、聊天激活、Debuff 重排与框体显隐，确保自定义位置与缩放绝不被重置
  if hooksecurefunc then
    local function reapplyManaged()
      if applyingStock or not lastStockLayout then return end
      applyingStock = true
      local uiW, uiH = readUiSize()
      positionUnitFramesFromCache(uiW, uiH)
      positionChatFrameFromCache(uiW, uiH, false)
      positionWatchFrame()
      if ANILLA_EDIT_MODE then
        updateEditOverlay(uiW, uiH)
      end
      applyingStock = false
    end
    local function keepCustomChatEditArt()
      stripStockEditBoxArt(ChatFrame1EditBox or ChatFrameEditBox)
    end
    local function keepCustomDebuffs()
      if applyingStock then return end
      positionStockDebuffs(ANILLA_HUD_SCALES and ANILLA_HUD_SCALES.debuffs or 1.0)
    end
    pcall(hooksecurefunc, "FCF_DockUpdate", reapplyManaged)
    pcall(hooksecurefunc, "FCF_UpdateDockPosition", reapplyManaged)
    pcall(hooksecurefunc, "UIParent_ManageFramePositions", reapplyManaged)
    pcall(hooksecurefunc, "DebuffButton_UpdateAnchors", keepCustomDebuffs)
    pcall(hooksecurefunc, "ChatEdit_UpdateHeader", keepCustomChatEditArt)
    pcall(hooksecurefunc, "ChatEdit_ActivateChat", keepCustomChatEditArt)
  end
  if TargetFrame and TargetFrame.HookScript and not TargetFrame.__anillaPosHook then
    TargetFrame.__anillaPosHook = true
    TargetFrame:HookScript("OnShow", function()
      positionUnitFramesFromCache()
    end)
  end

  -- 5. 圆形菜单 10 项原生系统面板直调入口（不依赖按键绑定，100% 稳定触发）
  function ANILLA_OPEN_RADIAL_PANEL(idx)
    pcall(function()
      if idx == 0 then
        if AnillaUI and AnillaUI.ToggleCharacter then
          AnillaUI.ToggleCharacter("PaperDollFrame")
        elseif ToggleCharacter then
          ToggleCharacter("PaperDollFrame")
        elseif ToggleFrame and CharacterFrame then
          ToggleFrame(CharacterFrame)
        end
      elseif idx == 1 then
        if AnillaUI and AnillaUI.ToggleSpellBook then
          AnillaUI.ToggleSpellBook(BOOKTYPE_SPELL or "spell")
        elseif ToggleSpellBook then
          ToggleSpellBook(BOOKTYPE_SPELL or "spell")
        elseif ToggleFrame and SpellBookFrame then
          ToggleFrame(SpellBookFrame)
        end
      elseif idx == 2 then
        local lvl = UnitLevel and UnitLevel("player") or 80
        local minLvl = SHOW_TALENT_LEVEL or 10
        if lvl < minLvl then
          if UIErrorsFrame and UIErrorsFrame.AddMessage then
            UIErrorsFrame:AddMessage("需要达到 " .. minLvl .. " 级才能解锁天赋", 1.0, 0.82, 0.1)
          end
        elseif AnillaUI and AnillaUI.ToggleTalents then
          AnillaUI.ToggleTalents()
        elseif ToggleTalentFrame then
          ToggleTalentFrame()
        elseif TalentMicroButton and TalentMicroButton.GetScript then
          local fn = TalentMicroButton:GetScript("OnClick")
          if fn then fn(TalentMicroButton) end
        end
      elseif idx == 3 then
        if AnillaUI and AnillaUI.ToggleAchievements then
          AnillaUI.ToggleAchievements()
        elseif ToggleAchievementFrame then
          ToggleAchievementFrame()
        elseif AchievementMicroButton and AchievementMicroButton.GetScript then
          local fn = AchievementMicroButton:GetScript("OnClick")
          if fn then fn(AchievementMicroButton) end
        end
      elseif idx == 4 then
        if AnillaUI and AnillaUI.ToggleQuestLog then
          AnillaUI.ToggleQuestLog()
        elseif ToggleFrame and QuestLogFrame then
          ToggleFrame(QuestLogFrame)
        elseif ToggleQuestLog then
          ToggleQuestLog()
        elseif QuestLogMicroButton and QuestLogMicroButton.GetScript then
          local fn = QuestLogMicroButton:GetScript("OnClick")
          if fn then fn(QuestLogMicroButton) end
        end
      elseif idx == 5 then
        if AnillaUI and AnillaUI.ToggleBags then
          AnillaUI.ToggleBags()
        else
          local anyOpen = false
          for i = 1, 13 do
            local cf = _G["ContainerFrame" .. i]
            if cf and cf:IsShown() then anyOpen = true; break end
          end
          if anyOpen then
            if CloseAllBags then
              CloseAllBags()
            else
              for b = 0, 4 do if CloseBag then CloseBag(b) end end
            end
          else
            if OpenAllBags then
              OpenAllBags(true)
            elseif ToggleBackpack then
              ToggleBackpack()
            else
              for b = 0, 4 do if OpenBag then OpenBag(b) end end
            end
          end
        end
      elseif idx == 6 then
        if AnillaUI and AnillaUI.ToggleSocial then
          AnillaUI.ToggleSocial(1)
        elseif ToggleFriendsFrame then
          ToggleFriendsFrame(1)
        elseif ToggleFrame and FriendsFrame then
          ToggleFrame(FriendsFrame)
        end
      elseif idx == 7 then
        local lvl = UnitLevel and UnitLevel("player") or 80
        local minLvl = SHOW_PVP_LEVEL or 10
        if lvl < minLvl then
          if UIErrorsFrame and UIErrorsFrame.AddMessage then
            UIErrorsFrame:AddMessage("需要达到 " .. minLvl .. " 级才能解锁 PvP 面板", 1.0, 0.82, 0.1)
          end
        elseif AnillaUI and AnillaUI.TogglePvp then
          AnillaUI.TogglePvp()
        elseif TogglePVPFrame then
          TogglePVPFrame()
        elseif ToggleCharacter then
          ToggleCharacter("PVPFrame")
        end
      elseif idx == 8 then
        local lvl = UnitLevel and UnitLevel("player") or 80
        local minLvl = SHOW_LFD_LEVEL or 15
        if lvl < minLvl then
          if UIErrorsFrame and UIErrorsFrame.AddMessage then
            UIErrorsFrame:AddMessage("需要达到 " .. minLvl .. " 级才能解锁地下城查找器", 1.0, 0.82, 0.1)
          end
        elseif AnillaUI and AnillaUI.ToggleLfd then
          AnillaUI.ToggleLfd()
        elseif ToggleLFDParentFrame then
          ToggleLFDParentFrame()
        elseif ToggleFrame and LFDParentFrame then
          ToggleFrame(LFDParentFrame)
        elseif ToggleLFGParentFrame then
          ToggleLFGParentFrame()
        end
      elseif idx == 9 then
        if AnillaUI and AnillaUI.ToggleGameMenu then
          AnillaUI.ToggleGameMenu()
        elseif ToggleGameMenu then
          ToggleGameMenu()
        elseif ToggleFrame and GameMenuFrame then
          ToggleFrame(GameMenuFrame)
        elseif GameMenuFrame then
          if GameMenuFrame:IsShown() then GameMenuFrame:Hide() else GameMenuFrame:Show() end
        end
      end
    end)
  end

  -- 编辑态显隐切换：由 ANILLA_EDIT_OVERLAY 统一为全部 16 个模块绘制高清中文名称与占位框
  function ANILLA_SET_EDIT_MODE(editing)
    ANILLA_EDIT_MODE = editing and true or false
    if lastStockLayout then
      lastStockLayout.editMode = ANILLA_EDIT_MODE
      local uiW, uiH = readUiSize()
      updateEditOverlay(uiW, uiH)
    elseif not ANILLA_EDIT_MODE and editOverlay then
      editOverlay:Hide()
    end
  end

  -- 5a. AOE 滑动瞄准高清中文提示浮层（顶部状态胶囊 + 红色取消圆叉下方文字，完全非交互零阻挡）
  local aoeHintOverlay = nil
  local function ensureAoeHintOverlay()
    if aoeHintOverlay then return aoeHintOverlay end
    local ov = CreateFrame("Frame", "ANILLA_AOE_HINT_OVERLAY", UIParent)
    ov:SetAllPoints(UIParent)
    ov:SetFrameStrata("FULLSCREEN_DIALOG")
    ov:SetFrameLevel(45)
    ov:EnableMouse(false)

    local fontPath = getHudFont()

    local pill = CreateFrame("Frame", nil, ov)
    pill:SetSize(280, 32)
    pill:SetPoint("TOP", UIParent, "TOP", 0, -48)
    pill:EnableMouse(false)
    pill:SetBackdrop({
      bgFile = "Interface\\Buttons\\WHITE8X8",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    pill:SetBackdropColor(0.08, 0.07, 0.06, 0.90)
    pill:SetBackdropBorderColor(0.82, 0.68, 0.34, 0.96)
    local ptxt = pill:CreateFontString(nil, "OVERLAY")
    pcall(function() ptxt:SetFont(fontPath, 15, "OUTLINE") end)
    ptxt:SetPoint("CENTER", pill, "CENTER", 0, 0)
    ptxt:SetJustifyH("CENTER")
    pill.text = ptxt
    ov.pill = pill

    local ctag = ov:CreateFontString(nil, "OVERLAY")
    pcall(function() ctag:SetFont(fontPath, 15, "OUTLINE") end)
    ctag:SetJustifyH("CENTER")
    ov.cancelTag = ctag

    ov:Hide()
    aoeHintOverlay = ov
    return ov
  end

  function ANILLA_SET_AOE_HINT(mode, cx, cy, cr, hover, sw, sh)
    pcall(function()
      if not mode or mode == 0 then
        if aoeHintOverlay then aoeHintOverlay:Hide() end
        return
      end
      local ov = ensureAoeHintOverlay()
      local uiW, uiH = readUiSize()
      local sx = (sw and sw > 1) and (uiW / sw) or 1
      local sy = (sh and sh > 1) and (uiH / sh) or 1
      local isHover = (hover == 1 or hover == true)

      if mode == 2 and not isHover then
        ov.pill:SetBackdropColor(0.28, 0.05, 0.05, 0.94)
        ov.pill:SetBackdropBorderColor(1.0, 0.28, 0.24, 1.0)
        ov.pill.text:SetTextColor(1.0, 0.36, 0.30, 1.0)
        ov.pill.text:SetText("超出施法范围")
        ov.pill:Show()
      elseif isHover then
        ov.pill:SetBackdropColor(0.26, 0.05, 0.05, 0.92)
        ov.pill:SetBackdropBorderColor(1.0, 0.32, 0.26, 1.0)
        ov.pill.text:SetTextColor(1.0, 0.88, 0.82, 1.0)
        ov.pill.text:SetText("松手取消本次施法")
        ov.pill:Show()
      else
        ov.pill:SetBackdropColor(0.08, 0.07, 0.06, 0.88)
        ov.pill:SetBackdropBorderColor(0.84, 0.70, 0.36, 0.95)
        ov.pill.text:SetTextColor(1.0, 0.86, 0.32, 1.0)
        ov.pill.text:SetText("滑动瞄准落点 · 松手释放")
        ov.pill:Show()
      end
      local pw = math.max(190, (ov.pill.text:GetStringWidth() or 180) + 42)
      ov.pill:SetWidth(pw)

      local tagX = (tonumber(cx) or 0) * sx
      local rawY = (tonumber(cy) or 0) + (tonumber(cr) or 34) + 14
      if sh and sh > 1 and rawY > sh - 22 then
        rawY = math.max(12, (tonumber(cy) or 0) - (tonumber(cr) or 34) - 26)
      end
      local tagY = -(rawY * sy)
      ov.cancelTag:ClearAllPoints()
      ov.cancelTag:SetPoint("TOP", UIParent, "TOPLEFT", tagX, tagY)
      if isHover then
        ov.cancelTag:SetText("松手取消")
        ov.cancelTag:SetTextColor(1.0, 0.38, 0.32, 1.0)
      else
        ov.cancelTag:SetText("划入取消")
        ov.cancelTag:SetTextColor(0.98, 0.90, 0.82, 0.95)
      end
      ov:Show()
    end)
  end

  -- 5. 无软键盘语音转文字直接发送到当前活跃聊天频道（优先使用 11_chat.lua 选中的发言频道）
  function ANILLA_SEND_VOICE_CHAT(msg)
    if not msg or msg == "" then return end
    if AnillaUI and AnillaUI.SendVoiceChat then
      local ok = pcall(AnillaUI.SendVoiceChat, msg)
      if ok then return end
    end
    pcall(function()
      local eb = ChatFrame1EditBox or ChatFrameEditBox
      local chatType = "SAY"
      local target = nil
      if eb and eb.GetAttribute then
        local t = eb:GetAttribute("chatType")
        if type(t) == "string" and t ~= "" then
          chatType = t
        end
        if chatType == "WHISPER" then
          target = eb:GetAttribute("tellTarget")
          if not target or target == "" then chatType = "SAY" end
        elseif chatType == "CHANNEL" then
          target = eb:GetAttribute("channelTarget")
          if not target then chatType = "SAY" end
        end
      end
      if SendChatMessage then
        SendChatMessage(msg, chatType, nil, target)
      end
    end)
  end

  -- 5b. 点击底中聊天区 ▲ 展开箭头，开关全新独立聊天面板 AnillaChatFrame
  function ANILLA_TOGGLE_CHAT_PANEL()
    pcall(function()
      if AnillaUI and AnillaUI.ToggleChatPanel then
        AnillaUI.ToggleChatPanel()
      end
    end)
  end

  -- 5c. 接收 Android 语音识别状态/错误提示（kind: 0=普通提示, 1=错误提示, 2=无系统语音服务时自动拉起输入框）
  function ANILLA_ON_VOICE_STATUS(kind, msg)
    pcall(function()
      if AnillaUI and AnillaUI.Toast and msg and msg ~= "" then
        if kind == 1 then
          AnillaUI.Toast(msg, 1.0, 0.36, 0.30)
        elseif kind == 2 then
          AnillaUI.Toast(msg, 1.0, 0.86, 0.32)
        else
          AnillaUI.Toast(msg, 0.48, 0.96, 0.62)
        end
      elseif UIErrorsFrame and UIErrorsFrame.AddMessage and msg and msg ~= "" then
        UIErrorsFrame:AddMessage(msg, 1.0, 0.85, 0.25)
      end
      if kind == 2 and ANILLA_FOCUS_CHAT then
        ANILLA_FOCUS_CHAT()
      end
    end)
  end

  -- 点击底中聊天区打字气泡时打开并聚焦自定义古铜风格输入条（若已加载 11_chat.lua 则附带单行快捷发言频道切换）
  function ANILLA_FOCUS_CHAT()
    if AnillaUI and AnillaUI.FocusQuickChat then
      local ok, handled = pcall(AnillaUI.FocusQuickChat)
      if ok and handled then return end
    end
    pcall(function()
      local eb = ChatFrame1EditBox or ChatFrameEditBox
      local uiW = readUiSize()
      if eb then
        configureChatEditBox(eb, uiW, false)
        stripStockEditBoxArt(eb)
        eb:Show()
      end
      if ChatFrame_OpenChat then
        ChatFrame_OpenChat("")
      end
      if eb then
        configureChatEditBox(eb, uiW, false)
        stripStockEditBoxArt(eb)
        eb:Show()
        eb:SetFocus()
      end
    end)
  end

  -- 从背包/角色/链接等处「发到聊天」：若新版聊天面板已打开则直插面板输入框，否则拉起置顶快捷输入条
  function ANILLA_INSERT_CHAT_LINK(link)
    if not link or link == "" then return false end
    if AnillaUI and AnillaUI.InsertChatLinkIntoPanel then
      local ok, handled = pcall(AnillaUI.InsertChatLinkIntoPanel, link)
      if ok and handled then return true end
    end
    local ok = false
    pcall(function()
      local eb = (ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow())
        or ChatFrame1EditBox
        or ChatFrameEditBox
      if not eb then return end
      local uiW = readUiSize()
      local wasOpen = eb:IsShown() and eb.HasFocus and eb:HasFocus()
      local prevText = (wasOpen and eb.GetText and eb:GetText()) or ""

      if not wasOpen then
        if ChatFrame_OpenChat then
          ChatFrame_OpenChat("")
        elseif ChatEdit_ActivateChat then
          ChatEdit_ActivateChat(eb)
        end
      end

      -- 关键修复：解除 3.3.5a ChatFrame_OpenChat 埋下的下一帧 self:SetText(self.text) 覆写炸弹
      eb.setText = 0
      eb.text = nil

      configureChatEditBox(eb, uiW, false)
      stripStockEditBoxArt(eb)
      eb:Show()
      eb:SetFocus()

      local inserted = false
      if ChatEdit_InsertLink then
        inserted = ChatEdit_InsertLink(link) and true or false
      end
      local cur = (eb.GetText and eb:GetText()) or ""
      if (not inserted) or not string.find(cur, link, 1, true) then
        local sep = (prevText ~= "" and string.sub(prevText, -1) ~= " ") and " " or ""
        local nextText = (wasOpen and prevText ~= "") and (prevText .. sep .. link .. " ") or (link .. " ")
        if eb.SetText then
          eb:SetText(nextText)
        elseif eb.Insert then
          eb:Insert(link .. " ")
        end
      end
      eb.setText = 0
      eb.text = nil
      if eb.SetCursorPosition and eb.GetText then
        pcall(eb.SetCursorPosition, eb, #(eb:GetText() or ""))
      end
      eb:Show()
      eb:SetFocus()
      ok = true
    end)
    return ok
  end

  -- 软键盘被玩家手动收起时自动失焦并隐藏悬浮聊天输入条（同步通知 11_chat.lua 恢复输入区锚点）
  function ANILLA_BLUR_CHAT()
    if AnillaUI and AnillaUI.OnSoftKeyboardHidden then
      pcall(AnillaUI.OnSoftKeyboardHidden)
    end
    pcall(function()
      local eb = ChatFrame1EditBox or ChatFrameEditBox
      if not eb then return end
      local focused = eb.HasFocus and eb:HasFocus()
      if focused or eb:IsShown() then
        if ChatEdit_DeactivateChat then
          pcall(ChatEdit_DeactivateChat, eb)
        end
        if eb.ClearFocus then eb:ClearFocus() end
        eb:Hide()
      end
    end)
  end

  -- 低频巡检（每秒 1 次，且全量走 ensurePoint 差量检测）：未偏离时零布局写入，彻底避免 UI 重建掉帧
  local function keepChatAndWatchAligned()
    if applyingStock or not lastStockLayout then return end
    local now = GetTime and GetTime() or 0
    if now > 0 and (now - lastAlignCheckAt) < 1.0 then
      return
    end
    lastAlignCheckAt = now
    applyingStock = true
    local uiW, uiH = readUiSize()
    positionUnitFramesFromCache(uiW, uiH)
    positionChatFrameFromCache(uiW, uiH, false)
    positionWatchFrame()
    if ANILLA_EDIT_MODE then
      updateEditOverlay(uiW, uiH)
    end
    applyingStock = false
  end

  -- 单次轻量轮询函数：一次性打包动作条(1..66)、宠物条(1..10)、经验、自动攻击图标、阵营、光标与编辑标志
  function ANILLA_POLL_HUD()
    keepChatAndWatchAligned()
    local out = {}
    local faction = select(1, UnitFactionGroup("player")) or ""
    local curKind = GetCursorInfo and GetCursorInfo() or nil
    local carrying = (CursorHasItem and CursorHasItem())
      or (CursorHasSpell and CursorHasSpell())
      or (CursorHasMacro and CursorHasMacro())
      or (curKind ~= nil)
    local xp = UnitXP and UnitXP("player") or 0
    local xpMax = UnitXPMax and UnitXPMax("player") or 1
    if xpMax <= 0 then xpMax = 1 end
    local rested = (GetXPExhaustion and (GetXPExhaustion() or 0) > 0) and 1 or 0
    local editReq = ANILLA_EDIT_HUD_REQUESTED and 1 or 0
    ANILLA_EDIT_HUD_REQUESTED = false
    local voiceReq = ANILLA_VOICE_INPUT_REQUESTED and 1 or 0
    ANILLA_VOICE_INPUT_REQUESTED = false

    local _, classFile = UnitClass("player")
    local atkTex = ""
    if classFile == "HUNTER" and GetInventoryItemTexture then
      atkTex = GetInventoryItemTexture("player", 18) or ""
    end
    if atkTex == "" and GetInventoryItemTexture then
      atkTex = GetInventoryItemTexture("player", 16) or ""
    end
    if atkTex == "" then
      atkTex = "Interface\\Icons\\INV_Sword_04"
    end

    local modalOpen = (ANILLA_HAS_MODAL_PANEL and ANILLA_HAS_MODAL_PANEL()) and 1 or 0
    if AnillaUI and AnillaUI.SyncHudChatTicker then
      pcall(AnillaUI.SyncHudChatTicker, modalOpen == 1)
    end
    local suppressCarry = 0
    if (AnillaBagFrame and AnillaBagFrame:IsShown())
      or (AnillaBankFrame and AnillaBankFrame:IsShown())
      or (AnillaGuildBankFrame and AnillaGuildBankFrame:IsShown())
      or (AnillaCharacterFrame and AnillaCharacterFrame:IsShown())
    then
      suppressCarry = 1
    else
      for pi = 1, 4 do
        local sp = _G["StaticPopup" .. pi]
        if sp and sp:IsShown() then
          suppressCarry = 1
          break
        end
      end
    end
    out[1] = string.format(
      "H|%d|%d|%.4f|%d|%d|%s|%d|%d|%d",
      (faction == "Horde") and 1 or 0,
      carrying and 1 or 0,
      xp / xpMax,
      rested,
      editReq,
      atkTex,
      modalOpen,
      suppressCarry,
      voiceReq
    )

    local now = GetTime and GetTime() or 0
    local idx = 2
    local hasTarget = UnitExists and UnitExists("target") and true or false
    for slot = 1, 67 do
      local tex = GetActionTexture and GetActionTexture(slot) or nil
      if tex and tex ~= "" then
        local usable, noMana = nil, nil
        if IsUsableAction then
          usable, noMana = IsUsableAction(slot)
        end
        local start, dur, enable = 0, 0, 1
        if GetActionCooldown then
          start, dur, enable = GetActionCooldown(slot)
        end
        start = tonumber(start) or 0
        dur = tonumber(dur) or 0
        local remain = 0
        if enable ~= 0 and enable ~= false and dur > 0 and start > 0 then
          remain = start + dur - now
          if remain < 0 then remain = 0 end
          if remain > dur then remain = dur end
        end
        local onCd = (dur > 1.5 and remain > 0.05) and 1 or 0
        local oor = 0
        if hasTarget and IsActionInRange then
          local hasRange = true
          if ActionHasRange then hasRange = ActionHasRange(slot) and true or false end
          if hasRange and IsActionInRange(slot) == 0 then oor = 1 end
        end
        local act = ((IsCurrentAction and IsCurrentAction(slot)) or (IsAutoRepeatAction and IsAutoRepeatAction(slot))) and 1 or 0
        local cnt = GetActionCount and GetActionCount(slot) or 0
        out[idx] = string.format(
          "A|%d|%s|%d|%d|%d|%d|%.2f|%.2f|%d|%d",
          slot, tex, usable and 1 or 0, onCd, act, cnt, remain, dur, noMana and 1 or 0, oor
        )
        idx = idx + 1
      end
    end

    out[idx] = string.format(
      "S|%.2f|%.2f|%d|%d|%d|%.2f|%.0f|%d|%.1f|%d|%d|%d|%d|%d|%d|%d|%d|%d|%.0f|%.0f|%d|%d|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f",
      tonumber(ANILLA_CAM_SENS_X) or 1.0,
      tonumber(ANILLA_CAM_SENS_Y) or 1.0,
      tonumber(ANILLA_CAM_SLOP) or 16,
      ANILLA_CAM_INVERT and 1 or 0,
      ANILLA_PERF_ENABLED and 1 or 0,
      tonumber(ANILLA_GFX_RENDER_SCALE) or 0.75,
      tonumber(ANILLA_GFX_FARCLIP) or 350,
      tonumber(ANILLA_GFX_FPS_CAP) or 60,
      tonumber(ANILLA_GFX_PARTICLE) or 0.7,
      tonumber(ANILLA_GFX_CLUTTER) or 0,
      tonumber(ANILLA_GFX_SHADOW) or 0,
      tonumber(ANILLA_GFX_BASE_MIP) or 0,
      tonumber(ANILLA_GFX_TEX_FILTER) or 0,
      tonumber(ANILLA_GFX_TEX_MAX_DIM) or 0,
      ANILLA_GFX_GLOW and 1 or 0,
      tonumber(ANILLA_GFX_VSYNC_MODE) or 0,
      ANILLA_GFX_DRS and 1 or 0,
      (ANILLA_BAG_MERGE ~= false) and 1 or 0,
      tonumber(ANILLA_LOOT_X) or 58,
      tonumber(ANILLA_LOOT_Y) or -110,
      (ANILLA_NAMEPLATE_LOS ~= false) and 1 or 0,
      tonumber(ANILLA_GFX_ENH_PRESET) or 0,
      tonumber(ANILLA_GFX_ENH_WATER) or 0.0,
      tonumber(ANILLA_GFX_ENH_FOG) or 0.0,
      tonumber(ANILLA_GFX_ENH_SCATTER) or 0.0,
      tonumber(ANILLA_GFX_ENH_WET) or 0.0,
      tonumber(ANILLA_GFX_ENH_NIGHT) or 0.0,
      tonumber(ANILLA_GFX_ENH_LIGHTS) or 0.0,
      tonumber(ANILLA_GFX_ENH_TONEMAP) or 0.0,
      tonumber(ANILLA_GFX_ENH_VIBRANCE) or 0.0,
      tonumber(ANILLA_GFX_ENH_WATER_REFL) or 0.0,
      tonumber(ANILLA_GFX_ENH_SKY) or 0.0,
      tonumber(ANILLA_GFX_ENH_CLOUDS) or 0.0,
      tonumber(ANILLA_GFX_ENH_STORM) or 0.0,
      tonumber(ANILLA_GFX_ENH_FOLIAGE) or 0.0,
      tonumber(ANILLA_GFX_ENH_WINDOW) or 0.0,
      tonumber(ANILLA_GFX_ENH_SHARPEN) or 0.0,
      tonumber(ANILLA_GFX_ENH_MOTES) or 0.0,
      tonumber(ANILLA_GFX_ENH_GODRAYS) or 0.0,
      tonumber(ANILLA_GFX_ENH_RAIN_FOG) or 0.0,
      tonumber(ANILLA_GFX_ENH_RAIN_FOG_H) or 0.0
    )
    idx = idx + 1

    if (tonumber(ANILLA_ENV_CTRL_SEQ) or 0) > 0 then
      out[idx] = string.format(
        "E|%d|%d|%d|%d|%.1f",
        tonumber(ANILLA_ENV_CTRL_SEQ) or 0,
        tonumber(ANILLA_ENV_WEATHER_MODE) or 0,
        ANILLA_ENV_TIME_FOLLOW and 1 or 0,
        tonumber(ANILLA_ENV_TIME_MINUTE) or 720,
        tonumber(ANILLA_ENV_TIME_SPEED) or 0
      )
      idx = idx + 1
    end

    local hasPet = (HasPetUI and HasPetUI()) and true or false
    if hasPet then
      out[idx] = "P|1"
      idx = idx + 1
      for p = 1, 10 do
        local name, _, tex, isToken, isActive, autoAllowed, autoEnabled = GetPetActionInfo(p)
        if tex and tex ~= "" then
          if isToken and _G[tex] then
            tex = _G[tex]
          end
          local usable = GetPetActionSlotUsable and GetPetActionSlotUsable(p)
          local start, dur, enable = 0, 0, 1
          if GetPetActionCooldown then
            start, dur, enable = GetPetActionCooldown(p)
          end
          local onCd = (enable == 1 and dur and dur > 1.5 and start and (start + dur - now) > 0.05) and 1 or 0
          out[idx] = string.format(
            "T|%d|%s|%d|%d|%d|%d|%d",
            p,
            tostring(tex),
            isActive and 1 or 0,
            autoAllowed and 1 or 0,
            autoEnabled and 1 or 0,
            (usable == nil or usable) and 1 or 0,
            onCd
          )
          idx = idx + 1
        end
      end
    else
      out[idx] = "P|0"
    end

    if ANILLA_ADDON_PREFS_DIRTY and ANILLA_EXPORT_ADDON_PREFS then
      local ok, raw = pcall(ANILLA_EXPORT_ADDON_PREFS)
      if ok and type(raw) == "string" then
        ANILLA_ADDON_PREFS_DIRTY = false
        local enc = string.gsub(raw, "\\", "\\\\")
        enc = string.gsub(enc, "\r", "")
        enc = string.gsub(enc, "\n", "\\n")
        out[#out + 1] = "X|" .. enc
      end
    end

    return table.concat(out, "\n")
  end
end
"#;

/// 登录界面（GlueXML）移动端改造脚本：
/// 1. 清除原版底部「版权所有...」与私服「月下...」两行声明，替换为指定单行声明；
/// 2. 在右侧「服务条款」按钮正下方新增同风格「服务器设置」按钮；
/// 3. 点击「服务器设置」弹出魔兽风格配置窗口，支持配置服务器地址并立即热生效 + 持久化保存。
const MOBILE_GLUE_INIT_LUA: &str = r#"
if not ANILLA_GLUE_BOOTED then
  ANILLA_GLUE_BOOTED = true
  ANILLA_PENDING_SERVER_HOST = nil

  local CUSTOM_NOTICE = "本客户端由DuRuo Li制作，警惕无良倒狗，谁买谁煞笔"

  local function getLoginFont()
    if AccountLoginVersion and AccountLoginVersion.GetFont then
      local f, sz, fl = AccountLoginVersion:GetFont()
      if f and f ~= "" then
        return f, sz or 13, fl or ""
      end
    end
    if AccountLoginAccountEdit and AccountLoginAccountEdit.GetFont then
      local f, sz, fl = AccountLoginAccountEdit:GetFont()
      if f and f ~= "" then
        return f, sz or 14, fl or ""
      end
    end
    return "Fonts\\ARKai_T.ttf", 13, ""
  end

  local function isCopyrightOrThirdPartyText(txt)
    if type(txt) ~= "string" or txt == "" then return false end
    if txt == CUSTOM_NOTICE then return false end
    if string.find(txt, "版权", 1, true)
      or string.find(txt, "版權", 1, true)
      or string.find(txt, "暴雪", 1, true)
      or string.find(txt, "保留所有权利", 1, true)
      or string.find(txt, "月下", 1, true)
      or string.find(txt, "交流群", 1, true)
      or string.find(txt, "Copyright", 1, true)
      or string.find(txt, "Blizzard", 1, true)
      or string.find(txt, "All Rights Reserved", 1, true)
    then
      return true
    end
    return false
  end

  local function scrubCopyrightRegions(frame, depth)
    if not frame or depth > 3 then return end
    local name = frame.GetName and frame:GetName() or ""
    if name == "AnillaServerConfigDialog"
      or name == "AnillaServerConfigOverlay"
      or name == "AnillaServerConfigBtn"
    then
      return
    end
    if frame.GetRegions then
      local regions = { frame:GetRegions() }
      for _, r in ipairs(regions) do
        if r and r.GetObjectType and r:GetObjectType() == "FontString" then
          local rname = r.GetName and r:GetName() or ""
          if rname ~= "AnillaLoginNoticeText" and rname ~= "AnillaServerAddrText" then
            local txt = r.GetText and r:GetText() or ""
            if isCopyrightOrThirdPartyText(txt) then
              pcall(function()
                r:SetText("")
                r:Hide()
              end)
            end
          end
        end
      end
    end
    if frame.GetChildren then
      local children = { frame:GetChildren() }
      for _, child in ipairs(children) do
        scrubCopyrightRegions(child, depth + 1)
      end
    end
  end

  local function applyLoginNotice()
    pcall(function()
      if not AccountLoginUI then return end
      scrubCopyrightRegions(AccountLoginUI, 0)
      if AccountLogin then
        scrubCopyrightRegions(AccountLogin, 0)
      end
      if not AnillaLoginNoticeText then
        local fs = AccountLoginUI:CreateFontString("AnillaLoginNoticeText", "OVERLAY")
        local fontPath, _, fontFlags = getLoginFont()
        pcall(function() fs:SetFont(fontPath, 13, fontFlags) end)
        fs:SetTextColor(1.0, 0.86, 0.28, 1.0)
        if fs.SetShadowOffset then fs:SetShadowOffset(1, -1) end
        if fs.SetShadowColor then fs:SetShadowColor(0, 0, 0, 1) end
        fs:SetPoint("BOTTOM", AccountLoginUI, "BOTTOM", 0, 14)
        AnillaLoginNoticeText = fs
      end
      AnillaLoginNoticeText:SetText(CUSTOM_NOTICE)
      AnillaLoginNoticeText:Show()
    end)
  end

  local function findTosButton()
    if AccountLoginTOSButton then
      return AccountLoginTOSButton
    end
    if AccountLoginUI and AccountLoginUI.GetChildren then
      local children = { AccountLoginUI:GetChildren() }
      for _, child in ipairs(children) do
        if child and child.GetObjectType and child:GetObjectType() == "Button" then
          local cname = child.GetName and child:GetName() or ""
          local ctxt = child.GetText and child:GetText() or ""
          if string.find(cname, "TOS", 1, true)
            or string.find(ctxt, "服务条款", 1, true)
            or string.find(ctxt, "服務條款", 1, true)
            or string.find(ctxt, "Terms", 1, true)
          then
            return child
          end
        end
      end
    end
    return AccountLoginCreditsButton or AccountLoginOptionsButton
  end

  local function createGlueButton(name, parent, width, height, label)
    local ok, btn = pcall(CreateFrame, "Button", name, parent, "GlueButtonSmallTemplateBlue")
    if not ok or not btn then
      ok, btn = pcall(CreateFrame, "Button", name, parent, "GlueButtonSmallTemplate")
    end
    if not ok or not btn then
      btn = CreateFrame("Button", name, parent)
      if btn.SetBackdrop then
        pcall(function()
          btn:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
          })
          btn:SetBackdropColor(0.08, 0.22, 0.48, 0.95)
          btn:SetBackdropBorderColor(0.86, 0.72, 0.34, 1.0)
        end)
      end
      local fs = btn:CreateFontString(nil, "OVERLAY")
      local fontPath, _, fontFlags = getLoginFont()
      pcall(function() fs:SetFont(fontPath, 13, fontFlags) end)
      fs:SetPoint("CENTER", btn, "CENTER", 0, 0)
      fs:SetTextColor(1.0, 0.88, 0.35, 1.0)
      btn:SetFontString(fs)
    end
    btn:SetWidth(width)
    btn:SetHeight(height)
    btn:SetText(label)
    return btn
  end

  local function ensureServerConfigDialog()
    if AnillaServerConfigOverlay then
      return AnillaServerConfigOverlay
    end
    local parent = GlueParent or AccountLoginUI or AccountLogin
    if not parent then return nil end

    local overlay = CreateFrame("Frame", "AnillaServerConfigOverlay", parent)
    overlay:SetFrameStrata("DIALOG")
    overlay:SetAllPoints(parent)
    overlay:EnableMouse(true)
    overlay:Hide()

    local dim = overlay:CreateTexture(nil, "BACKGROUND")
    dim:SetAllPoints(overlay)
    dim:SetTexture(0, 0, 0, 0.58)

    local dlg = CreateFrame("Frame", "AnillaServerConfigDialog", overlay)
    dlg:SetFrameStrata("DIALOG")
    dlg:SetWidth(430)
    dlg:SetHeight(216)
    dlg:SetPoint("CENTER", overlay, "CENTER", 0, 42)
    dlg:EnableMouse(true)
    if dlg.SetBackdrop then
      pcall(function()
        dlg:SetBackdrop({
          bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
          edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
          tile = true, tileSize = 32, edgeSize = 32,
          insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
        dlg:SetBackdropColor(0.04, 0.08, 0.14, 0.96)
      end)
    end

    local fontPath, _, fontFlags = getLoginFont()

    local title = dlg:CreateFontString(nil, "OVERLAY")
    pcall(function() title:SetFont(fontPath, 16, fontFlags) end)
    title:SetTextColor(1.0, 0.86, 0.32, 1.0)
    title:SetPoint("TOP", dlg, "TOP", 0, -22)
    title:SetText("服务器设置")

    local hint = dlg:CreateFontString(nil, "OVERLAY")
    pcall(function() hint:SetFont(fontPath, 12, fontFlags) end)
    hint:SetTextColor(0.85, 0.90, 0.96, 1.0)
    hint:SetPoint("TOP", title, "BOTTOM", 0, -12)
    hint:SetText("请输入服务器地址或 IP:端口（默认端口 3724）")

    local edit = CreateFrame("EditBox", "AnillaServerEditBox", dlg)
    edit:SetWidth(356)
    edit:SetHeight(34)
    edit:SetPoint("TOP", hint, "BOTTOM", 0, -14)
    edit:SetAutoFocus(false)
    edit:SetMaxLetters(64)
    pcall(function() edit:SetFont(fontPath, 14, fontFlags) end)
    edit:SetTextColor(1.0, 1.0, 1.0, 1.0)
    if edit.SetTextInsets then edit:SetTextInsets(10, 10, 4, 4) end
    local editBg = edit:CreateTexture(nil, "BACKGROUND")
    editBg:SetAllPoints(edit)
    editBg:SetTexture(0.03, 0.08, 0.16, 0.94)
    if edit.SetBackdrop then
      pcall(function()
        edit:SetBackdrop({
          bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
          edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
          tile = true, tileSize = 16, edgeSize = 14,
          insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        edit:SetBackdropColor(0.03, 0.06, 0.11, 0.95)
        edit:SetBackdropBorderColor(0.84, 0.70, 0.34, 1.0)
      end)
    end

    local errFs = dlg:CreateFontString("AnillaServerErrorText", "OVERLAY")
    pcall(function() errFs:SetFont(fontPath, 11, fontFlags) end)
    errFs:SetTextColor(1.0, 0.35, 0.35, 1.0)
    errFs:SetPoint("TOP", edit, "BOTTOM", 0, -6)
    errFs:SetText("")

    local function submitServerHost()
      local raw = edit:GetText() or ""
      -- 兼容中文输入法全角冒号和句号
      raw = string.gsub(raw, "：", ":")
      raw = string.gsub(raw, "。", ".")
      raw = string.gsub(raw, "．", ".")
      raw = string.gsub(raw, "^%s+", "")
      raw = string.gsub(raw, "%s+$", "")
      if raw == "" then
        errFs:SetText("请输入有效的服务器地址，例：192.168.1.25:3724")
        return
      end
      errFs:SetText("")
      ANILLA_PENDING_SERVER_HOST = raw
      ANILLA_CURRENT_SERVER_HOST = raw
      edit:ClearFocus()
      overlay:Hide()
    end

    edit:SetScript("OnEnterPressed", submitServerHost)
    edit:SetScript("OnEscapePressed", function(self)
      self:ClearFocus()
      overlay:Hide()
    end)

    local saveBtn = createGlueButton("AnillaServerSaveBtn", dlg, 128, 32, "保存")
    saveBtn:SetPoint("BOTTOMRIGHT", dlg, "BOTTOM", -12, 22)
    saveBtn:SetScript("OnClick", submitServerHost)

    local cancelBtn = createGlueButton("AnillaServerCancelBtn", dlg, 128, 32, "取消")
    cancelBtn:SetPoint("BOTTOMLEFT", dlg, "BOTTOM", 12, 22)
    cancelBtn:SetScript("OnClick", function()
      edit:ClearFocus()
      overlay:Hide()
    end)

    AnillaServerConfigOverlay = overlay
    return overlay
  end

  function ANILLA_UPDATE_SERVER_LABEL(addr)
    ANILLA_CURRENT_SERVER_HOST = addr or ""
    pcall(function()
      if AnillaServerAddrText then
        AnillaServerAddrText:SetText(addr or "")
      end
      if AccountLoginRealmName and AccountLoginRealmName.SetText then
        AccountLoginRealmName:SetText(addr or "")
      end
    end)
  end

  function ANILLA_SERVER_ERROR(msg)
    pcall(function()
      local overlay = ensureServerConfigDialog()
      if overlay then
        overlay:Show()
        if AnillaServerErrorText then
          AnillaServerErrorText:SetText(msg or "服务器地址格式无效")
        end
        if AnillaServerEditBox then
          AnillaServerEditBox:SetFocus()
        end
      end
    end)
  end

  local function installServerConfigButton()
    pcall(function()
      if not AccountLoginUI or AnillaServerConfigBtn then return end
      local tos = findTosButton()
      local w = (tos and tos.GetWidth and tos:GetWidth()) or 132
      local h = (tos and tos.GetHeight and tos:GetHeight()) or 30
      if w < 80 then w = 132 end
      if h < 20 then h = 30 end

      local btn = createGlueButton("AnillaServerConfigBtn", AccountLoginUI, w, h, "服务器设置")
      if tos then
        btn:SetPoint("TOP", tos, "BOTTOM", 0, -4)
      else
        btn:SetPoint("BOTTOMRIGHT", AccountLoginUI, "BOTTOMRIGHT", -24, 108)
      end
      btn:SetScript("OnClick", function()
        local overlay = ensureServerConfigDialog()
        if overlay then
          overlay:Show()
          if AnillaServerErrorText then
            AnillaServerErrorText:SetText("")
          end
          if AnillaServerEditBox then
            AnillaServerEditBox:SetText(ANILLA_CURRENT_SERVER_HOST or "")
            AnillaServerEditBox:SetFocus()
            if AnillaServerEditBox.HighlightText then
              AnillaServerEditBox:HighlightText()
            end
          end
        end
      end)

      -- 把原本在服务条款下方的服务器名（如 yuexia335）挪到「服务器设置」按钮正下方显示当前真实地址
      if AccountLoginRealmName then
        pcall(function()
          AccountLoginRealmName:ClearAllPoints()
          AccountLoginRealmName:SetPoint("TOP", btn, "BOTTOM", 0, -6)
          AccountLoginRealmName:SetText(ANILLA_CURRENT_SERVER_HOST or "")
        end)
      else
        local addrFs = AccountLoginUI:CreateFontString("AnillaServerAddrText", "OVERLAY")
        local fontPath, _, fontFlags = getLoginFont()
        pcall(function() addrFs:SetFont(fontPath, 11, fontFlags) end)
        addrFs:SetTextColor(0.95, 0.84, 0.45, 0.92)
        addrFs:SetPoint("TOP", btn, "BOTTOM", 0, -6)
        addrFs:SetText(ANILLA_CURRENT_SERVER_HOST or "")
        AnillaServerAddrText = addrFs
      end
    end)
  end

  local function disableLoginAutoFocus()
    pcall(function()
      if AccountLoginAccountEdit then
        if AccountLoginAccountEdit.SetAutoFocus then AccountLoginAccountEdit:SetAutoFocus(false) end
        if AccountLoginAccountEdit.ClearFocus then AccountLoginAccountEdit:ClearFocus() end
      end
      if AccountLoginPasswordEdit then
        if AccountLoginPasswordEdit.SetAutoFocus then AccountLoginPasswordEdit:SetAutoFocus(false) end
        if AccountLoginPasswordEdit.ClearFocus then AccountLoginPasswordEdit:ClearFocus() end
      end
    end)
  end

  applyLoginNotice()
  installServerConfigButton()
  disableLoginAutoFocus()

  -- 仅在地址为空时拦截。本机服务端（127.0.0.1 / localhost）由同机服务端 App 提供，
  -- 不能再像纯远程客户端那样禁止回环地址，否则本地单机模式无法登录。
  if AccountLogin_Login and not ANILLA_ORIG_ACCOUNT_LOGIN then
    ANILLA_ORIG_ACCOUNT_LOGIN = AccountLogin_Login
    AccountLogin_Login = function(...)
      local host = string.lower(tostring(ANILLA_CURRENT_SERVER_HOST or ""))
      if host == "" then
        ANILLA_SERVER_ERROR("请先配置游戏服务器地址（本机服务端填 127.0.0.1:3724）")
        return
      end
      return ANILLA_ORIG_ACCOUNT_LOGIN(...)
    end
  end

  if AccountLogin and AccountLogin.HookScript and not AccountLogin.__anillaGlueHook then
    AccountLogin.__anillaGlueHook = true
    AccountLogin:HookScript("OnShow", function()
      applyLoginNotice()
      installServerConfigButton()
      disableLoginAutoFocus()
      ANILLA_UPDATE_SERVER_LABEL(ANILLA_CURRENT_SERVER_HOST or "")
    end)
  end
end
"#;

/// 登录界面（Glue）移动端驱动系统（由 `anilla-android` 注册到 `Update`，桌面端不注册、零影响）：
/// - 替换底部版权/月下文字为自定义声明；
/// - 在「服务条款」下方注入「服务器设置」按钮与弹窗；
/// - 实时接收弹窗保存的新服务器地址，热更新 `Realmlist` + `Config.wtf` + `benilla-config/server-host.txt`。
pub fn drive_mobile_glue_system(world: &mut World) {
    if !world.contains_resource::<MobileHudSnapshot>() {
        return;
    }
    let in_world = world
        .get_resource::<crate::char_select::MobileClientState>()
        .is_some_and(|m| m.in_world);
    if in_world {
        return;
    }

    let vm_session = world
        .get_non_send_resource::<benilla_ui::script::UiScript>()
        .map(|s| s.session())
        .unwrap_or(0);
    if vm_session == 0 {
        return;
    }

    let need_init = world
        .get_resource::<MobileHudSnapshot>()
        .is_some_and(|s| s.initialized_glue_vm != vm_session);

    if need_init {
        let current_host = world
            .get_resource::<crate::realmlist::Realmlist>()
            .map(|r| r.address().to_string())
            .unwrap_or_default();
        let escaped_host = escape_lua_string(&current_host);
        let seed = format!(r#"ANILLA_CURRENT_SERVER_HOST = "{escaped_host}""#);
        let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&seed));
        match crate::ui_script::safe_world::lend(world, |s| s.run(MOBILE_GLUE_INIT_LUA)) {
            Some(Err(e)) => warn!("mobile_hud glue init lua failed: {e}"),
            Some(Ok(())) => {
                if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
                    snap.initialized_glue_vm = vm_session;
                }
            }
            None => {}
        }
        return;
    }

    // 约每 80ms 检查一次玩家是否在「服务器设置」弹窗点了保存。
    let now = Instant::now();
    let due = world
        .get_resource::<MobileHudSnapshot>()
        .and_then(|s| s.last_glue_poll)
        .is_none_or(|t| now.duration_since(t).as_millis() >= 80);
    if !due {
        return;
    }
    if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
        snap.last_glue_poll = Some(now);
    }

    // 同步最新真实 Realmlist 地址到登录界面显示（确保读完 Config.wtf / realmlist.wtf 后实时更新）。
    let live_host = world
        .get_resource::<crate::realmlist::Realmlist>()
        .map(|r| r.address().to_string())
        .unwrap_or_default();
    let host_changed = world
        .get_resource::<MobileHudSnapshot>()
        .is_some_and(|s| s.last_glue_host != live_host);
    if host_changed {
        if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
            snap.last_glue_host = live_host.clone();
        }
        let escaped = escape_lua_string(&live_host);
        let sync_lua = format!(
            r#"if ANILLA_UPDATE_SERVER_LABEL then ANILLA_UPDATE_SERVER_LABEL("{escaped}") end"#
        );
        let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&sync_lua));
    }

    let pending = crate::ui_script::safe_world::lend(world, |s| {
        s.eval::<String>(
            "local v = ANILLA_PENDING_SERVER_HOST; ANILLA_PENDING_SERVER_HOST = nil; return v or ''",
        )
    });
    let Some(Ok(raw)) = pending else {
        return;
    };
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return;
    }

    match crate::realmlist::normalize(trimmed) {
        Some(normalized) => {
            if let Some(mut rl) = world.get_resource_mut::<crate::realmlist::Realmlist>() {
                rl.set_from_ui(&normalized);
            }
            if let Some(dir) = crate::config_dir() {
                let _ = std::fs::write(dir.join("server-host.txt"), format!("{normalized}\n"));
            }
            let escaped = escape_lua_string(&normalized);
            let update_lua = format!(
                r#"pcall(SetCVar, "realmList", "{escaped}")
                   if ANILLA_UPDATE_SERVER_LABEL then ANILLA_UPDATE_SERVER_LABEL("{escaped}") end"#
            );
            let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&update_lua));
            info!("mobile_hud: updated server realmlist from login dialog -> {normalized}");
        }
        None => {
            let _ = crate::ui_script::safe_world::lend(world, |s| {
                s.run(r#"if ANILLA_SERVER_ERROR then ANILLA_SERVER_ERROR("地址格式无效，例：192.168.1.25:3724") end"#)
            });
        }
    }
}

/// 在 `bindings::latch_and_dispatch` 末尾执行移动端队列与周期状态轮询。
///
/// 桌面端没有注册 [`MobileHudSnapshot`] / [`MobileUiQueue`] 资源时会立即返回，零开销。
pub(crate) fn drive_mobile_hud_in_dispatch(world: &mut World) {
    if !world.contains_resource::<MobileHudSnapshot>()
        || !world.contains_resource::<MobileUiQueue>()
    {
        return;
    }

    let in_world = world
        .get_resource::<crate::char_select::MobileClientState>()
        .is_some_and(|m| m.in_world && !m.loading);
    if !in_world {
        if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
            snap.has_target = false;
            snap.cursor_carrying = false;
            snap.has_pet = false;
            snap.modal_panel_open = false;
            snap.edit_hud_requested = false;
            snap.voice_input_requested = false;
            snap.context_kind = MobileContextKind::Attack;
            snap.context_entity = None;
        }
        return;
    }

    // 0. 首次加载持久化移动端设置（视角灵敏度、滑动距离、性能监控与画质性能参数），并立即热应用一次。
    let mut initial_gfx: Option<MobileSettings> = None;
    if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
        if !snap.settings_loaded {
            snap.settings = MobileSettings::load();
            snap.settings_loaded = true;
            initial_gfx = Some(snap.settings);
        }
    }
    if let Some(gfx) = initial_gfx {
        apply_mobile_graphics_settings(world, gfx);
    }

    // 1. 若当前 Lua VM 是新会话（首次进世界或 `/reload`），幂等注入移动端 UI 脚本并回填设置。
    let vm_session = world
        .get_non_send_resource::<benilla_ui::script::UiScript>()
        .map(|s| s.session())
        .unwrap_or(0);
    let need_init = vm_session != 0
        && world
            .get_resource::<MobileHudSnapshot>()
            .is_some_and(|s| s.initialized_vm != vm_session);

    if need_init {
        if let Some(Err(e)) =
            crate::ui_script::safe_world::lend(world, |s| s.install_mobile_helpers())
        {
            warn!("mobile_hud helpers install failed: {e}");
        }
        if let Some(Err(e)) = crate::ui_script::safe_world::lend(world, |s| s.run(MOBILE_INIT_LUA))
        {
            warn!("mobile_hud init lua failed: {e}");
        } else {
            for &(mod_name, src) in crate::mobile_ui::MOBILE_UI_MODULES {
                if let Some(Err(e)) = crate::ui_script::safe_world::lend(world, |s| s.run(src)) {
                    warn!("mobile_ui {mod_name} init lua failed: {e}");
                }
            }
            if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
                snap.initialized_vm = vm_session;
                snap.perf_dirty = snap.settings.perf_overlay;
            }
        }
        if let Some(settings) = world
            .get_resource::<MobileHudSnapshot>()
            .map(|s| s.settings)
        {
            let sync_lua = format!(
                "if ANILLA_SYNC_SETTINGS then ANILLA_SYNC_SETTINGS({:.2},{:.2},{:.0},{},{},{:.2},{:.0},{},{:.1},{},{},{},{},{},{},{},{},{},{:.0},{:.0},{},{},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2},{:.2}) end",
                settings.cam_sens_x,
                settings.cam_sens_y,
                settings.cam_slop_px,
                u8::from(settings.cam_invert_y),
                u8::from(settings.perf_overlay),
                settings.gfx_render_scale,
                settings.gfx_farclip,
                settings.gfx_fps_cap,
                settings.gfx_particle_density,
                settings.gfx_clutter,
                settings.gfx_shadow,
                settings.gfx_base_mip,
                settings.gfx_tex_filter,
                settings.gfx_tex_max_dim,
                u8::from(settings.gfx_glow),
                settings.gfx_vsync_mode,
                u8::from(settings.gfx_drs),
                u8::from(settings.bag_merge),
                settings.loot_x,
                settings.loot_y,
                u8::from(settings.nameplate_los),
                settings.gfx_enh_preset,
                settings.gfx_enh_water,
                settings.gfx_enh_fog,
                settings.gfx_enh_scatter,
                settings.gfx_enh_wet,
                settings.gfx_enh_night,
                settings.gfx_enh_lights,
                settings.gfx_enh_tonemap,
                settings.gfx_enh_vibrance,
                settings.gfx_enh_water_refl,
                settings.gfx_enh_sky,
                settings.gfx_enh_clouds,
                settings.gfx_enh_storm,
                settings.gfx_enh_foliage,
                settings.gfx_enh_window,
                settings.gfx_enh_sharpen,
                settings.gfx_enh_motes,
                settings.gfx_enh_god_rays,
                settings.gfx_enh_rain_fog,
                settings.gfx_enh_rain_fog_h,
            );
            let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&sync_lua));
        }
        let addon_prefs = load_addon_prefs();
        if !addon_prefs.is_empty() {
            let escaped = escape_lua_multiline(&addon_prefs);
            let code = format!(
                r#"if ANILLA_SYNC_ADDON_PREFS then ANILLA_SYNC_ADDON_PREFS("{escaped}") end"#
            );
            let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
        }
        // 新 VM 挂载完毕后立即重放上一次缓存的原版框体偏移。
        let cached_layout = world
            .get_resource::<MobileUiQueue>()
            .and_then(|q| q.last_stock_layout);
        if let Some(lay) = cached_layout {
            apply_stock_frames_lua(world, lay);
        }
    }

    // 2. 消费移动端队列中的全部指令（UseAction / PlaceAction / PickupAction / Pet / Interact / 语音直发）。
    let ops = world
        .get_resource_mut::<MobileUiQueue>()
        .map(|mut q| std::mem::take(&mut q.ops))
        .unwrap_or_default();
    let had_ops = !ops.is_empty();

    for op in ops {
        match op {
            MobileUiOp::UseAction(slot) => {
                if (1..=120).contains(&slot) {
                    let code = format!("pcall(UseAction, {slot})");
                    let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
                }
            }
            MobileUiOp::PlaceAction(slot) => {
                if (1..=120).contains(&slot) {
                    let code = format!("pcall(PlaceAction, {slot})");
                    let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
                }
            }
            MobileUiOp::PickupAction(slot) => {
                if (1..=120).contains(&slot) {
                    let code = format!("pcall(PickupAction, {slot})");
                    let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
                }
            }
            MobileUiOp::CastPet(slot) => {
                if (1..=10).contains(&slot) {
                    let code = format!("pcall(CastPetAction, {slot})");
                    let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
                }
            }
            MobileUiOp::TogglePetAutocast(slot) => {
                if (1..=10).contains(&slot) {
                    let code = format!("pcall(TogglePetAutocast, {slot})");
                    let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
                }
            }
            MobileUiOp::SelectPet => {
                let _ = crate::ui_script::safe_world::lend(world, |s| {
                    s.run(r#"pcall(TargetUnit, "pet")"#)
                });
            }
            MobileUiOp::TriggerContextMain => {
                let (kind, entity) = world
                    .get_resource::<MobileHudSnapshot>()
                    .map(|s| (s.context_kind, s.context_entity))
                    .unwrap_or((MobileContextKind::Attack, None));
                if kind != MobileContextKind::Attack {
                    if let Some(ent) = entity {
                        world.write_message(Interact(ent));
                        continue;
                    }
                }
                // 默认/战斗态：若大圆专属槽位 67 已拖入技能/物品/宏则优先施放；空槽则兜底回退默认自动攻击。
                let _ = crate::ui_script::safe_world::lend(world, |s| {
                    s.run(
                        r#"pcall(function()
                            local hasCustom = (HasAction and HasAction(67)) or (GetActionTexture and GetActionTexture(67) ~= nil)
                            if hasCustom and UseAction then
                                UseAction(67)
                                return
                            end
                            local _, cls = UnitClass("player")
                            if cls == "HUNTER" and CastSpellByName and UnitExists("target") and UnitCanAttack("player", "target") then
                                CastSpellByName("Auto Shot")
                            end
                            if AttackTarget then AttackTarget() end
                        end)"#,
                    )
                });
            }
            MobileUiOp::ToggleChatPanel => {
                let _ = crate::ui_script::safe_world::lend(world, |s| {
                    s.run("if ANILLA_TOGGLE_CHAT_PANEL then ANILLA_TOGGLE_CHAT_PANEL() end")
                });
            }
            MobileUiOp::FocusChatInput => {
                let _ = crate::ui_script::safe_world::lend(world, |s| {
                    s.run("if ANILLA_FOCUS_CHAT then ANILLA_FOCUS_CHAT() end")
                });
            }
            MobileUiOp::BlurChatInput => {
                let _ = crate::ui_script::safe_world::lend(world, |s| {
                    s.run("if ANILLA_BLUR_CHAT then ANILLA_BLUR_CHAT() end")
                });
            }
            MobileUiOp::SendVoiceChat(text) => {
                let escaped = escape_lua_string(&text);
                let code = format!(
                    r#"if ANILLA_SEND_VOICE_CHAT then ANILLA_SEND_VOICE_CHAT("{escaped}") end"#
                );
                let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
            }
            MobileUiOp::NotifyVoiceStatus(kind, message) => {
                let escaped = escape_lua_string(&message);
                let code = format!(
                    r#"if ANILLA_ON_VOICE_STATUS then ANILLA_ON_VOICE_STATUS({kind},"{escaped}") end"#
                );
                let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
            }
            MobileUiOp::SkipCinematic => {
                let _ = crate::ui_script::safe_world::lend(world, |s| {
                    s.run(
                        r#"pcall(function()
                            if StopCinematic and ((InCinematic and InCinematic()) or (CinematicFrame and CinematicFrame:IsShown())) then
                                StopCinematic()
                            end
                            if MovieFrame and MovieFrame:IsShown() then
                                if MovieFrame.StopMovie then MovieFrame:StopMovie() end
                                if GameMovieFinished then GameMovieFinished() end
                                MovieFrame:Hide()
                            end
                        end)"#,
                    )
                });
            }
            MobileUiOp::OpenRadialPanel(idx) => {
                let code =
                    format!("if ANILLA_OPEN_RADIAL_PANEL then ANILLA_OPEN_RADIAL_PANEL({idx}) end");
                let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
            }
            MobileUiOp::SyncStockFrames(lay) => {
                apply_stock_frames_lua(world, lay);
            }
            MobileUiOp::SetEditModeVisual(editing) => {
                let code = format!(
                    "if ANILLA_SET_EDIT_MODE then ANILLA_SET_EDIT_MODE({}) end",
                    if editing { "true" } else { "false" }
                );
                let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
            }
            MobileUiOp::CommitGroundAoe => {
                let cell = world
                    .get_resource::<crate::target::ReticleCell>()
                    .copied()
                    .unwrap_or_default();
                if cell == crate::target::ReticleCell::OutOfRange {
                    // 用户选定方案 1.A：超出射程松手弹出原版红字「超出范围」并自动取消本次瞄准退出虚化。
                    crate::spell::targeting::stop_targeting_in_world(world);
                    crate::ui_action::show_line_in_world(
                        world,
                        "mobile_aoe",
                        crate::ui_action::UiError::key("ERR_OUT_OF_RANGE"),
                    );
                } else if !crate::spell::commit_ground_cast_mobile(world) {
                    // 未命中有效地面（如划到天空）时安全取消瞄准，避免卡在虚化态。
                    crate::spell::targeting::stop_targeting_in_world(world);
                }
                if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
                    snap.aoe_aim_dragging = false;
                    snap.aoe_aim_cancel_hover = false;
                    snap.aoe_aim_screen_pos = None;
                }
            }
            MobileUiOp::CancelSpellTargeting => {
                crate::spell::targeting::stop_targeting_in_world(world);
                if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
                    snap.aoe_aim_dragging = false;
                    snap.aoe_aim_cancel_hover = false;
                    snap.aoe_aim_screen_pos = None;
                }
            }
            MobileUiOp::UpdateAoeHint {
                mode,
                cancel_x,
                cancel_y,
                cancel_r,
                hover,
                screen_w,
                screen_h,
            } => {
                let code = format!(
                    "if ANILLA_SET_AOE_HINT then ANILLA_SET_AOE_HINT({mode},{cancel_x:.1},{cancel_y:.1},{cancel_r:.1},{},{screen_w:.1},{screen_h:.1}) end",
                    u8::from(hover),
                );
                let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
            }
        }
    }

    // 3. 轻量同步 ECS 基础标志：仅当选中存活目标时才置位 has_target（拾取死亡怪物尸体时不弹出动作条！）。
    let has_target = world
        .get_resource::<Selection>()
        .and_then(|s| s.target)
        .is_some_and(|ent| {
            world
                .get::<ObjectStore>(ent)
                .is_none_or(|store| !store.0.unit_is_dead())
        });
    let ecs_carrying = world
        .get_resource::<CursorPayloadHeld>()
        .is_some_and(|c| c.0);
    let ecs_has_pet = world.get_resource::<PetBar>().is_some_and(PetBar::has_bar);
    let ground_spell = world
        .get_resource::<crate::spell::SpellTargeting>()
        .and_then(|t| t.spell_for(crate::spell::TargetingWants::Location));
    let ground_active = ground_spell.is_some();
    let ground_oor = ground_active
        && world
            .get_resource::<crate::target::ReticleCell>()
            .is_some_and(|c| *c == crate::target::ReticleCell::OutOfRange);
    if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
        let mut changed = false;
        if snap.has_target != has_target {
            snap.has_target = has_target;
            changed = true;
        }
        let want_carry = ecs_carrying && !snap.suppress_hud_carry;
        if want_carry && !snap.cursor_carrying {
            snap.cursor_carrying = true;
            changed = true;
        } else if snap.suppress_hud_carry && snap.cursor_carrying {
            snap.cursor_carrying = false;
            changed = true;
        }
        if snap.has_pet != ecs_has_pet {
            snap.has_pet = ecs_has_pet;
            changed = true;
        }
        if snap.ground_targeting_active != ground_active
            || snap.ground_targeting_spell != ground_spell
            || snap.ground_targeting_out_of_range != ground_oor
        {
            snap.ground_targeting_active = ground_active;
            snap.ground_targeting_spell = ground_spell;
            snap.ground_targeting_out_of_range = ground_oor;
            if !ground_active {
                snap.aoe_aim_dragging = false;
                snap.aoe_aim_cancel_hover = false;
                snap.aoe_aim_screen_pos = None;
            }
            changed = true;
        }
        if changed {
            snap.hud_revision = snap.hud_revision.wrapping_add(1);
        }
    }

    // 4. 约每 110ms 扫描一次周围 10 码可交互实体，动态更新整合大圆（尸体拾取/箱子门锣齿轮/NPC类型）。
    let now = Instant::now();
    let due_scan = world
        .get_resource::<MobileHudSnapshot>()
        .and_then(|s| s.last_world_scan)
        .is_none_or(|t| now.duration_since(t).as_millis() >= 110);
    if due_scan {
        let (target_hostile_alive, ctx_kind, ctx_entity) = scan_nearest_context(world);
        if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
            snap.last_world_scan = Some(now);
            let changed = snap.target_hostile_alive != target_hostile_alive
                || snap.context_kind != ctx_kind
                || snap.context_entity != ctx_entity;
            snap.target_hostile_alive = target_hostile_alive;
            snap.context_kind = ctx_kind;
            snap.context_entity = ctx_entity;
            if changed {
                snap.hud_revision = snap.hud_revision.wrapping_add(1);
            }
        }
    }

    // 5. 自适应频率通过 `ANILLA_POLL_HUD()` 刷新动作条/宠物条/经验条/设置：
    //    战斗、选中目标、拖拽中或刚执行点击操作时 125ms 高响应；脱战漫游无目标时降至 220ms 降主线程 Lua 开销。
    let poll_interval_ms: u128 = if had_ops || has_target || ecs_carrying || ecs_has_pet {
        125
    } else {
        220
    };
    let due_lua = had_ops
        || world
            .get_resource::<MobileHudSnapshot>()
            .and_then(|s| s.last_lua_poll)
            .is_none_or(|t| now.duration_since(t).as_millis() >= poll_interval_ms);
    if due_lua {
        if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
            snap.last_lua_poll = Some(now);
        }
        let polled = crate::ui_script::safe_world::lend(world, |s| {
            s.eval::<String>("return ANILLA_POLL_HUD and ANILLA_POLL_HUD() or ''")
        });
        if let Some(Ok(payload)) = polled {
            if !payload.is_empty() {
                let mut gfx_to_apply: Option<MobileSettings> = None;
                let mut env_to_apply: Option<MobileEnvControl> = None;
                if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
                    snap.action_polled_at = Some(now);
                    let (gfx, env) =
                        parse_poll_payload(&payload, &mut snap, ecs_carrying, ecs_has_pet);
                    gfx_to_apply = gfx;
                    env_to_apply = env;
                    snap.hud_revision = snap.hud_revision.wrapping_add(1);
                }
                if let Some(gfx) = gfx_to_apply {
                    apply_mobile_graphics_settings(world, gfx);
                }
                if let Some(env) = env_to_apply {
                    apply_mobile_env_control(world, env);
                }
            }
        }
        // 推送当前游戏时钟分钟给面板（用于「按系统」与「时间流逝」实时显示当前 HH:MM）。
        if let Some(live_min) = world
            .get_resource::<benilla_world::lighting::GameClock>()
            .map(|c| c.minute)
        {
            let should_push = world
                .get_resource_mut::<MobileHudSnapshot>()
                .is_some_and(|mut s| {
                    if s.last_pushed_clock_min != Some(live_min) {
                        s.last_pushed_clock_min = Some(live_min);
                        true
                    } else {
                        false
                    }
                });
            if should_push {
                let code = format!(
                    "if ANILLA_SET_CLOCK_MINUTE then ANILLA_SET_CLOCK_MINUTE({live_min}) end"
                );
                let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
            }
        }
        sync_ground_aoe_flags(world);
    }

    // 5b. 动态稳帧分辨率（P3 DRS）：开启时根据平滑帧耗每 1.5s 在 [0.50, 玩家设定上限] 间按 5% 步进自动微调。
    step_dynamic_resolution_scale(world, now);

    // 6. 当性能监控开关开启且平台层产生了新一帧采集文字时，推送给屏幕顶上方单行监控条。
    let perf_update = world
        .get_resource_mut::<MobileHudSnapshot>()
        .and_then(|mut snap| {
            if snap.settings.perf_overlay && snap.perf_dirty {
                snap.perf_dirty = false;
                Some((snap.perf_head.clone(), snap.perf_tail.clone()))
            } else {
                None
            }
        });
    if let Some((head, tail)) = perf_update {
        let eh = escape_lua_string(&head);
        let et = escape_lua_string(&tail);
        let code =
            format!(r#"if ANILLA_SET_PERF_TEXT then ANILLA_SET_PERF_TEXT("{eh}","{et}") end"#);
        let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
    }
}

fn apply_stock_frames_lua(world: &mut World, lay: StockFrameLayout) {
    let mut boxes_lua = String::with_capacity(512);
    boxes_lua.push('{');
    for (i, b) in lay.boxes.iter().enumerate() {
        if i > 0 {
            boxes_lua.push(',');
        }
        use std::fmt::Write;
        let _ = write!(
            boxes_lua,
            "{{{:.1},{:.1},{:.1},{:.1},{:.2}}}",
            b.x, b.y, b.w, b.h, b.scale
        );
    }
    boxes_lua.push('}');
    let sel_1based = lay.selected_idx.map_or(0u8, |idx| idx.saturating_add(1));
    let code = format!(
        "if ANILLA_APPLY_STOCK_LAYOUT then ANILLA_APPLY_STOCK_LAYOUT({:.1},{:.1},{},{},{},{}) end",
        lay.screen_w,
        lay.screen_h,
        if lay.edit_mode { "true" } else { "false" },
        sel_1based,
        if lay.edit_snap { "true" } else { "false" },
        boxes_lua,
    );
    let _ = crate::ui_script::safe_world::lend(world, |s| s.run(&code));
}

fn escape_lua_string(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' | '\r' => out.push(' '),
            '\0' => {}
            other => out.push(other),
        }
    }
    out
}

fn escape_lua_multiline(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' | '\0' => {}
            other => out.push(other),
        }
    }
    out
}

fn unescape_poll_multiline(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut chars = s.chars();
    while let Some(ch) = chars.next() {
        if ch == '\\' {
            match chars.next() {
                Some('n') => out.push('\n'),
                Some('\\') => out.push('\\'),
                Some(other) => {
                    out.push('\\');
                    out.push(other);
                }
                None => out.push('\\'),
            }
        } else {
            out.push(ch);
        }
    }
    out
}

/// 将移动端「画质与性能」面板配置实时热应用到引擎 CVar 与草丛系统（仅在首次加载或玩家改值时调用）。
fn apply_mobile_graphics_settings(world: &mut World, s: MobileSettings) {
    let prev_vsync = world
        .get_resource::<MobileHudSnapshot>()
        .and_then(|snap| snap.last_vsync_mode);
    let vsync_changed = prev_vsync != Some(s.gfx_vsync_mode);
    let (want_vsync, want_triple) = match s.gfx_vsync_mode {
        1 => ("0", "0"), // 解除垂直同步（极速）
        2 => ("1", "0"), // 标准双缓冲 VSync
        _ => ("1", "1"), // 三缓冲 VSync（防 30Hz 掉半帧）
    };

    let events = if let Some(mut cvars) = world.get_resource_mut::<crate::cvars::Cvars>() {
        cvars.set("renderScale", &format!("{:.2}", s.gfx_render_scale));
        cvars.set("farclip", &format!("{:.0}", s.gfx_farclip));
        cvars.set("maxFPS", &s.gfx_fps_cap.to_string());
        cvars.set("particleDensity", &format!("{:.1}", s.gfx_particle_density));
        cvars.set("extShadowQuality", &s.gfx_shadow.to_string());
        cvars.set("baseMip", &s.gfx_base_mip.to_string());
        cvars.set("textureFilteringMode", &s.gfx_tex_filter.to_string());
        cvars.set("ffxGlow", if s.gfx_glow { "1" } else { "0" });
        if vsync_changed {
            cvars.set("gxVSync", want_vsync);
            cvars.set("gxTripleBuffer", want_triple);
        }
        match s.gfx_clutter {
            0 => {
                cvars.set("groundEffectDist", "0");
            }
            1 => {
                cvars.set("groundEffectDensity", "24");
                cvars.set("groundEffectDist", "60");
            }
            _ => {
                cvars.set("groundEffectDensity", "64");
                cvars.set("groundEffectDist", "95");
            }
        }
        cvars.take_events()
    } else {
        Vec::new()
    };
    for ev in events {
        world.trigger(ev);
    }
    if vsync_changed {
        if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
            snap.last_vsync_mode = Some(s.gfx_vsync_mode);
        }
        crate::video::restart_gx_now(world);
    }
    if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
        snap.drs_active_scale = s.gfx_render_scale;
        snap.drs_last_adjust = Some(Instant::now());
        snap.drs_stable_streak = 0;
    }
    // 3.3.5a 的 groundEffectDensity 校验拒绝 < 16，直接按档位同步 ClutterConfig.density，
    // 确保在「关 ↔ 中 ↔ 高」之间反复切换时每次都能立即触发 rescatter_clutter 热生效。
    let target_clutter_density = match s.gfx_clutter {
        0 => 0.0_f32,
        1 => 1.5_f32,
        _ => 4.0_f32,
    };
    if let Some(mut clutter) = world.get_resource_mut::<benilla_world::clutter::ClutterConfig>() {
        if (clutter.density - target_clutter_density).abs() > 0.01 {
            clutter.density = target_clutter_density;
        }
    }
    let next_enh = s.visual_enhancement();
    if let Some(mut enh) = world.get_resource_mut::<benilla_world::lighting::VisualEnhancement>() {
        if *enh != next_enh {
            *enh = next_enh;
        }
    }
    info!(
        "mobile_hud: applied graphics settings scale={:.2} farclip={:.0} maxFPS={} particle={:.1} clutter={} shadow={} baseMip={} filter={} texMaxDim={} glow={} vsyncMode={} drs={} enhPreset={} water={:.2} waterRefl={:.2} fog={:.2} rainFog={:.2} rainFogH={:.2} scatter={:.2} wet={:.2} night={:.2} lights={:.2} tonemap={:.2} vibrance={:.2} sky={:.2} clouds={:.2} storm={:.2} foliage={:.2} window={:.2} sharpen={:.2} motes={:.2} godRays={:.2}",
        s.gfx_render_scale,
        s.gfx_farclip,
        s.gfx_fps_cap,
        s.gfx_particle_density,
        s.gfx_clutter,
        s.gfx_shadow,
        s.gfx_base_mip,
        s.gfx_tex_filter,
        s.gfx_tex_max_dim,
        s.gfx_glow,
        s.gfx_vsync_mode,
        s.gfx_drs,
        s.gfx_enh_preset,
        s.gfx_enh_water,
        s.gfx_enh_water_refl,
        s.gfx_enh_fog,
        s.gfx_enh_rain_fog,
        s.gfx_enh_rain_fog_h,
        s.gfx_enh_scatter,
        s.gfx_enh_wet,
        s.gfx_enh_night,
        s.gfx_enh_lights,
        s.gfx_enh_tonemap,
        s.gfx_enh_vibrance,
        s.gfx_enh_sky,
        s.gfx_enh_clouds,
        s.gfx_enh_storm,
        s.gfx_enh_foliage,
        s.gfx_enh_window,
        s.gfx_enh_sharpen,
        s.gfx_enh_motes,
        s.gfx_enh_god_rays,
    );
}

/// 将移动端「天空与天时」面板下发的天气/时间/时间流逝指令立即应用到世界调试状态（客户端纯视觉与环境音）。
fn apply_mobile_env_control(world: &mut World, ctrl: MobileEnvControl) {
    let Some(mut debug) = world.get_resource_mut::<benilla_world::dev_state::DebugState>() else {
        return;
    };
    match ctrl.weather_mode {
        0 => {
            if debug.weather.force {
                debug.weather.restore_system = true;
            }
        }
        1 => {
            debug.weather.force = true;
            debug.weather.dirty = true;
            debug.weather.kind = 0;
            debug.weather.grade = 0.0;
            debug.weather.instant = true;
            debug.weather.thunderstorm_mode = false;
        }
        2 => {
            debug.weather.force = true;
            debug.weather.dirty = true;
            debug.weather.kind = 1;
            debug.weather.grade = 0.58;
            debug.weather.instant = true;
            debug.weather.thunderstorm_mode = false;
        }
        3 => {
            debug.weather.force = true;
            debug.weather.dirty = true;
            debug.weather.kind = 1;
            debug.weather.grade = 1.0;
            debug.weather.instant = true;
            debug.weather.thunderstorm_mode = true;
        }
        4 => {
            debug.weather.force = true;
            debug.weather.dirty = true;
            debug.weather.kind = 2;
            debug.weather.grade = 0.90;
            debug.weather.instant = true;
            debug.weather.thunderstorm_mode = false;
        }
        _ => {
            debug.weather.force = true;
            debug.weather.dirty = true;
            debug.weather.kind = 3;
            debug.weather.grade = 0.90;
            debug.weather.instant = true;
            debug.weather.thunderstorm_mode = false;
        }
    }

    if ctrl.time_follow {
        debug.lighting.follow_server_time = true;
        debug.lighting.time_speed = 0.0;
    } else {
        let m = ctrl.manual_minute % 1440;
        let speed = if ctrl.time_speed.is_finite() {
            ctrl.time_speed.clamp(0.0, 600.0)
        } else {
            0.0
        };
        let was_follow = debug.lighting.follow_server_time;
        let was_speed = debug.lighting.time_speed;
        debug.lighting.follow_server_time = false;
        debug.lighting.time_speed = speed;
        // 仅当切换自系统、停止流逝或明确拖动时刻时重置浮点分钟，切流速时保留当前时刻无缝变速。
        if was_follow || speed <= 0.001 || (was_speed - speed).abs() < 0.1 {
            debug.lighting.manual_minute = m;
            debug.lighting.manual_minute_f = f64::from(m);
            debug.lighting.last_synced_minute = m;
        }
    }
    info!(
        "mobile_hud: applied env control weather_mode={} time_follow={} minute={} speed={:.1}x",
        ctrl.weather_mode, ctrl.time_follow, ctrl.manual_minute, ctrl.time_speed
    );
}

/// P3 动态稳帧分辨率控制器：开启 `gfx_drs` 时按平滑帧耗每 1.5s 在 `[0.50, gfx_render_scale]` 间按 5% 步进自动微调，
/// 野外维持高清、主城/团战负载飙升时平滑降分辨率保帧率。
fn step_dynamic_resolution_scale(world: &mut World, now: Instant) {
    let next_scale = {
        let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() else {
            return;
        };
        if let Some(prev) = snap.drs_last_frame.replace(now) {
            // Clamp single-frame loading spikes so one asset hitch does not permanently tank scale.
            let dt_ms = (now.duration_since(prev).as_secs_f32() * 1000.0).clamp(4.0, 50.0);
            snap.drs_ema_ms = snap.drs_ema_ms * 0.93 + dt_ms * 0.07;
        }
        if !snap.settings.gfx_drs {
            return;
        }
        let ceiling = snap.settings.gfx_render_scale.clamp(0.50, 1.00);
        let due = snap
            .drs_last_adjust
            .is_none_or(|t| now.duration_since(t).as_millis() >= 1500);
        if !due {
            return;
        }
        snap.drs_last_adjust = Some(now);
        let target_fps = match snap.settings.gfx_fps_cap {
            0 => 60.0_f32,
            cap => cap as f32,
        };
        let target_ms = 1000.0 / target_fps.max(30.0);
        let cur = snap.drs_active_scale.clamp(0.50, ceiling);
        let wanted = if snap.drs_ema_ms > target_ms * 1.25 {
            snap.drs_stable_streak = 0;
            (cur - 0.05).max(0.50)
        } else if snap.drs_ema_ms <= target_ms * 1.03 && cur < ceiling - 0.005 {
            // Require two consecutive healthy intervals (3 s) before stepping back up so 60 Hz
            // VSync (~16.6 ms) reliably recovers crisp scale without oscillating.
            snap.drs_stable_streak = snap.drs_stable_streak.saturating_add(1);
            if snap.drs_stable_streak >= 2 {
                snap.drs_stable_streak = 0;
                (cur + 0.05).min(ceiling)
            } else {
                cur
            }
        } else {
            snap.drs_stable_streak = 0;
            cur
        };
        let wanted = (wanted * 20.0).round() / 20.0;
        if (wanted - cur).abs() >= 0.04 {
            snap.drs_active_scale = wanted;
            Some((cur, wanted, snap.drs_ema_ms))
        } else {
            None
        }
    };

    if let Some((old_s, new_s, ema_ms)) = next_scale {
        let events = if let Some(mut cvars) = world.get_resource_mut::<crate::cvars::Cvars>() {
            cvars.set("renderScale", &format!("{new_s:.2}"));
            cvars.take_events()
        } else {
            Vec::new()
        };
        for ev in events {
            world.trigger(ev);
        }
        info!("mobile_hud: DRS renderScale {old_s:.2} -> {new_s:.2} (ema={ema_ms:.1}ms)");
    }
}

fn parse_poll_payload(
    payload: &str,
    snap: &mut MobileHudSnapshot,
    ecs_carrying: bool,
    ecs_has_pet: bool,
) -> (Option<MobileSettings>, Option<MobileEnvControl>) {
    let mut gfx_updated: Option<MobileSettings> = None;
    let mut env_updated: Option<MobileEnvControl> = None;
    if snap.action_slots.len() != 67 {
        snap.action_slots.resize(67, MobileActionSlot::default());
    }
    if snap.pet_slots.len() != 10 {
        snap.pet_slots.resize(10, MobilePetSlot::default());
    }
    for slot in &mut snap.action_slots {
        *slot = MobileActionSlot::default();
    }
    for slot in &mut snap.pet_slots {
        *slot = MobilePetSlot::default();
    }
    let mut lua_has_pet = ecs_has_pet;
    let mut first_pet_tex: Option<String> = None;

    for line in payload.lines() {
        let mut parts = line.split('|');
        let Some(tag) = parts.next() else {
            continue;
        };
        match tag {
            "H" => {
                snap.faction_horde = parts.next() == Some("1");
                let lua_carry = parts.next() == Some("1");
                snap.cursor_carrying = lua_carry || ecs_carrying;
                snap.xp_ratio = parts
                    .next()
                    .and_then(|v| v.parse::<f32>().ok())
                    .unwrap_or(0.0)
                    .clamp(0.0, 1.0);
                snap.xp_rested = parts.next() == Some("1");
                if parts.next() == Some("1") {
                    snap.edit_hud_requested = true;
                }
                if let Some(tex) = parts.next().filter(|s| !s.is_empty()) {
                    snap.auto_attack_icon = Some(tex.to_string());
                }
                snap.modal_panel_open = parts.next() == Some("1");
                snap.suppress_hud_carry = parts.next() == Some("1");
                if parts.next() == Some("1") {
                    snap.voice_input_requested = true;
                }
                if snap.suppress_hud_carry {
                    snap.cursor_carrying = false;
                }
            }
            "A" => {
                let Some(slot_idx) = parts.next().and_then(|v| v.parse::<usize>().ok()) else {
                    continue;
                };
                if !(1..=67).contains(&slot_idx) {
                    continue;
                }
                let tex = parts.next().unwrap_or_default();
                let usable = parts.next() == Some("1");
                let on_cd = parts.next() == Some("1");
                let active = parts.next() == Some("1");
                let count = parts
                    .next()
                    .and_then(|v| v.parse::<u32>().ok())
                    .unwrap_or(0);
                let cd_remaining = parts
                    .next()
                    .and_then(|v| v.parse::<f32>().ok())
                    .filter(|v| v.is_finite())
                    .unwrap_or(0.0)
                    .max(0.0);
                let cd_duration = parts
                    .next()
                    .and_then(|v| v.parse::<f32>().ok())
                    .filter(|v| v.is_finite())
                    .unwrap_or(0.0)
                    .max(0.0);
                let no_mana = parts.next() == Some("1");
                let out_of_range = parts.next() == Some("1");
                let prev_aoe = snap.action_slots[slot_idx - 1].is_ground_aoe;
                snap.action_slots[slot_idx - 1] = MobileActionSlot {
                    texture: (!tex.is_empty()).then(|| tex.to_string()),
                    usable,
                    on_cooldown: on_cd,
                    active,
                    count,
                    cd_remaining,
                    cd_duration,
                    no_mana,
                    out_of_range,
                    is_ground_aoe: prev_aoe,
                };
            }
            "S" => {
                let mut num = || parts.next().and_then(|v| v.parse::<f32>().ok());
                let sx = num();
                let sy = num();
                let slop = num();
                let inv = num();
                let perf = num();
                if let (Some(sx), Some(sy), Some(slop), Some(inv), Some(perf)) =
                    (sx, sy, slop, inv, perf)
                {
                    let cur = snap.settings;
                    let next = MobileSettings {
                        cam_sens_x: sx,
                        cam_sens_y: sy,
                        cam_slop_px: slop,
                        cam_invert_y: inv >= 0.5,
                        perf_overlay: perf >= 0.5,
                        gfx_render_scale: num().unwrap_or(cur.gfx_render_scale),
                        gfx_farclip: num().unwrap_or(cur.gfx_farclip),
                        gfx_fps_cap: num().map_or(cur.gfx_fps_cap, |v| v.round().max(0.0) as u32),
                        gfx_particle_density: num().unwrap_or(cur.gfx_particle_density),
                        gfx_clutter: num().map_or(cur.gfx_clutter, |v| v.round().max(0.0) as u8),
                        gfx_shadow: num().map_or(cur.gfx_shadow, |v| v.round().max(0.0) as u8),
                        gfx_base_mip: num().map_or(cur.gfx_base_mip, |v| v.round().max(0.0) as u8),
                        gfx_tex_filter: num()
                            .map_or(cur.gfx_tex_filter, |v| v.round().max(0.0) as u8),
                        gfx_tex_max_dim: num()
                            .map_or(cur.gfx_tex_max_dim, |v| v.round().max(0.0) as u32),
                        gfx_glow: num().map_or(cur.gfx_glow, |v| v >= 0.5),
                        gfx_vsync_mode: num()
                            .map_or(cur.gfx_vsync_mode, |v| v.round().max(0.0) as u8),
                        gfx_drs: num().map_or(cur.gfx_drs, |v| v >= 0.5),
                        bag_merge: num().map_or(cur.bag_merge, |v| v >= 0.5),
                        loot_x: num().unwrap_or(cur.loot_x),
                        loot_y: num().unwrap_or(cur.loot_y),
                        nameplate_los: num().map_or(cur.nameplate_los, |v| v >= 0.5),
                        gfx_enh_preset: num()
                            .map_or(cur.gfx_enh_preset, |v| v.round().max(0.0) as u8),
                        gfx_enh_water: num().unwrap_or(cur.gfx_enh_water),
                        gfx_enh_fog: num().unwrap_or(cur.gfx_enh_fog),
                        gfx_enh_scatter: num().unwrap_or(cur.gfx_enh_scatter),
                        gfx_enh_wet: num().unwrap_or(cur.gfx_enh_wet),
                        gfx_enh_night: num().unwrap_or(cur.gfx_enh_night),
                        gfx_enh_lights: num().unwrap_or(cur.gfx_enh_lights),
                        gfx_enh_tonemap: num().unwrap_or(cur.gfx_enh_tonemap),
                        gfx_enh_vibrance: num().unwrap_or(cur.gfx_enh_vibrance),
                        gfx_enh_water_refl: num().unwrap_or(cur.gfx_enh_water_refl),
                        gfx_enh_sky: num().unwrap_or(cur.gfx_enh_sky),
                        gfx_enh_clouds: num().unwrap_or(cur.gfx_enh_clouds),
                        gfx_enh_storm: num().unwrap_or(cur.gfx_enh_storm),
                        gfx_enh_foliage: num().unwrap_or(cur.gfx_enh_foliage),
                        gfx_enh_window: num().unwrap_or(cur.gfx_enh_window),
                        gfx_enh_sharpen: num().unwrap_or(cur.gfx_enh_sharpen),
                        gfx_enh_motes: num().unwrap_or(cur.gfx_enh_motes),
                        gfx_enh_god_rays: num().unwrap_or(cur.gfx_enh_god_rays),
                        gfx_enh_rain_fog: num().unwrap_or(cur.gfx_enh_rain_fog),
                        gfx_enh_rain_fog_h: num().unwrap_or(cur.gfx_enh_rain_fog_h),
                    }
                    .clamped();
                    if snap.settings_loaded && next != snap.settings {
                        let need_gfx = next.graphics_changed(&snap.settings);
                        snap.settings = next;
                        next.save();
                        if need_gfx {
                            gfx_updated = Some(next);
                        }
                    }
                }
            }
            "P" => {
                lua_has_pet = parts.next() == Some("1") || ecs_has_pet;
            }
            "T" => {
                let Some(p_idx) = parts.next().and_then(|v| v.parse::<usize>().ok()) else {
                    continue;
                };
                if !(1..=10).contains(&p_idx) {
                    continue;
                }
                let tex = parts.next().unwrap_or_default();
                let active = parts.next() == Some("1");
                let auto_allowed = parts.next() == Some("1");
                let auto_enabled = parts.next() == Some("1");
                let usable = parts.next() != Some("0");
                let on_cd = parts.next() == Some("1");
                let tex_opt = (!tex.is_empty()).then(|| tex.to_string());
                if p_idx >= 4 && first_pet_tex.is_none() {
                    first_pet_tex = tex_opt.clone();
                }
                let prev_aoe = snap.pet_slots[p_idx - 1].is_ground_aoe;
                snap.pet_slots[p_idx - 1] = MobilePetSlot {
                    texture: tex_opt,
                    active,
                    autocast_allowed: auto_allowed,
                    autocast_enabled: auto_enabled,
                    usable,
                    on_cooldown: on_cd,
                    is_ground_aoe: prev_aoe,
                };
            }
            "E" => {
                let seq = parts
                    .next()
                    .and_then(|v| v.parse::<u32>().ok())
                    .unwrap_or(0);
                if seq != 0 && seq != snap.last_env_ctrl_seq {
                    let weather_mode = parts
                        .next()
                        .and_then(|v| v.parse::<u8>().ok())
                        .unwrap_or(0)
                        .min(5);
                    let time_follow = parts.next() != Some("0");
                    let manual_minute = parts
                        .next()
                        .and_then(|v| v.parse::<u32>().ok())
                        .unwrap_or(720)
                        % 1440;
                    let time_speed = parts
                        .next()
                        .and_then(|v| v.parse::<f32>().ok())
                        .unwrap_or(0.0);
                    snap.last_env_ctrl_seq = seq;
                    env_updated = Some(MobileEnvControl {
                        weather_mode,
                        time_follow,
                        manual_minute,
                        time_speed,
                    });
                }
            }
            "X" => {
                if let Some(raw) = line.strip_prefix("X|") {
                    save_addon_prefs(&unescape_poll_multiline(raw));
                }
            }
            _ => {}
        }
    }
    snap.has_pet = lua_has_pet;
    snap.pet_portrait_icon = first_pet_tex;
    (gfx_updated, env_updated)
}

/// 从 ECS `ActionSlots` / `PetBar` + `Spells` + `Items` 零开销刷新每个动作槽与宠物槽的地面 AOE 标志。
fn sync_ground_aoe_flags(world: &mut World) {
    let mut slot_aoe = [false; 67];
    let mut pet_aoe = [false; 10];
    if let Some(spells) = world.get_resource::<crate::ui_action::Spells>() {
        let items = world.get_resource::<crate::items::Items>();
        if let Some(action_slots) = world.get_resource::<crate::ui_action::ActionSlots>() {
            for (idx, flag) in slot_aoe.iter_mut().enumerate() {
                if let Some(btn) = action_slots.buttons.get(&(idx as u8)) {
                    let spell_id = match btn.kind {
                        benilla_protocol::messages::ACTION_KIND_SPELL => Some(btn.action),
                        benilla_protocol::messages::ACTION_KIND_ITEM => items
                            .and_then(|it| it.template_cached(btn.action))
                            .and_then(|info| info.use_spell.as_ref().map(|u| u.spell_id)),
                        _ => None,
                    };
                    if let Some(sid) = spell_id {
                        if let Some(def) = spells.catalog.get(sid) {
                            *flag = crate::spell::cast_target::is_ground_target_spell(def);
                        }
                    }
                }
            }
        }
        if let Some(pet_bar) = world.get_resource::<PetBar>() {
            if pet_bar.has_bar() {
                for (idx, flag) in pet_aoe.iter_mut().enumerate() {
                    if let Some(entry) = pet_bar.spells.bar.get(idx) {
                        if entry.is_spell() {
                            if let Some(def) = spells.catalog.get(entry.action()) {
                                *flag = crate::spell::cast_target::is_ground_target_spell(def);
                            }
                        }
                    }
                }
            }
        }
    }
    if let Some(mut snap) = world.get_resource_mut::<MobileHudSnapshot>() {
        for (slot, aoe) in snap.action_slots.iter_mut().zip(slot_aoe) {
            slot.is_ground_aoe = aoe;
        }
        for (slot, aoe) in snap.pet_slots.iter_mut().zip(pet_aoe) {
            slot.is_ground_aoe = aoe;
        }
    }
}

/// 扫描玩家半径 10 码内最近的可交互实体，按优先级决定右下角整合大圆的功能与图标：
/// 1. 若当前选中存活可攻击敌对目标 → 锁定自动攻击（防止战中误交互周围尸体/箱子）；
/// 2. 附近有可拾取战利品的尸体 (`unit_lootable`) → 背包拾取图标；
/// 3. 附近可交互物件（箱子、门、锣、任务点、采集点、邮箱等）或 NPC（修理/购买/任务/交谈/训练/飞行/旅店）。
fn scan_nearest_context(world: &mut World) -> (bool, MobileContextKind, Option<Entity>) {
    world
        .run_system_cached(scan_nearest_context_step)
        .unwrap_or((false, MobileContextKind::Attack, None))
}

#[allow(clippy::too_many_arguments)]
fn scan_nearest_context_step(
    self_q: Query<(Entity, &Transform, &ObjectStore), With<SelfPlayer>>,
    entities: Query<(Entity, &Transform, &ObjectStore, &NetEntity, &Guid)>,
    stores: Query<&ObjectStore>,
    selection: Option<Res<Selection>>,
    quest_statuses: Option<Res<QuestStatuses>>,
    factions: Option<Res<crate::target::Factions>>,
    reputations: Option<Res<crate::net::Reputations>>,
    group: Option<Res<crate::ui_party::GroupState>>,
) -> (bool, MobileContextKind, Option<Entity>) {
    use benilla_protocol::EntityKind;

    let Ok((self_entity, self_tf, self_store)) = self_q.single() else {
        return (false, MobileContextKind::Attack, None);
    };
    let self_pos = self_tf.translation;
    let selected_entity = selection.and_then(|s| s.target);

    // 判断是否选中了存活敌对目标（无 NPC 服务标记且非死亡，且阵营可攻击）。
    if let Some(sel) = selected_entity {
        if sel != self_entity {
            if let Ok(store) = stores.get(sel) {
                let dead = store.0.unit_is_dead();
                let is_service_npc = store.0.unit_npc_flags() != 0;
                if !dead && !is_service_npc {
                    let party = crate::target::party_of(group.as_deref());
                    if let Some(reps) = reputations.as_deref() {
                        if crate::target::can_attack(
                            Some(store),
                            factions.as_deref(),
                            reps,
                            party,
                            Some(self_store),
                        ) {
                            return (true, MobileContextKind::Attack, None);
                        }
                    }
                }
            }
        }
    }

    const INTERACT_RANGE_SQ: f32 = 10.5 * 10.5;
    let mut best_loot: Option<(f32, Entity)> = None;
    let mut best_other: Option<(f32, MobileContextKind, Entity)> = None;

    for (ent, tf, store, net, guid) in &entities {
        if ent == self_entity {
            continue;
        }
        let dist_sq = tf.translation.distance_squared(self_pos);
        if dist_sq > INTERACT_RANGE_SQ {
            continue;
        }

        match net.kind {
            EntityKind::Unit | EntityKind::Corpse => {
                if store.0.unit_is_dead() {
                    if store.0.unit_lootable() && best_loot.is_none_or(|(d, _)| dist_sq < d) {
                        best_loot = Some((dist_sq, ent));
                    }
                    continue;
                }
                let flags = store.0.unit_npc_flags();
                if flags == 0 {
                    continue;
                }
                let qstatus = quest_statuses.as_deref().and_then(|q| q.status(guid.0));
                let kind = classify_npc_flags(flags, qstatus);
                // 若玩家主动选中了某个近处 NPC，给距离加权优先显示该 NPC。
                let score = if Some(ent) == selected_entity {
                    dist_sq * 0.25
                } else {
                    dist_sq
                };
                if best_other.is_none_or(|(d, _, _)| score < d) {
                    best_other = Some((score, kind, ent));
                }
            }
            EntityKind::GameObject => {
                let go_type = store.0.gameobject_type_id();
                if let Some(kind) = classify_gameobject_type(go_type) {
                    if best_other.is_none_or(|(d, _, _)| dist_sq < d) {
                        best_other = Some((dist_sq, kind, ent));
                    }
                }
            }
            _ => {}
        }
    }

    if let Some((_, ent)) = best_loot {
        return (false, MobileContextKind::Loot, Some(ent));
    }
    if let Some((_, kind, ent)) = best_other {
        return (false, kind, Some(ent));
    }

    (false, MobileContextKind::Attack, None)
}

fn classify_npc_flags(flags: u32, quest_status: Option<u32>) -> MobileContextKind {
    // 3.3.5a QuestGiverStatus: 7/8 = 可交任务问号，5/6 = 可接任务感叹号。
    if let Some(qs) = quest_status {
        if qs == 7 || qs == 8 {
            return MobileContextKind::QuestTurnIn;
        }
        if qs == 5 || qs == 6 {
            return MobileContextKind::Quest;
        }
    }
    if flags & npc_flags::REPAIR != 0 {
        return MobileContextKind::Repair;
    }
    if flags & npc_flags::VENDOR != 0 {
        return MobileContextKind::Buy;
    }
    if flags & npc_flags::TRAINER != 0 {
        return MobileContextKind::Trainer;
    }
    if flags & npc_flags::FLIGHTMASTER != 0 {
        return MobileContextKind::Taxi;
    }
    if flags & npc_flags::INNKEEPER != 0 {
        return MobileContextKind::Innkeeper;
    }
    if flags & npc_flags::MAILBOX != 0 {
        return MobileContextKind::Mail;
    }
    if flags & npc_flags::QUESTGIVER != 0 {
        return MobileContextKind::Quest;
    }
    if flags
        & (npc_flags::GOSSIP
            | npc_flags::BANKER
            | npc_flags::AUCTIONEER
            | npc_flags::STABLEMASTER
            | npc_flags::BATTLEMASTER
            | npc_flags::SPIRITHEALER
            | npc_flags::SPIRITGUIDE
            | npc_flags::GUILD_BANKER
            | npc_flags::PETITIONER
            | npc_flags::TABARDDESIGNER
            | npc_flags::SPELLCLICK)
        != 0
    {
        return MobileContextKind::Speak;
    }
    MobileContextKind::Speak
}

/// 3.3.5a 可交互 `GameObject` 类型映射（箱子、门、按钮/锣、任务点、采集点、椅子、邮箱等）。
fn classify_gameobject_type(go_type: i32) -> Option<MobileContextKind> {
    match go_type {
        19 => Some(MobileContextKind::Mail), // GAMEOBJECT_TYPE_MAILBOX
        0  // DOOR 门
        | 1  // BUTTON 按钮/锣
        | 2  // QUESTGIVER 任务物件
        | 3  // CHEST 宝箱/矿草
        | 4  // BINDER 旅店绑定石
        | 5  // GENERIC 通用交互
        | 7  // CHAIR 椅子
        | 9  // TEXT 书本/告示牌
        | 10 // GOOBER 机关/锣/传送门/任务点
        | 18 // RITUAL 召唤仪式
        | 22 // SPELLCASTER 施法点
        | 23 // MEETINGSTONE 集合石
        | 25 // FISHINGHOLE 鱼点
        | 27 // MINI_GAME 小游戏
        | 29 // GUILD_BANK 公会银行
        | 31 // BARBER_CHAIR 理发椅
        => Some(MobileContextKind::Gear),
        _ => None,
    }
}
