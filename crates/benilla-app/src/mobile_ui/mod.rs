//! 3.3.5a 纯原生手游化 UI 改造层（P0 + P1 面板族，零第三方插件依赖）。
//!
//! 每个模块独立按顺序加载至 Lua VM，避免单一 chunk 触发 Lua 5.1 的 200 local 上限，
//! 且单模块故障不会波及其余面板。

/// 按依赖顺序加载的移动端原生 UI 脚本列表：`(模块名, Lua 源码)`。
pub(crate) const MOBILE_UI_MODULES: &[(&str, &str)] = &[
    // P0 核心战斗与循环面板
    ("01_common", include_str!("01_common.lua")),
    ("02_bags_bank", include_str!("02_bags_bank.lua")),
    ("03_character", include_str!("03_character.lua")),
    ("04_merchant", include_str!("04_merchant.lua")),
    ("05_loot_roll", include_str!("05_loot_roll.lua")),
    ("06_quest_gossip", include_str!("06_quest_gossip.lua")),
    // P1 养成、交易与商业技能面板（07/08/09商业技能/10b邮箱遇 DragonUI 自动退让）
    ("07_talents_glyphs", include_str!("07_talents_glyphs.lua")),
    ("08_spellbook_collections", include_str!("08_spellbook_collections.lua")),
    ("09_professions_trainer", include_str!("09_professions_trainer.lua")),
    ("10_auction_mail", include_str!("10_auction_mail.lua")),
    // 11 聊天系统整体重构（底中纯文字滚动 + 按 ▲ 展开独立 AnillaChatFrame，策略 C 双环境常驻）
    ("11_chat", include_str!("11_chat.lua")),
    // P2 组队、战场、社交、交易与宝石镶嵌面板（策略 C 双环境常驻）
    ("12_lfg_pvp", include_str!("12_lfg_pvp.lua")),
    ("13_social_guild_raid", include_str!("13_social_guild_raid.lua")),
    ("14_trade_socketing", include_str!("14_trade_socketing.lua")),
    // P3 飞行与大地图（策略 A 遇巨龙 UI 自动退让）+ 成就、宏编辑器与系统设置热区放大
    ("15_taxi_worldmap", include_str!("15_taxi_worldmap.lua")),
    ("16_achievement_macro_options", include_str!("16_achievement_macro_options.lua")),
    // 第三方插件纯手游化通用底座（零修饰键：核心与布局编辑 / 小地图收纳抽屉 / 设置中心与通用配置增强）
    ("17_addons_core", include_str!("17_addons_core.lua")),
    ("18_addons_drawer", include_str!("18_addons_drawer.lua")),
    ("19_addons_settings", include_str!("19_addons_settings.lua")),
    // 第三方插件专项手游化：CleanBot 机器人战术指挥条（聊天框右上 / 常驻5核含召唤 / 单人半透明状态球）
    ("20_addon_cleanbot", include_str!("20_addon_cleanbot.lua")),
];

/// 内嵌新版羊皮纸背景贴图在 `WorldAssets::generated_sprite` 中的永久缓存键。
pub(crate) const PARCHMENT_BG_KEY: &str = "anilla/parchment-bg";

/// 内嵌新版羊皮纸背景贴图的逻辑尺寸（供 `SetTexture` 尺寸探针返回，避免零尺寸区域误判）。
pub(crate) const PARCHMENT_BG_SIZE: (u32, u32) = (1024, 768);

/// 1024×768 原创浅暖手工羊皮纸贴图（编译期内嵌，零外置文件部署成本）。
const PARCHMENT_BG_BYTES: &[u8] = include_bytes!("parchment_bg.jpg");

/// 判断 Lua `SetTexture` 路径是否指向内嵌新版羊皮纸贴图（大小写与斜杠不敏感，零堆分配）。
pub(crate) fn is_parchment_bg_path(path: &str) -> bool {
    const TARGET: &[u8] = b"interface\\anilla\\parchmentbg";
    let bytes = path.as_bytes();
    if bytes.len() != TARGET.len() {
        return false;
    }
    bytes.iter().zip(TARGET.iter()).all(|(&a, &b)| {
        let na = if a == b'/' { b'\\' } else { a.to_ascii_lowercase() };
        na == b
    })
}

/// 解码编译期内嵌的新版浅暖羊皮纸贴图（`WorldAssets::generated_sprite` 仅首次调用一次并永久缓存）。
pub(crate) fn parchment_bg_pixels() -> (u32, u32, Vec<u8>) {
    match image::load_from_memory_with_format(PARCHMENT_BG_BYTES, image::ImageFormat::Jpeg) {
        Ok(img) => {
            let rgba = img.to_rgba8();
            let (w, h) = rgba.dimensions();
            (w, h, rgba.into_raw())
        }
        Err(_) => (1, 1, vec![244, 231, 199, 255]),
    }
}

#[cfg(test)]
mod tests {
    use super::{
        MOBILE_UI_MODULES, PARCHMENT_BG_SIZE, is_parchment_bg_path, parchment_bg_pixels,
    };

    #[test]
    fn all_mobile_lua_modules_compile_cleanly_in_lua51() {
        let lua = mlua::Lua::new();
        for &(name, src) in MOBILE_UI_MODULES {
            lua.load(src)
                .set_name(name)
                .into_function()
                .unwrap_or_else(|e| panic!("Lua 5.1 compile failed for {name}: {e}"));
        }
    }

    #[test]
    fn embedded_parchment_bg_decodes_to_expected_rgba_dimensions() {
        let (w, h, rgba) = parchment_bg_pixels();
        assert_eq!((w, h), PARCHMENT_BG_SIZE);
        assert_eq!(rgba.len(), (w as usize) * (h as usize) * 4);
    }

    #[test]
    fn parchment_bg_path_matches_case_and_slash_insensitively() {
        assert!(is_parchment_bg_path("Interface\\Anilla\\ParchmentBg"));
        assert!(is_parchment_bg_path("interface/anilla/parchmentbg"));
        assert!(!is_parchment_bg_path("Interface\\Stationery\\StationeryTest1"));
    }
}
