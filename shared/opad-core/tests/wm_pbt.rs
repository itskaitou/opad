use opad_core::wm::*;
use std::collections::{HashMap, HashSet};
use tear_pbt::prelude::*;

fn rect_intersection_area(a: WmRect, b: WmRect) -> f64 {
    let x_overlap = (a.max_x().min(b.max_x()) - a.x.max(b.x)).max(0.0);
    let y_overlap = (a.max_y().min(b.max_y()) - a.y.max(b.y)).max(0.0);
    x_overlap * y_overlap
}

fn zone_point(rect: WmRect, zone_idx: u8) -> (f64, f64) {
    match zone_idx % 5 {
        0 => (rect.mid_x(), rect.mid_y()),                      // Swap
        1 => (rect.x + rect.w * 0.08, rect.mid_y()),            // SplitLeft
        2 => (rect.max_x() - rect.w * 0.08, rect.mid_y()),      // SplitRight
        3 => (rect.mid_x(), rect.y + rect.h * 0.08),            // SplitTop
        _ => (rect.mid_x(), rect.max_y() - rect.h * 0.08),      // SplitBottom
    }
}

fn assert_global_invariants(wm: &WmEngine, expected_live: &HashSet<String>) {
    let snap = wm.snapshot();
    assert_eq!(snap.workspaces.len(), MAX_WORKSPACES);

    let mut seen = HashSet::new();
    for ws in &snap.workspaces {
        let mut visible_ids = HashSet::new();
        for tile in &ws.tiles {
            assert!(
                seen.insert(tile.id.clone()),
                "duplicate tile id across workspaces: {}",
                tile.id
            );
            if !tile.minimized {
                visible_ids.insert(tile.id.clone());
            }
        }
        // Valid focus invariant: None iff zero visible tiles; otherwise points to a live visible tile
        if visible_ids.is_empty() {
            assert_eq!(
                ws.focused_tile_id, None,
                "workspace {} has no visible tiles but focus is {:?}",
                ws.index, ws.focused_tile_id
            );
        } else {
            let focus = ws.focused_tile_id.as_ref().unwrap_or_else(|| {
                panic!(
                    "workspace {} has {} visible tiles but focus is None",
                    ws.index,
                    visible_ids.len()
                )
            });
            assert!(
                visible_ids.contains(focus),
                "workspace {} focus {focus} is not in visible tiles {:?}",
                ws.index,
                visible_ids
            );
        }
    }

    assert_eq!(
        seen.len() + wm.scratchpad_count() as usize,
        expected_live.len(),
        "tile conservation violated: workspaces={} scratchpad={} expected={}",
        seen.len(),
        wm.scratchpad_count(),
        expected_live.len()
    );
    for id in &seen {
        assert!(
            expected_live.contains(id),
            "unexpected phantom tile id {id}"
        );
    }
}

