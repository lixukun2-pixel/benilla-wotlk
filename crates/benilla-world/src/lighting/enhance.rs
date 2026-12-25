//! 阶段一移动端零额外 Pass 画质增强配置（8 项可自由左右滑动的独立连续参数）。
//!
//! 所有字段默认保持 `0.0`（原版 3.3.5a 复古视觉），仅在玩家通过移动端画质面板或
//! `$WOW_GFX_ENHANCE` / `$WOW_ENH_*` 环境变量显式启用时生效，不改变任何原版测试基准。

use bevy::prelude::*;
use bevy::render::extract_resource::ExtractResource;

/// 移动端画质增强运行态配置，由 [`super::global_light`] 打包到既有 27 行共享光照缓冲，
/// 同时提取到 Render World 供 [`crate::ffx_glow`] 与 [`crate::liquid`] 控制色调映射与水面写实倒影快照。
#[derive(Resource, Clone, Copy, Debug, PartialEq, ExtractResource)]
pub struct VisualEnhancement {
    /// 清澈活水增强强度（`0.0` = 原版水面，`0.0..=1.0` 连续混合清澈透明、丝绸细浪、波光、焦散与灯火倒影）。
    pub water: f32,
    /// 水面写实实体倒影与水下折射强度（`0.0` = 关闭/零额外 Pass，`0.0..=1.0` 开启半分辨率场景快照、像素入水软边、折射与 SSR 倒影）。
    pub water_reflection: f32,
    /// 山谷高度雾浓度（`0.0` = 关，`0.0..=1.0`）。
    pub height_fog: f32,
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
}

impl VisualEnhancement {
    /// 100% 原版 3.3.5a 复古视觉（全部增强关闭）。
    pub const VANILLA: Self = Self {
        water: 0.0,
        water_reflection: 0.0,
        height_fog: 0.0,
        scatter: 0.0,
        wet_strength: 0.0,
        night_darken: 0.0,
        point_light_scale: 0.0,
        tonemap: 0.0,
        vibrance: 0.0,
    };

    /// 均衡增强预设（日常游玩推荐，高性价比：开清澈活水，关闭实体倒影快照省电，可随时手调）。
    pub const BALANCED: Self = Self {
        water: 0.85,
        water_reflection: 0.0,
        height_fog: 0.75,
        scatter: 0.70,
        wet_strength: 0.80,
        night_darken: 0.45,
        point_light_scale: 1.0,
        tonemap: 0.70,
        vibrance: 0.50,
    };

    /// 电影光影预设（夜景与风景截图推荐：默认开启水面写实倒影与折射）。
    pub const CINEMATIC: Self = Self {
        water: 1.0,
        water_reflection: 1.0,
        height_fog: 1.0,
        scatter: 1.0,
        wet_strength: 1.0,
        night_darken: 0.80,
        point_light_scale: 1.25,
        tonemap: 0.90,
        vibrance: 0.65,
    };

    /// 是否处于全部关闭的原版复古状态。
    pub fn is_vanilla(&self) -> bool {
        self.water <= 0.0
            && self.water_reflection <= 0.0
            && self.height_fog <= 0.0
            && self.scatter <= 0.0
            && self.wet_strength <= 0.0
            && self.night_darken <= 0.0
            && self.point_light_scale <= 0.0
            && self.tonemap <= 0.0
            && self.vibrance <= 0.0
    }

    /// 过滤 NaN / Inf 并将所有浮点强度夹紧到合法区间。
    pub fn sanitized(self) -> Self {
        let clamp = |v: f32, hi: f32| if v.is_finite() { v.clamp(0.0, hi) } else { 0.0 };
        Self {
            water: clamp(self.water, 1.0),
            water_reflection: clamp(self.water_reflection, 1.0),
            height_fog: clamp(self.height_fog, 1.0),
            scatter: clamp(self.scatter, 1.0),
            wet_strength: clamp(self.wet_strength, 1.0),
            night_darken: clamp(self.night_darken, 1.0),
            point_light_scale: clamp(self.point_light_scale, 1.5),
            tonemap: clamp(self.tonemap, 1.0),
            vibrance: clamp(self.vibrance, 1.0),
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
            "1" | "balanced" => Self::BALANCED,
            "2" | "cinematic" => Self::CINEMATIC,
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
        cfg.sanitized()
    }
}

impl Default for VisualEnhancement {
    fn default() -> Self {
        Self::from_env()
    }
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
            _ => None,
        });
        assert_eq!(custom.water, 0.0);
        assert_eq!(custom.water_reflection, 0.75);
        assert_eq!(custom.night_darken, 1.0);
        assert_eq!(custom.height_fog, VisualEnhancement::BALANCED.height_fog);
        assert_eq!(custom.point_light_scale, 1.35);
        assert_eq!(custom.vibrance, 0.8);
        assert!(!custom.is_vanilla());
        assert_eq!(VisualEnhancement::BALANCED.water_reflection, 0.0);
        assert_eq!(VisualEnhancement::CINEMATIC.water_reflection, 1.0);

        let nan = VisualEnhancement {
            height_fog: f32::NAN,
            night_darken: -0.5,
            point_light_scale: 3.0,
            tonemap: 2.0,
            ..VisualEnhancement::VANILLA
        }
        .sanitized();
        assert_eq!(nan.height_fog, 0.0);
        assert_eq!(nan.night_darken, 0.0);
        assert_eq!(nan.point_light_scale, 1.5);
        assert_eq!(nan.tonemap, 1.0);
    }
}
