//! Real OPad Wing Client process for Tear concurrent two-process model tests (`--stdio`).
//! Connects over real loopback TCP + AEAD `OGC1` UDP to `wing-host-sim`, driving `opad_core::wing`
//! cursor tracker, replay window, held-input safety release, pane receiver, and clipboard verifier.

use std::collections::HashSet;
use std::io::{self, BufRead, BufReader, Write};
use std::net::{SocketAddr, TcpStream, UdpSocket};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use opad_core::wing::*;
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum ClientCmd {
    Status,
    Pair { uri: String },
    Ping,
    ClipboardText { text: String },
    Disconnect,
    Quit,
}

#[derive(Serialize)]
struct ClientSnapshot {
    ok: bool,
    connected: bool,
    state: String,
    active_monitor: String,
    cursor_visible: bool,
    cursor_x: f64,
    cursor_y: f64,
    held_buttons: usize,
    held_keys: usize,
    theme_slug: Option<String>,
    clipboard_text: Option<String>,
    received_panes: Vec<String>,
    received_pty_bytes: usize,
    pongs_received: u32,
}

struct ClientState {
    fsm: Arc<WingSessionFsm>,
    replay: Arc<WingReplayWindow>,
    tracker: Arc<WingCursorTracker>,
    lan_keys: Option<WingLanKeys>,
    tcp_writer: Option<TcpStream>,
    udp_sock: Option<UdpSocket>,
    host_udp_addr: Option<SocketAddr>,
    udp_seq: u32,
    cursor_visible: bool,
    cursor_x: f64,
    cursor_y: f64,
    held_buttons: HashSet<u16>,
    held_keys: HashSet<u16>,
    theme_slug: Option<String>,
    clipboard_text: Option<String>,
    received_panes: Vec<String>,
    received_pty_bytes: usize,
    pongs_received: u32,
}

fn wall_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(1_000)
}

impl ClientState {
    fn snapshot(&self) -> ClientSnapshot {
        ClientSnapshot {
            ok: true,
            connected: self.tcp_writer.is_some(),
            state: format!("{:?}", self.fsm.state()),
            active_monitor: format!("{:?}", self.fsm.active_monitor()),
            cursor_visible: self.cursor_visible,
            cursor_x: self.cursor_x,
            cursor_y: self.cursor_y,
            held_buttons: self.held_buttons.len(),
            held_keys: self.held_keys.len(),
            theme_slug: self.theme_slug.clone(),
            clipboard_text: self.clipboard_text.clone(),
            received_panes: self.received_panes.clone(),
            received_pty_bytes: self.received_pty_bytes,
            pongs_received: self.pongs_received,
        }
    }

    fn release_all_local(&mut self) {
        self.held_buttons.clear();
        self.held_keys.clear();
        self.cursor_visible = false;
    }

