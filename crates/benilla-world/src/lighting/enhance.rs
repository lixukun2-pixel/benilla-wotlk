//! 移动端画质增强配置（阶段一零额外 Pass + 水体写实重构 + 电影氛围天空/云影/雷暴）。
//!
//! 所有字段默认保持 `0.0`（原版 3.3.5a 复古视觉），仅在玩家通过移动端画质面板或
//! `$WOW_GFX_ENHANCE` / `$WOW_ENH_*` 环境变量显式启用时生效，不改变任何原版测试基准。

use bevy::prelude::*;
use bevy::render::extract_resource::ExtractResource;

/// 移动端画质增强运行态配置，由 [`super::global_light`] 打包到既有共享光照缓冲，
/// 同时提取到 Render World 供 [`crate::ffx_glow`] 与 [`crate::liquid`] 控制色调映射与水面写实倒影快照。
#[derive(Resource, Clone, Copy, Debug, PartialEq, ExtractResource)]
pub struct VisualEnhancement {
    /// 清澈活水增强强度（`0.0` = 原版水面，`0.0..=1.0` 连续混合清澈透明、丝绸细浪、波光、焦散与灯火倒影）。
    pub water: f32,
    /// 水面写实实体倒影与水下折射强度（`0.0` = 关闭/零额外 Pass，`0.0..=1.0` 开启半分辨率场景快照、像素入水软边、折射与 SSR 倒影）。
    pub water_reflection: f32,
    /// 山谷高度雾浓度（`0.0` = 关，`0.0..=1.0`）。
    pub height_fog: f32,
    /// 雨天地面流雾浓淡（`0.0` = 关，`0.0..=1.0`，仅雨天/雷暴生效，下雪与沙尘自动静默）。
    pub rain_fog_density: f32,
    /// 雨天地面流雾高度（`0.0..=1.0`，映射为约 `1.5..=12.0` 码贴地雾层高度）。
    pub rain_fog_height: f32,
    /// 天体前向散射 / 日月光晕强度（`0.0` = 关，`0.0..=1.0`，含远山 WDL 对齐）。
    pub scatter: f32,
    /// 雨天湿润表面反光强度（`0.0` = 关，`0.0..=1.0`，联动 `WeatherState` 渐湿缓干）。
    pub wet_strength: f32,
    /// 深邃夜晚压暗强度（`0.0` = 原版夜晚，`0.0..=1.0`）。
    pub night_darken: f32,
    /// 动态点光强度倍率（`0.0` = 原版 3 盏顶点光；`>0.0` 解锁 8 盏逐像素点光 + 室外 WMO 受光，最高 `1.5`）。
    pub point_light_scale: f32,
    /// 电影级色调映射 ACES 强度（`0.0` = 关，`0.0..=1.0`，仅作用于 3D 世界底图）。
    pub tonemap: f32,
    /// 色彩鲜活度 Vibrance 强度（`0.0` = 关，`0.0..=1.0`，独立于 ACES 自由搭配）。
    pub vibrance: f32,
    /// 物理大气天穹与夜空星空银河强度（`0.0` = 原版天空与白点星空，`0.0..=1.0` 平滑大气散射、暮光带、闪烁繁星与淡银河）。
    pub sky_atmosphere: f32,
    /// GPU 双层立体体积云、穿云银边、大地游移云影与省电水面流云倒影强度（`0.0` = 原版平面云，`0.0..=1.0`）。
    pub volumetric_clouds: f32,
    /// 雷暴多脉冲云间闪电、锯齿电弧与物理延迟雷声强度（`0.0` = 关，`0.0..=1.0`，仅中大雨/雷暴室外生效）。
    pub thunderstorm: f32,
    /// 活体植被与风吹草动强度（`0.0` = 原版静止植被，`0.0..=1.0` 开启草丛双频麦浪、天气强风、玩家/坐骑踩草缓弹、树冠微拂与逆光透叶）。
    pub foliage_wind: f32,
    /// 夜间窗户透光与立体补光强度（`0.0` = 原版，`0.0..=1.0` 开启玻璃窗菲涅尔透光与炉火呼吸、窗外暖光外溢、立体冷暖半球补光、室外角色克制逆光轮廓光与旋转柔化冷色阴影）。
    pub window_light: f32,
    /// 轻量 FidelityFX CAS 对比度自适应锐化强度（`0.0` = 关，`0.0..=1.0`，寄生后处理合成零额外 Pass，拯救移动端 75% 缩放/DRS 模糊）。
    pub sharpen: f32,
    /// 轻量氛围微粒池强度（`0.0` = 关，`0.0..=1.0`，晴昼阳光浮尘花粉与深夜克制萤火，单批次 ≤56 颗，室内/雷暴自动静默）。
    pub ambient_motes: f32,
    /// 电影级丁达尔体积光束强度（`0.0` = 关/零额外 Pass，`0.0..=1.0` 开启按需 1/4 分辨率屏幕空间径向光柱；仅面朝太阳/明月且室外非暴风时运行）。
    pub god_rays: f32,
}

