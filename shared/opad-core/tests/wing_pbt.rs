use opad_core::wing::*;
use std::collections::HashSet;
use tear_pbt::prelude::*;

#[tear_pbt::test(runs = 200)]
fn pbt_ogc1_aead_roundtrip_and_tamper_rejection() {
    let gen_input = (
        gens::u32_range(0..=10_000),
        gens::u32_range(0..=100_000),
        gens::i32_range(-500..=500),
        gens::i32_range(-500..=500),
        gens::u32_range(0..=16),
        gens::u8_range(0..=5),
    );
    property(gen_input, |_cx, (seq, ts_ms, dx_i, dy_i, epoch, secret_idx)| {
        let secrets = [
            "secret-alpha-01",
            "flight-usb-c-link",
            "hotspot-wing-99",
            "lan-mdns-key",
            "tailscale-fallback",
            "ephemeral-pair-token",
        ];
        let keys = wing_derive_lan_keys(secrets[secret_idx as usize].to_string()).unwrap();
        let ev = WingControlEvent {
            dx: dx_i as f32 * 0.25,
            dy: dy_i as f32 * 0.25,
            ..WingControlEvent::empty(WingMsgType::PointerRel, seq, ts_ms)
        };
        let wire = wing_encode_packet(ev.clone(), Some(keys.clone()), epoch).unwrap();
        let win = WingReplayWindow::new(256);

        // Single-bit tamper in ciphertext or tag MUST fail and MUST NOT poison replay window
        let mut tampered = wire.clone();
        let flip_idx = OGC1_HEADER_SIZE + OGC1_NONCE_SIZE + ((seq as usize) % (tampered.len() - OGC1_HEADER_SIZE - OGC1_NONCE_SIZE));
        tampered[flip_idx] ^= 0x01;
        assert!(wing_decode_packet(tampered, Some(keys.clone()), true, Some(win.clone())).is_err());

        // Original packet still decodes cleanly
        let decoded = wing_decode_packet(wire.clone(), Some(keys.clone()), true, Some(win.clone())).unwrap();
        assert!(decoded.was_encrypted);
        assert_eq!(decoded.event, ev);

        // Immediate replay MUST fail
        assert!(matches!(
            wing_decode_packet(wire, Some(keys), true, Some(win)),
            Err(WingError::ReplayDetected { .. })
        ));
    })
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_replay_window_exact_sliding_contract() {
    property(gens::vec(gens::u32_range(0..=600), 1..=80), |_cx, seqs| {
        let win = WingReplayWindow::new(256);
        let mut seen = HashSet::new();
        let mut max_seen: Option<u32> = None;

        for seq in seqs {
            let actual = win.check_and_record(seq);
            let expected = match max_seen {
                None => true,
                Some(m) if seq > m => true,
                Some(m) => {
                    let in_window = m.checked_sub(256).map_or(true, |cut| seq > cut);
                    in_window && !seen.contains(&seq)
                }
            };
            assert_eq!(actual, expected, "replay window mismatch at seq={seq}");
            if actual {
                seen.insert(seq);
                max_seen = Some(max_seen.map_or(seq, |m| m.max(seq)));
            }
        }
    })
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_multi_resolution_edge_crossing_and_cursor_bounds() {
    let gen_input = (
        gens::u32_range(360..=2800),
        gens::u32_range(600..=2200),
        gens::u32_range(360..=2600),
        gens::u32_range(600..=2200),
        gens::bool(),
        gens::i32_range(-100..=100),
        gens::vec(gens::i32_range(-600..=600), 1..=25),
        gens::vec(gens::i32_range(-600..=600), 1..=25),
    );
    property(
        gen_input,
        |_cx, (hw, hh, ww, wh, wing_on_left, off_pct, dxs, dys)| {
            let arrangement = if wing_on_left {
                WingArrangement::WingOnLeft
            } else {
                WingArrangement::WingOnRight
            };
            let layout = WingDeskLayout {
                host_display: WingDisplayRect {
                    name: "Host".to_string(),
                    width: hw as f64,
                    height: hh as f64,
                    scale: 2.0,
                },
                wing_display: WingDisplayRect {
                    name: "Wing".to_string(),
                    width: ww as f64,
                    height: wh as f64,
                    scale: 2.0,
                },
                arrangement,
                vertical_offset: off_pct as f64 / 100.0,
            };

            // Instant 0 ms crossing at the shared host edge
            let (edge_x, push_dx) = match arrangement {
                WingArrangement::WingOnRight => ((hw - 1) as f64, 1.0),
                WingArrangement::WingOnLeft => (0.0, -1.0),
            };
            let cross = wing_check_edge_crossing(layout.clone(), edge_x, (hh as f64) * 0.5, push_dx, 0.0)
                .expect("pushing past shared edge must cross with 0 ms friction");
            assert_eq!(cross.to_monitor, WingMonitor::Wing);
            assert!((0.0..=1.0).contains(&cross.normalized_pos));

            let tracker = WingCursorTracker::new(layout);
            let start = tracker.enter_wing(cross.normalized_pos);
            assert!(start.x >= 0.0 && start.x <= (ww - 1) as f64);
            assert!(start.y >= 0.0 && start.y <= (wh - 1) as f64);

            for (dx, dy) in dxs.into_iter().zip(dys.into_iter()) {
                let step = tracker.step_remote_cursor(dx as f64, dy as f64);
                assert!(step.x.is_finite() && step.y.is_finite());
                assert!(step.x >= 0.0 && step.x <= (ww - 1) as f64);
                assert!(step.y >= 0.0 && step.y <= (wh - 1) as f64);
                if let Some(back) = step.crossing {
                    assert_eq!(back.to_monitor, WingMonitor::Host);
                    assert!((0.0..=1.0).contains(&back.normalized_pos));
                }
            }
        },
    )
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_fsm_zero_cursor_trap_across_arbitrary_event_sequences() {
    // Ops: 0=connect, 1=enter_wing, 2=pong, 3=watchdog_advance(50ms),
    //      4=watchdog_stale(500ms), 5=panic_chord, 6=host_touch, 7=background_lock, 8=disconnect
    property(gens::vec(gens::u8_range(0..=8), 1..=60), |_cx, ops| {
        let fsm = WingSessionFsm::new(400);
        let mut now: u64 = 10_000;
        for op in ops {
            match op {
                0 => {
                    now += 10;
                    let a = fsm.on_connected(now);
                    assert_eq!(a.active_monitor, WingMonitor::Host);
                }
                1 => {
                    now += 10;
                    let a = fsm.on_enter_wing(now);
                    if a.state != WingSessionState::ActiveOnWing {
                        assert_eq!(a.active_monitor, WingMonitor::Host);
                    }
                }
                2 => {
                    now += 15;
                    fsm.on_pong(now);
                }
                3 => {
                    now += 50;
                    let _ = fsm.on_watchdog_tick(now);
                }
                4 => {
                    now += 500;
                    let a = fsm.on_watchdog_tick(now);
                    assert_eq!(
                        a.active_monitor,
                        WingMonitor::Host,
                        "cursor must NEVER stay on Wing past 400ms watchdog"
                    );
                }
                5 => {
                    let a = fsm.on_escape(WingEscapeReason::PanicChord);
                    assert_eq!(a.active_monitor, WingMonitor::Host);
                    assert!(a.emit_release_all);
                }
                6 => {
                    let a = fsm.on_escape(WingEscapeReason::HostTouch);
                    assert_eq!(a.active_monitor, WingMonitor::Host);
                    assert!(a.emit_release_all);
                }
                7 => {
                    let a = fsm.on_escape(WingEscapeReason::AppBackgroundOrLock);
                    assert_eq!(a.active_monitor, WingMonitor::Host);
                    assert!(a.emit_release_all);
                }
                _ => {
                    let a = fsm.on_disconnected(WingEscapeReason::SocketError);
                    assert_eq!(a.active_monitor, WingMonitor::Host);
                    assert!(a.emit_release_all);
                }
            }
            // Global invariant: active_monitor == Wing iff state == ActiveOnWing
            assert_eq!(
                fsm.active_monitor() == WingMonitor::Wing,
                fsm.state() == WingSessionState::ActiveOnWing
            );
        }
    })
    .check();
}

#[tear_pbt::test(runs = 250)]
fn pbt_auto_pair_never_trusts_unknown_public_lan_ips() {
    let gen_input = (
        gens::u8_range(0..=255),
        gens::u8_range(0..=255),
        gens::u8_range(0..=255),
        gens::u8_range(0..=255),
        gens::u8_range(0..=3),
    );
    property(gen_input, |_cx, (a, b, c, d, t)| {
        let ip = format!("{a}.{b}.{c}.{d}");
        let is_cgnat = a == 100 && (64..=127).contains(&b);
        assert_eq!(wing_is_tailscale_ipv4(ip.clone()), is_cgnat);
        let is_rndis = a == 192 && b == 168 && c == 42;
        let transport = match t {
            0 => WingTransportKind::SharedLan,
            1 => WingTransportKind::LocalHotspot,
            2 => WingTransportKind::Tailscale,
            _ => WingTransportKind::Other,
        };
        let auto = wing_should_auto_pair(transport, ip, false);
        assert_eq!(auto, is_cgnat || is_rndis);
    })
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_msg_key_atomic_modifiers_and_legacy_3byte_compat() {
    let gen_input = (
        gens::u32_range(1..=10_000),
        gens::u32_range(0..=100_000),
        gens::u16_range(0..=512),
        gens::u8_range(0..=2),
        gens::u32_range(0..=u32::MAX),
        gens::bool(),
    );
    property(
        gen_input,
        |_cx, (seq, ts_ms, keycode, state, depressed, use_aead)| {
            let keys = wing_derive_lan_keys("pbt-key-secret".to_string()).unwrap();
            let ev = WingControlEvent {
                keycode,
                state,
                depressed,
                modifiers: (depressed & 0xFFFF) as u16,
                ..WingControlEvent::empty(WingMsgType::Key, seq, ts_ms)
            };
            let wire = wing_encode_packet(
                ev.clone(),
                if use_aead { Some(keys.clone()) } else { None },
                1,
            )
            .unwrap();
            if !use_aead {
                assert_eq!(wire.len(), OGC1_HEADER_SIZE + 7);
            }
            let dec = wing_decode_packet(
                wire,
                if use_aead { Some(keys) } else { None },
                use_aead,
                None,
            )
            .unwrap();
            assert_eq!(dec.event.keycode, keycode);
            assert_eq!(dec.event.state, state);
            assert_eq!(dec.event.depressed, depressed);
            assert_eq!(dec.event.modifiers, (depressed & 0xFFFF) as u16);

            // Legacy 3-byte plaintext MSG_KEY packet must always decode with zero modifiers
            let mut legacy = vec![0u8; OGC1_HEADER_SIZE + 3];
            legacy[0..4].copy_from_slice(&OGC1_MAGIC);
            legacy[4] = OGC1_VERSION;
            legacy[6] = WingMsgType::Key.wire_code();
            legacy[8..12].copy_from_slice(&seq.to_be_bytes());
            legacy[12..16].copy_from_slice(&ts_ms.to_be_bytes());
            legacy[16..18].copy_from_slice(&keycode.to_be_bytes());
            legacy[18] = state;
            let dec_legacy = wing_decode_packet(legacy, None, false, None).unwrap();
            assert_eq!(dec_legacy.event.keycode, keycode);
            assert_eq!(dec_legacy.event.state, state);
            assert_eq!(dec_legacy.event.depressed, 0);
            assert_eq!(dec_legacy.event.modifiers, 0);
        },
    )
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_pointer_velocity_curve_monotonic_symmetric_and_bounded() {
    let gen_input = (
        gens::u32_range(1..=400),
        gens::u32_range(1..=400),
        gens::u32_range(1..=60),
        gens::u32_range(10..=40),
        gens::u32_range(10..=40),
    );
    property(
        gen_input,
        |_cx, (d_a, d_b, dt_ms_u, hs_ten, ws_ten)| {
            let host_scale = hs_ten as f64 / 10.0;
            let wing_scale = ws_ten as f64 / 10.0;
            let dt_ms = dt_ms_u as f64;
            let small = d_a.min(d_b) as f64 * 0.25;
            let large = d_a.max(d_b) as f64 * 0.25;

            let out_s = wing_scale_pointer_delta(small, 0.0, host_scale, wing_scale, dt_ms);
            let out_l = wing_scale_pointer_delta(large, 0.0, host_scale, wing_scale, dt_ms);
            let out_neg = wing_scale_pointer_delta(-large, -small, host_scale, wing_scale, dt_ms);
            let out_pos = wing_scale_pointer_delta(large, small, host_scale, wing_scale, dt_ms);

            assert!(out_s.x.is_finite() && out_s.y.is_finite());
            assert!(out_l.x.is_finite() && out_l.y.is_finite());
            assert!(out_s.x > 0.0);
            assert!(out_l.x >= out_s.x);
            if large > small {
                assert!(out_l.x > out_s.x, "velocity curve must be strictly monotonic");
                assert!(
                    (out_l.x / large) >= (out_s.x / small) - 1e-12,
                    "gain must be non-decreasing with speed"
                );
            }
            // Odd symmetry across quadrants
            assert!((out_neg.x + out_pos.x).abs() < 1e-9);
            assert!((out_neg.y + out_pos.y).abs() < 1e-9);
            // Gain bounded strictly within [0.60, 2.75] * (wing_scale / host_scale)
            let ratio = wing_scale / host_scale;
            let eff_gain = out_l.x / large;
            assert!(eff_gain >= 0.60 * ratio - 1e-9);
            assert!(eff_gain <= 2.75 * ratio + 1e-9);
        },
    )
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_authoritative_normalized_cursor_zero_drift_roundtrip() {
    let gen_input = (
        gens::u32_range(360..=2800),
        gens::u32_range(400..=2400),
        gens::u32_range(10..=40),
        gens::u32_range(10..=40),
        gens::bool(),
        gens::vec(gens::i32_range(-120..=120), 1..=25),
        gens::vec(gens::i32_range(-120..=120), 1..=25),
    );
    property(
        gen_input,
        |_cx, (ww, wh, hs_ten, ws_ten, wing_on_left, dxs, dys)| {
            let host_scale = hs_ten as f64 / 10.0;
            let wing_scale = ws_ten as f64 / 10.0;
            let layout = WingDeskLayout {
                host_display: WingDisplayRect {
                    name: "Host".to_string(),
                    width: 1366.0,
                    height: 1024.0,
                    scale: host_scale,
                },
                wing_display: WingDisplayRect {
                    name: "Wing".to_string(),
                    width: ww as f64,
                    height: wh as f64,
                    scale: wing_scale,
                },
                arrangement: if wing_on_left {
                    WingArrangement::WingOnLeft
                } else {
                    WingArrangement::WingOnRight
                },
                vertical_offset: 0.0,
            };

            let authoritative = WingCursorTracker::new(layout.clone());
            let receiver = WingCursorTracker::new(layout);
            authoritative.enter_wing(0.5);

            for (dx, dy) in dxs.into_iter().zip(dys.into_iter()) {
                let step = authoritative.step_remote_cursor_normalized(
                    dx as f64,
                    dy as f64,
                    host_scale,
                    wing_scale,
                    16.0,
                );
                assert!(step.nx.is_finite() && step.ny.is_finite());
                assert!((0.0..=1.0).contains(&step.nx));
                assert!((0.0..=1.0).contains(&step.ny));

                // Encode through OGC1 MSG_POINTER_ABS (f32 wire) and snap receiver
                let ev = WingControlEvent {
                    nx: step.nx as f32,
                    ny: step.ny as f32,
                    ..WingControlEvent::empty(WingMsgType::PointerAbs, 1, 1)
                };
                let wire = wing_encode_packet(ev, None, 0).unwrap();
                let dec = wing_decode_packet(wire, None, false, None).unwrap();
                let snapped = receiver.set_normalized_position(dec.event.nx as f64, dec.event.ny as f64);
                assert!((snapped.x - step.x).abs() < 0.01);
                assert!((snapped.y - step.y).abs() < 0.01);
            }
        },
    )
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_lan_first_transport_ranking_beats_tailscale() {
    let gen_input = (
        gens::u8_range(1..=254),
        gens::u8_range(1..=254),
        gens::u8_range(1..=254),
        gens::u8_range(64..=127),
        gens::u8_range(1..=254),
    );
    property(gen_input, |_cx, (usb_d, hs_d, lan_d, ts_b, ts_d)| {
        let usb_ip = format!("192.168.42.{usb_d}");
        let hotspot_ip = format!("192.168.43.{hs_d}");
        let lan_ip = format!("192.168.1.{lan_d}");
        let ts_ip = format!("100.{ts_b}.0.{ts_d}");
        let other_ip = format!("203.0.113.{lan_d}");

        let ranked_ips = wing_rank_connect_addresses(vec![
            other_ip.clone(),
            ts_ip.clone(),
            lan_ip.clone(),
            hotspot_ip.clone(),
            usb_ip.clone(),
        ]);
        assert_eq!(ranked_ips, vec![usb_ip.clone(), hotspot_ip.clone(), lan_ip.clone(), ts_ip.clone(), other_ip.clone()]);

        let ranked_ifaces = wing_rank_interfaces(vec![
            WingInterfaceCandidate {
                iface_name: "wan0".to_string(),
                ip: other_ip,
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "utun4".to_string(),
                ip: ts_ip.clone(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "en0".to_string(),
                ip: lan_ip,
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "ap0".to_string(),
                ip: hotspot_ip,
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "rndis0".to_string(),
                ip: usb_ip,
                kind: WingTransportKind::Other,
                priority: 0,
            },
        ]);
        let kinds: Vec<WingTransportKind> = ranked_ifaces.iter().map(|c| c.kind).collect();
        let prios: Vec<u32> = ranked_ifaces.iter().map(|c| c.priority).collect();
        assert_eq!(
            kinds,
            vec![
                WingTransportKind::UsbTether,
                WingTransportKind::LocalHotspot,
                WingTransportKind::SharedLan,
                WingTransportKind::Tailscale,
                WingTransportKind::Other,
            ]
        );
        assert_eq!(prios, vec![10, 20, 30, 40, 100]);

        // Tailscale auto-pair trust stays intact
        assert!(wing_should_auto_pair(WingTransportKind::Tailscale, ts_ip, false));
    })
    .check();
}

#[tear_pbt::test(runs = 200)]
fn pbt_continuity_control_envelopes_json_roundtrip() {
    use std::collections::HashMap;

    let gen_input = (
        gens::u8_range(0..=31),
        gens::i32_range(-100..=100),
        gens::u64_range(0..=1_000_000),
        gens::u64_range(0..=10_000_000),
        gens::u8_range(0..=4),
    );
    property(
        gen_input,
        |_cx, (flags, align_pct, seed, started_at, shape_idx)| {
            let on_left = (flags & 1) != 0;
            let ss_active = (flags & 2) != 0;
            let is_dark = (flags & 4) != 0;
            let anim = (flags & 8) != 0;
            let locked = (flags & 16) != 0;
            let shapes = ["arrow", "ibeam", "pointer", "resize_ew", "resize_ns"];
            let effects = ["matrix", "starfield", "plasma", "minimal", "clock"];
            let layout_env = WingControlEnvelope::LayoutSync {
                arrangement: if on_left {
                    WingArrangement::WingOnLeft
                } else {
                    WingArrangement::WingOnRight
                },
                vertical_align: align_pct as f64 / 100.0,
            };
            let ss_env = WingControlEnvelope::ScreensaverSync {
                active: ss_active,
                effect: effects[shape_idx as usize].to_string(),
                seed,
                started_at_ms: started_at,
            };
            let mut palette = HashMap::new();
            palette.insert("background".to_string(), "#1a1b26".to_string());
            palette.insert("accent".to_string(), "#7aa2f7".to_string());
            let app_env = WingControlEnvelope::AppearanceSync {
                theme_slug: "tokyo-night".to_string(),
                theme_name: "Tokyo Night".to_string(),
                is_dark,
                palette_hex: palette,
                wallpaper_id: if anim { Some("wp-01".to_string()) } else { None },
                bar_style: if is_dark { Some("glassy".to_string()) } else { None },
                animations_enabled: Some(anim),
                locked: Some(locked),
            };
            let cur_env = WingControlEnvelope::CursorShape {
                shape: shapes[shape_idx as usize].to_string(),
            };

            for env in [layout_env, ss_env, app_env, cur_env] {
                let json = wing_encode_control_json(env.clone()).unwrap();
                let decoded = wing_decode_control_json(json).unwrap();
                assert_eq!(decoded, env);
            }
        },
    )
    .check();
}