#[tear_pbt::test(runs = 300)]
fn pbt_tile_conservation_and_valid_focus_across_all_wm_operations() {
    let op_gen = (
        gens::vec(gens::u8_range(0..=18), 1..=55),
        gens::vec(gens::u8_range(0..=9), 55..=55),
        gens::vec(gens::u8_range(0..=4), 55..=55),
        gens::vec(gens::i32_range(-150..=150), 55..=55),
        gens::vec(gens::i32_range(-150..=150), 55..=55),
    );

    property(op_gen, |_cx, (ops, args, zones, dxs, dys)| {
        let wm = WmEngine::new();
        let area = WmRect::new(0.0, 26.0, 1280.0, 840.0);
        let mut live: HashSet<String> = HashSet::new();

        for (step_idx, op) in ops.into_iter().enumerate() {
            let arg_u8 = args[step_idx];
            let zone_u8 = zones[step_idx];
            let dx_i = dxs[step_idx];
            let dy_i = dys[step_idx];
            let dir = match arg_u8 % 4 {
                0 => WmDirection::Left,
                1 => WmDirection::Right,
                2 => WmDirection::Up,
                _ => WmDirection::Down,
            };
            match op {
                0 | 1 => {
                    if let Some(id) = wm.open_tile(
                        "terminal".to_string(),
                        format!("T{step_idx}"),
                        None,
                        area,
                    ) {
                        assert!(live.insert(id));
                    }
                }
                2 => {
                    let _ = wm.swap_direction(dir, area);
                }
                3 | 4 => {
                    // Drop focused tile onto another tile across all 5 WmDropZones
                    let placements = wm.layout_placements(area);
                    let visible: Vec<&WmTilePlacement> = placements
                        .iter()
                        .filter(|p| !p.minimized && !p.hidden && !p.floating_chrome)
                        .collect();
                    if visible.len() >= 2 {
                        let src = visible[arg_u8 as usize % visible.len()];
                        let dst = visible[(arg_u8 as usize + 1) % visible.len()];
                        let (cx, cy) = zone_point(dst.rect, zone_u8);
                        let _ = wm.preview_tile_drop(src.id.clone(), cx, cy, area);
                        let _ = wm.commit_tile_drop(src.id.clone(), cx, cy, area);
                    }
                }
                5 => {
                    let _ = wm.move_direction_structural(dir, area);
                }
                6 => {
                    let _ = wm.toggle_split();
                }
                7 => {
                    let placements = wm.layout_placements(area);
                    if let Some(p) = placements.iter().find(|p| !p.minimized && !p.hidden) {
                        let cx = p.rect.x + ((arg_u8 % 2) as f64 * p.rect.w * 0.8 + 4.0);
                        let cy = p.rect.y + (((arg_u8 / 2) % 2) as f64 * p.rect.h * 0.8 + 4.0);
                        if let Some(corner) = wm.begin_corner_resize(p.id.clone(), cx, cy, area) {
                            let _ = wm.update_corner_resize(
                                p.id.clone(),
                                corner,
                                dx_i as f64,
                                dy_i as f64,
                                area,
                            );
                            wm.end_corner_resize();
                        }
                    }
                }
                8 => {
                    let follow = (zone_u8 % 2) == 0;
                    let _ = wm.move_focused_to_workspace(arg_u8 as u32 % MAX_WORKSPACES as u32, follow, area);
                }
                9 => {
                    let _ = wm.toggle_popout(area);
                }
                10 => {
                    let _ = wm.toggle_minimize();
                }
                11 => {
                    let _ = wm.unminimize_last();
                }
                12 => {
                    let _ = wm.cycle_layout((zone_u8 % 2) == 1, area);
                }
                13 => {
                    let _ = wm.cycle_focus((zone_u8 % 2) == 0);
                }
                14 => {
                    let _ = wm.resize_focused_pixels(dx_i as f64, dy_i as f64, area);
                }
                15 => {
                    let _ = wm.switch_workspace_relative(if zone_u8 % 2 == 0 { 1 } else { -1 });
                }
                16 => {
                    let _ = wm.switch_to_former_workspace();
                }
                17 => {
                    let _ = wm.move_focused_to_scratchpad(area);
                }
                _ => {
                    let _ = wm.toggle_scratchpad(area);
                }
            }

            assert_global_invariants(&wm, &live);
        }
    })
    .check();
}

