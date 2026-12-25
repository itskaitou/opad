use opad_core::bar::*;
use opad_core::dock::*;
use opad_core::plugins::*;
use opad_core::shell_json::*;
use opad_core::themes::*;
use opad_core::wm::*;
use opad_core::workspace_preview::*;

fn fold_inner_area() -> WmRect {
    WmRect::new(0.0, 26.0, 960.0, 1020.0)
}

fn ipad_area() -> WmRect {
    WmRect::new(0.0, 26.0, 1194.0, 808.0)
}

#[test]
fn contract_floating_cascade_wraps_modulo_4() {
    let a = ipad_area();
    let f0 = floating_open_frame(a, 0);
    let f1 = floating_open_frame(a, 1);
    let f4 = floating_open_frame(a, 4);
    assert_eq!(f1.x - f0.x, FLOATING_CASCADE_STEP);
    assert_eq!(f1.y - f0.y, FLOATING_CASCADE_STEP);
    assert_eq!(f0, f4, "cascade index must wrap modulo 4");
}

#[test]
fn contract_floating_lone_share_recenters_when_over_80_percent() {
    let a = ipad_area();
    let lone = WmRect::new(a.x, a.y, a.w * 0.9, a.h * 0.9);
    let floated = floating_from_tiled_spot(lone, a, 0);
    assert_eq!(floated, floating_open_frame(a, 0));
}

#[test]
fn contract_floating_in_place_inset_keeps_spot_lowered_by_titlebar() {
    let a = ipad_area();
    let half = WmRect::new(a.x, a.y, a.w * 0.5, a.h);
    let floated = floating_from_tiled_spot(half, a, 0);
    assert_eq!(floated.x, half.x + FLOATING_IN_PLACE_INSET);
    assert_eq!(
        floated.y,
        half.y + FLOATING_IN_PLACE_INSET + FLOATING_TITLEBAR_HEIGHT
    );
    assert_eq!(floated.w, half.w - FLOATING_IN_PLACE_INSET * 2.0);
}

#[test]
fn contract_monocle_keeps_pinned_popout_only_and_fullscreen_hides_all() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let _t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
    let t2 = wm.open_tile("web".into(), "Pop".into(), None, a).unwrap();
    let t3 = wm.open_tile("notes".into(), "Pin".into(), None, a).unwrap();

    // Pop out t2 (unpinned)
    assert!(wm.focus_tile(t2.clone()));
    assert!(wm.toggle_popout(a));
    // Pin t3
    assert!(wm.focus_tile(t3.clone()));
    assert!(wm.toggle_pin(a));

    // Monocle keeps pinned t3, hides unpinned popout t2
    assert!(wm.toggle_monocle());
    let mono = wm.layout_placements(a);
    assert!(mono.iter().any(|p| p.id == t3 && p.pinned && !p.hidden));
    assert!(!mono.iter().any(|p| p.id == t2 && !p.hidden));

    // Fullscreen hides all popouts (including pinned t3)
    assert!(wm.toggle_fullscreen());
    let fs = wm.layout_placements(a);
    assert!(!fs.iter().any(|p| p.id == t3));
    assert!(!fs.iter().any(|p| p.id == t2));
}

#[test]
fn contract_entering_floating_absorbs_popouts_and_scrolling_clears_them() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let _t1 = wm.open_tile("terminal".into(), "A".into(), None, a).unwrap();
    let t2 = wm.open_tile("notes".into(), "B".into(), None, a).unwrap();
    assert!(wm.toggle_pin(a));
    assert!(wm.snapshot().workspaces[0].tiles.iter().any(|t| t.id == t2 && t.pinned));

    // Entering Floating absorbs popout frames
    wm.set_layout(WmLayoutMode::Floating, a);
    assert!(wm.snapshot().workspaces[0].tiles.iter().all(|t| !t.pinned && !t.popped_out));
    assert_eq!(wm.layout_placements(a).len(), 2);

    // Back to Dwindle, popout again, then Scrolling clears popout
    wm.set_layout(WmLayoutMode::Dwindle, a);
    assert!(wm.focus_tile(t2.clone()));
    assert!(wm.toggle_popout(a));
    wm.set_layout(WmLayoutMode::Scrolling, a);
    assert!(wm.snapshot().workspaces[0].tiles.iter().all(|t| !t.popped_out));
}

