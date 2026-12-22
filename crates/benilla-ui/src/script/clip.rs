//! The ScrollFrame clip, shared by `extract` and the pointer hit-test so drawing and hitting agree.

use crate::layout::Rect;
use crate::widget::{FrameKind, HandleMap, KindState};

use super::model::Model;
use super::FrameHandle;

/// Scroll child → its ScrollFrame's resolved rect, for every live ScrollFrame with a rect and a
/// live child. Rebuilt per call and never cached, so no scroll change needs invalidating.
pub(super) fn scroll_clip_sources(model: &Model) -> HandleMap<FrameHandle, Rect> {
    let mut sources = HandleMap::default();
    // The ScrollFrames register in the arena's scroll list at creation: no walk of every frame.
    for &h in model.arena.scroll_kinds() {
        let Some(frame) = model.arena.frame(h) else {
            continue;
        };
        if frame.kind != FrameKind::ScrollFrame {
            continue;
        }
        let KindState::Scroll(state) = &frame.kind_state else {
            continue;
        };
        let Some(child) = state.child else { continue };
        if model.arena.frame(child).is_none() {
            continue; // stale child handle
        }
        if let Some(&rect) = model.resolved.get(&h) {
            sources.insert(child, rect);
        }
    }
    sources
}

/// The clip `h` draws and hits within: the intersection of every ScrollFrame rect whose scroll
/// child is `h` or an ancestor of it, so nested ScrollFrames intersect; `None` is unclipped.
pub(super) fn effective_clip(
    model: &Model,
    sources: &HandleMap<FrameHandle, Rect>,
    mut h: FrameHandle,
) -> Option<Rect> {
    if sources.is_empty() {
        return None;
    }
    let mut clip: Option<Rect> = None;
    loop {
        if let Some(&r) = sources.get(&h) {
            clip = Some(match clip {
                Some(c) => intersect_rect(c, r),
                None => r,
            });
        }
        match model.arena.frame(h).and_then(|f| f.parent) {
            Some(p) => h = p,
            None => break,
        }
    }
    clip
}

/// Generation-stamped dense per-frame scroll-clip resolver reused across extracts so every visible
/// frame computes its effective ScrollFrame clip at most once (zero `HandleMap` hashing, shared by
/// all regions owned by the frame and all descendant frames).
#[derive(Default)]
pub(crate) struct ScrollClipCache {
    stamp: u64,
    has_sources: bool,
    /// Indexed by `FrameHandle::index`: `(stamp, handle_gen, scroll_frame_rect)`.
    source_slots: Vec<(u64, u32, Rect)>,
    /// Indexed by `FrameHandle::index`: `(stamp, handle_gen, effective_clip)`.
    clip_slots: Vec<(u64, u32, Option<Rect>)>,
}

impl ScrollClipCache {
    /// Snapshot the current ScrollFrame child → clip rect table into dense slot storage.
    pub(crate) fn prepare(&mut self, model: &Model) {
        self.stamp = self.stamp.wrapping_add(1);
        if self.stamp == 0 {
            self.source_slots.clear();
            self.clip_slots.clear();
            self.stamp = 1;
        }
        self.has_sources = false;
        let cap = model.arena.frame_slot_cap();
        if self.source_slots.len() < cap {
            self.source_slots.resize(
                cap,
                (0, 0, Rect::new(0.0, 0.0, 0.0, 0.0)),
            );
        }
        if self.clip_slots.len() < cap {
            self.clip_slots.resize(cap, (0, 0, None));
        }
        let stamp = self.stamp;
        for &h in model.arena.scroll_kinds() {
            let Some(frame) = model.arena.frame(h) else {
                continue;
            };
            if frame.kind != FrameKind::ScrollFrame {
                continue;
            }
            let KindState::Scroll(state) = &frame.kind_state else {
                continue;
            };
            let Some(child) = state.child else { continue };
            if model.arena.frame(child).is_none() {
                continue;
            }
            if let Some(&rect) = model.resolved.get(&h) {
                let idx = child.index() as usize;
                if idx < self.source_slots.len() {
                    self.source_slots[idx] = (stamp, child.generation(), rect);
                    self.has_sources = true;
                }
            }
        }
    }

    /// Effective ScrollFrame clip for `h`, memoized in O(1) by slot index.
    #[inline]
    pub(crate) fn clip_of(&mut self, model: &Model, h: FrameHandle) -> Option<Rect> {
        if !self.has_sources {
            return None;
        }
        let idx = h.index() as usize;
        if let Some(&(s, g, cached)) = self.clip_slots.get(idx) {
            if s == self.stamp && g == h.generation() {
                return cached;
            }
        }
        self.compute_clip(model, h)
    }

    fn compute_clip(&mut self, model: &Model, h: FrameHandle) -> Option<Rect> {
        let parent_clip = model
            .arena
            .frame(h)
            .and_then(|f| f.parent)
            .and_then(|p| self.clip_of(model, p));
        let idx = h.index() as usize;
        let own_clip = self
            .source_slots
            .get(idx)
            .and_then(|&(s, g, r)| (s == self.stamp && g == h.generation()).then_some(r));
        let clip = match (parent_clip, own_clip) {
            (Some(a), Some(b)) => Some(intersect_rect(a, b)),
            (Some(a), None) | (None, Some(a)) => Some(a),
            (None, None) => None,
        };
        if let Some(slot) = self.clip_slots.get_mut(idx) {
            *slot = (self.stamp, h.generation(), clip);
        }
        clip
    }
}

/// Rect intersection, y-up. Disjoint rects give an inverted rect, which the pointer never hits
/// and the app's `clip_quad` draws nothing in.
pub(super) fn intersect_rect(a: Rect, b: Rect) -> Rect {
    Rect::new(
        a.bottom.max(b.bottom),
        a.left.max(b.left),
        a.top.min(b.top),
        a.right.min(b.right),
    )
}