#[tear_pbt::test(runs = 300)]
fn pbt_dwindle_rects_disjoint_bounded_and_min_size_preserved() {
    let gen_input = (
        gens::u32_range(960..=1600),
        gens::u32_range(640..=1200),
        gens::u8_range(2..=5),
        gens::vec(gens::u8_range(0..=5), 1..=35),
        gens::vec(gens::u8_range(0..=7), 35..=35),
        gens::vec(gens::u8_range(0..=4), 35..=35),
        gens::vec(gens::i32_range(-200..=200), 35..=35),
        gens::vec(gens::i32_range(-200..=200), 35..=35),
    );

    property(gen_input, |_cx, (w, h, count, ops, idxs, zones, dxs, dys)| {
        let wm = WmEngine::new();
        let area = WmRect::new(0.0, 26.0, w as f64, h as f64);
        for i in 0..count {
            wm.open_tile("terminal".into(), format!("W{i}"), None, area).unwrap();
        }

        let check_dwindle = |wm: &WmEngine| {
            let visible: Vec<WmTilePlacement> = wm
                .layout_placements(area)
                .into_iter()
                .filter(|p| !p.minimized && !p.hidden && !p.floating_chrome)
                .collect();
            for p in &visible {
                assert!(
                    area.contains_rect(p.rect),
                    "tile {} rect {:?} escaped area {:?}",
                    p.id,
                    p.rect,
                    area
                );
                assert!(
                    p.rect.w >= FLOATING_MIN_WIDTH - 0.5 && p.rect.h >= FLOATING_MIN_HEIGHT - 0.5,
                    "tile {} shrunk below 160x100: {:?}",
                    p.id,
                    p.rect
                );
            }
            for i in 0..visible.len() {
                for j in (i + 1)..visible.len() {
                    let overlap = rect_intersection_area(visible[i].rect, visible[j].rect);
                    assert!(
                        overlap < 0.01,
                        "overlapping dwindle tiles {} {:?} and {} {:?} (overlap={})",
                        visible[i].id,
                        visible[i].rect,
                        visible[j].id,
                        visible[j].rect,
                        overlap
                    );
                }
            }
        };

        check_dwindle(&wm);

        for (step_idx, op) in ops.into_iter().enumerate() {
            let idx = idxs[step_idx];
            let zone_u8 = zones[step_idx];
            let dx_i = dxs[step_idx];
            let dy_i = dys[step_idx];
            match op {
                0 | 1 => {
                    let visible: Vec<WmTilePlacement> = wm
                        .layout_placements(area)
                        .into_iter()
                        .filter(|p| !p.minimized && !p.hidden && !p.floating_chrome)
                        .collect();
                    if visible.len() >= 2 {
                        let src = &visible[idx as usize % visible.len()];
                        let dst = &visible[(idx as usize + 1) % visible.len()];
                        let (cx, cy) = zone_point(dst.rect, zone_u8);
                        let _ = wm.commit_tile_drop(src.id.clone(), cx, cy, area);
                    }
                }
                2 => {
                    let dir = match idx % 4 {
                        0 => WmDirection::Left,
                        1 => WmDirection::Right,
                        2 => WmDirection::Up,
                        _ => WmDirection::Down,
                    };
                    let _ = wm.move_direction_structural(dir, area);
                }
                3 => {
                    let divs = wm.tiled_dividers(area);
                    if !divs.is_empty() {
                        let div = &divs[idx as usize % divs.len()];
                        let ratio = 0.15 + ((zone_u8 as f64) / 4.0) * 0.70;
                        let _ = wm.set_divider_ratio(div.split_id.clone(), ratio, area);
                    }
                }
                4 => {
                    let visible: Vec<WmTilePlacement> = wm
                        .layout_placements(area)
                        .into_iter()
                        .filter(|p| !p.minimized && !p.hidden && !p.floating_chrome)
                        .collect();
                    if !visible.is_empty() {
                        let p = &visible[idx as usize % visible.len()];
                        let cx = p.rect.x + ((zone_u8 % 2) as f64 * p.rect.w * 0.8 + 4.0);
                        let cy = p.rect.y + (((zone_u8 / 2) % 2) as f64 * p.rect.h * 0.8 + 4.0);
                        if let Some(corner) = wm.begin_corner_resize(p.id.clone(), cx, cy, area) {
                            let _ = wm.update_corner_resize(
                                p.id.clone(),
                                corner,
                                dx_i as f64,
                                dy_i as f64,
                                area,
                            );
                            wm.end_corner_resize();
                        }
                    }
                }
                _ => {
                    let _ = wm.resize_focused_pixels(dx_i as f64, dy_i as f64, area);
                }
            }
            check_dwindle(&wm);
        }
    })
    .check();
}