impl VisualEnhancement {
    /// 100% 原版 3.3.5a 复古视觉（全部增强关闭）。
    pub const VANILLA: Self = Self {
        water: 0.0,
        water_reflection: 0.0,
        height_fog: 0.0,
        rain_fog_density: 0.0,
        rain_fog_height: 0.0,
        scatter: 0.0,
        wet_strength: 0.0,
        night_darken: 0.0,
        point_light_scale: 0.0,
        tonemap: 0.0,
        vibrance: 0.0,
        sky_atmosphere: 0.0,
        volumetric_clouds: 0.0,
        thunderstorm: 0.0,
        foliage_wind: 0.0,
        window_light: 0.0,
        sharpen: 0.0,
        ambient_motes: 0.0,
        god_rays: 0.0,
    };

    /// 省电氛围预设（长续航与中低端机推荐：全零额外 Pass，保留核心光影、活水、云雾、夜窗与 CAS 清晰锐化，关闭倒影快照、微粒池与丁达尔光束）。
    pub const POWER_SAVE: Self = Self {
        water: 0.70,
        water_reflection: 0.0,
        height_fog: 0.60,
        rain_fog_density: 0.55,
        rain_fog_height: 0.45,
        scatter: 0.55,
        wet_strength: 0.55,
        night_darken: 0.35,
        point_light_scale: 0.75,
        tonemap: 0.60,
        vibrance: 0.40,
        sky_atmosphere: 0.75,
        volumetric_clouds: 0.50,
        thunderstorm: 0.65,
        foliage_wind: 0.55,
        window_light: 0.70,
        sharpen: 0.55,
        ambient_motes: 0.0,
        god_rays: 0.0,
    };

    /// 均衡电影预设（日常游玩推荐，全零额外 Pass：开清澈活水、大气体积云影、雷暴、活体植被、夜窗立体光影、CAS 锐化与氛围微粒，默认关闭两项 `★耗帧` 额外 Pass）。
    pub const BALANCED: Self = Self {
        water: 0.85,
        water_reflection: 0.0,
        height_fog: 0.75,
        rain_fog_density: 0.70,
        rain_fog_height: 0.50,
        scatter: 0.70,
        wet_strength: 0.80,
        night_darken: 0.45,
        point_light_scale: 1.0,
        tonemap: 0.70,
        vibrance: 0.50,
        sky_atmosphere: 0.85,
        volumetric_clouds: 0.80,
        thunderstorm: 0.85,
        foliage_wind: 0.85,
        window_light: 0.85,
        sharpen: 0.55,
        ambient_motes: 0.75,
        god_rays: 0.0,
    };

    /// 极致大片预设（旗舰机与风景截图推荐：开启全部两项 `★耗帧` 按需额外 Pass——水面写实倒影折射与 1/4 分辨率丁达尔体积光束）。
    pub const CINEMATIC: Self = Self {
        water: 1.0,
        water_reflection: 1.0,
        height_fog: 1.0,
        rain_fog_density: 0.85,
        rain_fog_height: 0.60,
        scatter: 1.0,
        wet_strength: 1.0,
        night_darken: 0.80,
        point_light_scale: 1.25,
        tonemap: 0.90,
        vibrance: 0.65,
        sky_atmosphere: 1.0,
        volumetric_clouds: 1.0,
        thunderstorm: 1.0,
        foliage_wind: 1.0,
        window_light: 1.0,
        sharpen: 0.70,
        ambient_motes: 1.0,
        god_rays: 0.85,
    };

