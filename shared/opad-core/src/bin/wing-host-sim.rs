//! Real OPad Wing Host process for Tear concurrent model tests (`--stdio`) and live
//! Android emulator E2E verification (`--listen-tcp` / `--listen-udp`).

use std::collections::HashMap;
use std::io::{self, BufRead, BufReader, Write};
use std::net::{SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use opad_core::wing::*;
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum HostCmd {
    Status,
    PairUri { secret: String, side: Option<String> },
    ThemeSync { slug: String, name: String },
    WorkspaceStrip { active_monitor: String, active_workspace: u32 },
    EnterWing { pos: f32 },
    PointerRel { dx: f32, dy: f32 },
    Button { button: u16, state: u8 },
    Key { keycode: u16, state: u8 },
    PaneThrowWeb { pane_id: String, url: String, title: String, scroll_y: f64 },
    PaneThrowPty { pane_id: String, stream_id: String, title: String, stdout: Option<String> },
    ClipboardText { text: String },
    PanicEscape,
    WatchdogTick { advance_ms: u64 },
    Disconnect,
    Quit,
}

#[derive(Serialize)]
struct HostSnapshot {
    ok: bool,
    tcp_port: u16,
    udp_port: u16,
    state: String,
    active_monitor: String,
    client_connected: bool,
    client_udp_seen: bool,
    last_theme: Option<String>,
    last_clipboard: Option<String>,
    received_leaves: u32,
    received_panes: u32,
    pairing_uri: Option<String>,
}

struct HostState {
    tcp_port: u16,
    udp_port: u16,
    secret: String,
    lan_keys: WingLanKeys,
    fsm: Arc<WingSessionFsm>,
    replay: Arc<WingReplayWindow>,
    tcp_writer: Option<TcpStream>,
    udp_sock: UdpSocket,
    client_udp_addr: Option<SocketAddr>,
    udp_seq: u32,
    now_ms: u64,
    last_theme: Option<String>,
    last_clipboard: Option<String>,
    received_leaves: u32,
    received_panes: u32,
    pairing_uri: Option<String>,
}

fn wall_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(1_000)
}

impl HostState {
    fn snapshot(&self) -> HostSnapshot {
        HostSnapshot {
            ok: true,
            tcp_port: self.tcp_port,
            udp_port: self.udp_port,
            state: format!("{:?}", self.fsm.state()),
            active_monitor: format!("{:?}", self.fsm.active_monitor()),
            client_connected: self.tcp_writer.is_some(),
            client_udp_seen: self.client_udp_addr.is_some(),
            last_theme: self.last_theme.clone(),
            last_clipboard: self.last_clipboard.clone(),
            received_leaves: self.received_leaves,
            received_panes: self.received_panes,
            pairing_uri: self.pairing_uri.clone(),
        }
    }

    fn send_tcp(&mut self, env: WingControlEnvelope) {
        if let Some(stream) = self.tcp_writer.as_mut() {
            if let Ok(json) = wing_encode_control_json(env) {
                let _ = writeln!(stream, "{json}");
                let _ = stream.flush();
            }
        }
    }

    fn send_udp(&mut self, mut ev: WingControlEvent) {
        self.udp_seq = self.udp_seq.wrapping_add(1);
        ev.seq = self.udp_seq;
        ev.ts_ms = (wall_ms() & 0xFFFF_FFFF) as u32;
        if let Some(addr) = self.client_udp_addr {
            if let Ok(wire) = wing_encode_packet(ev, Some(self.lan_keys.clone()), 0) {
                let _ = self.udp_sock.send_to(&wire, addr);
            }
        }
    }
}

