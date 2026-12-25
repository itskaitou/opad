use crate::workspace_preview::{PreviewTileInput, WorkspacePreviewInput};
use std::collections::{HashMap, HashSet};
use std::sync::Mutex;

pub const MAX_WORKSPACES: usize = 10;
pub const MAX_TILES_PER_WORKSPACE: usize = 8;
pub const TILE_GAP_PT: f64 = 4.0;
pub const STOCK_OMARCHY_GAP_PT: f64 = 10.0;

pub const FLOATING_TITLEBAR_HEIGHT: f64 = 30.0;
pub const FLOATING_CASCADE_STEP: f64 = 36.0;
pub const FLOATING_CASCADE_SLOTS: usize = 4;
pub const FLOATING_IN_PLACE_INSET: f64 = 10.0;
pub const FLOATING_LONE_SHARE: f64 = 0.8;
pub const FLOATING_MIN_WIDTH: f64 = 160.0;
pub const FLOATING_MIN_HEIGHT: f64 = 100.0;
pub const SCROLLING_COLUMN_WIDTH_RATIO: f64 = 0.49;

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmLayoutMode {
    Dwindle,
    Floating,
    Scrolling,
}

impl WmLayoutMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            WmLayoutMode::Dwindle => "tiling",
            WmLayoutMode::Floating => "floating",
            WmLayoutMode::Scrolling => "scrolling",
        }
    }

    pub fn cycled(self, backwards: bool) -> Self {
        match (self, backwards) {
            (WmLayoutMode::Dwindle, false) => WmLayoutMode::Floating,
            (WmLayoutMode::Floating, false) => WmLayoutMode::Scrolling,
            (WmLayoutMode::Scrolling, false) => WmLayoutMode::Dwindle,
            (WmLayoutMode::Dwindle, true) => WmLayoutMode::Scrolling,
            (WmLayoutMode::Scrolling, true) => WmLayoutMode::Floating,
            (WmLayoutMode::Floating, true) => WmLayoutMode::Dwindle,
        }
    }
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmDirection {
    Left,
    Down,
    Up,
    Right,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmDropZone {
    Swap,
    SplitLeft,
    SplitRight,
    SplitTop,
    SplitBottom,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmCorner {
    TopLeft,
    TopRight,
    BottomLeft,
    BottomRight,
}

#[derive(uniffi::Record, Debug, Clone, Copy, PartialEq)]
pub struct WmRect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl WmRect {
    pub fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Self { x, y, w, h }
    }
    pub fn max_x(&self) -> f64 {
        self.x + self.w
    }
    pub fn max_y(&self) -> f64 {
        self.y + self.h
    }
    pub fn mid_x(&self) -> f64 {
        self.x + self.w / 2.0
    }
    pub fn mid_y(&self) -> f64 {
        self.y + self.h / 2.0
    }
    pub fn contains_point(&self, px: f64, py: f64) -> bool {
        px >= self.x && px <= self.max_x() && py >= self.y && py <= self.max_y()
    }
    pub fn contains_rect(&self, inner: WmRect) -> bool {
        inner.x >= self.x - 0.5
            && inner.y >= self.y - 0.5
            && inner.max_x() <= self.max_x() + 0.5
            && inner.max_y() <= self.max_y() + 0.5
    }
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WmDropPreview {
    pub target_tile_id: String,
    pub zone: WmDropZone,
    pub preview_rect: WmRect,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WmDividerInfo {
    pub split_id: String,
    pub is_columns: bool,
    pub bounds: WmRect,
    pub ratio: f64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WmTileState {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub address: Option<String>,
    pub minimized: bool,
    pub popped_out: bool,
    pub pinned: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WmTilePlacement {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub address: Option<String>,
    pub workspace_index: u32,
    pub rect: WmRect,
    pub focused: bool,
    pub floating_chrome: bool,
    pub pinned: bool,
    pub minimized: bool,
    pub hidden: bool,
    pub z_index: u32,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WmWorkspaceSnapshot {
    pub index: u32,
    pub layout_mode: WmLayoutMode,
    pub focused_tile_id: Option<String>,
    pub monocle: bool,
    pub fullscreen: bool,
    pub tile_count: u32,
    pub tiles: Vec<WmTileState>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WmDesktopSnapshot {
    pub active_workspace: u32,
    pub workspaces: Vec<WmWorkspaceSnapshot>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SplitAxis {
    Columns,
    Rows,
}

impl SplitAxis {
    fn toggled(self) -> Self {
        match self {
            SplitAxis::Columns => SplitAxis::Rows,
            SplitAxis::Rows => SplitAxis::Columns,
        }
    }
}

#[derive(Debug, Clone)]
struct TileRecord {
    id: String,
    kind: String,
    title: String,
    address: Option<String>,
}

#[derive(Debug, Clone)]
enum BspNode {
    Leaf(TileRecord),
    Split {
        id: String,
        axis: SplitAxis,
        ratio: f64,
        first: Box<BspNode>,
        second: Box<BspNode>,
    },
}

pub fn corner_from_box(rect: WmRect, px: f64, py: f64) -> WmCorner {
    let left = px < rect.mid_x();
    let top = py < rect.mid_y();
    match (left, top) {
        (true, true) => WmCorner::TopLeft,
        (false, true) => WmCorner::TopRight,
        (true, false) => WmCorner::BottomLeft,
        (false, false) => WmCorner::BottomRight,
    }
}

fn classify_drop_zone(rect: WmRect, cx: f64, cy: f64) -> WmDropZone {
    let w = rect.w.max(1.0);
    let h = rect.h.max(1.0);
    let u = ((cx - rect.x) / w).clamp(0.0, 1.0);
    let v = ((cy - rect.y) / h).clamp(0.0, 1.0);
    if (0.25..=0.75).contains(&u) && (0.25..=0.75).contains(&v) {
        return WmDropZone::Swap;
    }
    let dl = u;
    let dr = 1.0 - u;
    let dt = v;
    let db = 1.0 - v;
    let min_d = dl.min(dr).min(dt).min(db);
    if (min_d - dl).abs() < 1e-9 {
        WmDropZone::SplitLeft
    } else if (min_d - dr).abs() < 1e-9 {
        WmDropZone::SplitRight
    } else if (min_d - dt).abs() < 1e-9 {
        WmDropZone::SplitTop
    } else {
        WmDropZone::SplitBottom
    }
}

fn drop_preview_rect(target: WmRect, zone: WmDropZone, gap: f64) -> WmRect {
    match zone {
        WmDropZone::Swap => target,
        WmDropZone::SplitLeft => {
            let eff_gap = gap.min((target.w - 2.0).max(0.0));
            let w1 = ((target.w - eff_gap).max(2.0) * 0.5).floor().max(1.0);
            WmRect::new(target.x, target.y, w1, target.h)
        }
        WmDropZone::SplitRight => {
            let eff_gap = gap.min((target.w - 2.0).max(0.0));
            let usable = (target.w - eff_gap).max(2.0);
            let w1 = (usable * 0.5).floor().max(1.0);
            let w2 = (usable - w1).max(1.0);
            WmRect::new(target.x + w1 + eff_gap, target.y, w2, target.h)
        }
        WmDropZone::SplitTop => {
            let eff_gap = gap.min((target.h - 2.0).max(0.0));
            let h1 = ((target.h - eff_gap).max(2.0) * 0.5).floor().max(1.0);
            WmRect::new(target.x, target.y, target.w, h1)
        }
        WmDropZone::SplitBottom => {
            let eff_gap = gap.min((target.h - 2.0).max(0.0));
            let usable = (target.h - eff_gap).max(2.0);
            let h1 = (usable * 0.5).floor().max(1.0);
            let h2 = (usable - h1).max(1.0);
            WmRect::new(target.x, target.y + h1 + eff_gap, target.w, h2)
        }
    }
}

impl BspNode {
    fn tiles(&self, out: &mut Vec<TileRecord>) {
        match self {
            BspNode::Leaf(t) => out.push(t.clone()),
            BspNode::Split { first, second, .. } => {
                first.tiles(out);
                second.tiles(out);
            }
        }
    }

    fn count(&self) -> usize {
        match self {
            BspNode::Leaf(_) => 1,
            BspNode::Split { first, second, .. } => first.count() + second.count(),
        }
    }

    fn contains(&self, id: &str) -> bool {
        match self {
            BspNode::Leaf(t) => t.id == id,
            BspNode::Split { first, second, .. } => first.contains(id) || second.contains(id),
        }
    }

    fn from_tiles<F>(tiles: Vec<TileRecord>, alloc_split_id: &mut F) -> Option<BspNode>
    where
        F: FnMut() -> String,
    {
        let mut iter = tiles.into_iter();
        let first = iter.next()?;
        let mut root = BspNode::Leaf(first);
        for tile in iter {
            root = BspNode::Split {
                id: alloc_split_id(),
                axis: SplitAxis::Columns,
                ratio: 0.5,
                first: Box::new(root),
                second: Box::new(BspNode::Leaf(tile)),
            };
        }
        Some(root)
    }

    fn filtered(&self, skip: &HashSet<String>) -> Option<BspNode> {
        match self {
            BspNode::Leaf(t) => {
                if skip.contains(&t.id) {
                    None
                } else {
                    Some(BspNode::Leaf(t.clone()))
                }
            }
            BspNode::Split {
                id,
                axis,
                ratio,
                first,
                second,
            } => match (first.filtered(skip), second.filtered(skip)) {
                (Some(a), Some(b)) => Some(BspNode::Split {
                    id: id.clone(),
                    axis: *axis,
                    ratio: *ratio,
                    first: Box::new(a),
                    second: Box::new(b),
                }),
                (Some(a), None) => Some(a),
                (None, Some(b)) => Some(b),
                (None, None) => None,
            },
        }
    }

    fn layout(&self, rect: WmRect, gap: f64, out: &mut Vec<(TileRecord, WmRect)>) {
        match self {
            BspNode::Leaf(t) => out.push((t.clone(), rect)),
            BspNode::Split {
                axis,
                ratio,
                first,
                second,
                ..
            } => {
                let r = ratio.clamp(0.15, 0.85);
                match axis {
                    SplitAxis::Columns => {
                        let eff_gap = gap.max(0.0).min((rect.w - 2.0).max(0.0));
                        let usable = (rect.w - eff_gap).max(2.0);
                        let w1 = (usable * r).floor().clamp(1.0, (usable - 1.0).max(1.0));
                        let w2 = (usable - w1).max(1.0);
                        first.layout(WmRect::new(rect.x, rect.y, w1, rect.h), gap, out);
                        second.layout(
                            WmRect::new(rect.x + w1 + eff_gap, rect.y, w2, rect.h),
                            gap,
                            out,
                        );
                    }
                    SplitAxis::Rows => {
                        let eff_gap = gap.max(0.0).min((rect.h - 2.0).max(0.0));
                        let usable = (rect.h - eff_gap).max(2.0);
                        let h1 = (usable * r).floor().clamp(1.0, (usable - 1.0).max(1.0));
                        let h2 = (usable - h1).max(1.0);
                        first.layout(WmRect::new(rect.x, rect.y, rect.w, h1), gap, out);
                        second.layout(
                            WmRect::new(rect.x, rect.y + h1 + eff_gap, rect.w, h2),
                            gap,
                            out,
                        );
                    }
                }
            }
        }
    }

    fn collect_dividers(&self, rect: WmRect, gap: f64, out: &mut Vec<WmDividerInfo>) {
        if let BspNode::Split {
            id,
            axis,
            ratio,
            first,
            second,
        } = self
        {
            let r = ratio.clamp(0.15, 0.85);
            out.push(WmDividerInfo {
                split_id: id.clone(),
                is_columns: *axis == SplitAxis::Columns,
                bounds: rect,
                ratio: r,
            });
            match axis {
                SplitAxis::Columns => {
                    let eff_gap = gap.max(0.0).min((rect.w - 2.0).max(0.0));
                    let usable = (rect.w - eff_gap).max(2.0);
                    let w1 = (usable * r).floor().clamp(1.0, (usable - 1.0).max(1.0));
                    let w2 = (usable - w1).max(1.0);
                    first.collect_dividers(WmRect::new(rect.x, rect.y, w1, rect.h), gap, out);
                    second.collect_dividers(
                        WmRect::new(rect.x + w1 + eff_gap, rect.y, w2, rect.h),
                        gap,
                        out,
                    );
                }
                SplitAxis::Rows => {
                    let eff_gap = gap.max(0.0).min((rect.h - 2.0).max(0.0));
                    let usable = (rect.h - eff_gap).max(2.0);
                    let h1 = (usable * r).floor().clamp(1.0, (usable - 1.0).max(1.0));
                    let h2 = (usable - h1).max(1.0);
                    first.collect_dividers(WmRect::new(rect.x, rect.y, rect.w, h1), gap, out);
                    second.collect_dividers(
                        WmRect::new(rect.x, rect.y + h1 + eff_gap, rect.w, h2),
                        gap,
                        out,
                    );
                }
            }
        }
    }

    fn set_split_ratio(&mut self, split_id: &str, new_ratio: f64) -> bool {
        match self {
            BspNode::Leaf(_) => false,
            BspNode::Split {
                id,
                ratio,
                first,
                second,
                ..
            } => {
                if id == split_id {
                    *ratio = new_ratio.clamp(0.15, 0.85);
                    return true;
                }
                first.set_split_ratio(split_id, new_ratio)
                    || second.set_split_ratio(split_id, new_ratio)
            }
        }
    }

    /// Finds the deepest ancestor split matching `wanted_axis` and preferably having `target_id`
    /// on `prefer_in_first` side (Hyprland `smart_resizing = true` edge-specific ancestor lookup).
    /// Returns `(split_id, ratio, span_length, tile_is_in_first)`.
    fn resolve_smart_ancestor(
        &self,
        rect: WmRect,
        gap: f64,
        target_id: &str,
        wanted_axis: SplitAxis,
        prefer_in_first: bool,
    ) -> Option<(String, f64, f64, bool)> {
        let mut preferred: Option<(String, f64, f64, bool)> = None;
        let mut fallback: Option<(String, f64, f64, bool)> = None;
        self.walk_ancestors(
            rect,
            gap,
            target_id,
            wanted_axis,
            prefer_in_first,
            &mut preferred,
            &mut fallback,
        );
        preferred.or(fallback)
    }

    #[allow(clippy::too_many_arguments)]
    fn walk_ancestors(
        &self,
        rect: WmRect,
        gap: f64,
        target_id: &str,
        wanted_axis: SplitAxis,
        prefer_in_first: bool,
        preferred: &mut Option<(String, f64, f64, bool)>,
        fallback: &mut Option<(String, f64, f64, bool)>,
    ) {
        let BspNode::Split {
            id,
            axis,
            ratio,
            first,
            second,
        } = self
        else {
            return;
        };
        let in_first = first.contains(target_id);
        let in_second = second.contains(target_id);
        if !in_first && !in_second {
            return;
        }
        let r = ratio.clamp(0.15, 0.85);
        if *axis == wanted_axis {
            let span = match axis {
                SplitAxis::Columns => (rect.w - gap.max(0.0).min((rect.w - 2.0).max(0.0))).max(2.0),
                SplitAxis::Rows => (rect.h - gap.max(0.0).min((rect.h - 2.0).max(0.0))).max(2.0),
            };
            let entry = (id.clone(), r, span, in_first);
            if in_first == prefer_in_first {
                *preferred = Some(entry);
            } else {
                *fallback = Some(entry);
            }
        }
        match axis {
            SplitAxis::Columns => {
                let eff_gap = gap.max(0.0).min((rect.w - 2.0).max(0.0));
                let usable = (rect.w - eff_gap).max(2.0);
                let w1 = (usable * r).floor().clamp(1.0, (usable - 1.0).max(1.0));
                let w2 = (usable - w1).max(1.0);
                if in_first {
                    first.walk_ancestors(
                        WmRect::new(rect.x, rect.y, w1, rect.h),
                        gap,
                        target_id,
                        wanted_axis,
                        prefer_in_first,
                        preferred,
                        fallback,
                    );
                } else {
                    second.walk_ancestors(
                        WmRect::new(rect.x + w1 + eff_gap, rect.y, w2, rect.h),
                        gap,
                        target_id,
                        wanted_axis,
                        prefer_in_first,
                        preferred,
                        fallback,
                    );
                }
            }
            SplitAxis::Rows => {
                let eff_gap = gap.max(0.0).min((rect.h - 2.0).max(0.0));
                let usable = (rect.h - eff_gap).max(2.0);
                let h1 = (usable * r).floor().clamp(1.0, (usable - 1.0).max(1.0));
                let h2 = (usable - h1).max(1.0);
                if in_first {
                    first.walk_ancestors(
                        WmRect::new(rect.x, rect.y, rect.w, h1),
                        gap,
                        target_id,
                        wanted_axis,
                        prefer_in_first,
                        preferred,
                        fallback,
                    );
                } else {
                    second.walk_ancestors(
                        WmRect::new(rect.x, rect.y + h1 + eff_gap, rect.w, h2),
                        gap,
                        target_id,
                        wanted_axis,
                        prefer_in_first,
                        preferred,
                        fallback,
                    );
                }
            }
        }
    }

    fn insert_at(
        self,
        target_id: &str,
        new_tile: TileRecord,
        axis: SplitAxis,
        split_id: String,
    ) -> (BspNode, bool) {
        match self {
            BspNode::Leaf(existing) => {
                if existing.id == target_id {
                    (
                        BspNode::Split {
                            id: split_id,
                            axis,
                            ratio: 0.5,
                            first: Box::new(BspNode::Leaf(existing)),
                            second: Box::new(BspNode::Leaf(new_tile)),
                        },
                        true,
                    )
                } else {
                    (BspNode::Leaf(existing), false)
                }
            }
            BspNode::Split {
                id,
                axis: cur_axis,
                ratio,
                first,
                second,
            } => {
                let (new_first, inserted) =
                    first.insert_at(target_id, new_tile.clone(), axis, split_id.clone());
                if inserted {
                    return (
                        BspNode::Split {
                            id,
                            axis: cur_axis,
                            ratio,
                            first: Box::new(new_first),
                            second,
                        },
                        true,
                    );
                }
                let (new_second, inserted2) = second.insert_at(target_id, new_tile, axis, split_id);
                (
                    BspNode::Split {
                        id,
                        axis: cur_axis,
                        ratio,
                        first: Box::new(new_first),
                        second: Box::new(new_second),
                    },
                    inserted2,
                )
            }
        }
    }

    fn insert_relative(
        self,
        target_id: &str,
        new_tile: TileRecord,
        axis: SplitAxis,
        place_before: bool,
        split_id: String,
    ) -> (BspNode, bool) {
        match self {
            BspNode::Leaf(existing) => {
                if existing.id == target_id {
                    let (first, second) = if place_before {
                        (Box::new(BspNode::Leaf(new_tile)), Box::new(BspNode::Leaf(existing)))
                    } else {
                        (Box::new(BspNode::Leaf(existing)), Box::new(BspNode::Leaf(new_tile)))
                    };
                    (
                        BspNode::Split {
                            id: split_id,
                            axis,
                            ratio: 0.5,
                            first,
                            second,
                        },
                        true,
                    )
                } else {
                    (BspNode::Leaf(existing), false)
                }
            }
            BspNode::Split {
                id,
                axis: cur_axis,
                ratio,
                first,
                second,
            } => {
                let (new_first, inserted) = first.insert_relative(
                    target_id,
                    new_tile.clone(),
                    axis,
                    place_before,
                    split_id.clone(),
                );
                if inserted {
                    return (
                        BspNode::Split {
                            id,
                            axis: cur_axis,
                            ratio,
                            first: Box::new(new_first),
                            second,
                        },
                        true,
                    );
                }
                let (new_second, inserted2) =
                    second.insert_relative(target_id, new_tile, axis, place_before, split_id);
                (
                    BspNode::Split {
                        id,
                        axis: cur_axis,
                        ratio,
                        first: Box::new(new_first),
                        second: Box::new(new_second),
                    },
                    inserted2,
                )
            }
        }
    }

    fn remove(self, id: &str) -> Option<BspNode> {
        match self {
            BspNode::Leaf(t) => {
                if t.id == id {
                    None
                } else {
                    Some(BspNode::Leaf(t))
                }
            }
            BspNode::Split {
                id: split_id,
                axis,
                ratio,
                first,
                second,
            } => match (first.remove(id), second.remove(id)) {
                (Some(a), Some(b)) => Some(BspNode::Split {
                    id: split_id,
                    axis,
                    ratio,
                    first: Box::new(a),
                    second: Box::new(b),
                }),
                (Some(a), None) => Some(a),
                (None, Some(b)) => Some(b),
                (None, None) => None,
            },
        }
    }

    fn swap_tiles(&mut self, a_id: &str, b_id: &str) -> bool {
        if a_id == b_id {
            return false;
        }
        let Some(tile_a) = self.find_tile(a_id) else {
            return false;
        };
        let Some(tile_b) = self.find_tile(b_id) else {
            return false;
        };
        self.replace_tile_pair(a_id, &tile_b, b_id, &tile_a);
        true
    }

    fn find_tile(&self, id: &str) -> Option<TileRecord> {
        match self {
            BspNode::Leaf(t) => (t.id == id).then(|| t.clone()),
            BspNode::Split { first, second, .. } => {
                first.find_tile(id).or_else(|| second.find_tile(id))
            }
        }
    }

    fn replace_tile_pair(&mut self, id_a: &str, new_a: &TileRecord, id_b: &str, new_b: &TileRecord) {
        match self {
            BspNode::Leaf(t) => {
                if t.id == id_a {
                    *t = new_a.clone();
                } else if t.id == id_b {
                    *t = new_b.clone();
                }
            }
            BspNode::Split { first, second, .. } => {
                first.replace_tile_pair(id_a, new_a, id_b, new_b);
                second.replace_tile_pair(id_a, new_a, id_b, new_b);
            }
        }
    }

    /// Reparents `src_id` onto `dst_id` according to `zone` (Swap or 4-edge split).
    /// Enforces >=160x100 minimum leaf dimensions (when `area` permits) with automatic
    /// rollback to `Swap` so every drop succeeds cleanly without microscopic panes.
    fn reparent_tile<F>(
        &mut self,
        src_id: &str,
        dst_id: &str,
        zone: WmDropZone,
        area: WmRect,
        gap: f64,
        skip_visible: &HashSet<String>,
        alloc_split_id: &mut F,
    ) -> bool
    where
        F: FnMut() -> String,
    {
        if src_id == dst_id || !self.contains(src_id) || !self.contains(dst_id) {
            return false;
        }
        if zone == WmDropZone::Swap {
            return self.swap_tiles(src_id, dst_id);
        }
        let Some(src_tile) = self.find_tile(src_id) else {
            return false;
        };
        let backup = self.clone();
        let Some(without_src) = self.clone().remove(src_id) else {
            return false;
        };
        let (axis, place_before) = match zone {
            WmDropZone::SplitLeft => (SplitAxis::Columns, true),
            WmDropZone::SplitRight => (SplitAxis::Columns, false),
            WmDropZone::SplitTop => (SplitAxis::Rows, true),
            WmDropZone::SplitBottom => (SplitAxis::Rows, false),
            WmDropZone::Swap => unreachable!(),
        };
        let (candidate, inserted) =
            without_src.insert_relative(dst_id, src_tile, axis, place_before, alloc_split_id());
        if !inserted {
            *self = backup;
            return false;
        }

        // Minimum-size guardrail: dry-run visible layout and rollback -> Swap if any leaf < 160x100
        if area.w >= FLOATING_MIN_WIDTH && area.h >= FLOATING_MIN_HEIGHT {
            if let Some(vis) = candidate.filtered(skip_visible) {
                let mut dry = Vec::new();
                vis.layout(area, gap, &mut dry);
                let too_small = dry
                    .iter()
                    .any(|(_, r)| r.w < FLOATING_MIN_WIDTH || r.h < FLOATING_MIN_HEIGHT);
                if too_small {
                    *self = backup;
                    return self.swap_tiles(src_id, dst_id);
                }
            }
        }
        *self = candidate;
        true
    }

    fn toggle_parent_split(&mut self, target_id: &str) -> bool {
        match self {
            BspNode::Leaf(_) => false,
            BspNode::Split {
                axis,
                first,
                second,
                ..
            } => {
                let direct_child = matches!(&**first, BspNode::Leaf(t) if t.id == target_id)
                    || matches!(&**second, BspNode::Leaf(t) if t.id == target_id);
                if direct_child {
                    *axis = axis.toggled();
                    return true;
                }
                first.toggle_parent_split(target_id) || second.toggle_parent_split(target_id)
            }
        }
    }

    fn adjust_split_ratio(&mut self, target_id: &str, wanted_axis: SplitAxis, delta: f64) -> bool {
        match self {
            BspNode::Leaf(_) => false,
            BspNode::Split {
                axis,
                ratio,
                first,
                second,
                ..
            } => {
                let in_first = first.contains(target_id);
                let in_second = second.contains(target_id);
                if !in_first && !in_second {
                    return false;
                }
                // Try deepest matching ancestor first.
                let adjusted_child = if in_first {
                    first.adjust_split_ratio(target_id, wanted_axis, delta)
                } else {
                    second.adjust_split_ratio(target_id, wanted_axis, delta)
                };
                if adjusted_child {
                    return true;
                }
                if *axis == wanted_axis {
                    let sign = if in_first { 1.0 } else { -1.0 };
                    *ratio = (*ratio + sign * delta).clamp(0.15, 0.85);
                    return true;
                }
                false
            }
        }
    }
}

fn leaves_satisfy_min_size(node: &BspNode, skip: &HashSet<String>, area: WmRect, gap: f64) -> bool {
    if area.w < FLOATING_MIN_WIDTH || area.h < FLOATING_MIN_HEIGHT {
        return true;
    }
    let Some(vis) = node.filtered(skip) else {
        return true;
    };
    let mut rects = Vec::new();
    vis.layout(area, gap, &mut rects);
    rects
        .iter()
        .all(|(_, r)| r.w >= FLOATING_MIN_WIDTH && r.h >= FLOATING_MIN_HEIGHT)
}

#[derive(Debug, Clone, Default)]
struct FloatingState {
    frames: HashMap<String, WmRect>,
    order: Vec<String>,
    minimized: Vec<String>,
    tiled: HashSet<String>,
    restore_maximized: HashMap<String, WmRect>,
    opened: usize,
}

#[derive(Debug, Clone, Default)]
struct PopoutState {
    frames: HashMap<String, WmRect>,
    order: Vec<String>,
    pinned: HashSet<String>,
    restore_maximized: HashMap<String, WmRect>,
    opened: usize,
}

#[derive(Debug, Clone)]
struct WorkspaceState {
    root: Option<BspNode>,
    focus: Option<String>,
    mode: WmLayoutMode,
    monocle: bool,
    fullscreen: bool,
    floating: FloatingState,
    popouts: PopoutState,
    scrolling_widths: HashMap<String, f64>,
}

impl Default for WorkspaceState {
    fn default() -> Self {
        Self {
            root: None,
            focus: None,
            mode: WmLayoutMode::Dwindle,
            monocle: false,
            fullscreen: false,
            floating: FloatingState::default(),
            popouts: PopoutState::default(),
            scrolling_widths: HashMap::new(),
        }
    }
}

#[derive(Debug, Clone)]
struct CornerResizeSession {
    tile_id: String,
    corner: WmCorner,
    workspace_index: usize,
    is_floating_or_popout: bool,
    start_frame: Option<WmRect>,
    // For Dwindle 2-axis smart_resizing: (split_id, start_ratio, span_px)
    split_x: Option<(String, f64, f64)>,
    split_y: Option<(String, f64, f64)>,
    start_scrolling_ratio: Option<f64>,
}

pub fn floating_clamp(frame: WmRect, area: WmRect) -> WmRect {
    let min_w = FLOATING_MIN_WIDTH.min(area.w.max(1.0));
    let max_h = (area.h - FLOATING_TITLEBAR_HEIGHT).max(1.0);
    let min_h = FLOATING_MIN_HEIGHT.min(max_h);
    let w = frame.w.clamp(min_w, area.w.max(min_w)).floor();
    let h = frame.h.clamp(min_h, max_h).floor();
    let min_y = area.y + FLOATING_TITLEBAR_HEIGHT;
    let max_x = (area.max_x() - w).max(area.x);
    let max_y = (area.max_y() - h).max(min_y);
    let x = frame.x.clamp(area.x, max_x).floor();
    let y = frame.y.clamp(min_y, max_y).floor();
    WmRect::new(x, y, w, h)
}

pub fn floating_resize_corner(
    start: WmRect,
    corner: WmCorner,
    dx: f64,
    dy: f64,
    area: WmRect,
) -> WmRect {
    let min_w = FLOATING_MIN_WIDTH.min(area.w.max(1.0));
    let max_h = (area.h - FLOATING_TITLEBAR_HEIGHT).max(1.0);
    let min_h = FLOATING_MIN_HEIGHT.min(max_h);
    let min_y = area.y + FLOATING_TITLEBAR_HEIGHT;

    let mut left = start.x;
    let mut right = start.max_x();
    let mut top = start.y;
    let mut bottom = start.max_y();

    match corner {
        WmCorner::TopLeft => {
            left = (left + dx).clamp(area.x, right - min_w);
            top = (top + dy).clamp(min_y, bottom - min_h);
        }
        WmCorner::TopRight => {
            right = (right + dx).clamp(left + min_w, area.max_x());
            top = (top + dy).clamp(min_y, bottom - min_h);
        }
        WmCorner::BottomLeft => {
            left = (left + dx).clamp(area.x, right - min_w);
            bottom = (bottom + dy).clamp(top + min_h, area.max_y());
        }
        WmCorner::BottomRight => {
            right = (right + dx).clamp(left + min_w, area.max_x());
            bottom = (bottom + dy).clamp(top + min_h, area.max_y());
        }
    }
    floating_clamp(
        WmRect::new(left, top, (right - left).max(min_w), (bottom - top).max(min_h)),
        area,
    )
}

pub fn floating_open_frame(area: WmRect, cascade_index: usize) -> WmRect {
    let w = (area.w * 0.64).min(1100.0).floor();
    let h = (area.h * 0.68).min(760.0).floor();
    let step = (cascade_index % FLOATING_CASCADE_SLOTS) as f64 * FLOATING_CASCADE_STEP;
    let base_x = area.x + (area.w - w) / 2.0 + step;
    let base_y =
        area.y + FLOATING_TITLEBAR_HEIGHT + (area.h - FLOATING_TITLEBAR_HEIGHT - h) / 2.0 + step;
    floating_clamp(WmRect::new(base_x, base_y, w, h), area)
}

pub fn floating_from_tiled_spot(spot: WmRect, area: WmRect, cascade_index: usize) -> WmRect {
    let fills_both = spot.w > area.w * FLOATING_LONE_SHARE && spot.h > area.h * FLOATING_LONE_SHARE;
    if area.contains_rect(spot) && !fills_both {
        let inset = FLOATING_IN_PLACE_INSET;
        let candidate = WmRect::new(
            spot.x + inset,
            spot.y + inset + FLOATING_TITLEBAR_HEIGHT,
            spot.w - inset * 2.0,
            spot.h - inset * 2.0 - FLOATING_TITLEBAR_HEIGHT,
        );
        floating_clamp(candidate, area)
    } else {
        floating_open_frame(area, cascade_index)
    }
}

impl WorkspaceState {
    fn all_tiles(&self) -> Vec<TileRecord> {
        let mut out = Vec::new();
        if let Some(ref root) = self.root {
            root.tiles(&mut out);
        }
        out
    }

    fn tile_count(&self) -> usize {
        self.root.as_ref().map(|r| r.count()).unwrap_or(0)
    }

    fn skip_from_dwindle(&self) -> HashSet<String> {
        let mut skip: HashSet<String> = self.popouts.frames.keys().cloned().collect();
        for id in &self.floating.minimized {
            skip.insert(id.clone());
        }
        skip
    }

    fn tiled_layout(&self, area: WmRect, gap: f64, single_square: bool) -> Vec<(TileRecord, WmRect)> {
        let skip = self.skip_from_dwindle();
        let Some(ref root) = self.root else {
            return Vec::new();
        };
        let Some(filtered) = root.filtered(&skip) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        let effective_area = if single_square && filtered.count() == 1 {
            let side = area.w.min(area.h).max(1.0).floor();
            WmRect::new(
                area.x + ((area.w - side) / 2.0).floor(),
                area.y + ((area.h - side) / 2.0).floor(),
                side,
                side,
            )
        } else {
            area
        };
        filtered.layout(effective_area, gap, &mut out);
        out
    }

    fn floating_tiled_layout(&self, area: WmRect, gap: f64) -> Vec<(TileRecord, WmRect)> {
        if self.floating.tiled.is_empty() {
            return Vec::new();
        }
        let Some(ref root) = self.root else {
            return Vec::new();
        };
        let mut skip = HashSet::new();
        for tile in self.all_tiles() {
            if !self.floating.tiled.contains(&tile.id) || self.is_minimized(&tile.id) {
                skip.insert(tile.id);
            }
        }
        let Some(filtered) = root.filtered(&skip) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        filtered.layout(area, gap, &mut out);
        out
    }

    fn ensure_floating_frames(&mut self, area: WmRect, gap: f64) {
        let tiles = self.all_tiles();
        let tiled_spots: HashMap<String, WmRect> = self
            .tiled_layout(area, gap, false)
            .into_iter()
            .map(|(t, r)| (t.id, r))
            .collect();
        for tile in &tiles {
            if !self.floating.frames.contains_key(&tile.id) {
                let frame = if let Some(pop) = self.popouts.frames.get(&tile.id) {
                    floating_clamp(*pop, area)
                } else if let Some(spot) = tiled_spots.get(&tile.id) {
                    floating_from_tiled_spot(*spot, area, self.floating.opened)
                } else {
                    floating_open_frame(area, self.floating.opened)
                };
                self.floating.frames.insert(tile.id.clone(), frame);
                self.floating.opened += 1;
            }
            if !self.floating.order.contains(&tile.id) {
                self.floating.order.push(tile.id.clone());
            }
        }
        self.prune_auxiliary_state();
    }

    fn prune_auxiliary_state(&mut self) {
        let valid: HashSet<String> = self.all_tiles().into_iter().map(|t| t.id).collect();
        self.floating.frames.retain(|id, _| valid.contains(id));
        self.floating.order.retain(|id| valid.contains(id));
        self.floating.minimized.retain(|id| valid.contains(id));
        self.floating.tiled.retain(|id| valid.contains(id));
        self.floating
            .restore_maximized
            .retain(|id, _| valid.contains(id));
        self.popouts.frames.retain(|id, _| valid.contains(id));
        self.popouts.order.retain(|id| valid.contains(id));
        self.popouts.pinned.retain(|id| valid.contains(id));
        self.popouts
            .restore_maximized
            .retain(|id, _| valid.contains(id));
        self.scrolling_widths.retain(|id, _| valid.contains(id));
    }

    fn raise_floating(&mut self, id: &str) {
        if let Some(pos) = self.floating.order.iter().position(|x| x == id) {
            let item = self.floating.order.remove(pos);
            self.floating.order.push(item);
        }
    }

    fn lower_floating(&mut self, id: &str) {
        if let Some(pos) = self.floating.order.iter().position(|x| x == id) {
            let item = self.floating.order.remove(pos);
            self.floating.order.insert(0, item);
        }
    }

    fn raise_popout(&mut self, id: &str) {
        if let Some(pos) = self.popouts.order.iter().position(|x| x == id) {
            let item = self.popouts.order.remove(pos);
            self.popouts.order.push(item);
        }
    }

    fn is_minimized(&self, id: &str) -> bool {
        self.floating.minimized.iter().any(|x| x == id)
    }

    fn unmaximize_all_floating(&mut self) {
        let keys: Vec<String> = self.floating.restore_maximized.keys().cloned().collect();
        for id in keys {
            if let Some(orig) = self.floating.restore_maximized.remove(&id) {
                self.floating.frames.insert(id, orig);
            }
        }
    }

    fn set_mode(&mut self, next: WmLayoutMode, area: WmRect, gap: f64) {
        if self.mode == next {
            return;
        }
        match next {
            WmLayoutMode::Floating => {
                self.monocle = false;
                self.fullscreen = false;
                self.floating.tiled.clear();
                self.ensure_floating_frames(area, gap);
                // Absorb popout frames and clear popout table.
                self.popouts.frames.clear();
                self.popouts.order.clear();
                self.popouts.pinned.clear();
                self.popouts.restore_maximized.clear();
            }
            WmLayoutMode::Scrolling => {
                self.monocle = false;
                self.fullscreen = false;
                self.floating.tiled.clear();
                self.popouts.frames.clear();
                self.popouts.order.clear();
                self.popouts.pinned.clear();
                self.popouts.restore_maximized.clear();
                self.floating.minimized.clear();
            }
            WmLayoutMode::Dwindle => {
                self.floating.tiled.clear();
                self.floating.minimized.clear();
            }
        }
        self.mode = next;
        self.ensure_valid_focus();
    }

    fn pick_visible_focus(&self) -> Option<String> {
        let tiles = self.all_tiles();
        if self.mode == WmLayoutMode::Floating {
            for id in self.floating.order.iter().rev() {
                if !self.is_minimized(id) && !self.floating.tiled.contains(id) {
                    return Some(id.clone());
                }
            }
            for tile in tiles.iter().rev() {
                if !self.is_minimized(&tile.id) {
                    return Some(tile.id.clone());
                }
            }
            return None;
        }
        for tile in tiles.iter().rev() {
            if !self.is_minimized(&tile.id) {
                return Some(tile.id.clone());
            }
        }
        None
    }

    fn ensure_valid_focus(&mut self) {
        let valid = self.focus.as_ref().is_some_and(|fid| {
            self.root.as_ref().is_some_and(|r| r.contains(fid)) && !self.is_minimized(fid)
        });
        if !valid {
            self.focus = self.pick_visible_focus();
        }
    }
}

struct DesktopState {
    workspaces: [WorkspaceState; MAX_WORKSPACES],
    active: usize,
    previous_workspace: Option<usize>,
    next_id: u64,
    next_split_id: u64,
    tile_gap_pt: f64,
    gaps_disabled: bool,
    single_square_aspect: bool,
    saved_widths: HashMap<String, f64>,
    minimized_from: HashMap<String, usize>,
    scratchpad: Vec<TileRecord>,
    scratchpad_visible: bool,
    scratchpad_frames: HashMap<String, WmRect>,
    scratchpad_focus: Option<String>,
    active_corner_resize: Option<CornerResizeSession>,
}

impl Default for DesktopState {
    fn default() -> Self {
        Self {
            workspaces: std::array::from_fn(|_| WorkspaceState::default()),
            active: 0,
            previous_workspace: None,
            next_id: 1,
            next_split_id: 1,
            tile_gap_pt: TILE_GAP_PT,
            gaps_disabled: false,
            single_square_aspect: false,
            saved_widths: HashMap::new(),
            minimized_from: HashMap::new(),
            scratchpad: Vec::new(),
            scratchpad_visible: false,
            scratchpad_frames: HashMap::new(),
            scratchpad_focus: None,
            active_corner_resize: None,
        }
    }
}

impl DesktopState {
    fn effective_gap(&self) -> f64 {
        if self.gaps_disabled {
            0.0
        } else {
            self.tile_gap_pt
        }
    }

    fn alloc_tile_id(&mut self) -> String {
        let id = format!("tile-{}", self.next_id);
        self.next_id += 1;
        id
    }

    fn alloc_split_id(&mut self) -> String {
        let id = format!("split-{}", self.next_split_id);
        self.next_split_id += 1;
        id
    }

    fn scrolling_placements(&self, ws_index: usize, area: WmRect) -> Vec<WmTilePlacement> {
        let ws = &self.workspaces[ws_index];
        let all_tiles = ws.all_tiles();
        if all_tiles.is_empty() {
            return Vec::new();
        }
        let visible_tiles: Vec<TileRecord> = all_tiles
            .iter()
            .filter(|t| !ws.is_minimized(&t.id))
            .cloned()
            .collect();
        let mut out = Vec::new();

        // Emit minimized scrolling tiles as hidden/minimized records
        for tile in &all_tiles {
            if ws.is_minimized(&tile.id) {
                out.push(WmTilePlacement {
                    id: tile.id.clone(),
                    kind: tile.kind.clone(),
                    title: tile.title.clone(),
                    address: tile.address.clone(),
                    workspace_index: ws_index as u32,
                    rect: WmRect::new(area.x, area.y, 0.0, 0.0),
                    focused: false,
                    floating_chrome: false,
                    pinned: false,
                    minimized: true,
                    hidden: true,
                    z_index: 0,
                });
            }
        }

        if visible_tiles.is_empty() {
            return out;
        }

        if visible_tiles.len() == 1 || ws.fullscreen {
            let focus_id = ws.focus.as_deref().unwrap_or(&visible_tiles[0].id);
            for (i, tile) in visible_tiles.iter().enumerate() {
                let focused = tile.id == focus_id;
                let visible = visible_tiles.len() == 1 || focused;
                out.push(WmTilePlacement {
                    id: tile.id.clone(),
                    kind: tile.kind.clone(),
                    title: tile.title.clone(),
                    address: tile.address.clone(),
                    workspace_index: ws_index as u32,
                    rect: area,
                    focused,
                    floating_chrome: false,
                    pinned: false,
                    minimized: false,
                    hidden: !visible,
                    z_index: i as u32,
                });
            }
            return out;
        }

        let gap = self.effective_gap();
        let widths: Vec<f64> = visible_tiles
            .iter()
            .map(|t| {
                let ratio = ws
                    .scrolling_widths
                    .get(&t.id)
                    .copied()
                    .unwrap_or(SCROLLING_COLUMN_WIDTH_RATIO)
                    .clamp(0.25, 0.98);
                (area.w * ratio).floor().max(120.0)
            })
            .collect();
        let mut offsets = Vec::with_capacity(visible_tiles.len());
        let mut cursor = 0.0;
        for (i, &w) in widths.iter().enumerate() {
            offsets.push(cursor);
            cursor += w;
            if i + 1 < widths.len() {
                cursor += gap;
            }
        }
        let total_w = cursor;

        let focused_idx = ws
            .focus
            .as_ref()
            .and_then(|fid| visible_tiles.iter().position(|t| &t.id == fid))
            .unwrap_or(0);

        let focused_center = offsets[focused_idx] + widths[focused_idx] / 2.0;
        let max_scroll = (total_w - area.w).max(0.0);
        let scroll_x = (focused_center - area.w / 2.0).clamp(0.0, max_scroll);

        for (i, tile) in visible_tiles.iter().enumerate() {
            let x = area.x + offsets[i] - scroll_x;
            let rect = WmRect::new(x, area.y, widths[i], area.h);
            let visible = rect.max_x() > area.x + 1.0 && rect.x < area.max_x() - 1.0;
            out.push(WmTilePlacement {
                id: tile.id.clone(),
                kind: tile.kind.clone(),
                title: tile.title.clone(),
                address: tile.address.clone(),
                workspace_index: ws_index as u32,
                rect,
                focused: ws.focus.as_deref() == Some(tile.id.as_str()),
                floating_chrome: false,
                pinned: false,
                minimized: false,
                hidden: !visible,
                z_index: i as u32,
            });
        }
        out
    }

    fn placements_for_active(&self, area: WmRect) -> Vec<WmTilePlacement> {
        let active_idx = self.active;
        let ws = &self.workspaces[active_idx];
        let gap = self.effective_gap();
        let mut result = Vec::new();

        match ws.mode {
            WmLayoutMode::Dwindle => {
                let tiled = ws.tiled_layout(area, gap, self.single_square_aspect);
                if ws.fullscreen || ws.monocle {
                    let focus_id = ws
                        .focus
                        .as_deref()
                        .or_else(|| tiled.first().map(|(t, _)| t.id.as_str()));
                    for (i, (tile, _)) in tiled.iter().enumerate() {
                        let focused = Some(tile.id.as_str()) == focus_id;
                        result.push(WmTilePlacement {
                            id: tile.id.clone(),
                            kind: tile.kind.clone(),
                            title: tile.title.clone(),
                            address: tile.address.clone(),
                            workspace_index: active_idx as u32,
                            rect: area,
                            focused,
                            floating_chrome: false,
                            pinned: false,
                            minimized: false,
                            hidden: !focused,
                            z_index: i as u32,
                        });
                    }
                } else {
                    for (i, (tile, rect)) in tiled.into_iter().enumerate() {
                        let focused = ws.focus.as_deref() == Some(tile.id.as_str());
                        result.push(WmTilePlacement {
                            id: tile.id,
                            kind: tile.kind,
                            title: tile.title,
                            address: tile.address,
                            workspace_index: active_idx as u32,
                            rect,
                            focused,
                            floating_chrome: false,
                            pinned: false,
                            minimized: false,
                            hidden: false,
                            z_index: i as u32,
                        });
                    }
                }
                // Include minimized tiled windows as hidden/minimized placements
                for tile in ws.all_tiles() {
                    if ws.is_minimized(&tile.id) && !ws.popouts.frames.contains_key(&tile.id) {
                        result.push(WmTilePlacement {
                            id: tile.id,
                            kind: tile.kind,
                            title: tile.title,
                            address: tile.address,
                            workspace_index: active_idx as u32,
                            rect: WmRect::new(area.x, area.y, 0.0, 0.0),
                            focused: false,
                            floating_chrome: false,
                            pinned: false,
                            minimized: true,
                            hidden: true,
                            z_index: 0,
                        });
                    }
                }
            }
            WmLayoutMode::Floating => {
                // 1. Any tiles explicitly toggled into tiled state via SUPER+T inside Floating mode
                let float_tiled = ws.floating_tiled_layout(area, gap);
                for (i, (tile, rect)) in float_tiled.into_iter().enumerate() {
                    let focused = ws.focus.as_deref() == Some(tile.id.as_str());
                    result.push(WmTilePlacement {
                        id: tile.id,
                        kind: tile.kind,
                        title: tile.title,
                        address: tile.address,
                        workspace_index: active_idx as u32,
                        rect: if ws.fullscreen && focused { area } else { rect },
                        focused,
                        floating_chrome: false,
                        pinned: false,
                        minimized: false,
                        hidden: ws.fullscreen && !focused,
                        z_index: 1 + i as u32,
                    });
                }

                // 2. Floating windows on top
                let tiles: HashMap<String, TileRecord> = ws
                    .all_tiles()
                    .into_iter()
                    .map(|t| (t.id.clone(), t))
                    .collect();
                for (z, id) in ws.floating.order.iter().enumerate() {
                    if ws.floating.tiled.contains(id) {
                        continue;
                    }
                    let Some(tile) = tiles.get(id) else { continue };
                    let minimized = ws.is_minimized(id);
                    let raw = ws
                        .floating
                        .frames
                        .get(id)
                        .copied()
                        .unwrap_or_else(|| floating_open_frame(area, z));
                    let rect = if ws.fullscreen && ws.focus.as_deref() == Some(id.as_str()) {
                        area
                    } else {
                        floating_clamp(raw, area)
                    };
                    result.push(WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: active_idx as u32,
                        rect,
                        focused: !minimized && ws.focus.as_deref() == Some(id.as_str()),
                        floating_chrome: !ws.fullscreen,
                        pinned: false,
                        minimized,
                        hidden: minimized,
                        z_index: 10 + z as u32,
                    });
                }
            }
            WmLayoutMode::Scrolling => {
                result.extend(self.scrolling_placements(active_idx, area));
            }
        }

        // Pop-outs: fullscreen hides all; monocle keeps pinned only (SHARED-WM-CONTRACT §10).
        if !ws.fullscreen {
            let mut z = 100u32;
            // 1. Pinned pop-outs from other workspaces draw first.
            for (ws_idx, other) in self.workspaces.iter().enumerate() {
                if ws_idx == active_idx || other.mode != WmLayoutMode::Dwindle {
                    continue;
                }
                let lookup: HashMap<String, TileRecord> = other
                    .all_tiles()
                    .into_iter()
                    .map(|t| (t.id.clone(), t))
                    .collect();
                for id in &other.popouts.order {
                    if !other.popouts.pinned.contains(id) || other.is_minimized(id) {
                        continue;
                    }
                    let Some(tile) = lookup.get(id) else { continue };
                    let Some(&frame) = other.popouts.frames.get(id) else {
                        continue;
                    };
                    result.push(WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: ws_idx as u32,
                        rect: floating_clamp(frame, area),
                        focused: false,
                        floating_chrome: true,
                        pinned: true,
                        minimized: false,
                        hidden: false,
                        z_index: z,
                    });
                    z += 1;
                }
            }

            // 2. Active workspace's own pop-outs draw on top.
            if ws.mode == WmLayoutMode::Dwindle {
                let lookup: HashMap<String, TileRecord> = ws
                    .all_tiles()
                    .into_iter()
                    .map(|t| (t.id.clone(), t))
                    .collect();
                for id in &ws.popouts.order {
                    if ws.is_minimized(id) {
                        continue;
                    }
                    let is_pinned = ws.popouts.pinned.contains(id);
                    if ws.monocle && !is_pinned {
                        continue;
                    }
                    let Some(tile) = lookup.get(id) else { continue };
                    let Some(&frame) = ws.popouts.frames.get(id) else {
                        continue;
                    };
                    result.push(WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: active_idx as u32,
                        rect: floating_clamp(frame, area),
                        focused: ws.focus.as_deref() == Some(id.as_str()),
                        floating_chrome: true,
                        pinned: is_pinned,
                        minimized: false,
                        hidden: false,
                        z_index: z,
                    });
                    z += 1;
                }
            }
        }

        // 3. Special scratchpad overlay when visible (`SUPER+S`).
        if self.scratchpad_visible && !self.scratchpad.is_empty() {
            let mut z = 200u32;
            for (i, tile) in self.scratchpad.iter().enumerate() {
                let frame = self
                    .scratchpad_frames
                    .get(&tile.id)
                    .copied()
                    .unwrap_or_else(|| floating_open_frame(area, i));
                result.push(WmTilePlacement {
                    id: tile.id.clone(),
                    kind: tile.kind.clone(),
                    title: tile.title.clone(),
                    address: tile.address.clone(),
                    workspace_index: active_idx as u32,
                    rect: floating_clamp(frame, area),
                    focused: self.scratchpad_focus.as_deref() == Some(tile.id.as_str()),
                    floating_chrome: true,
                    pinned: false,
                    minimized: false,
                    hidden: false,
                    z_index: z,
                });
                z += 1;
            }
        }

        result
    }
}

fn find_directional_neighbor(
    rects: &[(TileRecord, WmRect)],
    origin_id: &str,
    direction: WmDirection,
) -> Option<String> {
    let (_, origin) = rects.iter().find(|(t, _)| t.id == origin_id)?;
    let mut best: Option<(f64, String)> = None;
    for (tile, rect) in rects {
        if tile.id == origin_id {
            continue;
        }
        let (primary, secondary) = match direction {
            WmDirection::Left => {
                if rect.mid_x() >= origin.mid_x() - 0.5 {
                    continue;
                }
                (
                    (origin.x - rect.max_x()).max(0.0) + (origin.mid_x() - rect.mid_x()) * 0.25,
                    (origin.mid_y() - rect.mid_y()).abs(),
                )
            }
            WmDirection::Right => {
                if rect.mid_x() <= origin.mid_x() + 0.5 {
                    continue;
                }
                (
                    (rect.x - origin.max_x()).max(0.0) + (rect.mid_x() - origin.mid_x()) * 0.25,
                    (origin.mid_y() - rect.mid_y()).abs(),
                )
            }
            WmDirection::Up => {
                if rect.mid_y() >= origin.mid_y() - 0.5 {
                    continue;
                }
                (
                    (origin.y - rect.max_y()).max(0.0) + (origin.mid_y() - rect.mid_y()) * 0.25,
                    (origin.mid_x() - rect.mid_x()).abs(),
                )
            }
            WmDirection::Down => {
                if rect.mid_y() <= origin.mid_y() + 0.5 {
                    continue;
                }
                (
                    (rect.y - origin.max_y()).max(0.0) + (rect.mid_y() - origin.mid_y()) * 0.25,
                    (origin.mid_x() - rect.mid_x()).abs(),
                )
            }
        };
        let score = primary * 4.0 + secondary;
        if best.as_ref().map(|(s, _)| score < *s).unwrap_or(true) {
            best = Some((score, tile.id.clone()));
        }
    }
    best.map(|(_, id)| id)
}

/// Stateful Omarchy 4.6 / Hyprland 0.57.2 window manager exposed to Swift and Kotlin over UniFFI.
#[derive(uniffi::Object)]
pub struct WmEngine {
    state: Mutex<DesktopState>,
}

#[uniffi::export]
impl WmEngine {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self {
            state: Mutex::new(DesktopState::default()),
        }
    }

    pub fn active_workspace(&self) -> u32 {
        self.state.lock().unwrap().active as u32
    }

    pub fn previous_workspace(&self) -> Option<u32> {
        self.state
            .lock()
            .unwrap()
            .previous_workspace
            .map(|i| i as u32)
    }

    pub fn switch_workspace(&self, index: u32) -> bool {
        let idx = index as usize;
        if idx >= MAX_WORKSPACES {
            return false;
        }
        let mut st = self.state.lock().unwrap();
        if idx != st.active {
            st.previous_workspace = Some(st.active);
            st.active = idx;
            st.active_corner_resize = None;
        }
        true
    }

    /// `SUPER + TAB` (`delta = 1`) / `SUPER + SHIFT + TAB` (`delta = -1`).
    pub fn switch_workspace_relative(&self, delta: i32) -> u32 {
        let mut st = self.state.lock().unwrap();
        let n = MAX_WORKSPACES as i32;
        let next = ((st.active as i32 + delta).rem_euclid(n)) as usize;
        if next != st.active {
            st.previous_workspace = Some(st.active);
            st.active = next;
            st.active_corner_resize = None;
        }
        st.active as u32
    }

    /// `SUPER + CTRL + TAB` — toggles to previously active workspace.
    pub fn switch_to_former_workspace(&self) -> u32 {
        let mut st = self.state.lock().unwrap();
        if let Some(prev) = st.previous_workspace {
            if prev < MAX_WORKSPACES && prev != st.active {
                let cur = st.active;
                st.active = prev;
                st.previous_workspace = Some(cur);
                st.active_corner_resize = None;
            }
        }
        st.active as u32
    }

    pub fn set_tile_gap(&self, gap_pt: f64) {
        let mut st = self.state.lock().unwrap();
        st.tile_gap_pt = gap_pt.clamp(0.0, 32.0);
    }

    pub fn toggle_gaps_disabled(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        st.gaps_disabled = !st.gaps_disabled;
        st.gaps_disabled
    }

    pub fn toggle_single_square_aspect(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        st.single_square_aspect = !st.single_square_aspect;
        st.single_square_aspect
    }

    pub fn snapshot(&self) -> WmDesktopSnapshot {
        let st = self.state.lock().unwrap();
        let workspaces = st
            .workspaces
            .iter()
            .enumerate()
            .map(|(idx, ws)| {
                let tiles: Vec<WmTileState> = ws
                    .all_tiles()
                    .into_iter()
                    .map(|t| {
                        let popped = ws.popouts.frames.contains_key(&t.id);
                        let pinned = ws.popouts.pinned.contains(&t.id);
                        let minimized = ws.is_minimized(&t.id);
                        WmTileState {
                            id: t.id,
                            kind: t.kind,
                            title: t.title,
                            address: t.address,
                            minimized,
                            popped_out: popped,
                            pinned,
                        }
                    })
                    .collect();
                WmWorkspaceSnapshot {
                    index: idx as u32,
                    layout_mode: ws.mode,
                    focused_tile_id: ws.focus.clone(),
                    monocle: ws.monocle,
                    fullscreen: ws.fullscreen,
                    tile_count: tiles.len() as u32,
                    tiles,
                }
            })
            .collect();
        WmDesktopSnapshot {
            active_workspace: st.active as u32,
            workspaces,
        }
    }

    pub fn open_tile(
        &self,
        kind: String,
        title: String,
        address: Option<String>,
        area: WmRect,
    ) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        if st.workspaces[active].tile_count() >= MAX_TILES_PER_WORKSPACE {
            return None;
        }
        let gap = st.effective_gap();
        let single_sq = st.single_square_aspect;
        let id = st.alloc_tile_id();
        let split_id = st.alloc_split_id();
        let tile = TileRecord {
            id: id.clone(),
            kind,
            title,
            address,
        };
        let ws = &mut st.workspaces[active];
        if ws.mode == WmLayoutMode::Floating {
            // Match workspace-modes.lua:343 — unmaximize existing floating windows on new open
            ws.unmaximize_all_floating();
        }
        if ws.root.is_none() {
            ws.root = Some(BspNode::Leaf(tile));
        } else {
            let tiled_now = ws.tiled_layout(area, gap, single_sq);
            let target_id = ws
                .focus
                .clone()
                .filter(|fid| !ws.popouts.frames.contains_key(fid) && !ws.is_minimized(fid))
                .or_else(|| tiled_now.last().map(|(t, _)| t.id.clone()))
                .or_else(|| ws.all_tiles().last().map(|t| t.id.clone()))
                .unwrap();

            let axis = tiled_now
                .into_iter()
                .find(|(t, _)| t.id == target_id)
                .map(|(_, r)| {
                    let can_col = (r.w - gap) * 0.5 >= FLOATING_MIN_WIDTH;
                    let can_row = (r.h - gap) * 0.5 >= FLOATING_MIN_HEIGHT;
                    if r.w >= r.h {
                        if can_col || !can_row {
                            SplitAxis::Columns
                        } else {
                            SplitAxis::Rows
                        }
                    } else if can_row || !can_col {
                        SplitAxis::Rows
                    } else {
                        SplitAxis::Columns
                    }
                })
                .unwrap_or(SplitAxis::Columns);

            let root = ws.root.take().unwrap();
            let (new_root, _) = root.insert_at(&target_id, tile, axis, split_id);
            ws.root = Some(new_root);
        }

        if ws.mode == WmLayoutMode::Floating {
            let frame = floating_open_frame(area, ws.floating.opened);
            ws.floating.frames.insert(id.clone(), frame);
            ws.floating.order.push(id.clone());
            ws.floating.opened += 1;
        }
        ws.focus = Some(id.clone());
        Some(id)
    }

    pub fn close_focused(&self, area: WmRect) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let focus = st.workspaces[active].focus.clone()?;
        if Self::remove_tile_from_workspace(&mut st.workspaces[active], &focus, area) {
            st.minimized_from.remove(&focus);
            Some(focus)
        } else {
            None
        }
    }

    pub fn close_tile(&self, tile_id: String, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        for ws in &mut st.workspaces {
            if Self::remove_tile_from_workspace(ws, &tile_id, area) {
                st.minimized_from.remove(&tile_id);
                return true;
            }
        }
        if let Some(pos) = st.scratchpad.iter().position(|t| t.id == tile_id) {
            st.scratchpad.remove(pos);
            st.scratchpad_frames.remove(&tile_id);
            if st.scratchpad_focus.as_deref() == Some(tile_id.as_str()) {
                st.scratchpad_focus = st.scratchpad.last().map(|t| t.id.clone());
            }
            if st.scratchpad.is_empty() {
                st.scratchpad_visible = false;
            }
            return true;
        }
        false
    }

    /// `CTRL + ALT + DELETE` (`omarchy-hyprland-window-close-all`): closes every tile across
    /// all workspaces and scratchpad, and returns to workspace 0.
    pub fn close_all_tiles(&self) -> Vec<String> {
        let mut st = self.state.lock().unwrap();
        let mut closed = Vec::new();
        for ws in &mut st.workspaces {
            for tile in ws.all_tiles() {
                closed.push(tile.id);
            }
            *ws = WorkspaceState::default();
        }
        for tile in st.scratchpad.drain(..) {
            closed.push(tile.id);
        }
        st.scratchpad_frames.clear();
        st.scratchpad_focus = None;
        st.scratchpad_visible = false;
        st.minimized_from.clear();
        st.active = 0;
        st.previous_workspace = None;
        st.active_corner_resize = None;
        closed
    }

    pub fn focus_tile(&self, tile_id: String) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if !ws.root.as_ref().map(|r| r.contains(&tile_id)).unwrap_or(false) {
            return false;
        }
        ws.floating.minimized.retain(|x| x != &tile_id);
        st.minimized_from.remove(&tile_id);
        let ws = &mut st.workspaces[active];
        if ws.mode == WmLayoutMode::Floating {
            ws.raise_floating(&tile_id);
        } else if ws.popouts.frames.contains_key(&tile_id) {
            ws.raise_popout(&tile_id);
        }
        ws.focus = Some(tile_id);
        true
    }

    /// `ALT + TAB` (`forward = true`) / `ALT + SHIFT + TAB` (`forward = false`) with exact
    /// stock `tiling.lua:57-62` floating z-order raise/lower semantics to prevent ping-pong.
    pub fn cycle_focus(&self, forward: bool) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        let origin = ws.focus.clone();

        if ws.mode == WmLayoutMode::Floating {
            let visible: Vec<String> = ws
                .floating
                .order
                .iter()
                .filter(|id| !ws.is_minimized(id) && !ws.floating.tiled.contains(*id))
                .cloned()
                .chain(
                    ws.all_tiles()
                        .into_iter()
                        .filter(|t| ws.floating.tiled.contains(&t.id) && !ws.is_minimized(&t.id))
                        .map(|t| t.id),
                )
                .collect();
            if visible.is_empty() {
                ws.focus = None;
                return None;
            }
            if visible.len() == 1 {
                let only = visible[0].clone();
                ws.raise_floating(&only);
                ws.focus = Some(only.clone());
                return Some(only);
            }
            let pos = origin
                .as_ref()
                .and_then(|o| visible.iter().position(|id| id == o))
                .unwrap_or(0);
            if forward {
                let next = visible[(pos + 1) % visible.len()].clone();
                ws.raise_floating(&next);
                ws.focus = Some(next.clone());
                return Some(next);
            } else {
                if let Some(ref cur) = origin {
                    ws.lower_floating(cur);
                }
                let prev = visible[(pos + visible.len() - 1) % visible.len()].clone();
                ws.raise_floating(&prev);
                ws.focus = Some(prev.clone());
                return Some(prev);
            }
        }

        let visible: Vec<String> = ws
            .all_tiles()
            .into_iter()
            .filter(|t| !ws.is_minimized(&t.id))
            .map(|t| t.id)
            .collect();
        if visible.is_empty() {
            ws.focus = None;
            return None;
        }
        let pos = origin
            .as_ref()
            .and_then(|o| visible.iter().position(|id| id == o))
            .unwrap_or(0);
        let next_idx = if forward {
            (pos + 1) % visible.len()
        } else {
            (pos + visible.len() - 1) % visible.len()
        };
        let next = visible[next_idx].clone();
        if ws.popouts.frames.contains_key(&next) {
            ws.raise_popout(&next);
        }
        ws.focus = Some(next.clone());
        Some(next)
    }

    pub fn focus_direction(&self, direction: WmDirection, area: WmRect) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let single_sq = st.single_square_aspect;
        let ws = &mut st.workspaces[active];
        let origin = ws.focus.clone()?;

        match ws.mode {
            WmLayoutMode::Dwindle => {
                let rects = ws.tiled_layout(area, gap, single_sq);
                let next = find_directional_neighbor(&rects, &origin, direction)?;
                ws.focus = Some(next.clone());
                Some(next)
            }
            WmLayoutMode::Floating => {
                let visible: Vec<String> = ws
                    .floating
                    .order
                    .iter()
                    .filter(|id| !ws.is_minimized(id))
                    .cloned()
                    .collect();
                if visible.len() <= 1 {
                    return visible.first().cloned();
                }
                let pos = visible.iter().position(|id| id == &origin).unwrap_or(0);
                let backwards = matches!(direction, WmDirection::Left | WmDirection::Up);
                let next_idx = if backwards {
                    (pos + visible.len() - 1) % visible.len()
                } else {
                    (pos + 1) % visible.len()
                };
                let next = visible[next_idx].clone();
                ws.raise_floating(&next);
                ws.focus = Some(next.clone());
                Some(next)
            }
            WmLayoutMode::Scrolling => {
                let tiles: Vec<TileRecord> = ws
                    .all_tiles()
                    .into_iter()
                    .filter(|t| !ws.is_minimized(&t.id))
                    .collect();
                let pos = tiles.iter().position(|t| t.id == origin)?;
                let next_idx = match direction {
                    WmDirection::Left if pos > 0 => pos - 1,
                    WmDirection::Right if pos + 1 < tiles.len() => pos + 1,
                    _ => return None,
                };
                let next = tiles[next_idx].id.clone();
                ws.focus = Some(next.clone());
                Some(next)
            }
        }
    }

    pub fn swap_direction(&self, direction: WmDirection, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let single_sq = st.single_square_aspect;
        let ws = &mut st.workspaces[active];
        let Some(origin) = ws.focus.clone() else {
            return false;
        };
        match ws.mode {
            WmLayoutMode::Dwindle => {
                let rects = ws.tiled_layout(area, gap, single_sq);
                let Some(target) = find_directional_neighbor(&rects, &origin, direction) else {
                    return false;
                };
                if let Some(ref mut root) = ws.root {
                    return root.swap_tiles(&origin, &target);
                }
                false
            }
            WmLayoutMode::Scrolling => {
                let tiles: Vec<TileRecord> = ws
                    .all_tiles()
                    .into_iter()
                    .filter(|t| !ws.is_minimized(&t.id))
                    .collect();
                let Some(pos) = tiles.iter().position(|t| t.id == origin) else {
                    return false;
                };
                let neighbor_idx = match direction {
                    WmDirection::Left if pos > 0 => pos - 1,
                    WmDirection::Right if pos + 1 < tiles.len() => pos + 1,
                    _ => return false,
                };
                let target = tiles[neighbor_idx].id.clone();
                if let Some(ref mut root) = ws.root {
                    return root.swap_tiles(&origin, &target);
                }
                false
            }
            WmLayoutMode::Floating => false,
        }
    }

    /// Hyprland `movewindow <dir>`: structurally reparents the focused tile into the adjacent
    /// neighbor split in `direction` (with automatic min-size fallback to Swap).
    pub fn move_direction_structural(&self, direction: WmDirection, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let single_sq = st.single_square_aspect;
        let mode = st.workspaces[active].mode;
        let Some(origin) = st.workspaces[active].focus.clone() else {
            return false;
        };

        match mode {
            WmLayoutMode::Dwindle => {
                let rects = st.workspaces[active].tiled_layout(area, gap, single_sq);
                let Some(target) = find_directional_neighbor(&rects, &origin, direction) else {
                    return false;
                };
                let zone = match direction {
                    WmDirection::Left => WmDropZone::SplitLeft,
                    WmDirection::Right => WmDropZone::SplitRight,
                    WmDirection::Up => WmDropZone::SplitTop,
                    WmDirection::Down => WmDropZone::SplitBottom,
                };
                let skip = st.workspaces[active].skip_from_dwindle();
                let mut next_sid = st.next_split_id;
                let mut alloc = || {
                    let s = format!("split-{next_sid}");
                    next_sid += 1;
                    s
                };
                let moved = st.workspaces[active]
                    .root
                    .as_mut()
                    .is_some_and(|root| {
                        root.reparent_tile(&origin, &target, zone, area, gap, &skip, &mut alloc)
                    });
                st.next_split_id = next_sid;
                if moved {
                    st.workspaces[active].focus = Some(origin);
                }
                moved
            }
            WmLayoutMode::Scrolling => {
                let tiles: Vec<TileRecord> = st.workspaces[active]
                    .all_tiles()
                    .into_iter()
                    .filter(|t| !st.workspaces[active].is_minimized(&t.id))
                    .collect();
                let Some(pos) = tiles.iter().position(|t| t.id == origin) else {
                    return false;
                };
                let target_idx = match direction {
                    WmDirection::Left if pos > 0 => pos - 1,
                    WmDirection::Right if pos + 1 < tiles.len() => pos + 1,
                    _ => return false,
                };
                Self::reorder_scrolling_inner(&mut st, active, &origin, target_idx)
            }
            WmLayoutMode::Floating => false,
        }
    }

    /// 5-zone drag-and-drop preview for tiled Dwindle & Scrolling grab-to-rearrange (`SUPER + mouse:272`).
    pub fn preview_tile_drop(
        &self,
        dragged_id: String,
        cursor_x: f64,
        cursor_y: f64,
        area: WmRect,
    ) -> Option<WmDropPreview> {
        let st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &st.workspaces[active];
        if ws.fullscreen || ws.monocle {
            return None;
        }
        let gap = st.effective_gap();

        match ws.mode {
            WmLayoutMode::Dwindle => {
                if !ws.root.as_ref().is_some_and(|r| r.contains(&dragged_id))
                    || ws.popouts.frames.contains_key(&dragged_id)
                    || ws.is_minimized(&dragged_id)
                {
                    return None;
                }
                let rects = ws.tiled_layout(area, gap, st.single_square_aspect);
                let (target_tile, target_rect) = rects
                    .iter()
                    .find(|(t, r)| t.id != dragged_id && r.contains_point(cursor_x, cursor_y))?;
                let mut zone = classify_drop_zone(*target_rect, cursor_x, cursor_y);

                // Dry-run guardrail: degrade to Swap if splitting would violate 160x100 min-leaf
                if zone != WmDropZone::Swap
                    && area.w >= FLOATING_MIN_WIDTH
                    && area.h >= FLOATING_MIN_HEIGHT
                {
                    if let Some(root) = ws.root.clone() {
                        let skip = ws.skip_from_dwindle();
                        let dry_root = root;
                        let mut dummy_id = 999_000u64;
                        let mut alloc = || {
                            dummy_id += 1;
                            format!("dry-{dummy_id}")
                        };
                        if let Some(src_tile) = dry_root.find_tile(&dragged_id) {
                            if let Some(without_src) = dry_root.remove(&dragged_id) {
                                let (axis, place_before) = match zone {
                                    WmDropZone::SplitLeft => (SplitAxis::Columns, true),
                                    WmDropZone::SplitRight => (SplitAxis::Columns, false),
                                    WmDropZone::SplitTop => (SplitAxis::Rows, true),
                                    WmDropZone::SplitBottom => (SplitAxis::Rows, false),
                                    WmDropZone::Swap => unreachable!(),
                                };
                                let (cand, ok) = without_src.insert_relative(
                                    &target_tile.id,
                                    src_tile,
                                    axis,
                                    place_before,
                                    alloc(),
                                );
                                if !ok || !leaves_satisfy_min_size(&cand, &skip, area, gap) {
                                    zone = WmDropZone::Swap;
                                }
                            }
                        }
                    }
                }

                Some(WmDropPreview {
                    target_tile_id: target_tile.id.clone(),
                    zone,
                    preview_rect: drop_preview_rect(*target_rect, zone, gap),
                })
            }
            WmLayoutMode::Scrolling => {
                let placements = st.scrolling_placements(active, area);
                let target = placements
                    .iter()
                    .find(|p| !p.minimized && !p.hidden && p.id != dragged_id && p.rect.contains_point(cursor_x, cursor_y))?;
                let place_left = cursor_x < target.rect.mid_x();
                let bar_x = if place_left {
                    target.rect.x
                } else {
                    (target.rect.max_x() - 4.0).max(target.rect.x)
                };
                Some(WmDropPreview {
                    target_tile_id: target.id.clone(),
                    zone: if place_left {
                        WmDropZone::SplitLeft
                    } else {
                        WmDropZone::SplitRight
                    },
                    preview_rect: WmRect::new(bar_x, target.rect.y, 4.0, target.rect.h),
                })
            }
            WmLayoutMode::Floating => None,
        }
    }

    /// Commits a tiled/scrolling drag drop at `(cursor_x, cursor_y)` onto the active workspace.
    /// Dropping onto self or empty space is a strict no-op (`false`).
    pub fn commit_tile_drop(
        &self,
        dragged_id: String,
        cursor_x: f64,
        cursor_y: f64,
        area: WmRect,
    ) -> bool {
        let preview = self.preview_tile_drop(dragged_id.clone(), cursor_x, cursor_y, area);
        let Some(preview) = preview else {
            return false;
        };
        if preview.target_tile_id == dragged_id {
            return false;
        }
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let mode = st.workspaces[active].mode;

        match mode {
            WmLayoutMode::Dwindle => {
                let skip = st.workspaces[active].skip_from_dwindle();
                let mut next_sid = st.next_split_id;
                let mut alloc = || {
                    let s = format!("split-{next_sid}");
                    next_sid += 1;
                    s
                };
                let ok = st.workspaces[active]
                    .root
                    .as_mut()
                    .is_some_and(|root| {
                        root.reparent_tile(
                            &dragged_id,
                            &preview.target_tile_id,
                            preview.zone,
                            area,
                            gap,
                            &skip,
                            &mut alloc,
                        )
                    });
                st.next_split_id = next_sid;
                if ok {
                    st.workspaces[active].focus = Some(dragged_id);
                }
                ok
            }
            WmLayoutMode::Scrolling => {
                let tiles = st.workspaces[active].all_tiles();
                let Some(target_pos) = tiles.iter().position(|t| t.id == preview.target_tile_id)
                else {
                    return false;
                };
                Self::reorder_scrolling_inner(&mut st, active, &dragged_id, target_pos)
            }
            WmLayoutMode::Floating => false,
        }
    }

    pub fn reorder_scrolling_tile(&self, dragged_id: String, target_index: u32) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        Self::reorder_scrolling_inner(&mut st, active, &dragged_id, target_index as usize)
    }

    pub fn tiled_dividers(&self, area: WmRect) -> Vec<WmDividerInfo> {
        let st = self.state.lock().unwrap();
        let ws = &st.workspaces[st.active];
        if ws.mode != WmLayoutMode::Dwindle || ws.fullscreen || ws.monocle {
            return Vec::new();
        }
        let Some(ref root) = ws.root else {
            return Vec::new();
        };
        let skip = ws.skip_from_dwindle();
        let Some(vis) = root.filtered(&skip) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        vis.collect_dividers(area, st.effective_gap(), &mut out);
        out
    }

    pub fn set_divider_ratio(&self, split_id: String, ratio: f64, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        let skip = ws.skip_from_dwindle();
        let Some(ref mut root) = ws.root else {
            return false;
        };
        let before = root.clone();
        let before_ok = leaves_satisfy_min_size(&before, &skip, area, gap);
        if !root.set_split_ratio(&split_id, ratio) {
            return false;
        }
        if before_ok && !leaves_satisfy_min_size(root, &skip, area, gap) {
            *root = before;
            return false;
        }
        true
    }

    /// Hyprland `smart_resizing = true` corner resize start (`SUPER + mouse:273` or floating border grab).
    pub fn begin_corner_resize(
        &self,
        tile_id: String,
        cursor_x: f64,
        cursor_y: f64,
        area: WmRect,
    ) -> Option<WmCorner> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let placements = st.placements_for_active(area);
        let placement = placements
            .iter()
            .find(|p| p.id == tile_id && !p.minimized && !p.hidden)?;
        let corner = corner_from_box(placement.rect, cursor_x, cursor_y);
        let ws = &st.workspaces[active];

        let session = if placement.floating_chrome {
            let start_frame = ws
                .floating
                .frames
                .get(&tile_id)
                .copied()
                .or_else(|| ws.popouts.frames.get(&tile_id).copied())
                .unwrap_or(placement.rect);
            CornerResizeSession {
                tile_id,
                corner,
                workspace_index: active,
                is_floating_or_popout: true,
                start_frame: Some(start_frame),
                split_x: None,
                split_y: None,
                start_scrolling_ratio: None,
            }
        } else if ws.mode == WmLayoutMode::Scrolling {
            let ratio = ws
                .scrolling_widths
                .get(&tile_id)
                .copied()
                .unwrap_or(SCROLLING_COLUMN_WIDTH_RATIO);
            CornerResizeSession {
                tile_id,
                corner,
                workspace_index: active,
                is_floating_or_popout: false,
                start_frame: None,
                split_x: None,
                split_y: None,
                start_scrolling_ratio: Some(ratio),
            }
        } else {
            // Dwindle 2-axis smart_resizing: resolve Columns & Rows ancestors for this corner
            let skip = ws.skip_from_dwindle();
            let vis = ws.root.as_ref().and_then(|r| r.filtered(&skip));
            let prefer_x_first = matches!(corner, WmCorner::TopRight | WmCorner::BottomRight);
            let prefer_y_first = matches!(corner, WmCorner::BottomLeft | WmCorner::BottomRight);
            let split_x = vis.as_ref().and_then(|v| {
                v.resolve_smart_ancestor(area, gap, &tile_id, SplitAxis::Columns, prefer_x_first)
                    .map(|(sid, r, span, _)| (sid, r, span))
            });
            let split_y = vis.as_ref().and_then(|v| {
                v.resolve_smart_ancestor(area, gap, &tile_id, SplitAxis::Rows, prefer_y_first)
                    .map(|(sid, r, span, _)| (sid, r, span))
            });
            CornerResizeSession {
                tile_id,
                corner,
                workspace_index: active,
                is_floating_or_popout: false,
                start_frame: None,
                split_x,
                split_y,
                start_scrolling_ratio: None,
            }
        };

        st.active_corner_resize = Some(session);
        Some(corner)
    }

    /// Updates an in-flight corner resize by cumulative drag delta `(dx, dy)` (or starts one lazily
    /// if called directly without `begin_corner_resize`).
    pub fn update_corner_resize(
        &self,
        tile_id: String,
        corner: WmCorner,
        dx: f64,
        dy: f64,
        area: WmRect,
    ) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();

        let matches_existing = st
            .active_corner_resize
            .as_ref()
            .is_some_and(|s| s.tile_id == tile_id && s.corner == corner && s.workspace_index == active);

        if !matches_existing {
            // Lazily capture session at current geometry so standalone update calls work seamlessly
            let placements = st.placements_for_active(area);
            let Some(placement) = placements
                .iter()
                .find(|p| p.id == tile_id && !p.minimized && !p.hidden)
                .cloned()
            else {
                return false;
            };
            let ws = &st.workspaces[active];
            let session = if placement.floating_chrome {
                let start_frame = ws
                    .floating
                    .frames
                    .get(&tile_id)
                    .copied()
                    .or_else(|| ws.popouts.frames.get(&tile_id).copied())
                    .unwrap_or(placement.rect);
                CornerResizeSession {
                    tile_id: tile_id.clone(),
                    corner,
                    workspace_index: active,
                    is_floating_or_popout: true,
                    start_frame: Some(start_frame),
                    split_x: None,
                    split_y: None,
                    start_scrolling_ratio: None,
                }
            } else if ws.mode == WmLayoutMode::Scrolling {
                CornerResizeSession {
                    tile_id: tile_id.clone(),
                    corner,
                    workspace_index: active,
                    is_floating_or_popout: false,
                    start_frame: None,
                    split_x: None,
                    split_y: None,
                    start_scrolling_ratio: Some(
                        ws.scrolling_widths
                            .get(&tile_id)
                            .copied()
                            .unwrap_or(SCROLLING_COLUMN_WIDTH_RATIO),
                    ),
                }
            } else {
                let skip = ws.skip_from_dwindle();
                let vis = ws.root.as_ref().and_then(|r| r.filtered(&skip));
                let prefer_x_first = matches!(corner, WmCorner::TopRight | WmCorner::BottomRight);
                let prefer_y_first = matches!(corner, WmCorner::BottomLeft | WmCorner::BottomRight);
                let split_x = vis.as_ref().and_then(|v| {
                    v.resolve_smart_ancestor(area, gap, &tile_id, SplitAxis::Columns, prefer_x_first)
                        .map(|(sid, r, span, _)| (sid, r, span))
                });
                let split_y = vis.as_ref().and_then(|v| {
                    v.resolve_smart_ancestor(area, gap, &tile_id, SplitAxis::Rows, prefer_y_first)
                        .map(|(sid, r, span, _)| (sid, r, span))
                });
                CornerResizeSession {
                    tile_id: tile_id.clone(),
                    corner,
                    workspace_index: active,
                    is_floating_or_popout: false,
                    start_frame: None,
                    split_x,
                    split_y,
                    start_scrolling_ratio: None,
                }
            };
            st.active_corner_resize = Some(session);
        }

        let Some(sess) = st.active_corner_resize.clone() else {
            return false;
        };
        let ws = &mut st.workspaces[active];

        if sess.is_floating_or_popout {
            let Some(start) = sess.start_frame else {
                return false;
            };
            let next = floating_resize_corner(start, corner, dx, dy, area);
            if ws.mode == WmLayoutMode::Floating {
                ws.floating.restore_maximized.remove(&tile_id);
                ws.floating.frames.insert(tile_id, next);
                return true;
            }
            if ws.popouts.frames.contains_key(&tile_id) {
                ws.popouts.restore_maximized.remove(&tile_id);
                ws.popouts.frames.insert(tile_id, next);
                return true;
            }
            return false;
        }

        if let Some(start_ratio) = sess.start_scrolling_ratio {
            let sign = match corner {
                WmCorner::TopLeft | WmCorner::BottomLeft => -1.0,
                WmCorner::TopRight | WmCorner::BottomRight => 1.0,
            };
            let next = (start_ratio + sign * dx / area.w.max(1.0)).clamp(0.25, 0.98);
            ws.scrolling_widths.insert(tile_id, next);
            return true;
        }

        // Dwindle 2-axis atomic ratio update with >=160x100 min-leaf guardrail
        let skip = ws.skip_from_dwindle();
        let Some(ref mut root) = ws.root else {
            return false;
        };
        let before_ok = leaves_satisfy_min_size(root, &skip, area, gap);
        let mut changed = false;

        if let Some((ref sid, start_r, span)) = sess.split_x {
            let candidate_r = (start_r + dx / span.max(1.0)).clamp(0.15, 0.85);
            let backup = root.clone();
            if root.set_split_ratio(sid, candidate_r) {
                if before_ok && !leaves_satisfy_min_size(root, &skip, area, gap) {
                    *root = backup;
                } else {
                    changed = true;
                }
            }
        }
        if let Some((ref sid, start_r, span)) = sess.split_y {
            let candidate_r = (start_r + dy / span.max(1.0)).clamp(0.15, 0.85);
            let backup = root.clone();
            if root.set_split_ratio(sid, candidate_r) {
                if before_ok && !leaves_satisfy_min_size(root, &skip, area, gap) {
                    *root = backup;
                } else {
                    changed = true;
                }
            }
        }
        changed
    }

    pub fn end_corner_resize(&self) {
        self.state.lock().unwrap().active_corner_resize = None;
    }

    pub fn resize_focused(&self, direction: WmDirection, delta: f64, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let ws = &mut st.workspaces[active];
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if (ws.mode == WmLayoutMode::Floating && !ws.floating.tiled.contains(&focus))
            || ws.popouts.frames.contains_key(&focus)
        {
            let step = if delta.abs() <= 1.0 { 100.0 } else { delta.abs() };
            let (dw, dh) = match direction {
                WmDirection::Right => (step, 0.0),
                WmDirection::Left => (-step, 0.0),
                WmDirection::Down => (0.0, step),
                WmDirection::Up => (0.0, -step),
            };
            let table = if ws.mode == WmLayoutMode::Floating {
                &mut ws.floating.frames
            } else {
                &mut ws.popouts.frames
            };
            if let Some(frame) = table.get(&focus).copied() {
                let resized = WmRect::new(frame.x, frame.y, frame.w + dw, frame.h + dh);
                table.insert(focus, floating_clamp(resized, area));
                return true;
            }
            return false;
        }
        if ws.mode == WmLayoutMode::Scrolling {
            let sign = match direction {
                WmDirection::Right => 1.0,
                WmDirection::Left => -1.0,
                _ => return false,
            };
            let ratio_delta = if delta.abs() <= 1.0 {
                delta.abs()
            } else {
                delta.abs() / area.w.max(1.0)
            };
            let cur = ws
                .scrolling_widths
                .get(&focus)
                .copied()
                .unwrap_or(SCROLLING_COLUMN_WIDTH_RATIO);
            ws.scrolling_widths
                .insert(focus, (cur + sign * ratio_delta).clamp(0.25, 0.98));
            return true;
        }
        if ws.mode == WmLayoutMode::Dwindle {
            let (axis, signed_delta) = match direction {
                WmDirection::Right => (SplitAxis::Columns, delta.abs().min(0.25)),
                WmDirection::Left => (SplitAxis::Columns, -delta.abs().min(0.25)),
                WmDirection::Down => (SplitAxis::Rows, delta.abs().min(0.25)),
                WmDirection::Up => (SplitAxis::Rows, -delta.abs().min(0.25)),
            };
            let skip = ws.skip_from_dwindle();
            if let Some(ref mut root) = ws.root {
                let backup = root.clone();
                let before_ok = leaves_satisfy_min_size(&backup, &skip, area, gap);
                if !root.adjust_split_ratio(&focus, axis, signed_delta) {
                    return false;
                }
                if before_ok && !leaves_satisfy_min_size(root, &skip, area, gap) {
                    *root = backup;
                    return false;
                }
                return true;
            }
        }
        false
    }

    /// Stock Omarchy pixel resize (`SUPER + -/=` ±100 px, `SUPER + ALT + -/=` ±25 px,
    /// `SUPER + CTRL + -/=` ±300 px horizontal/vertical).
    pub fn resize_focused_pixels(&self, dx: f64, dy: f64, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let ws = &mut st.workspaces[active];
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if (ws.mode == WmLayoutMode::Floating && !ws.floating.tiled.contains(&focus))
            || ws.popouts.frames.contains_key(&focus)
        {
            let table = if ws.mode == WmLayoutMode::Floating {
                ws.floating.restore_maximized.remove(&focus);
                &mut ws.floating.frames
            } else {
                ws.popouts.restore_maximized.remove(&focus);
                &mut ws.popouts.frames
            };
            let Some(frame) = table.get(&focus).copied() else {
                return false;
            };
            let next = floating_clamp(WmRect::new(frame.x, frame.y, frame.w + dx, frame.h + dy), area);
            table.insert(focus, next);
            return true;
        }
        if ws.mode == WmLayoutMode::Scrolling {
            if dx.abs() < 1e-6 {
                return false;
            }
            let cur = ws
                .scrolling_widths
                .get(&focus)
                .copied()
                .unwrap_or(SCROLLING_COLUMN_WIDTH_RATIO);
            let next = (cur + dx / area.w.max(1.0)).clamp(0.25, 0.98);
            ws.scrolling_widths.insert(focus, next);
            return true;
        }
        if ws.mode == WmLayoutMode::Dwindle {
            let skip = ws.skip_from_dwindle();
            let Some(ref mut root) = ws.root else {
                return false;
            };
            let before_ok = leaves_satisfy_min_size(root, &skip, area, gap);
            let mut changed = false;
            if dx.abs() >= 1e-6 {
                if let Some((sid, cur_r, span, in_first)) = root
                    .filtered(&skip)
                    .and_then(|v| v.resolve_smart_ancestor(area, gap, &focus, SplitAxis::Columns, true))
                {
                    let sign = if in_first { 1.0 } else { -1.0 };
                    let next_r = (cur_r + sign * dx / span.max(1.0)).clamp(0.15, 0.85);
                    let backup = root.clone();
                    if root.set_split_ratio(&sid, next_r) {
                        if before_ok && !leaves_satisfy_min_size(root, &skip, area, gap) {
                            *root = backup;
                        } else {
                            changed = true;
                        }
                    }
                }
            }
            if dy.abs() >= 1e-6 {
                if let Some((sid, cur_r, span, in_first)) = root
                    .filtered(&skip)
                    .and_then(|v| v.resolve_smart_ancestor(area, gap, &focus, SplitAxis::Rows, true))
                {
                    let sign = if in_first { 1.0 } else { -1.0 };
                    let next_r = (cur_r + sign * dy / span.max(1.0)).clamp(0.15, 0.85);
                    let backup = root.clone();
                    if root.set_split_ratio(&sid, next_r) {
                        if before_ok && !leaves_satisfy_min_size(root, &skip, area, gap) {
                            *root = backup;
                        } else {
                            changed = true;
                        }
                    }
                }
            }
            return changed;
        }
        false
    }

    /// `SUPER + ALT + Home` (`omarchy-hyprland-window-width save`).
    pub fn save_focused_width(&self, area: WmRect) -> Option<f64> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let focus = st.workspaces[active].focus.clone()?;
        let placements = st.placements_for_active(area);
        let p = placements
            .iter()
            .find(|p| p.id == focus && !p.minimized && !p.hidden)?;
        let key = format!("{active}:{}", p.kind);
        let w = p.rect.w;
        st.saved_widths.insert(key, w);
        Some(w)
    }

    /// `SUPER + Home` (`omarchy-hyprland-window-width restore`).
    pub fn restore_focused_width(&self, area: WmRect) -> bool {
        let (target_w, cur_w) = {
            let st = self.state.lock().unwrap();
            let active = st.active;
            let Some(focus) = st.workspaces[active].focus.clone() else {
                return false;
            };
            let placements = st.placements_for_active(area);
            let Some(p) = placements
                .iter()
                .find(|p| p.id == focus && !p.minimized && !p.hidden)
            else {
                return false;
            };
            let key = format!("{active}:{}", p.kind);
            let Some(&saved) = st.saved_widths.get(&key) else {
                return false;
            };
            (saved, p.rect.w)
        };
        let dx = target_w - cur_w;
        if dx.abs() < 1.0 {
            return true;
        }
        self.resize_focused_pixels(dx, 0.0, area)
    }

    pub fn toggle_split(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if let Some(ref mut root) = ws.root {
            return root.toggle_parent_split(&focus);
        }
        false
    }

    pub fn cycle_layout(&self, backwards: bool, area: WmRect) -> WmLayoutMode {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let next = st.workspaces[active].mode.cycled(backwards);
        st.workspaces[active].set_mode(next, area, gap);
        st.active_corner_resize = None;
        next
    }

    pub fn set_layout(&self, mode: WmLayoutMode, area: WmRect) -> WmLayoutMode {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        st.workspaces[active].set_mode(mode, area, gap);
        st.active_corner_resize = None;
        mode
    }

    /// `SUPER + T`: toggles floating/tiled on the focused window across BOTH Dwindle AND Floating modes
    /// (including a single focused floating window in Floating mode!).
    pub fn toggle_popout(&self, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let single_sq = st.single_square_aspect;
        let ws = &mut st.workspaces[active];
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if ws.mode == WmLayoutMode::Floating {
            if ws.floating.tiled.remove(&focus) {
                // Return to floating
                ws.floating
                    .frames
                    .entry(focus.clone())
                    .or_insert_with(|| floating_open_frame(area, ws.floating.opened));
                if !ws.floating.order.contains(&focus) {
                    ws.floating.order.push(focus.clone());
                }
                ws.raise_floating(&focus);
                return true;
            } else {
                // Tile this window cleanly inside the Floating workspace (works even for 1 window!)
                ws.floating.restore_maximized.remove(&focus);
                ws.floating.tiled.insert(focus);
                return false;
            }
        }
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        if ws.popouts.frames.contains_key(&focus) {
            ws.popouts.frames.remove(&focus);
            ws.popouts.order.retain(|id| id != &focus);
            ws.popouts.pinned.remove(&focus);
            ws.popouts.restore_maximized.remove(&focus);
            return false;
        }
        let spot = ws
            .tiled_layout(area, gap, single_sq)
            .into_iter()
            .find(|(t, _)| t.id == focus)
            .map(|(_, r)| r)
            .unwrap_or(area);
        let frame = floating_from_tiled_spot(spot, area, ws.popouts.opened);
        ws.popouts.opened += 1;
        ws.popouts.frames.insert(focus.clone(), frame);
        ws.popouts.order.push(focus);
        true
    }

    pub fn toggle_pin(&self, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let gap = st.effective_gap();
        let single_sq = st.single_square_aspect;
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if ws.popouts.pinned.contains(&focus) {
            ws.popouts.pinned.remove(&focus);
            ws.popouts.frames.remove(&focus);
            ws.popouts.order.retain(|id| id != &focus);
            ws.popouts.restore_maximized.remove(&focus);
            return false;
        }
        if !ws.popouts.frames.contains_key(&focus) {
            let spot = ws
                .tiled_layout(area, gap, single_sq)
                .into_iter()
                .find(|(t, _)| t.id == focus)
                .map(|(_, r)| r)
                .unwrap_or(area);
            let frame = floating_from_tiled_spot(spot, area, ws.popouts.opened);
            ws.popouts.opened += 1;
            ws.popouts.frames.insert(focus.clone(), frame);
            ws.popouts.order.push(focus.clone());
        }
        ws.popouts.pinned.insert(focus);
        true
    }

    /// `SUPER + ALT + F` / floating titlebar double-click: maximizes a floating/popout window to `area`
    /// while preserving bar & gaps, restoring its prior frame on second toggle.
    pub fn toggle_maximized(&self, tile_id: Option<String>, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        let Some(id) = tile_id.or_else(|| ws.focus.clone()) else {
            return false;
        };
        let max_rect = WmRect::new(
            area.x,
            area.y + FLOATING_TITLEBAR_HEIGHT,
            area.w,
            (area.h - FLOATING_TITLEBAR_HEIGHT).max(FLOATING_MIN_HEIGHT),
        );
        if ws.mode == WmLayoutMode::Floating && !ws.floating.tiled.contains(&id) {
            if let Some(prev) = ws.floating.restore_maximized.remove(&id) {
                ws.floating.frames.insert(id, floating_clamp(prev, area));
                return false;
            }
            if let Some(cur) = ws.floating.frames.get(&id).copied() {
                ws.floating.restore_maximized.insert(id.clone(), cur);
                ws.floating.frames.insert(id.clone(), floating_clamp(max_rect, area));
                ws.raise_floating(&id);
                return true;
            }
        }
        if ws.popouts.frames.contains_key(&id) {
            if let Some(prev) = ws.popouts.restore_maximized.remove(&id) {
                ws.popouts.frames.insert(id, floating_clamp(prev, area));
                return false;
            }
            if let Some(cur) = ws.popouts.frames.get(&id).copied() {
                ws.popouts.restore_maximized.insert(id.clone(), cur);
                ws.popouts.frames.insert(id.clone(), floating_clamp(max_rect, area));
                ws.raise_popout(&id);
                return true;
            }
        }
        false
    }

    /// `SUPER + M` (`omarchy-hyprland-window-minimize`): works on Dwindle, Floating, AND Scrolling!
    pub fn toggle_minimize(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let Some(focus) = st.workspaces[active].focus.clone() else {
            return false;
        };
        if st.workspaces[active].is_minimized(&focus) {
            return false;
        }
        st.minimized_from.insert(focus.clone(), active);
        let ws = &mut st.workspaces[active];
        ws.floating.minimized.push(focus);
        ws.focus = ws.pick_visible_focus();
        true
    }

    pub fn unminimize_last(&self) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let id = st.workspaces[active].floating.minimized.pop()?;
        st.minimized_from.remove(&id);
        let ws = &mut st.workspaces[active];
        ws.raise_floating(&id);
        ws.focus = Some(id.clone());
        Some(id)
    }

    pub fn restore_minimized(&self, tile_id: String) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if !ws.is_minimized(&tile_id) {
            return false;
        }
        ws.floating.minimized.retain(|x| x != &tile_id);
        st.minimized_from.remove(&tile_id);
        let ws = &mut st.workspaces[active];
        ws.raise_floating(&tile_id);
        ws.focus = Some(tile_id);
        true
    }

    /// `SUPER + ALT + S`: moves focused tile silently into the special scratchpad workspace (`follow = false`).
    pub fn move_focused_to_scratchpad(&self, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let Some(focus_id) = st.workspaces[active].focus.clone() else {
            return false;
        };
        let Some(tile) = st.workspaces[active]
            .root
            .as_ref()
            .and_then(|r| r.find_tile(&focus_id))
        else {
            return false;
        };
        if !Self::remove_tile_from_workspace(&mut st.workspaces[active], &focus_id, area) {
            return false;
        }
        st.minimized_from.remove(&focus_id);
        let frame = floating_open_frame(area, st.scratchpad.len());
        st.scratchpad_frames.insert(tile.id.clone(), frame);
        st.scratchpad_focus = Some(tile.id.clone());
        st.scratchpad.push(tile);
        true
    }

    /// `SUPER + S`: toggles special scratchpad overlay visibility.
    pub fn toggle_scratchpad(&self, _area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        if st.scratchpad.is_empty() {
            st.scratchpad_visible = false;
            return false;
        }
        st.scratchpad_visible = !st.scratchpad_visible;
        if st.scratchpad_visible && st.scratchpad_focus.is_none() {
            st.scratchpad_focus = st.scratchpad.last().map(|t| t.id.clone());
        }
        st.scratchpad_visible
    }

    pub fn scratchpad_count(&self) -> u32 {
        self.state.lock().unwrap().scratchpad.len() as u32
    }

    pub fn scratchpad_visible(&self) -> bool {
        self.state.lock().unwrap().scratchpad_visible
    }

    pub fn toggle_monocle(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        ws.monocle = !ws.monocle;
        ws.monocle
    }

    pub fn toggle_fullscreen(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        ws.fullscreen = !ws.fullscreen;
        ws.fullscreen
    }

    pub fn move_floating(&self, tile_id: String, dx: f64, dy: f64, area: WmRect) -> Option<WmRect> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode == WmLayoutMode::Floating && !ws.floating.tiled.contains(&tile_id) {
            let cur = ws.floating.frames.get(&tile_id).copied()?;
            ws.floating.restore_maximized.remove(&tile_id);
            let next = floating_clamp(WmRect::new(cur.x + dx, cur.y + dy, cur.w, cur.h), area);
            ws.floating.frames.insert(tile_id.clone(), next);
            ws.raise_floating(&tile_id);
            ws.focus = Some(tile_id);
            return Some(next);
        }
        if let Some(cur) = ws.popouts.frames.get(&tile_id).copied() {
            ws.popouts.restore_maximized.remove(&tile_id);
            let next = floating_clamp(WmRect::new(cur.x + dx, cur.y + dy, cur.w, cur.h), area);
            ws.popouts.frames.insert(tile_id.clone(), next);
            ws.raise_popout(&tile_id);
            ws.focus = Some(tile_id);
            return Some(next);
        }
        None
    }

    pub fn resize_floating(
        &self,
        tile_id: String,
        dw: f64,
        dh: f64,
        area: WmRect,
    ) -> Option<WmRect> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode == WmLayoutMode::Floating && !ws.floating.tiled.contains(&tile_id) {
            let cur = ws.floating.frames.get(&tile_id).copied()?;
            ws.floating.restore_maximized.remove(&tile_id);
            let next = floating_clamp(WmRect::new(cur.x, cur.y, cur.w + dw, cur.h + dh), area);
            ws.floating.frames.insert(tile_id.clone(), next);
            return Some(next);
        }
        if let Some(cur) = ws.popouts.frames.get(&tile_id).copied() {
            ws.popouts.restore_maximized.remove(&tile_id);
            let next = floating_clamp(WmRect::new(cur.x, cur.y, cur.w + dw, cur.h + dh), area);
            ws.popouts.frames.insert(tile_id.clone(), next);
            return Some(next);
        }
        None
    }

    /// Moves the focused tile to `target_index` (0..=9).
    /// - `follow = true`: `SUPER + SHIFT + 1..0` — follows focus to `target_index`
    /// - `follow = false`: `SUPER + SHIFT + ALT + 1..0` — silent move, stays on active workspace
    pub fn move_focused_to_workspace(&self, target_index: u32, follow: bool, area: WmRect) -> bool {
        let target = target_index as usize;
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        if target >= MAX_WORKSPACES || target == active {
            return false;
        }
        if st.workspaces[target].tile_count() >= MAX_TILES_PER_WORKSPACE {
            return false;
        }
        let Some(focus_id) = st.workspaces[active].focus.clone() else {
            return false;
        };
        let Some(tile) = st.workspaces[active]
            .root
            .as_ref()
            .and_then(|r| r.find_tile(&focus_id))
        else {
            return false;
        };
        let split_id = st.alloc_split_id();
        Self::remove_tile_from_workspace(&mut st.workspaces[active], &focus_id, area);
        st.minimized_from.remove(&focus_id);
        let dst = &mut st.workspaces[target];
        if dst.root.is_none() {
            dst.root = Some(BspNode::Leaf(tile.clone()));
        } else {
            let anchor = dst
                .focus
                .clone()
                .or_else(|| dst.all_tiles().last().map(|t| t.id.clone()))
                .unwrap();
            let root = dst.root.take().unwrap();
            let (new_root, _) = root.insert_at(&anchor, tile.clone(), SplitAxis::Columns, split_id);
            dst.root = Some(new_root);
        }
        if dst.mode == WmLayoutMode::Floating {
            let frame = floating_open_frame(area, dst.floating.opened);
            dst.floating.frames.insert(tile.id.clone(), frame);
            dst.floating.order.push(tile.id.clone());
            dst.floating.opened += 1;
        }
        dst.focus = Some(tile.id);
        if follow {
            st.previous_workspace = Some(active);
            st.active = target;
            st.active_corner_resize = None;
        }
        true
    }

    pub fn layout_placements(&self, area: WmRect) -> Vec<WmTilePlacement> {
        let st = self.state.lock().unwrap();
        st.placements_for_active(area)
    }

    pub fn workspace_preview_input(
        &self,
        workspace_index: u32,
        area: WmRect,
    ) -> WorkspacePreviewInput {
        let st = self.state.lock().unwrap();
        let idx = (workspace_index as usize).min(MAX_WORKSPACES - 1);
        let ws = &st.workspaces[idx];
        let gap = st.effective_gap();
        let safe_w = area.w.max(320.0);
        let safe_h = area.h.max(200.0);
        let unit_area = WmRect::new(0.0, 0.0, safe_w, safe_h);

        let rects: HashMap<String, WmRect> = match ws.mode {
            WmLayoutMode::Dwindle => ws
                .tiled_layout(unit_area, gap, st.single_square_aspect)
                .into_iter()
                .map(|(t, r)| (t.id, r))
                .collect(),
            WmLayoutMode::Floating => ws.floating.frames.clone(),
            WmLayoutMode::Scrolling => {
                let all = ws.all_tiles();
                let n = all.len().max(1) as f64;
                let col = safe_w / n;
                all.into_iter()
                    .enumerate()
                    .map(|(i, t)| (t.id, WmRect::new(i as f64 * col, 0.0, col, safe_h)))
                    .collect()
            }
        };

        let tiles = ws
            .all_tiles()
            .into_iter()
            .map(|t| {
                let r = rects.get(&t.id).copied().unwrap_or(unit_area);
                PreviewTileInput {
                    id: t.id.clone(),
                    x: (r.x / safe_w).clamp(0.0, 1.0),
                    y: (r.y / safe_h).clamp(0.0, 1.0),
                    w: (r.w / safe_w).clamp(0.05, 1.0),
                    h: (r.h / safe_h).clamp(0.05, 1.0),
                    kind: t.kind.clone(),
                    title: t.title,
                    icon_key: t.kind,
                    focused: ws.focus.as_deref() == Some(t.id.as_str()),
                    minimized: ws.is_minimized(&t.id),
                }
            })
            .collect();

        WorkspacePreviewInput {
            workspace_id: workspace_index + 1,
            layout_mode: ws.mode.as_str().to_string(),
            stage_width: safe_w,
            stage_height: safe_h,
            tiles,
        }
    }
}