    /// 是否处于全部关闭的原版复古状态。
    pub fn is_vanilla(&self) -> bool {
        self.water <= 0.0
            && self.water_reflection <= 0.0
            && self.height_fog <= 0.0
            && self.rain_fog_density <= 0.0
            && self.rain_fog_height <= 0.0
            && self.scatter <= 0.0
            && self.wet_strength <= 0.0
            && self.night_darken <= 0.0
            && self.point_light_scale <= 0.0
            && self.tonemap <= 0.0
            && self.vibrance <= 0.0
            && self.sky_atmosphere <= 0.0
            && self.volumetric_clouds <= 0.0
            && self.thunderstorm <= 0.0
            && self.foliage_wind <= 0.0
            && self.window_light <= 0.0
            && self.sharpen <= 0.0
            && self.ambient_motes <= 0.0
            && self.god_rays <= 0.0
    }

    /// 过滤 NaN / Inf 并将所有浮点强度夹紧到合法区间。
    pub fn sanitized(self) -> Self {
        let clamp = |v: f32, hi: f32| if v.is_finite() { v.clamp(0.0, hi) } else { 0.0 };
        Self {
            water: clamp(self.water, 1.0),
            water_reflection: clamp(self.water_reflection, 1.0),
            height_fog: clamp(self.height_fog, 1.0),
            rain_fog_density: clamp(self.rain_fog_density, 1.0),
            rain_fog_height: clamp(self.rain_fog_height, 1.0),
            scatter: clamp(self.scatter, 1.0),
            wet_strength: clamp(self.wet_strength, 1.0),
            night_darken: clamp(self.night_darken, 1.0),
            point_light_scale: clamp(self.point_light_scale, 1.5),
            tonemap: clamp(self.tonemap, 1.0),
            vibrance: clamp(self.vibrance, 1.0),
            sky_atmosphere: clamp(self.sky_atmosphere, 1.0),
            volumetric_clouds: clamp(self.volumetric_clouds, 1.0),
            thunderstorm: clamp(self.thunderstorm, 1.0),
            foliage_wind: clamp(self.foliage_wind, 1.0),
            window_light: clamp(self.window_light, 1.0),
            sharpen: clamp(self.sharpen, 1.0),
            ambient_motes: clamp(self.ambient_motes, 1.0),
            god_rays: clamp(self.god_rays, 1.0),
        }
    }

    /// 按环境变量解析初始配置；未设置任何环境变量时严格返回 [`Self::VANILLA`]。
    pub fn from_env() -> Self {
        let get = |k: &str| std::env::var(k).ok();
        Self::from_lookup(get)
    }

