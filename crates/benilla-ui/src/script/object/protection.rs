//! Region protection: explicit XML protection and the parent/anchor dependencies it protects.

use mlua::{Lua, Table};

use crate::script::binding_abi::flag;
use crate::script::region_map::{set_shared, Side};
use crate::script::ModelCell;

/// Cached over structural protection mutations (`Model::protection_epoch`), indexed densely by
/// widget id with a generation stamp so combat `SetText`/`SetValue`/`SetWidth`/`SetPoint` on
/// unprotected widgets never rebuild the graph and lookups avoid SipHash entirely.
#[derive(Default)]
pub(crate) struct Cache {
    epoch: Option<u64>,
    stamp: u32,
    protected: Vec<u32>,
    pending: Vec<u32>,
}

impl Cache {
    /// Whether `id` is protected in the currently valid cache (`false` when already stale, since
    /// a stale cache will rebuild on the next [`Self::contains`] anyway).
    #[inline]
    pub(crate) fn is_cached_protected(&self, current_epoch: u64, id: u32) -> bool {
        self.epoch == Some(current_epoch)
            && self.protected.get(id as usize).copied() == Some(self.stamp)
    }

    pub(crate) fn contains(&mut self, model: &ModelCell, id: u32) -> bool {
        if self.epoch != Some(model.protection_epoch) {
            self.stamp = self.stamp.wrapping_add(1);
            if self.stamp == 0 {
                self.protected.fill(0);
                self.stamp = 1;
            }
            let min_len = (model.next_id as usize).saturating_add(1);
            if self.protected.len() < min_len {
                self.protected.resize(min_len, 0);
            }
            let stamp = self.stamp;
            self.pending.clear();
            for h in &model.protected_frames {
                if model.arena.frame(*h).is_some() {
                    if let Some(&fid) = model.frame_to_id.get(h) {
                        self.pending.push(fid);
                    }
                }
            }
            // `0x489bb0`: a region is protected by a protected child frame (`0x491350`; a region
            // has none, `0x4899f0`) or a protected dependent (`0x489b50`), one anchored to it. So
            // protection climbs to the parent and to every anchor target, never region to owner.
            while let Some(cur) = self.pending.pop() {
                let idx = cur as usize;
                if idx >= self.protected.len() {
                    self.protected.resize(idx + 1, 0);
                }
                if self.protected[idx] == stamp {
                    continue;
                }
                self.protected[idx] = stamp;
                if let Some(h) = model.id_to_frame.get(&cur) {
                    if let Some(parent) = model.arena.frame(*h).and_then(|f| f.parent) {
                        if let Some(&pid) = model.frame_to_id.get(&parent) {
                            self.pending.push(pid);
                        }
                    }
                    if let Some(input) = model.layout_inputs.get(h) {
                        for a in &input.anchors {
                            self.pending.push(a.relative_to);
                        }
                    }
                } else if let Some(rh) = model.id_to_region.get(&cur) {
                    if let Some(data) = model.region_data.get(rh) {
                        for a in &data.anchors {
                            self.pending.push(a.relative_to);
                        }
                    }
                }
            }
            self.epoch = Some(model.protection_epoch);
        }
        self.protected.get(id as usize).copied() == Some(self.stamp)
    }
}