impl WmEngine {
    fn reorder_scrolling_inner(
        st: &mut DesktopState,
        ws_index: usize,
        dragged_id: &str,
        target_index: usize,
    ) -> bool {
        let mut tiles = st.workspaces[ws_index].all_tiles();
        let Some(cur_pos) = tiles.iter().position(|t| t.id == dragged_id) else {
            return false;
        };
        let clamped_target = target_index.min(tiles.len().saturating_sub(1));
        if cur_pos == clamped_target {
            return false;
        }
        let tile = tiles.remove(cur_pos);
        tiles.insert(clamped_target, tile);
        let mut next_sid = st.next_split_id;
        let mut alloc = || {
            let s = format!("split-{next_sid}");
            next_sid += 1;
            s
        };
        st.workspaces[ws_index].root = BspNode::from_tiles(tiles, &mut alloc);
        st.next_split_id = next_sid;
        st.workspaces[ws_index].focus = Some(dragged_id.to_string());
        true
    }

    fn remove_tile_from_workspace(ws: &mut WorkspaceState, id: &str, _area: WmRect) -> bool {
        let Some(root) = ws.root.take() else {
            return false;
        };
        if !root.contains(id) {
            ws.root = Some(root);
            return false;
        }
        ws.root = root.remove(id);
        ws.prune_auxiliary_state();
        if ws.focus.as_deref() == Some(id) {
            ws.focus = ws.pick_visible_focus();
        } else {
            ws.ensure_valid_focus();
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn area() -> WmRect {
        WmRect::new(0.0, 26.0, 1194.0, 808.0)
    }

    #[test]
    fn opens_dwindle_bsp_tiles_with_4pt_gaps_and_caps_at_8() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Terminal".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Browser".into(), None, a).unwrap();
        let t3 = wm.open_tile("notes".into(), "Notes".into(), None, a).unwrap();

        let p = wm.layout_placements(a);
        assert_eq!(p.len(), 3);
        let r1 = p.iter().find(|x| x.id == t1).unwrap().rect;
        let r2 = p.iter().find(|x| x.id == t2).unwrap().rect;
        let r3 = p.iter().find(|x| x.id == t3).unwrap().rect;
        // 4 pt horizontal gap between left (t1) and right column (t2/t3)
        assert!((r2.x - r1.max_x() - TILE_GAP_PT).abs() < 0.01);
        // 4 pt vertical gap between t2 and t3
        assert!((r3.y - r2.max_y() - TILE_GAP_PT).abs() < 0.01);

        // Fill up to 8, 9th rejected
        for i in 4..=8 {
            assert!(wm.open_tile("terminal".into(), format!("T{i}"), None, a).is_some());
        }
        assert!(wm.open_tile("terminal".into(), "T9".into(), None, a).is_none());
    }