#[test]
fn contract_scrolling_centers_focused_column_without_end_gutter() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let mut ids = Vec::new();
    for i in 0..4 {
        ids.push(wm.open_tile("terminal".into(), format!("Col {i}"), None, a).unwrap());
    }
    wm.set_layout(WmLayoutMode::Scrolling, a);

    // Focus first column -> left edge pinned flush to area.x (no left gutter)
    wm.focus_tile(ids[0].clone());
    let p_first = wm.layout_placements(a);
    assert!((p_first[0].rect.x - a.x).abs() < 1.0);
    assert!(!p_first[0].hidden);

    // Focus last column -> right edge pinned flush to area.max_x() (no right gutter)
    wm.focus_tile(ids[3].clone());
    let p_last = wm.layout_placements(a);
    let last = p_last.iter().find(|p| p.id == ids[3]).unwrap();
    assert!((last.rect.max_x() - a.max_x()).abs() < 2.0);
    assert!(!last.hidden);
}

#[test]
fn contract_scrolling_swap_left_and_right_reorders_columns() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let t1 = wm.open_tile("terminal".into(), "First".into(), None, a).unwrap();
    let t2 = wm.open_tile("notes".into(), "Second".into(), None, a).unwrap();
    wm.set_layout(WmLayoutMode::Scrolling, a);
    wm.focus_tile(t2.clone());
    assert!(wm.swap_direction(WmDirection::Left, a));
    let p = wm.layout_placements(a);
    assert_eq!(p[0].id, t2);
    assert_eq!(p[1].id, t1);
}

#[test]
fn contract_backwards_layout_cycle_order() {
    let wm = WmEngine::new();
    let a = fold_inner_area();
    assert_eq!(wm.cycle_layout(true, a), WmLayoutMode::Scrolling);
    assert_eq!(wm.cycle_layout(true, a), WmLayoutMode::Floating);
    assert_eq!(wm.cycle_layout(true, a), WmLayoutMode::Dwindle);
}

#[test]
fn contract_closing_floating_window_skips_minimized_for_next_focus() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
    let t2 = wm.open_tile("notes".into(), "Two".into(), None, a).unwrap();
    let t3 = wm.open_tile("files".into(), "Three".into(), None, a).unwrap();
    wm.set_layout(WmLayoutMode::Floating, a);

    // Minimize t2
    wm.focus_tile(t2.clone());
    assert!(wm.toggle_minimize());
    // Focus t3 and close it -> focus should land on visible t1, NOT minimized t2
    wm.focus_tile(t3.clone());
    assert_eq!(wm.close_focused(a).as_deref(), Some(t3.as_str()));
    assert_eq!(
        wm.snapshot().workspaces[0].focused_tile_id.as_deref(),
        Some(t1.as_str())
    );
    assert!(wm.restore_minimized(t2.clone()));
    assert_eq!(
        wm.snapshot().workspaces[0].focused_tile_id.as_deref(),
        Some(t2.as_str())
    );
}

#[test]
fn contract_floating_direction_cycles_visible_windows_only() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
    let t2 = wm.open_tile("notes".into(), "Two".into(), None, a).unwrap();
    let t3 = wm.open_tile("files".into(), "Three".into(), None, a).unwrap();
    wm.set_layout(WmLayoutMode::Floating, a);

    wm.focus_tile(t2.clone());
    wm.toggle_minimize();
    wm.focus_tile(t1.clone());
    let next = wm.focus_direction(WmDirection::Right, a).unwrap();
    assert_eq!(next, t3);
}

#[test]
fn contract_close_tile_by_id_across_any_workspace() {
    let wm = WmEngine::new();
    let a = fold_inner_area();
    let t1 = wm.open_tile("terminal".into(), "WS1".into(), None, a).unwrap();
    wm.switch_workspace(3);
    assert!(wm.close_tile(t1, a));
    assert_eq!(wm.snapshot().workspaces[0].tile_count, 0);
}

#[test]
fn contract_rejects_out_of_range_workspace_switch() {
    let wm = WmEngine::new();
    assert!(wm.switch_workspace(9));
    assert_eq!(wm.active_workspace(), 9);
    assert!(!wm.switch_workspace(10));
    assert_eq!(wm.active_workspace(), 9);
}

