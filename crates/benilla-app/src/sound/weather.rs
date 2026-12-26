//! Weather sound: the `SMSG_WEATHER` id's `Weather.dbc` ambience kit (12340 stores it at
//! `0x4c8610`; 0 is none) is an input to the one zone-ambience channel, not a loop of its own. The
//! selector returns the weather kit while the zonetext indoor bit is clear (written 1 by the indoor
//! area feeder) and the area's `AmbienceID` while set, each swap a 5.0 s crossfade: rain is
//! replaced indoors, not ducked. The packet's `grade` drives rendering only. The channel itself is
//! `super::zone`'s.
//!
//! 扩展支持：玩家通过移动端天气面板手动切换雨/雪/沙尘时同步播放对应原生 `Weather.dbc` 环境音，
//! 点击「按系统运行」时自动恢复服务器最新 `wire_kit`；雷暴闪电触发延迟雷鸣时直接从本地 MPQ
//! `SoundEntries.dbc` 播放原版雷声（室内自动衰减为隔墙闷雷）。

use bevy::prelude::*;

use benilla_assets::WorldAssets;
use benilla_world::lighting::StormVisualState;
use benilla_world::schedule::WorldStage;
use benilla_world::weather::{WeatherKind, WeatherMessage, WeatherState};

use super::kit::{play_kit_ext, KitRef, PlayExtras, SoundCategory, SoundKits, Volume};
use super::{AudioListener, SoundConfig, SoundOutput};

/// The weather loop's SoundEntries kit fed to `zone_audio`, 0 for none.
#[derive(Resource, Default)]
pub(super) struct WeatherAmbience(pub(super) u32);

/// 缓存服务器原版下发的天气环境音 kit，供玩家从手动天气切回「按系统运行」时立即还原。
#[derive(Resource, Default)]
struct WireWeatherKit(u32);

/// Track the wire's weather sound kit, sync manual weather override ambience, and play delayed
/// thunder sound kits queued by the thunderstorm lightning state machine.
#[allow(clippy::too_many_arguments)]
fn track_weather_kit(
    mut kit: ResMut<WeatherAmbience>,
    mut wire_kit: ResMut<WireWeatherKit>,
    mut msgs: MessageReader<WeatherMessage>,
    weather_state: Option<Res<WeatherState>>,
    weather_table: Option<Res<crate::net::WeatherTable>>,
    storm: Option<ResMut<StormVisualState>>,
    kits: Option<ResMut<SoundKits>>,
    assets: Option<Res<WorldAssets>>,
    mut out: Option<NonSendMut<SoundOutput>>,
    config: Option<Res<SoundConfig>>,
    listener: Option<Res<AudioListener>>,
    interior: Option<Res<super::interior::CurrentInterior>>,
    mut thunder_cache: Local<Option<Vec<u32>>>,
    mut thunder_cursor: Local<usize>,
) {
    for m in msgs.read() {
        if wire_kit.0 != m.sound_id {
            info!("weather sound kit {} (grade {:.2})", m.sound_id, m.grade);
            wire_kit.0 = m.sound_id;
        }
    }

    let desired = if let Some(ws) = weather_state.as_deref() {
        if ws.forced_override {
            let eff_type = match ws.current_kind() {
                WeatherKind::Fine => 0,
                WeatherKind::Rain => 1,
                WeatherKind::Snow => 2,
                WeatherKind::Sand => 3,
            };
            let heavy = ws.thunderstorm_mode || ws.effect_density > 0.65;
            weather_table
                .as_deref()
                .map_or(0, |t| t.0.ambience_for_effect(eff_type, heavy))
        } else {
            wire_kit.0
        }
    } else {
        wire_kit.0
    };
    if kit.0 != desired {
        kit.0 = desired;
    }

    // 消费雷暴闪电到期雷声提示，直接播放玩家本地 MPQ 的原版雷鸣音效。
    let Some(mut storm) = storm else {
        return;
    };
    if storm.thunder_cues.is_empty() {
        return;
    }
    let cues = storm.drain_thunder_cues();
    let (Some(mut kits), Some(assets), Some(out), Some(config), Some(listener)) =
        (kits, assets, out.as_deref_mut(), config, listener)
    else {
        return;
    };
    let ids = thunder_cache.get_or_insert_with(|| kits.catalog().thunder_kit_ids());
    if ids.is_empty() {
        return;
    }
    let indoor_scale = if interior.as_deref().is_some_and(|i| i.0.is_some()) {
        0.45
    } else {
        1.0
    };
    for vol in cues {
        let pick = ids[*thunder_cursor % ids.len()];
        *thunder_cursor = thunder_cursor.wrapping_add(1);
        let gain = (vol * indoor_scale).clamp(0.15, 1.0);
        let _ = play_kit_ext(
            &mut kits,
            &assets,
            out,
            &config,
            listener.pos,
            KitRef::Id(pick),
            None,
            SoundCategory::Ambience,
            PlayExtras {
                volume_mult: Volume(gain),
                ..Default::default()
            },
        );
    }
}

/// Registration hook for [`super::SoundPlugin`].
pub(super) fn plugin(app: &mut App) {
    app.init_resource::<WeatherAmbience>()
        .init_resource::<WireWeatherKit>()
        // The weather's update runs in the world's (`0x78d170` at `0x7833f5`, inside `0x7831a0`), behind
        // the zone sounds' idle that reads it.
        .add_systems(
            PostUpdate,
            track_weather_kit
                .after(super::zone::zone_audio)
                .in_set(WorldStage::Present),
        );
}