#[tear_pbt::test(runs = 250)]
fn pbt_drop_onto_self_idempotent_and_swap_reversible() {
    let gen_input = (
        gens::u8_range(2..=6),
        gens::u8_range(0..=5),
        gens::u8_range(0..=5),
        gens::u8_range(0..=4),
    );

    property(gen_input, |_cx, (count, a_idx, b_idx, self_zone)| {
        let wm = WmEngine::new();
        let area = WmRect::new(0.0, 26.0, 1280.0, 840.0);
        let mut ids = Vec::new();
        for i in 0..count {
            ids.push(wm.open_tile("web".into(), format!("P{i}"), None, area).unwrap());
        }

        let before: HashMap<String, WmRect> = wm
            .layout_placements(area)
            .into_iter()
            .map(|p| (p.id, p.rect))
            .collect();

        let src_id = &ids[a_idx as usize % ids.len()];
        let dst_id = &ids[(a_idx as usize + 1 + (b_idx as usize % (ids.len() - 1))) % ids.len()];

        // 1. Dropping onto self is a strict no-op
        let src_rect = before[src_id];
        let (sx, sy) = zone_point(src_rect, self_zone);
        assert!(wm.preview_tile_drop(src_id.clone(), sx, sy, area).is_none());
        assert!(!wm.commit_tile_drop(src_id.clone(), sx, sy, area));
        let after_self: HashMap<String, WmRect> = wm
            .layout_placements(area)
            .into_iter()
            .map(|p| (p.id, p.rect))
            .collect();
        assert_eq!(before, after_self);

        // 2. Swap(src, dst) followed by Swap(src, dst) restores exact original rects
        let dst_rect = before[dst_id];
        assert!(wm.commit_tile_drop(src_id.clone(), dst_rect.mid_x(), dst_rect.mid_y(), area));
        let mid: HashMap<String, WmRect> = wm
            .layout_placements(area)
            .into_iter()
            .map(|p| (p.id, p.rect))
            .collect();
        assert_eq!(mid[src_id], before[dst_id]);
        assert_eq!(mid[dst_id], before[src_id]);

        let dst_now = mid[dst_id];
        assert!(wm.commit_tile_drop(src_id.clone(), dst_now.mid_x(), dst_now.mid_y(), area));
        let after_roundtrip: HashMap<String, WmRect> = wm
            .layout_placements(area)
            .into_iter()
            .map(|p| (p.id, p.rect))
            .collect();
        assert_eq!(before, after_roundtrip);
    })
    .check();
}

#[tear_pbt::test(runs = 250)]
fn pbt_floating_corner_resize_and_scrolling_reorder_invariants() {
    let gen_input = (
        gens::u8_range(2..=6),
        gens::u8_range(0..=3),
        gens::i32_range(-400..=400),
        gens::i32_range(-400..=400),
        gens::u8_range(0..=5),
        gens::u8_range(0..=5),
    );

    property(gen_input, |_cx, (count, corner_u8, dx_i, dy_i, drag_idx, target_idx)| {
        let wm = WmEngine::new();
        let area = WmRect::new(0.0, 26.0, 1200.0, 820.0);
        let mut ids = Vec::new();
        for i in 0..count {
            ids.push(wm.open_tile("notes".into(), format!("N{i}"), None, area).unwrap());
        }

        // 1. Floating all-4-corners resize keeps frame strictly inside area & >= 160x100
        wm.set_layout(WmLayoutMode::Floating, area);
        let corner = match corner_u8 {
            0 => WmCorner::TopLeft,
            1 => WmCorner::TopRight,
            2 => WmCorner::BottomLeft,
            _ => WmCorner::BottomRight,
        };
        let fid = ids[0].clone();
        assert!(wm.update_corner_resize(fid.clone(), corner, dx_i as f64, dy_i as f64, area));
        wm.end_corner_resize();
        let placed = wm
            .layout_placements(area)
            .into_iter()
            .find(|p| p.id == fid)
            .unwrap();
        assert!(area.contains_rect(placed.rect));
        assert!(placed.rect.y >= area.y + FLOATING_TITLEBAR_HEIGHT - 0.5);
        assert!(placed.rect.w >= FLOATING_MIN_WIDTH - 0.5);
        assert!(placed.rect.h >= FLOATING_MIN_HEIGHT - 0.5);

        // 2. Scrolling reorder preserves exact set of tile IDs and places dragged tile at target index
        wm.set_layout(WmLayoutMode::Scrolling, area);
        let src_pos = drag_idx as usize % ids.len();
        let dst_pos = target_idx as usize % ids.len();
        let dragged = ids[src_pos].clone();
        let changed = wm.reorder_scrolling_tile(dragged.clone(), dst_pos as u32);
        assert_eq!(changed, src_pos != dst_pos);
        let ordered: Vec<String> = wm
            .snapshot()
            .workspaces[0]
            .tiles
            .iter()
            .map(|t| t.id.clone())
            .collect();
        assert_eq!(ordered.len(), ids.len());
        assert_eq!(ordered[dst_pos], dragged);
        if changed {
            assert_eq!(
                wm.snapshot().workspaces[0].focused_tile_id.as_deref(),
                Some(dragged.as_str())
            );
        }
    })
    .check();
}