    #[test]
    fn focus_swap_toggle_split_and_resize_in_dwindle() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Left".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Right".into(), None, a).unwrap();
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t2.as_str()));

        // Focus left -> t1
        assert_eq!(wm.focus_direction(WmDirection::Left, a).as_deref(), Some(t1.as_str()));

        // Resize t1 wider to the right
        let before_w = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.w;
        assert!(wm.resize_focused(WmDirection::Right, 0.1, a));
        let after_w = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.w;
        assert!(after_w > before_w + 50.0);

        // Swap t1 right -> t1 moves to right side
        let before_x = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.x;
        assert!(wm.swap_direction(WmDirection::Right, a));
        let after_x = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.x;
        assert!(after_x > before_x);

        // Toggle split flips Columns -> Rows
        assert!(wm.toggle_split());
        let p = wm.layout_placements(a);
        assert!((p[0].rect.x - p[1].rect.x).abs() < 0.01);
        assert!(p[1].rect.y > p[0].rect.y);
    }

    #[test]
    fn layout_cycle_preserves_bsp_and_handles_floating_minimize_restore() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
        let t2 = wm.open_tile("notes".into(), "Two".into(), None, a).unwrap();
        let tiled_before = wm.layout_placements(a);

        // Dwindle -> Floating
        assert_eq!(wm.cycle_layout(false, a), WmLayoutMode::Floating);
        let float_p = wm.layout_placements(a);
        assert!(float_p.iter().all(|x| x.floating_chrome));
        assert!(float_p.iter().all(|x| x.rect.y >= a.y + FLOATING_TITLEBAR_HEIGHT));

        // Minimize focused (t2) -> focus shifts to visible t1
        assert!(wm.toggle_minimize());
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t1.as_str()));
        let p_min = wm.layout_placements(a);
        assert!(p_min.iter().find(|x| x.id == t2).unwrap().minimized);

        // Unminimize last restores t2 and focuses it
        assert_eq!(wm.unminimize_last().as_deref(), Some(t2.as_str()));
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t2.as_str()));

        // Floating -> Scrolling -> Dwindle restores original BSP layout
        assert_eq!(wm.cycle_layout(false, a), WmLayoutMode::Scrolling);
        assert_eq!(wm.cycle_layout(false, a), WmLayoutMode::Dwindle);
        let tiled_after = wm.layout_placements(a);
        assert_eq!(tiled_before.len(), tiled_after.len());
        for (b, af) in tiled_before.iter().zip(tiled_after.iter()) {
            assert_eq!(b.id, af.id);
            assert!((b.rect.w - af.rect.w).abs() < 1.0);
        }
    }

    #[test]
    fn popout_reflows_bsp_and_pinned_popout_follows_across_workspaces() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Web".into(), None, a).unwrap();

        // Pin t2 -> t1 reflows to full width, t2 floats pinned
        assert!(wm.toggle_pin(a));
        let p1 = wm.layout_placements(a);
        let r1 = p1.iter().find(|x| x.id == t1).unwrap().rect;
        assert!((r1.w - a.w).abs() < 1.0, "remaining tiled window must reflow without a hole");
        assert!(p1.iter().find(|x| x.id == t2).unwrap().pinned);

        // Switch to workspace 2: pinned t2 follows!
        assert!(wm.switch_workspace(1));
        let p2 = wm.layout_placements(a);
        assert_eq!(p2.len(), 1);
        assert_eq!(p2[0].id, t2);
        assert!(p2[0].pinned);
    }

    #[test]
    fn scrolling_layout_gives_lone_tile_full_width_and_multi_tiles_49_percent() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
        wm.set_layout(WmLayoutMode::Scrolling, a);
        let lone = wm.layout_placements(a);
        assert_eq!(lone.len(), 1);
        assert!((lone[0].rect.w - a.w).abs() < 1.0);

        let t2 = wm.open_tile("notes".into(), "Two".into(), None, a).unwrap();
        let multi = wm.layout_placements(a);
        assert_eq!(multi.len(), 2);
        let expected_col = (a.w * SCROLLING_COLUMN_WIDTH_RATIO).floor();
        assert!((multi[0].rect.w - expected_col).abs() < 1.0);
        assert!((multi[1].rect.w - expected_col).abs() < 1.0);
        assert_eq!(multi[1].id, t2);
        assert_eq!(wm.focus_direction(WmDirection::Left, a).as_deref(), Some(t1.as_str()));
    }

    #[test]
    fn floating_move_and_resize_clamp_to_area_and_min_size() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
        wm.set_layout(WmLayoutMode::Floating, a);

        let moved = wm.move_floating(t1.clone(), -9999.0, -9999.0, a).unwrap();
        assert_eq!(moved.x, a.x);
        assert_eq!(moved.y, a.y + FLOATING_TITLEBAR_HEIGHT);

        let shrunk = wm.resize_floating(t1.clone(), -9999.0, -9999.0, a).unwrap();
        assert_eq!(shrunk.w, FLOATING_MIN_WIDTH);
        assert_eq!(shrunk.h, FLOATING_MIN_HEIGHT);
    }

    #[test]
    fn moves_focused_tile_across_workspaces_follow_and_silent() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
        let t2 = wm.open_tile("notes".into(), "Notes".into(), None, a).unwrap();
        assert!(wm.focus_tile(t1.clone()));

        // Silent move (follow = false): stays on workspace 0
        assert!(wm.move_focused_to_workspace(2, false, a));
        assert_eq!(wm.active_workspace(), 0);
        let snap = wm.snapshot();
        assert_eq!(snap.workspaces[0].tile_count, 1);
        assert_eq!(snap.workspaces[2].tile_count, 1);
        assert_eq!(snap.workspaces[2].tiles[0].id, t1);

        // Follow move (follow = true): switches to workspace 9 (10th workspace, key 0)
        assert!(wm.focus_tile(t2.clone()));
        assert!(wm.move_focused_to_workspace(9, true, a));
        assert_eq!(wm.active_workspace(), 9);
        assert_eq!(wm.previous_workspace(), Some(0));

        let preview_in = wm.workspace_preview_input(2, a);
        assert_eq!(preview_in.workspace_id, 3);
        assert_eq!(preview_in.tiles.len(), 1);
        assert!(preview_in.tiles[0].focused);
    }

    #[test]
    fn drop_zones_reparent_dividers_and_two_axis_corner_resize() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Two".into(), None, a).unwrap();
        let t3 = wm.open_tile("notes".into(), "Three".into(), None, a).unwrap();

        let p = wm.layout_placements(a);
        let r1 = p.iter().find(|x| x.id == t1).unwrap().rect;
        let r2 = p.iter().find(|x| x.id == t2).unwrap().rect;

        // Dropping onto self is a strict no-op
        assert!(wm.preview_tile_drop(t1.clone(), r1.mid_x(), r1.mid_y(), a).is_none());
        assert!(!wm.commit_tile_drop(t1.clone(), r1.mid_x(), r1.mid_y(), a));

        // Center of t2 -> Swap
        let prev_swap = wm.preview_tile_drop(t1.clone(), r2.mid_x(), r2.mid_y(), a).unwrap();
        assert_eq!(prev_swap.zone, WmDropZone::Swap);
        assert!(wm.commit_tile_drop(t1.clone(), r2.mid_x(), r2.mid_y(), a));
        let after_swap = wm.layout_placements(a);
        let new_r1 = after_swap.iter().find(|x| x.id == t1).unwrap().rect;
        assert!((new_r1.x - r2.x).abs() < 1.0 && (new_r1.y - r2.y).abs() < 1.0);

        // SplitBottom on t3 -> reparents t1 under t3
        let r3 = after_swap.iter().find(|x| x.id == t3).unwrap().rect;
        let prev_bot = wm.preview_tile_drop(t1.clone(), r3.mid_x(), r3.max_y() - 5.0, a).unwrap();
        assert_eq!(prev_bot.zone, WmDropZone::SplitBottom);
        assert!(wm.commit_tile_drop(t1.clone(), r3.mid_x(), r3.max_y() - 5.0, a));

        // Dividers & set_divider_ratio
        let divs = wm.tiled_dividers(a);
        assert_eq!(divs.len(), 2);
        assert!(wm.set_divider_ratio(divs[0].split_id.clone(), 0.65, a));

        // 2-axis smart corner resize on tiled t1
        let p_now = wm.layout_placements(a);
        let r1_now = p_now.iter().find(|x| x.id == t1).unwrap().rect;
        let corner = wm.begin_corner_resize(t1.clone(), r1_now.x + 10.0, r1_now.y + 10.0, a).unwrap();
        assert_eq!(corner, WmCorner::TopLeft);
        assert!(wm.update_corner_resize(t1.clone(), corner, -60.0, -40.0, a));
        wm.end_corner_resize();
    }

    #[test]
    fn audit_gaps_floating_single_tile_minimize_tiled_scratchpad_cycle_and_widths() {
        let wm = WmEngine::new();
        let a = area();

        // 1. SUPER+T in Floating mode tiles even a single floating window cleanly!
        let t1 = wm.open_tile("terminal".into(), "Solo".into(), None, a).unwrap();
        wm.set_layout(WmLayoutMode::Floating, a);
        assert!(wm.layout_placements(a)[0].floating_chrome);
        assert!(!wm.toggle_popout(a)); // now tiled
        let p_tiled = wm.layout_placements(a);
        assert!(!p_tiled[0].floating_chrome);
        assert!((p_tiled[0].rect.w - a.w).abs() < 1.0);
        assert!(wm.toggle_popout(a)); // back to floating
        assert!(wm.layout_placements(a)[0].floating_chrome);

        // 2. ALT+TAB z-order cycle_focus + save/restore width + pixel resize
        let t2 = wm.open_tile("web".into(), "Web".into(), None, a).unwrap();
        assert!(wm.resize_focused_pixels(100.0, -50.0, a));
        let saved = wm.save_focused_width(a).unwrap();
        assert!(wm.resize_focused_pixels(-200.0, 0.0, a));
        assert!(wm.restore_focused_width(a));
        let restored_w = wm.layout_placements(a).iter().find(|x| x.id == t2).unwrap().rect.w;
        assert!((restored_w - saved).abs() < 2.0);
        let next_f = wm.cycle_focus(true).unwrap();
        assert_eq!(next_f, t1);
        let prev_f = wm.cycle_focus(false).unwrap();
        assert_eq!(prev_f, t2);

        // 3. SUPER+M minimize on Dwindle tiled workspace
        wm.set_layout(WmLayoutMode::Dwindle, a);
        assert!(wm.toggle_minimize());
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t1.as_str()));
        assert_eq!(wm.unminimize_last().as_deref(), Some(t2.as_str()));

        // 4. Scratchpad stash & toggle + workspace relative/former + close_all_tiles
        assert!(wm.move_focused_to_scratchpad(a));
        assert_eq!(wm.scratchpad_count(), 1);
        assert!(wm.toggle_scratchpad(a));
        assert!(wm.scratchpad_visible());
        assert_eq!(wm.switch_workspace_relative(1), 1);
        assert_eq!(wm.switch_workspace_relative(-2), 9); // wraps around 10 workspaces
        assert_eq!(wm.switch_to_former_workspace(), 1);

        let closed = wm.close_all_tiles();
        assert_eq!(closed.len(), 2);
        assert_eq!(wm.active_workspace(), 0);
        assert_eq!(wm.scratchpad_count(), 0);
    }
}