    fn send_udp(&mut self, mut ev: WingControlEvent) {
        self.udp_seq = self.udp_seq.wrapping_add(1);
        ev.seq = self.udp_seq;
        ev.ts_ms = (wall_ms() & 0xFFFF_FFFF) as u32;
        if let (Some(sock), Some(addr), Some(keys)) =
            (self.udp_sock.as_ref(), self.host_udp_addr, self.lan_keys.as_ref())
        {
            if let Ok(wire) = wing_encode_packet(ev, Some(keys.clone()), 0) {
                let _ = sock.send_to(&wire, addr);
            }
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
}

fn default_layout() -> WingDeskLayout {
    WingDeskLayout {
        host_display: WingDisplayRect {
            name: "iPad Pro".to_string(),
            width: 1366.0,
            height: 1024.0,
            scale: 2.0,
        },
        wing_display: WingDisplayRect {
            name: "Fold".to_string(),
            width: 1224.0,
            height: 924.0,
            scale: 2.0,
        },
        arrangement: WingArrangement::WingOnRight,
        vertical_offset: 0.0,
    }
}

fn main() {
    let shared = Arc::new(Mutex::new(ClientState {
        fsm: WingSessionFsm::new(400),
        replay: WingReplayWindow::new(256),
        tracker: WingCursorTracker::new(default_layout()),
        lan_keys: None,
        tcp_writer: None,
        udp_sock: None,
        host_udp_addr: None,
        udp_seq: 0,
        cursor_visible: false,
        cursor_x: 612.0,
        cursor_y: 462.0,
        held_buttons: HashSet::new(),
        held_keys: HashSet::new(),
        theme_slug: None,
        clipboard_text: None,
        received_panes: Vec::new(),
        received_pty_bytes: 0,
        pongs_received: 0,
    }));

    {
        let st = shared.lock().unwrap();
        println!("{}", serde_json::to_string(&st.snapshot()).unwrap());
        let _ = io::stdout().flush();
    }

    let stdin = io::stdin();
    for line in stdin.lock().lines().map_while(Result::ok) {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let cmd: ClientCmd = match serde_json::from_str(trimmed) {
            Ok(c) => c,
            Err(e) => {
                println!(r#"{{"ok":false,"error":"{}"}}"#, e.to_string().replace('"', "'"));
                let _ = io::stdout().flush();
                continue;
            }
        };
        let mut should_quit = false;
        let snap = match cmd {
            ClientCmd::Status => shared.lock().unwrap().snapshot(),
            ClientCmd::Pair { uri } => {
                if let Ok(payload) = wing_decode_pairing_uri(uri) {
                    if let Ok(keys) = wing_derive_lan_keys(payload.secret.clone()) {
                        let ip = payload.host_ips[0].clone();
                        let tcp_addr = format!("{ip}:{}", payload.tcp_port);
                        let udp_addr: SocketAddr = format!("{ip}:{}", payload.udp_port).parse().unwrap();
                        if let Ok(stream) = TcpStream::connect(&tcp_addr) {
                            let _ = stream.set_nodelay(true);
                            let reader_stream = stream.try_clone().unwrap();
                            let udp = UdpSocket::bind("127.0.0.1:0").unwrap();
                            udp.set_read_timeout(Some(Duration::from_millis(50))).ok();
                            let udp_rx = udp.try_clone().unwrap();

                            {
                                let mut st = shared.lock().unwrap();
                                st.lan_keys = Some(keys.clone());
                                st.replay.reset();
                                st.tcp_writer = Some(stream);
                                st.udp_sock = Some(udp);
                                st.host_udp_addr = Some(udp_addr);
                                st.fsm.on_connected(wall_ms());
                                let mut layout = default_layout();
                                layout.arrangement = payload.arrangement;
                                st.tracker.update_layout(layout);
                                st.send_tcp(WingControlEnvelope::Hello {
                                    device_name: "Fold Wing".to_string(),
                                    os: "android".to_string(),
                                    width: 1224,
                                    height: 924,
                                    scale: 2.0,
                                    mode: "wing".to_string(),
                                });
                                // Send initial UDP ping so host learns client UDP endpoint
                                st.send_udp(WingControlEvent {
                                    nonce_val: 1,
                                    ..WingControlEvent::empty(WingMsgType::Ping, 0, 0)
                                });
                            }

                            // TCP reader thread
                            let shared_tcp = Arc::clone(&shared);
                            thread::spawn(move || {
                                let reader = BufReader::new(reader_stream);
                                for line in reader.lines().map_while(Result::ok) {
                                    if let Ok(env) = wing_decode_control_json(line) {
                                        let mut st = shared_tcp.lock().unwrap();
                                        match env {
                                            WingControlEnvelope::ThemeSync { slug, .. } => {
                                                st.theme_slug = Some(slug);
                                            }
                                            WingControlEnvelope::ClipboardSync { text, sha256_hex, .. } => {
                                                if let Some(t) = text {
                                                    let h = wing_sha256_hex(t.as_bytes().to_vec());
                                                    if sha256_hex.is_empty() || h == sha256_hex {
                                                        st.clipboard_text = Some(t);
                                                    }
                                                }
                                            }
                                            WingControlEnvelope::PaneThrow { pane_id, .. } => {
                                                st.received_panes.push(pane_id);
                                            }
                                            WingControlEnvelope::PtyFrame { data_base64, .. } => {
                                                if let Some(b64) = data_base64 {
                                                    if let Ok(raw) = wing_base64_decode(b64) {
                                                        st.received_pty_bytes += raw.len();
                                                    }
                                                }
                                            }
                                            WingControlEnvelope::ReleaseAll { .. } => {
                                                st.release_all_local();
                                                st.fsm.on_escape(WingEscapeReason::RemoteLeave);
                                            }
                                            WingControlEnvelope::Disconnect { .. } => {
                                                st.release_all_local();
                                                st.tcp_writer = None;
                                                st.fsm.on_disconnected(WingEscapeReason::ManualDisconnect);
                                            }
                                            _ => {}
                                        }
                                    }
                                }
                                let mut st = shared_tcp.lock().unwrap();
                                st.release_all_local();
                                st.tcp_writer = None;
                                st.fsm.on_disconnected(WingEscapeReason::SocketError);
                            });

                            // UDP reader thread
                            let shared_udp = Arc::clone(&shared);
                            thread::spawn(move || {
                                let mut buf = [0u8; 1024];
                                loop {
                                    match udp_rx.recv_from(&mut buf) {
                                        Ok((n, _)) => {
                                            let raw = buf[..n].to_vec();
                                            let mut st = shared_udp.lock().unwrap();
                                            let Some(keys) = st.lan_keys.clone() else { break };
                                            if let Ok(dec) = wing_decode_packet(
                                                raw,
                                                Some(keys),
                                                true,
                                                Some(st.replay.clone()),
                                            ) {
                                                let now = wall_ms();
                                                st.fsm.on_pong(now);
                                                match dec.event.msg_type {
                                                    WingMsgType::Pong => {
                                                        st.pongs_received += 1;
                                                    }
                                                    WingMsgType::Enter => {
                                                        st.fsm.on_enter_wing(now);
                                                        let pt = st.tracker.enter_wing(dec.event.pos as f64);
                                                        st.cursor_x = pt.x;
                                                        st.cursor_y = pt.y;
                                                        st.cursor_visible = true;
                                                    }
                                                    WingMsgType::PointerRel => {
                                                        let step = st.tracker.step_remote_cursor(
                                                            dec.event.dx as f64,
                                                            dec.event.dy as f64,
                                                        );
                                                        st.cursor_x = step.x;
                                                        st.cursor_y = step.y;
                                                        if let Some(cross) = step.crossing {
                                                            st.release_all_local();
                                                            st.fsm.on_escape(WingEscapeReason::RemoteLeave);
                                                            st.send_udp(WingControlEvent {
                                                                edge: Some(cross.exit_edge),
                                                                pos: cross.normalized_pos as f32,
                                                                ..WingControlEvent::empty(WingMsgType::Leave, 0, 0)
                                                            });
                                                        } else {
                                                            st.cursor_visible = true;
                                                        }
                                                    }
                                                    WingMsgType::Button => {
                                                        if dec.event.state != 0 {
                                                            st.held_buttons.insert(dec.event.button);
                                                        } else {
                                                            st.held_buttons.remove(&dec.event.button);
                                                        }
                                                    }
                                                    WingMsgType::Key => {
                                                        if dec.event.state != 0 {
                                                            st.held_keys.insert(dec.event.keycode);
                                                        } else {
                                                            st.held_keys.remove(&dec.event.keycode);
                                                        }
                                                    }
                                                    WingMsgType::Leave | WingMsgType::ReleaseAll => {
                                                        st.release_all_local();
                                                        st.fsm.on_escape(WingEscapeReason::RemoteLeave);
                                                    }
                                                    _ => {}
                                                }
                                            }
                                        }
                                        Err(_) => {
                                            if shared_udp.lock().unwrap().tcp_writer.is_none() {
                                                break;
                                            }
                                        }
                                    }
                                }
                            });
                        }
                    }
                }
                shared.lock().unwrap().snapshot()
            }
            ClientCmd::Ping => {
                let mut st = shared.lock().unwrap();
                st.send_udp(WingControlEvent {
                    nonce_val: wall_ms(),
                    ..WingControlEvent::empty(WingMsgType::Ping, 0, 0)
                });
                st.snapshot()
            }
            ClientCmd::ClipboardText { text } => {
                let mut st = shared.lock().unwrap();
                let hash = wing_sha256_hex(text.as_bytes().to_vec());
                st.clipboard_text = Some(text.clone());
                st.send_tcp(WingControlEnvelope::ClipboardSync {
                    mime_type: "text/plain".to_string(),
                    text: Some(text),
                    bytes_base64: None,
                    sha256_hex: hash,
                    timestamp_ms: wall_ms(),
                });
                st.snapshot()
            }
            ClientCmd::Disconnect => {
                let mut st = shared.lock().unwrap();
                st.send_tcp(WingControlEnvelope::Disconnect {
                    reason: "client_disconnect".to_string(),
                });
                st.release_all_local();
                st.tcp_writer = None;
                st.udp_sock = None;
                st.fsm.on_disconnected(WingEscapeReason::ManualDisconnect);
                st.snapshot()
            }
            ClientCmd::Quit => {
                should_quit = true;
                shared.lock().unwrap().snapshot()
            }
        };
        println!("{}", serde_json::to_string(&snap).unwrap());
        let _ = io::stdout().flush();
        if should_quit {
            break;
        }
    }
}