#[test]
fn contract_toggle_popout_tuck_restores_original_bsp_slot() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let t1 = wm.open_tile("terminal".into(), "Left".into(), None, a).unwrap();
    let t2 = wm.open_tile("web".into(), "Right".into(), None, a).unwrap();
    let orig_r2 = wm.layout_placements(a).iter().find(|p| p.id == t2).unwrap().rect;

    // Pop out t2 -> floats, t1 takes full width
    assert!(wm.toggle_popout(a));
    assert!((wm.layout_placements(a).iter().find(|p| p.id == t1).unwrap().rect.w - a.w).abs() < 1.0);

    // Tuck t2 back -> restores original right-half BSP slot
    assert!(!wm.toggle_popout(a));
    let restored_r2 = wm.layout_placements(a).iter().find(|p| p.id == t2).unwrap().rect;
    assert!((restored_r2.x - orig_r2.x).abs() < 1.0);
    assert!((restored_r2.w - orig_r2.w).abs() < 1.0);
}

#[test]
fn contract_resize_focused_in_floating_mode() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let t1 = wm.open_tile("terminal".into(), "Float".into(), None, a).unwrap();
    wm.set_layout(WmLayoutMode::Floating, a);
    let before = wm.layout_placements(a)[0].rect;
    assert!(wm.resize_focused(WmDirection::Right, 100.0, a));
    let after = wm.layout_placements(a).iter().find(|p| p.id == t1).unwrap().rect;
    assert!(after.w > before.w);
}

#[test]
fn contract_workspace_preview_pipeline_from_wm_engine() {
    let wm = WmEngine::new();
    let a = fold_inner_area();
    wm.open_tile("terminal".into(), "Shell".into(), None, a);
    wm.open_tile("web".into(), "Docs".into(), Some("https://omarchy.org".into()), a);
    wm.open_tile("notes".into(), "Scratch".into(), None, a);

    let input = wm.workspace_preview_input(0, a);
    let layout = compute_workspace_preview_layout(input);
    assert_eq!(layout.workspace_id, 1);
    assert_eq!(layout.tiles.len(), 3);
    assert_eq!(layout.overflow_count, 0);
}

#[test]
fn contract_dock_left_right_top_positions_and_deduplication() {
    let b = fold_inner_area();
    let left = dock_compute_geometry(
        DockPositionMode::Left,
        DockVisibilityMode::Always,
        DockBackgroundMode::Glassy,
        5,
        true,
        false,
        false,
        b,
    );
    assert_eq!(left.strip_width, DOCK_SLOT_SIZE);
    assert_eq!(left.strip_height, 5.0 * DOCK_SLOT_SIZE);
    assert_eq!(left.origin_x, b.x + DOCK_EDGE_GAP);

    let right = dock_compute_geometry(
        DockPositionMode::Right,
        DockVisibilityMode::Always,
        DockBackgroundMode::None,
        4,
        true,
        false,
        false,
        b,
    );
    assert_eq!(right.origin_x, b.max_x() - DOCK_EDGE_GAP - DOCK_SLOT_SIZE);
    assert!(!right.shows_shelf);

    let entries = dock_build_entries(vec!["terminal".into(), "terminal".into(), "web".into()], vec![]);
    assert_eq!(entries.len(), 3, "apps + deduplicated terminal + web");
}

#[test]
fn contract_bar_positions_backgrounds_and_urgent_slots() {
    assert_eq!(bar_parse_position(Some("BOTTOM".into())), BarPositionMode::Bottom);
    assert_eq!(bar_parse_position(None), BarPositionMode::Top);
    assert_eq!(bar_parse_background(Some("opaque".into())), BarBackgroundMode::Opaque);
    assert_eq!(bar_parse_background(Some("invalid".into())), BarBackgroundMode::None);

    let slots = bar_workspace_slots(1, 1 << 1, 1 << 6, WmLayoutMode::Scrolling);
    assert_eq!(slots.len(), 6);
    assert_eq!(slots[0].opacity, 0.38);
    assert_eq!(slots[1].opacity, 1.0);
    assert!(slots[5].urgent);
    assert_eq!(slots[5].label, "7");
    assert_eq!(slots[5].opacity, 1.0);
}