    fn from_lookup(lookup: impl Fn(&str) -> Option<String>) -> Self {
        let mut cfg = match lookup("WOW_GFX_ENHANCE")
            .as_deref()
            .map(str::trim)
            .unwrap_or("")
        {
            "eco" | "powersave" | "power_save" => Self::POWER_SAVE,
            "1" | "balanced" => Self::BALANCED,
            "2" | "3" | "cinematic" => Self::CINEMATIC,
            _ => Self::VANILLA,
        };
        if let Some(v) = lookup("WOW_ENH_WATER") {
            cfg.water = parse_f32_or_flag(&v, cfg.water);
        }
        if let Some(v) = lookup("WOW_ENH_WATER_REFL") {
            cfg.water_reflection = parse_f32_or_flag(&v, cfg.water_reflection);
        }
        // 兼容旧合并环境变量 `WOW_ENH_ATMO`，再用独立 `WOW_ENH_FOG` / `WOW_ENH_SCATTER` 覆盖。
        if let Some(v) = lookup("WOW_ENH_ATMO") {
            let atmo = parse_f32_or_flag(&v, cfg.height_fog);
            cfg.height_fog = atmo;
            cfg.scatter = atmo;
        }
        if let Some(v) = lookup("WOW_ENH_FOG") {
            cfg.height_fog = parse_f32_or_flag(&v, cfg.height_fog);
        }
        if let Some(v) = lookup("WOW_ENH_RAIN_FOG") {
            cfg.rain_fog_density = parse_f32_or_flag(&v, cfg.rain_fog_density);
        }
        if let Some(v) = lookup("WOW_ENH_RAIN_FOG_H") {
            cfg.rain_fog_height = parse_f32_or_flag(&v, cfg.rain_fog_height);
        }
        if let Some(v) = lookup("WOW_ENH_SCATTER") {
            cfg.scatter = parse_f32_or_flag(&v, cfg.scatter);
        }
        if let Some(v) = lookup("WOW_ENH_WET") {
            cfg.wet_strength = parse_f32_or_flag(&v, cfg.wet_strength);
        }
        if let Some(v) = lookup("WOW_ENH_NIGHT") {
            cfg.night_darken = parse_f32_or_flag(&v, cfg.night_darken);
        }
        if let Some(v) = lookup("WOW_ENH_LIGHTS") {
            cfg.point_light_scale = parse_f32_or_flag(&v, cfg.point_light_scale);
        }
        if let Some(v) = lookup("WOW_ENH_TONEMAP") {
            cfg.tonemap = parse_f32_or_flag(&v, cfg.tonemap);
        }
        if let Some(v) = lookup("WOW_ENH_VIBRANCE") {
            cfg.vibrance = parse_f32_or_flag(&v, cfg.vibrance);
        }
        if let Some(v) = lookup("WOW_ENH_SKY") {
            cfg.sky_atmosphere = parse_f32_or_flag(&v, cfg.sky_atmosphere);
        }
        if let Some(v) = lookup("WOW_ENH_CLOUDS") {
            cfg.volumetric_clouds = parse_f32_or_flag(&v, cfg.volumetric_clouds);
        }
        if let Some(v) = lookup("WOW_ENH_STORM") {
            cfg.thunderstorm = parse_f32_or_flag(&v, cfg.thunderstorm);
        }
        if let Some(v) = lookup("WOW_ENH_FOLIAGE") {
            cfg.foliage_wind = parse_f32_or_flag(&v, cfg.foliage_wind);
        }
        if let Some(v) = lookup("WOW_ENH_WINDOW") {
            cfg.window_light = parse_f32_or_flag(&v, cfg.window_light);
        }
        if let Some(v) = lookup("WOW_ENH_SHARPEN") {
            cfg.sharpen = parse_f32_or_flag(&v, cfg.sharpen);
        }
        if let Some(v) = lookup("WOW_ENH_MOTES") {
            cfg.ambient_motes = parse_f32_or_flag(&v, cfg.ambient_motes);
        }
        if let Some(v) = lookup("WOW_ENH_GODRAYS") {
            cfg.god_rays = parse_f32_or_flag(&v, cfg.god_rays);
        }
        cfg.sanitized()
    }
}

impl Default for VisualEnhancement {
    fn default() -> Self {
        Self::from_env()
    }
}

/// 雷暴闪电实时视觉与延迟雷声桥接状态：由 [`super::global_light`] 每帧更新，
/// 供天空穹顶、立体云层、世界光照以及音频层（`benilla-app/src/sound/weather.rs`）消费。
#[derive(Resource, Clone, Debug)]
pub struct StormVisualState {
    /// 当前帧多脉冲闪电整体光强（`0.0..=1.0`，用于全场景瞬时冷白漫反射与云内散射）。
    pub flash_intensity: f32,
    /// 当前帧锯齿电弧核心可见度（`0.0..=1.0`，仅主闪瞬间亮起）。
    pub bolt_alpha: f32,
    /// 闪电爆发所在天穹单位方向（Bevy 坐标系，+Y 向上）。
    pub lightning_dir: Vec3,
    /// 当次闪电的随机形态种子（驱动分叉锯齿折线）。
    pub bolt_seed: f32,
    /// 本帧已到达延迟时间的雷声音量提示（`0.45..=1.0`），由音频模块消费后清空。
    pub thunder_cues: Vec<f32>,
}