pub(in crate::script) fn install(lua: &Lua, methods: &Table, side: Side) -> mlua::Result<()> {
    // IsProtected (`0x49cad0`): effective and explicit protection (`0x10000`), each 1 or nil.
    set_shared(lua, methods, side, "IsProtected", |lua, this: Table| {
        let id = super::decode_id(&this)?;
        let model = lua
            .app_data_ref::<crate::script::ModelCell>()
            .expect("model");
        let explicit = model
            .id_to_frame
            .get(&id)
            .is_some_and(|h| model.protected_frames.contains(h));
        let effective = model.protection_cache.borrow_mut().contains(&model, id);
        Ok((flag(effective), flag(explicit)))
    })?;
    // CanChangeProtectedState (`0x49cb60`): 1 unless protected while protected actions are barred,
    // the flag `InCombatLockdown` reads too.
    set_shared(
        lua,
        methods,
        side,
        "CanChangeProtectedState",
        |lua, this: Table| {
            let id = super::decode_id(&this)?;
            let model = lua
                .app_data_ref::<crate::script::ModelCell>()
                .expect("model");
            let allowed = model.protected_actions_allowed;
            let protected = model.protection_cache.borrow_mut().contains(&model, id);
            Ok(flag(allowed || !protected))
        },
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use crate::script::UiScript;

    fn script() -> UiScript {
        let s = UiScript::new().unwrap();
        let doc = crate::framexml::parse(
            r#"<Ui><Frame name="ProtectedTemplate" virtual="true" protected="true"/></Ui>"#,
        )
        .unwrap();
        let report = crate::loader::load(&s, &doc, &|_| None);
        assert!(report.errors.is_empty(), "{:?}", report.errors);
        s
    }

    #[test]
    fn protection_distinguishes_explicit_frames_from_their_dependencies() {
        let s = script();
        s.run(
            r#"
            Parent = CreateFrame("Frame")
            Target = CreateFrame("Frame")
            Header = CreateFrame("Frame", nil, Parent, "ProtectedTemplate")
            Header:SetPoint("CENTER", Target)
            Child = CreateFrame("Frame", nil, Header)
            local a,b = Header:IsProtected(); assert(a == 1 and b == 1)
            local a,b = Parent:IsProtected(); assert(a == 1 and b == nil)
            local a,b = Target:IsProtected(); assert(a == 1 and b == nil)
            local a,b = Child:IsProtected(); assert(a == nil and b == nil)
            -- RestrictedFrames.lua queries a surrogate carrying the same engine identity.
            local surrogate = setmetatable({[0]=Header[0]}, getmetatable(Header))
            local a,b = surrogate:IsProtected(); assert(a == 1 and b == 1)
            Header:ClearAllPoints()
            assert(Target:IsProtected() == nil)
            Header:SetParent(nil)
            assert(Parent:IsProtected() == nil)
            assert(Header:IsProtected() == 1)
            "#,
        )
        .unwrap();
        let epoch = s.visual_epoch();
        s.run("for i=1,20 do Header:IsProtected(); Target:IsProtected() end")
            .unwrap();
        assert_eq!(s.visual_epoch(), epoch);
    }

    /// A texture a protected frame anchors to is protected; its owner is not, as a region is no
    /// child frame of it.
    #[test]
    fn a_region_anchor_transmits_protection_and_clearing_it_releases_the_target() {
        let s = script();
        s.run(
            r#"
            local owner = CreateFrame("Frame")
            local target = owner:CreateTexture()
            local header = CreateFrame("Frame", nil, nil, "ProtectedTemplate")
            header:SetPoint("CENTER", target)
            local a,b = target:IsProtected(); assert(a == 1 and b == nil)
            assert(owner:IsProtected() == nil)
            assert(target.IsProtected == owner.IsProtected)
            header:ClearAllPoints()
            assert(target:IsProtected() == nil and owner:IsProtected() == nil)
            "#,
        )
        .unwrap();
    }

    #[test]
    fn combat_gates_protected_state_changes_but_not_ordinary_frames() {
        let mut s = script();
        s.run(
            r#"
            Header = CreateFrame("Frame", nil, nil, "ProtectedTemplate")
            Plain = CreateFrame("Frame")
            assert(Header:CanChangeProtectedState() == 1)
            "#,
        )
        .unwrap();
        s.set_regen_enabled(false);
        s.run(
            r#"
            assert(Header:CanChangeProtectedState() == nil)
            assert(Plain:CanChangeProtectedState() == 1)
            "#,
        )
        .unwrap();
        s.set_regen_enabled(true);
        assert_eq!(
            s.eval::<i64>("return Header:CanChangeProtectedState()")
                .unwrap(),
            1
        );
    }
}