#[test]
fn contract_theme_auto_detects_light_and_dark_without_mode() {
    let light_toml = r##"
background = "#ffffff"
foreground = "#111111"
accent = "#0055cc"
color0 = "#ffffff"
color1 = "#cc0000"
color2 = "#008800"
color3 = "#aa7700"
color4 = "#0055cc"
color5 = "#8800aa"
color6 = "#007788"
color7 = "#111111"
color8 = "#666666"
color9 = "#cc0000"
color10 = "#008800"
color11 = "#aa7700"
color12 = "#0055cc"
color13 = "#8800aa"
color14 = "#007788"
color15 = "#000000"
"##;
    let p = parse_theme_palette(light_toml.into()).unwrap();
    assert!(!p.is_dark);
    assert!(theme_contrast_ratio(p.fg_muted, p.bg) >= 4.5);
}

#[test]
fn contract_shell_json_roundtrips_all_mapped_fields() {
    let settings = ShellJsonSettings {
        bar_position: Some("bottom".into()),
        bar_background: Some("opaque".into()),
        bar_hidden: Some(false),
        dock_position: Some("left".into()),
        dock_visibility: Some("always".into()),
        dock_background: Some("glassy".into()),
        dock_pinned: Some(vec!["terminal".into(), "notes".into()]),
        theme: Some("catppuccin".into()),
        workspace_layout: Some("floating".into()),
        window_opacity: Some("stock".into()),
        animations_enabled: Some(true),
    };
    let json = merge_shell_json("{}".into(), settings.clone()).unwrap();
    let parsed = parse_shell_json(json).unwrap();
    assert_eq!(parsed, settings);
}

#[test]
fn contract_plugin_store_install_widget_into_array_and_object_shapes() {
    let widget_manifest = serde_json::json!({
        "slug": "test-pill",
        "name": "Test Pill",
        "kind": "widget",
        "version": "1.0.0",
        "author": "tester",
        "summary": "A test widget",
        "widget": { "name": "test-pill", "exec": "echo ok", "interval": 10 }
    })
    .to_string();

    // Array shape
    let arr_cfg = r#"{"widgets":[{"name":"other","exec":"echo 1"}]}"#.to_string();
    let res = install_plugin_into_config(arr_cfg, widget_manifest.clone()).unwrap();
    assert!(res.updated_config_json.contains("test-pill"));
    assert!(res.updated_config_json.contains("other"));

    // Object shape
    let obj_cfg = r#"{"widgets":{"telemetry":false,"items":[]}}"#.to_string();
    let res2 = install_plugin_into_config(obj_cfg, widget_manifest).unwrap();
    assert!(res2.updated_config_json.contains("\"telemetry\": false"));
    assert!(res2.updated_config_json.contains("test-pill"));
}

#[test]
fn contract_workspace_preview_scrolling_and_minimal_box_clamp() {
    let layout = compute_workspace_preview_layout(WorkspacePreviewInput {
        workspace_id: 1,
        layout_mode: "scrolling".into(),
        stage_width: 960.0,
        stage_height: 1020.0,
        tiles: vec![
            PreviewTileInput {
                id: "a".into(),
                x: 0.0,
                y: 0.0,
                w: 0.01,
                h: 0.01,
                kind: "terminal".into(),
                title: "A".into(),
                icon_key: "terminal".into(),
                focused: true,
                minimized: false,
            },
        ],
    });
    assert!(layout.tiles[0].width >= MIN_TILE_BOX_PT);
    assert!(layout.tiles[0].height >= MIN_TILE_BOX_PT);
}

#[test]
fn contract_wm_dwindle_four_direction_navigation() {
    let wm = WmEngine::new();
    let a = ipad_area();
    let t1 = wm.open_tile("terminal".into(), "TL".into(), None, a).unwrap();
    let t2 = wm.open_tile("web".into(), "R".into(), None, a).unwrap();
    let t3 = wm.open_tile("notes".into(), "BR".into(), None, a).unwrap();

    // t3 is bottom-right, up -> t2 (top-right), left -> t1 (left), down from t2 -> t3
    assert_eq!(wm.focus_direction(WmDirection::Up, a).as_deref(), Some(t2.as_str()));
    assert_eq!(wm.focus_direction(WmDirection::Down, a).as_deref(), Some(t3.as_str()));
    assert_eq!(wm.focus_direction(WmDirection::Left, a).as_deref(), Some(t1.as_str()));
    assert!(wm.focus_direction(WmDirection::Right, a).is_some());
}