fn main() {
    let mut tcp_port: u16 = 0;
    let mut udp_port: u16 = 0;
    let mut secret = "opad-wing-sim-secret".to_string();
    let args: Vec<String> = std::env::args().collect();
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--tcp-port" if i + 1 < args.len() => {
                tcp_port = args[i + 1].parse().unwrap_or(0);
                i += 2;
            }
            "--udp-port" if i + 1 < args.len() => {
                udp_port = args[i + 1].parse().unwrap_or(0);
                i += 2;
            }
            "--secret" if i + 1 < args.len() => {
                secret = args[i + 1].clone();
                i += 2;
            }
            _ => i += 1,
        }
    }

    let listener = TcpListener::bind(("0.0.0.0", tcp_port)).expect("bind wing host TCP");
    let bound_tcp_port = listener.local_addr().unwrap().port();
    let udp_sock = UdpSocket::bind(("0.0.0.0", udp_port)).expect("bind wing host UDP");
    let bound_udp_port = udp_sock.local_addr().unwrap().port();
    udp_sock.set_read_timeout(Some(Duration::from_millis(50))).ok();

    let lan_keys = wing_derive_lan_keys(secret.clone()).unwrap();
    let fsm = WingSessionFsm::new(400);
    fsm.start_discovery();

    let shared = Arc::new(Mutex::new(HostState {
        tcp_port: bound_tcp_port,
        udp_port: bound_udp_port,
        secret,
        lan_keys,
        fsm,
        replay: WingReplayWindow::new(256),
        tcp_writer: None,
        udp_sock: udp_sock.try_clone().unwrap(),
        client_udp_addr: None,
        udp_seq: 0,
        now_ms: wall_ms(),
        last_theme: None,
        last_clipboard: None,
        received_leaves: 0,
        received_panes: 0,
        pairing_uri: None,
    }));

    // TCP acceptor thread
    {
        let shared = Arc::clone(&shared);
        thread::spawn(move || {
            for incoming in listener.incoming().flatten() {
                let _ = incoming.set_nodelay(true);
                let reader_stream = match incoming.try_clone() {
                    Ok(s) => s,
                    Err(_) => continue,
                };
                {
                    let mut st = shared.lock().unwrap();
                    st.now_ms = wall_ms();
                    st.fsm.on_connected(st.now_ms);
                    st.tcp_writer = Some(incoming);
                    st.send_tcp(WingControlEnvelope::Hello {
                        device_name: "iPad Pro".to_string(),
                        os: "ipados".to_string(),
                        width: 1366,
                        height: 1024,
                        scale: 2.0,
                        mode: "host".to_string(),
                    });
                }
                let shared_r = Arc::clone(&shared);
                thread::spawn(move || {
                    let reader = BufReader::new(reader_stream);
                    for line in reader.lines().map_while(Result::ok) {
                        if let Ok(env) = wing_decode_control_json(line) {
                            let mut st = shared_r.lock().unwrap();
                            match env {
                                WingControlEnvelope::ClipboardSync { text, .. } => {
                                    st.last_clipboard = text;
                                }
                                WingControlEnvelope::PaneThrow { .. } => {
                                    st.received_panes += 1;
                                }
                                WingControlEnvelope::ReleaseAll { .. } => {
                                    st.fsm.on_escape(WingEscapeReason::RemoteLeave);
                                }
                                WingControlEnvelope::Disconnect { .. } => {
                                    st.tcp_writer = None;
                                    st.fsm.on_disconnected(WingEscapeReason::ManualDisconnect);
                                }
                                _ => {}
                            }
                        }
                    }
                    let mut st = shared_r.lock().unwrap();
                    st.tcp_writer = None;
                    st.fsm.on_disconnected(WingEscapeReason::SocketError);
                });
            }
        });
    }

    // UDP receiver thread (responds to PING with PONG and processes LEAVE/RELEASE_ALL)
    {
        let shared = Arc::clone(&shared);
        thread::spawn(move || {
            let mut buf = [0u8; 1024];
            loop {
                match udp_sock.recv_from(&mut buf) {
                    Ok((n, src)) => {
                        let raw = buf[..n].to_vec();
                        let mut st = shared.lock().unwrap();
                        if let Ok(dec) = wing_decode_packet(
                            raw,
                            Some(st.lan_keys.clone()),
                            true,
                            Some(st.replay.clone()),
                        ) {
                            st.client_udp_addr = Some(src);
                            st.now_ms = wall_ms();
                            st.fsm.on_pong(st.now_ms);
                            match dec.event.msg_type {
                                WingMsgType::Ping => {
                                    let pong = WingControlEvent {
                                        nonce_val: dec.event.nonce_val,
                                        ..WingControlEvent::empty(WingMsgType::Pong, 0, 0)
                                    };
                                    st.send_udp(pong);
                                }
                                WingMsgType::Leave | WingMsgType::ReleaseAll => {
                                    st.received_leaves += 1;
                                    st.fsm.on_escape(WingEscapeReason::RemoteLeave);
                                }
                                _ => {}
                            }
                        }
                    }
                    Err(_) => continue,
                }
            }
        });
    }

    // Announce readiness with bound ports on stdout line 1
    {
        let st = shared.lock().unwrap();
        println!("{}", serde_json::to_string(&st.snapshot()).unwrap());
        let _ = io::stdout().flush();
    }

    // Stdio JSON-line command loop
    let stdin = io::stdin();
    for line in stdin.lock().lines().map_while(Result::ok) {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let cmd: HostCmd = match serde_json::from_str(trimmed) {
            Ok(c) => c,
            Err(e) => {
                println!(r#"{{"ok":false,"error":"{}"}}"#, e.to_string().replace('"', "'"));
                let _ = io::stdout().flush();
                continue;
            }
        };
        let mut should_quit = false;
        let snap = {
            let mut st = shared.lock().unwrap();
            match cmd {
                HostCmd::Status => {}
                HostCmd::PairUri { secret: sec, side } => {
                    if let Ok(keys) = wing_derive_lan_keys(sec.clone()) {
                        st.secret = sec.clone();
                        st.lan_keys = keys;
                        st.replay.reset();
                        let arrangement = if side.as_deref() == Some("left") {
                            WingArrangement::WingOnLeft
                        } else {
                            WingArrangement::WingOnRight
                        };
                        let payload = WingPairingPayload {
                            version: 1,
                            device_name: "iPad Pro".to_string(),
                            host_ips: vec!["127.0.0.1".to_string()],
                            tcp_port: st.tcp_port,
                            udp_port: st.udp_port,
                            secret: sec.clone(),
                            arrangement,
                            confirm_code: wing_pairing_confirm_code(sec),
                        };
                        st.pairing_uri = wing_encode_pairing_uri(payload).ok();
                    }
                }
                HostCmd::ThemeSync { slug, name } => {
                    let mut pal = HashMap::new();
                    pal.insert("background".to_string(), "#1a1b26".to_string());
                    pal.insert("accent".to_string(), "#7aa2f7".to_string());
                    st.last_theme = Some(slug.clone());
                    st.send_tcp(WingControlEnvelope::ThemeSync {
                        slug,
                        name,
                        is_dark: true,
                        palette_hex: pal,
                    });
                }
                HostCmd::WorkspaceStrip {
                    active_monitor,
                    active_workspace,
                } => {
                    let mon = if active_monitor.eq_ignore_ascii_case("wing") {
                        WingMonitor::Wing
                    } else {
                        WingMonitor::Host
                    };
                    st.send_tcp(WingControlEnvelope::WorkspaceStripSync {
                        host_workspaces: vec![1, 2, 3],
                        wing_workspaces: vec![4, 5],
                        active_workspace,
                        active_monitor: mon,
                    });
                }
                HostCmd::EnterWing { pos } => {
                    st.now_ms = wall_ms();
                    st.fsm.on_pong(st.now_ms);
                    let act = st.fsm.on_enter_wing(st.now_ms);
                    if act.active_monitor == WingMonitor::Wing {
                        let ev = WingControlEvent {
                            edge: Some(WingEdge::Left),
                            pos,
                            ..WingControlEvent::empty(WingMsgType::Enter, 0, 0)
                        };
                        st.send_udp(ev);
                    }
                }
                HostCmd::PointerRel { dx, dy } => {
                    let ev = WingControlEvent {
                        dx,
                        dy,
                        ..WingControlEvent::empty(WingMsgType::PointerRel, 0, 0)
                    };
                    st.send_udp(ev);
                }
                HostCmd::Button { button, state } => {
                    let ev = WingControlEvent {
                        button,
                        state,
                        ..WingControlEvent::empty(WingMsgType::Button, 0, 0)
                    };
                    st.send_udp(ev);
                }
                HostCmd::Key { keycode, state } => {
                    let ev = WingControlEvent {
                        keycode,
                        state,
                        ..WingControlEvent::empty(WingMsgType::Key, 0, 0)
                    };
                    st.send_udp(ev);
                }
                HostCmd::PaneThrowWeb {
                    pane_id,
                    url,
                    title,
                    scroll_y,
                } => {
                    st.send_tcp(WingControlEnvelope::PaneThrow {
                        pane_id,
                        target_monitor: WingMonitor::Wing,
                        target_workspace: Some(4),
                        payload: WingPanePayload::Web {
                            url,
                            scroll_x: 0.0,
                            scroll_y,
                            title,
                            desktop_mode: true,
                            shields_enabled: true,
                        },
                        start_drag: false,
                        drop_norm_y: None,
                    });
                }
                HostCmd::PaneThrowPty {
                    pane_id,
                    stream_id,
                    title,
                    stdout,
                } => {
                    st.send_tcp(WingControlEnvelope::PaneThrow {
                        pane_id,
                        target_monitor: WingMonitor::Wing,
                        target_workspace: Some(4),
                        payload: WingPanePayload::Terminal {
                            mode: WingTerminalMode::PtyProxy,
                            host: None,
                            user: None,
                            port: None,
                            attach_cmd: None,
                            cwd: Some("/home/user/opad".to_string()),
                            pty_stream_id: Some(stream_id.clone()),
                            title,
                        },
                        start_drag: false,
                        drop_norm_y: None,
                    });
                    if let Some(out) = stdout {
                        st.send_tcp(WingControlEnvelope::PtyFrame {
                            stream_id,
                            kind: WingPtyFrameKind::Stdout,
                            data_base64: Some(wing_base64_encode(out.into_bytes())),
                            cols: None,
                            rows: None,
                        });
                    }
                }
                HostCmd::ClipboardText { text } => {
                    let hash = wing_sha256_hex(text.as_bytes().to_vec());
                    st.last_clipboard = Some(text.clone());
                    st.send_tcp(WingControlEnvelope::ClipboardSync {
                        mime_type: "text/plain".to_string(),
                        text: Some(text),
                        bytes_base64: None,
                        sha256_hex: hash,
                        timestamp_ms: wall_ms(),
                    });
                }
                HostCmd::PanicEscape => {
                    st.fsm.on_escape(WingEscapeReason::PanicChord);
                    st.send_udp(WingControlEvent::empty(WingMsgType::ReleaseAll, 0, 0));
                    st.send_tcp(WingControlEnvelope::ReleaseAll {
                        reason: "panic_chord".to_string(),
                    });
                }
                HostCmd::WatchdogTick { advance_ms } => {
                    st.now_ms = st.now_ms.saturating_add(advance_ms);
                    let act = st.fsm.on_watchdog_tick(st.now_ms);
                    if act.emit_release_all {
                        st.send_udp(WingControlEvent::empty(WingMsgType::ReleaseAll, 0, 0));
                        st.send_tcp(WingControlEnvelope::ReleaseAll {
                            reason: "watchdog_timeout".to_string(),
                        });
                    }
                }
                HostCmd::Disconnect => {
                    st.send_tcp(WingControlEnvelope::Disconnect {
                        reason: "host_disconnect".to_string(),
                    });
                    st.tcp_writer = None;
                    st.client_udp_addr = None;
                    st.fsm.on_disconnected(WingEscapeReason::ManualDisconnect);
                }
                HostCmd::Quit => {
                    should_quit = true;
                }
            }
            st.snapshot()
        };
        println!("{}", serde_json::to_string(&snap).unwrap());
        let _ = io::stdout().flush();
        if should_quit {
            break;
        }
    }
}