impl Default for StormVisualState {
    fn default() -> Self {
        Self {
            flash_intensity: 0.0,
            bolt_alpha: 0.0,
            lightning_dir: Vec3::new(0.4, 0.35, -0.84).normalize(),
            bolt_seed: 0.0,
            thunder_cues: Vec::new(),
        }
    }
}

impl StormVisualState {
    /// 取出并清空所有待播雷声音量提示。
    pub fn drain_thunder_cues(&mut self) -> Vec<f32> {
        std::mem::take(&mut self.thunder_cues)
    }
}

/// 多脉冲真实闪电包络函数：`age` 为本次雷击经过的秒数，返回 `(flash_intensity, bolt_alpha)`。
/// 模拟真实自然界主闪 + 0.14s 后二次余闪 + 柔和衰减，避免生硬整帧白屏闪烁。
pub(super) fn lightning_envelope(age: f32, double_flash: bool) -> (f32, f32) {
    if age < 0.0 || age > 0.62 {
        return (0.0, 0.0);
    }
    // 主闪：极快上升（0.025s）+ 指数回落。
    let p1 = if age < 0.025 {
        age / 0.025
    } else {
        (-(age - 0.025) * 12.5).exp()
    };
    // 二次余闪：在 0.14s 附近再次拉亮至约 0.72 峰值。
    let p2 = if double_flash && age >= 0.12 {
        let dt = age - 0.12;
        let pulse = if dt < 0.02 {
            dt / 0.02
        } else {
            (-(dt - 0.02) * 9.5).exp()
        };
        pulse * 0.72
    } else {
        0.0
    };
    let flash = p1.max(p2).clamp(0.0, 1.0);
    // 锯齿电弧仅在主闪及余闪极短峰值时清晰显现。
    let bolt1 = if age < 0.14 {
        (-(age - 0.018).max(0.0) * 18.0).exp() * (age / 0.018).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let bolt2 = if double_flash && (0.12..0.24).contains(&age) {
        let dt = age - 0.12;
        (-(dt - 0.015).max(0.0) * 20.0).exp() * (dt / 0.015).clamp(0.0, 1.0) * 0.65
    } else {
        0.0
    };
    (flash, bolt1.max(bolt2).clamp(0.0, 1.0))
}

fn parse_f32_or_flag(raw: &str, fallback: f32) -> f32 {
    let t = raw.trim();
    if t.eq_ignore_ascii_case("true") || t.eq_ignore_ascii_case("on") {
        return 1.0;
    }
    if t.eq_ignore_ascii_case("false") || t.eq_ignore_ascii_case("off") {
        return 0.0;
    }
    t.parse::<f32>().unwrap_or(fallback)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vanilla_is_strictly_inert_when_no_env_is_set() {
        let cfg = VisualEnhancement::from_lookup(|_| None);
        assert_eq!(cfg, VisualEnhancement::VANILLA);
        assert!(cfg.is_vanilla());
    }

    #[test]
    fn presets_and_individual_overrides_parse_and_clamp() {
        let custom = VisualEnhancement::from_lookup(|k| match k {
            "WOW_GFX_ENHANCE" => Some("1".into()),
            "WOW_ENH_NIGHT" => Some("1.5".into()),
            "WOW_ENH_WATER" => Some("0".into()),
            "WOW_ENH_WATER_REFL" => Some("0.75".into()),
            "WOW_ENH_LIGHTS" => Some("1.35".into()),
            "WOW_ENH_VIBRANCE" => Some("0.8".into()),
            "WOW_ENH_SKY" => Some("0.9".into()),
            "WOW_ENH_CLOUDS" => Some("0.65".into()),
            "WOW_ENH_STORM" => Some("off".into()),
            "WOW_ENH_FOLIAGE" => Some("0.92".into()),
            "WOW_ENH_WINDOW" => Some("0.88".into()),
            "WOW_ENH_SHARPEN" => Some("0.60".into()),
            "WOW_ENH_MOTES" => Some("0.70".into()),
            "WOW_ENH_GODRAYS" => Some("0.85".into()),
            "WOW_ENH_RAIN_FOG" => Some("0.80".into()),
            "WOW_ENH_RAIN_FOG_H" => Some("0.65".into()),
            _ => None,
        });
        assert_eq!(custom.water, 0.0);
        assert_eq!(custom.water_reflection, 0.75);
        assert_eq!(custom.night_darken, 1.0);
        assert_eq!(custom.height_fog, VisualEnhancement::BALANCED.height_fog);
        assert_eq!(custom.rain_fog_density, 0.80);
        assert_eq!(custom.rain_fog_height, 0.65);
        assert_eq!(custom.point_light_scale, 1.35);
        assert_eq!(custom.vibrance, 0.8);
        assert_eq!(custom.sky_atmosphere, 0.9);
        assert_eq!(custom.volumetric_clouds, 0.65);
        assert_eq!(custom.thunderstorm, 0.0);
        assert_eq!(custom.foliage_wind, 0.92);
        assert_eq!(custom.window_light, 0.88);
        assert_eq!(custom.sharpen, 0.60);
        assert_eq!(custom.ambient_motes, 0.70);
        assert_eq!(custom.god_rays, 0.85);
        assert!(!custom.is_vanilla());
        assert_eq!(VisualEnhancement::POWER_SAVE.water_reflection, 0.0);
        assert_eq!(VisualEnhancement::POWER_SAVE.god_rays, 0.0);
        assert_eq!(VisualEnhancement::BALANCED.water_reflection, 0.0);
        assert_eq!(VisualEnhancement::BALANCED.god_rays, 0.0);
        assert_eq!(VisualEnhancement::CINEMATIC.water_reflection, 1.0);
        assert_eq!(VisualEnhancement::CINEMATIC.god_rays, 0.85);

        let eco =
            VisualEnhancement::from_lookup(|k| (k == "WOW_GFX_ENHANCE").then(|| "eco".to_string()));
        assert_eq!(eco, VisualEnhancement::POWER_SAVE);

        let nan = VisualEnhancement {
            height_fog: f32::NAN,
            rain_fog_density: 2.2,
            rain_fog_height: f32::NEG_INFINITY,
            night_darken: -0.5,
            point_light_scale: 3.0,
            tonemap: 2.0,
            sky_atmosphere: 1.8,
            volumetric_clouds: -0.2,
            thunderstorm: f32::INFINITY,
            foliage_wind: f32::NAN,
            window_light: 2.5,
            sharpen: -0.4,
            ambient_motes: f32::NAN,
            god_rays: f32::INFINITY,
            ..VisualEnhancement::VANILLA
        }
        .sanitized();
        assert_eq!(nan.height_fog, 0.0);
        assert_eq!(nan.rain_fog_density, 1.0);
        assert_eq!(nan.rain_fog_height, 0.0);
        assert_eq!(nan.night_darken, 0.0);
        assert_eq!(nan.point_light_scale, 1.5);
        assert_eq!(nan.tonemap, 1.0);
        assert_eq!(nan.sky_atmosphere, 1.0);
        assert_eq!(nan.volumetric_clouds, 0.0);
        assert_eq!(nan.thunderstorm, 0.0);
        assert_eq!(nan.foliage_wind, 0.0);
        assert_eq!(nan.window_light, 1.0);
        assert_eq!(nan.sharpen, 0.0);
        assert_eq!(nan.ambient_motes, 0.0);
        assert_eq!(nan.god_rays, 0.0);
    }

    #[test]
    fn lightning_envelope_peaks_then_decays_cleanly() {
        let (f0, b0) = lightning_envelope(0.0, true);
        assert_eq!((f0, b0), (0.0, 0.0));
        let (fp, bp) = lightning_envelope(0.025, true);
        assert!(fp > 0.95 && bp > 0.75);
        let (f2, _) = lightning_envelope(0.14, true);
        assert!(f2 > 0.60, "double flash secondary peak: {f2}");
        assert_eq!(lightning_envelope(0.70, true), (0.0, 0.0));
    }
}
