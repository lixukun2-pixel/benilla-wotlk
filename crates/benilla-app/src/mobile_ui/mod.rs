//! 3.3.5a 纯原生手游化 UI 改造层（P0 面板族，零第三方插件依赖）。
//!
//! 每个模块独立按顺序加载至 Lua VM，避免单一 chunk 触发 Lua 5.1 的 200 local 上限，
//! 且单模块故障不会波及其余面板。

/// 按依赖顺序加载的 P0 移动端原生 UI 脚本列表：`(模块名, Lua 源码)`。
pub(crate) const MOBILE_P0_UI_MODULES: &[(&str, &str)] = &[
    ("01_common", include_str!("01_common.lua")),
    ("02_bags_bank", include_str!("02_bags_bank.lua")),
    ("03_character", include_str!("03_character.lua")),
    ("04_merchant", include_str!("04_merchant.lua")),
    ("05_loot_roll", include_str!("05_loot_roll.lua")),
    ("06_quest_gossip", include_str!("06_quest_gossip.lua")),
];

#[cfg(test)]
mod tests {
    use super::MOBILE_P0_UI_MODULES;

    #[test]
    fn all_p0_lua_modules_compile_cleanly_in_lua51() {
        let lua = mlua::Lua::new();
        for &(name, src) in MOBILE_P0_UI_MODULES {
            lua.load(src)
                .set_name(name)
                .into_function()
                .unwrap_or_else(|e| panic!("Lua 5.1 compile failed for {name}: {e}"));
        }
    }
}
