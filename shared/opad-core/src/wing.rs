//! OPad Wing Mode shared protocol, LAN AEAD crypto, desk layout, cursor tracker,
//! session FSM, QR pairing, and offline-first transport ranking.
//!
//! Wire-compatible with Open Garden's `OGC1` compact binary UDP protocol (MIT).

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};

pub const OGC1_MAGIC: [u8; 4] = *b"OGC1";
pub const OGC1_VERSION: u8 = 1;
pub const OGC1_FLAG_ENCRYPTED: u8 = 0x01;
pub const OGC1_HEADER_SIZE: usize = 16;
pub const OGC1_NONCE_SIZE: usize = 12;
pub const OGC1_TAG_SIZE: usize = 16;
pub const OGC1_MAX_PACKET_BYTES: usize = 1024;

pub const WING_DEFAULT_UDP_PORT: u16 = 8492;
pub const WING_DEFAULT_TCP_PORT: u16 = 8493;
pub const WING_DISCOVERY_GROUP: &str = "239.255.84.88";
pub const WING_DISCOVERY_PORT: u16 = 8489;
pub const WING_MDNS_SERVICE_TYPE: &str = "_opad-wing._tcp";
pub const WING_WATCHDOG_TIMEOUT_MS: u64 = 2000;
pub const WING_REPLAY_WINDOW_WIDTH: u32 = 256;
pub const WING_BEACON_PROTO: &str = "opad-wing-lan-v1";

// Canonical Linux evdev button codes
pub const BTN_LEFT: u16 = 272;
pub const BTN_RIGHT: u16 = 273;
pub const BTN_MIDDLE: u16 = 274;
pub const BTN_SIDE: u16 = 275;
pub const BTN_EXTRA: u16 = 276;

// Canonical Linux evdev keycodes (modifiers + escape)
pub const KEY_ESC: u16 = 1;
pub const KEY_LEFTCTRL: u16 = 29;
pub const KEY_LEFTSHIFT: u16 = 42;
pub const KEY_RIGHTSHIFT: u16 = 54;
pub const KEY_LEFTALT: u16 = 56;
pub const KEY_RIGHTCTRL: u16 = 97;
pub const KEY_RIGHTALT: u16 = 100;
pub const KEY_LEFTMETA: u16 = 125;
pub const KEY_RIGHTMETA: u16 = 126;

#[derive(uniffi::Error, thiserror::Error, Debug, Clone, PartialEq, Eq)]
pub enum WingError {
    #[error("Invalid secret: {detail}")]
    InvalidSecret { detail: String },
    #[error("Invalid packet: {detail}")]
    InvalidPacket { detail: String },
    #[error("Authentication failed: {detail}")]
    AuthFailed { detail: String },
    #[error("Replay detected for sequence {seq}")]
    ReplayDetected { seq: u32 },
    #[error("Invalid layout: {detail}")]
    InvalidLayout { detail: String },
    #[error("Invalid control message: {detail}")]
    InvalidControlMessage { detail: String },
    #[error("Invalid pairing payload: {detail}")]
    InvalidPairingPayload { detail: String },
    #[error("Invalid discovery beacon: {detail}")]
    InvalidBeacon { detail: String },
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WingProtocolDefaults {
    pub udp_port: u16,
    pub tcp_port: u16,
    pub discovery_group: String,
    pub discovery_port: u16,
    pub mdns_service_type: String,
    pub watchdog_timeout_ms: u64,
    pub replay_window_width: u32,
}

#[uniffi::export]
pub fn wing_protocol_defaults() -> WingProtocolDefaults {
    WingProtocolDefaults {
        udp_port: WING_DEFAULT_UDP_PORT,
        tcp_port: WING_DEFAULT_TCP_PORT,
        discovery_group: WING_DISCOVERY_GROUP.to_string(),
        discovery_port: WING_DISCOVERY_PORT,
        mdns_service_type: WING_MDNS_SERVICE_TYPE.to_string(),
        watchdog_timeout_ms: WING_WATCHDOG_TIMEOUT_MS,
        replay_window_width: WING_REPLAY_WINDOW_WIDTH,
    }
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingMsgType {
    Hello,
    Ping,
    Pong,
    Enter,
    Leave,
    PointerRel,
    PointerAbs,
    Button,
    Scroll,
    Key,
    Modifiers,
    ReleaseAll,
}

impl WingMsgType {
    pub fn wire_code(self) -> u8 {
        match self {
            WingMsgType::Hello => 0x01,
            WingMsgType::Ping => 0x02,
            WingMsgType::Pong => 0x03,
            WingMsgType::Enter => 0x10,
            WingMsgType::Leave => 0x11,
            WingMsgType::PointerRel => 0x20,
            WingMsgType::PointerAbs => 0x21,
            WingMsgType::Button => 0x22,
            WingMsgType::Scroll => 0x23,
            WingMsgType::Key => 0x30,
            WingMsgType::Modifiers => 0x31,
            WingMsgType::ReleaseAll => 0x40,
        }
    }

    pub fn from_wire_code(code: u8) -> Result<Self, WingError> {
        match code {
            0x01 => Ok(WingMsgType::Hello),
            0x02 => Ok(WingMsgType::Ping),
            0x03 => Ok(WingMsgType::Pong),
            0x10 => Ok(WingMsgType::Enter),
            0x11 => Ok(WingMsgType::Leave),
            0x20 => Ok(WingMsgType::PointerRel),
            0x21 => Ok(WingMsgType::PointerAbs),
            0x22 => Ok(WingMsgType::Button),
            0x23 => Ok(WingMsgType::Scroll),
            0x30 => Ok(WingMsgType::Key),
            0x31 => Ok(WingMsgType::Modifiers),
            0x40 => Ok(WingMsgType::ReleaseAll),
            _ => Err(WingError::InvalidPacket {
                detail: format!("unknown OGC1 message type: 0x{code:02x}"),
            }),
        }
    }
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingEdge {
    Left,
    Right,
    Top,
    Bottom,
}

impl WingEdge {
    pub fn wire_code(self) -> u8 {
        match self {
            WingEdge::Left => 0,
            WingEdge::Right => 1,
            WingEdge::Top => 2,
            WingEdge::Bottom => 3,
        }
    }

    pub fn from_wire_code(code: u8) -> Result<Self, WingError> {
        match code {
            0 => Ok(WingEdge::Left),
            1 => Ok(WingEdge::Right),
            2 => Ok(WingEdge::Top),
            3 => Ok(WingEdge::Bottom),
            _ => Err(WingError::InvalidPacket {
                detail: format!("invalid edge code: {code}"),
            }),
        }
    }
}

#[uniffi::export]
pub fn wing_opposite_edge(edge: WingEdge) -> WingEdge {
    match edge {
        WingEdge::Left => WingEdge::Right,
        WingEdge::Right => WingEdge::Left,
        WingEdge::Top => WingEdge::Bottom,
        WingEdge::Bottom => WingEdge::Top,
    }
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingArrangement {
    WingOnLeft,
    WingOnRight,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingMonitor {
    Host,
    Wing,
}

// ---------------------------------------------------------------------------
// Canonical Linux evdev keycode & button helpers
// ---------------------------------------------------------------------------

const EVDEV_NAME_TABLE: &[(&str, u16)] = &[
    ("KEY_ESC", 1),
    ("KEY_1", 2),
    ("KEY_2", 3),
    ("KEY_3", 4),
    ("KEY_4", 5),
    ("KEY_5", 6),
    ("KEY_6", 7),
    ("KEY_7", 8),
    ("KEY_8", 9),
    ("KEY_9", 10),
    ("KEY_0", 11),
    ("KEY_MINUS", 12),
    ("KEY_EQUAL", 13),
    ("KEY_BACKSPACE", 14),
    ("KEY_TAB", 15),
    ("KEY_Q", 16),
    ("KEY_W", 17),
    ("KEY_E", 18),
    ("KEY_R", 19),
    ("KEY_T", 20),
    ("KEY_Y", 21),
    ("KEY_U", 22),
    ("KEY_I", 23),
    ("KEY_O", 24),
    ("KEY_P", 25),
    ("KEY_LEFTBRACE", 26),
    ("KEY_RIGHTBRACE", 27),
    ("KEY_ENTER", 28),
    ("KEY_LEFTCTRL", 29),
    ("KEY_A", 30),
    ("KEY_S", 31),
    ("KEY_D", 32),
    ("KEY_F", 33),
    ("KEY_G", 34),
    ("KEY_H", 35),
    ("KEY_J", 36),
    ("KEY_K", 37),
    ("KEY_L", 38),
    ("KEY_SEMICOLON", 39),
    ("KEY_APOSTROPHE", 40),
    ("KEY_GRAVE", 41),
    ("KEY_LEFTSHIFT", 42),
    ("KEY_BACKSLASH", 43),
    ("KEY_Z", 44),
    ("KEY_X", 45),
    ("KEY_C", 46),
    ("KEY_V", 47),
    ("KEY_B", 48),
    ("KEY_N", 49),
    ("KEY_M", 50),
    ("KEY_COMMA", 51),
    ("KEY_DOT", 52),
    ("KEY_SLASH", 53),
    ("KEY_RIGHTSHIFT", 54),
    ("KEY_LEFTALT", 56),
    ("KEY_SPACE", 57),
    ("KEY_CAPSLOCK", 58),
    ("KEY_F1", 59),
    ("KEY_F2", 60),
    ("KEY_F3", 61),
    ("KEY_F4", 62),
    ("KEY_F5", 63),
    ("KEY_F6", 64),
    ("KEY_F7", 65),
    ("KEY_F8", 66),
    ("KEY_F9", 67),
    ("KEY_F10", 68),
    ("KEY_F11", 87),
    ("KEY_F12", 88),
    ("KEY_RIGHTCTRL", 97),
    ("KEY_RIGHTALT", 100),
    ("KEY_HOME", 102),
    ("KEY_UP", 103),
    ("KEY_PAGEUP", 104),
    ("KEY_LEFT", 105),
    ("KEY_RIGHT", 106),
    ("KEY_END", 107),
    ("KEY_DOWN", 108),
    ("KEY_PAGEDOWN", 109),
    ("KEY_DELETE", 111),
    ("KEY_LEFTMETA", 125),
    ("KEY_RIGHTMETA", 126),
];

const EVDEV_MAC_TABLE: &[(u16, u16)] = &[
    (1, 53),
    (2, 18),
    (3, 19),
    (4, 20),
    (5, 21),
    (6, 23),
    (7, 22),
    (8, 26),
    (9, 28),
    (10, 25),
    (11, 29),
    (12, 27),
    (13, 24),
    (14, 51),
    (15, 48),
    (16, 12),
    (17, 13),
    (18, 14),
    (19, 15),
    (20, 17),
    (21, 16),
    (22, 32),
    (23, 34),
    (24, 31),
    (25, 35),
    (26, 33),
    (27, 30),
    (28, 36),
    (29, 59),
    (30, 0),
    (31, 1),
    (32, 2),
    (33, 3),
    (34, 5),
    (35, 4),
    (36, 38),
    (37, 40),
    (38, 37),
    (39, 41),
    (40, 39),
    (41, 50),
    (42, 56),
    (43, 42),
    (44, 6),
    (45, 7),
    (46, 8),
    (47, 9),
    (48, 11),
    (49, 45),
    (50, 46),
    (51, 43),
    (52, 47),
    (53, 44),
    (54, 60),
    (56, 58),
    (57, 49),
    (58, 57),
    (59, 122),
    (60, 120),
    (61, 99),
    (62, 118),
    (63, 96),
    (64, 97),
    (65, 98),
    (66, 100),
    (67, 101),
    (68, 109),
    (87, 103),
    (88, 111),
    (97, 62),
    (100, 61),
    (102, 115),
    (103, 126),
    (104, 116),
    (105, 123),
    (106, 124),
    (107, 119),
    (108, 125),
    (109, 121),
    (111, 117),
    (125, 55),
    (126, 54),
];

#[uniffi::export]
pub fn wing_evdev_from_name(name: String) -> Option<u16> {
    let upper = name.trim().to_ascii_uppercase();
    EVDEV_NAME_TABLE
        .iter()
        .find(|(k, _)| *k == upper)
        .map(|(_, code)| *code)
}

#[uniffi::export]
pub fn wing_evdev_to_name(keycode: u16) -> Option<String> {
    EVDEV_NAME_TABLE
        .iter()
        .find(|(_, code)| *code == keycode)
        .map(|(k, _)| (*k).to_string())
}

#[uniffi::export]
pub fn wing_evdev_to_mac_keycode(keycode: u16) -> Option<u16> {
    EVDEV_MAC_TABLE
        .iter()
        .find(|(ev, _)| *ev == keycode)
        .map(|(_, mac)| *mac)
}

#[uniffi::export]
pub fn wing_mac_to_evdev_keycode(mac_keycode: u16) -> Option<u16> {
    EVDEV_MAC_TABLE
        .iter()
        .find(|(_, mac)| *mac == mac_keycode)
        .map(|(ev, _)| *ev)
}

#[uniffi::export]
pub fn wing_default_release_chord() -> Vec<u16> {
    vec![KEY_LEFTCTRL, KEY_LEFTALT, KEY_LEFTSHIFT, KEY_ESC]
}

/// Returns true when the emergency recall chord (`Ctrl+Alt+Shift+Esc`, left or right modifiers) is held.
#[uniffi::export]
pub fn wing_is_release_chord_pressed(pressed_evdev_codes: Vec<u16>) -> bool {
    let has_ctrl = pressed_evdev_codes
        .iter()
        .any(|&c| c == KEY_LEFTCTRL || c == KEY_RIGHTCTRL);
    let has_alt = pressed_evdev_codes
        .iter()
        .any(|&c| c == KEY_LEFTALT || c == KEY_RIGHTALT);
    let has_shift = pressed_evdev_codes
        .iter()
        .any(|&c| c == KEY_LEFTSHIFT || c == KEY_RIGHTSHIFT);
    let has_esc = pressed_evdev_codes.contains(&KEY_ESC);
    has_ctrl && has_alt && has_shift && has_esc
}

#[uniffi::export]
pub fn wing_evdev_button_code(name: String) -> Option<u16> {
    match name.trim().to_ascii_lowercase().as_str() {
        "left" | "btn_left" | "primary" => Some(BTN_LEFT),
        "right" | "btn_right" | "secondary" => Some(BTN_RIGHT),
        "middle" | "btn_middle" => Some(BTN_MIDDLE),
        "side" | "btn_side" | "back" => Some(BTN_SIDE),
        "extra" | "btn_extra" | "forward" => Some(BTN_EXTRA),
        _ => None,
    }
}

// ---------------------------------------------------------------------------
// Zero-dependency FIPS 180-4 SHA-256, RFC 2104 HMAC-SHA256, HKDF-SHA256, CTR
// ---------------------------------------------------------------------------

const SHA256_K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

fn sha256(data: &[u8]) -> [u8; 32] {
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];

    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut padded = Vec::with_capacity(data.len() + 72);
    padded.extend_from_slice(data);
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0x00);
    }
    padded.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                chunk[i * 4],
                chunk[i * 4 + 1],
                chunk[i * 4 + 2],
                chunk[i * 4 + 3],
            ]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }

        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let temp1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(SHA256_K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let temp2 = s0.wrapping_add(maj);

            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(temp1);
            d = c;
            c = b;
            b = a;
            a = temp1.wrapping_add(temp2);
        }

        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }

    let mut out = [0u8; 32];
    for (i, word) in h.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

fn hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut k_block = [0u8; 64];
    if key.len() > 64 {
        let digest = sha256(key);
        k_block[..32].copy_from_slice(&digest);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }

    let mut ipad = Vec::with_capacity(64 + msg.len());
    let mut opad = Vec::with_capacity(64 + 32);
    for b in k_block {
        ipad.push(b ^ 0x36);
        opad.push(b ^ 0x5c);
    }
    ipad.extend_from_slice(msg);
    let inner = sha256(&ipad);
    opad.extend_from_slice(&inner);
    sha256(&opad)
}

fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff: u8 = 0;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn ctr_keystream(enc_key: &[u8], nonce: &[u8; OGC1_NONCE_SIZE], len: usize) -> Vec<u8> {
    if len == 0 {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(len);
    let mut counter: u32 = 0;
    let mut block_input = [0u8; OGC1_NONCE_SIZE + 4];
    block_input[..OGC1_NONCE_SIZE].copy_from_slice(nonce);
    while out.len() < len {
        block_input[OGC1_NONCE_SIZE..].copy_from_slice(&counter.to_be_bytes());
        let block = hmac_sha256(enc_key, &block_input);
        let take = (len - out.len()).min(block.len());
        out.extend_from_slice(&block[..take]);
        counter = counter.wrapping_add(1);
    }
    out
}

fn xor_bytes(a: &[u8], b: &[u8]) -> Vec<u8> {
    a.iter().zip(b.iter()).map(|(&x, &y)| x ^ y).collect()
}

#[uniffi::export]
pub fn wing_sha256_hex(data: Vec<u8>) -> String {
    let digest = sha256(&data);
    let mut out = String::with_capacity(64);
    for b in digest {
        out.push_str(&format!("{b:02x}"));
    }
    out
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WingLanKeys {
    pub enc_key: Vec<u8>,
    pub mac_key: Vec<u8>,
}

/// Derives separate 32-byte encryption and MAC keys using the exact Open Garden HKDF-SHA256 construction.
#[uniffi::export]
pub fn wing_derive_lan_keys(secret: String) -> Result<WingLanKeys, WingError> {
    let trimmed = secret.trim();
    if trimmed.is_empty() {
        return Err(WingError::InvalidSecret {
            detail: "LAN control encryption requires a non-empty pairing secret".to_string(),
        });
    }
    let prk = hmac_sha256(b"open-garden-control-v1-salt", trimmed.as_bytes());
    let enc_key = hmac_sha256(&prk, b"enc\x01").to_vec();
    let mac_key = hmac_sha256(&prk, b"mac\x01").to_vec();
    Ok(WingLanKeys { enc_key, mac_key })
}

// ---------------------------------------------------------------------------
// Sliding 256-packet Replay Window
// ---------------------------------------------------------------------------

#[derive(Debug)]
struct ReplayWindowInner {
    width: u32,
    max_seq: Option<u32>,
    seen: HashSet<u32>,
}

impl ReplayWindowInner {
    fn new(width: u32) -> Self {
        Self {
            width: width.max(32),
            max_seq: None,
            seen: HashSet::new(),
        }
    }

    fn check_and_record(&mut self, seq: u32) -> bool {
        let Some(max_seq) = self.max_seq else {
            self.max_seq = Some(seq);
            self.seen.clear();
            self.seen.insert(seq);
            return true;
        };

        if seq > max_seq {
            self.max_seq = Some(seq);
            if let Some(cutoff) = seq.checked_sub(self.width) {
                self.seen.retain(|&s| s > cutoff);
            }
            self.seen.insert(seq);
            return true;
        }

        if let Some(cutoff) = max_seq.checked_sub(self.width) {
            if seq <= cutoff {
                return false;
            }
        }
        if self.seen.contains(&seq) {
            return false;
        }
        self.seen.insert(seq);
        true
    }
}

#[derive(uniffi::Object, Debug)]
pub struct WingReplayWindow {
    inner: Mutex<ReplayWindowInner>,
}

#[uniffi::export]
impl WingReplayWindow {
    #[uniffi::constructor]
    pub fn new(width: u32) -> Arc<Self> {
        let effective = if width == 0 {
            WING_REPLAY_WINDOW_WIDTH
        } else {
            width
        };
        Arc::new(Self {
            inner: Mutex::new(ReplayWindowInner::new(effective)),
        })
    }

    pub fn check_and_record(&self, seq: u32) -> bool {
        self.inner
            .lock()
            .expect("replay window lock poisoned")
            .check_and_record(seq)
    }

    pub fn reset(&self) {
        let mut guard = self.inner.lock().expect("replay window lock poisoned");
        guard.max_seq = None;
        guard.seen.clear();
    }
}

// ---------------------------------------------------------------------------
// OGC1 Compact Binary UDP Protocol Codec
// ---------------------------------------------------------------------------

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingControlEvent {
    pub msg_type: WingMsgType,
    pub seq: u32,
    pub ts_ms: u32,
    pub edge: Option<WingEdge>,
    pub pos: f32,
    pub dx: f32,
    pub dy: f32,
    pub nx: f32,
    pub ny: f32,
    pub button: u16,
    pub keycode: u16,
    pub state: u8,
    pub modifiers: u16,
    pub depressed: u32,
    pub latched: u32,
    pub locked: u32,
    pub session_id: u64,
    pub role_flags: u16,
    pub nonce_val: u64,
}

impl WingControlEvent {
    pub fn empty(msg_type: WingMsgType, seq: u32, ts_ms: u32) -> Self {
        Self {
            msg_type,
            seq,
            ts_ms,
            edge: None,
            pos: 0.5,
            dx: 0.0,
            dy: 0.0,
            nx: 0.5,
            ny: 0.5,
            button: 0,
            keycode: 0,
            state: 0,
            modifiers: 0,
            depressed: 0,
            latched: 0,
            locked: 0,
            session_id: 0,
            role_flags: 0,
            nonce_val: 0,
        }
    }
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingDecodedPacket {
    pub event: WingControlEvent,
    pub was_encrypted: bool,
}

fn clamp01_f32(val: f32) -> f32 {
    if !val.is_finite() {
        return 0.5;
    }
    val.clamp(0.0, 1.0)
}

fn encode_payload(event: &WingControlEvent) -> Result<Vec<u8>, WingError> {
    let mut out = Vec::with_capacity(12);
    match event.msg_type {
        WingMsgType::Hello => {
            out.extend_from_slice(&event.session_id.to_be_bytes());
            out.extend_from_slice(&event.role_flags.to_be_bytes());
        }
        WingMsgType::Ping | WingMsgType::Pong => {
            out.extend_from_slice(&event.nonce_val.to_be_bytes());
        }
        WingMsgType::Enter => {
            let edge = event.edge.unwrap_or(WingEdge::Left);
            out.push(edge.wire_code());
            out.extend_from_slice(&clamp01_f32(event.pos).to_be_bytes());
            out.extend_from_slice(&event.modifiers.to_be_bytes());
        }
        WingMsgType::Leave => {
            let edge = event.edge.unwrap_or(WingEdge::Left);
            out.push(edge.wire_code());
            out.extend_from_slice(&clamp01_f32(event.pos).to_be_bytes());
        }
        WingMsgType::PointerRel | WingMsgType::Scroll => {
            if !event.dx.is_finite() || !event.dy.is_finite() {
                return Err(WingError::InvalidPacket {
                    detail: "non-finite pointer or scroll delta".to_string(),
                });
            }
            out.extend_from_slice(&event.dx.to_be_bytes());
            out.extend_from_slice(&event.dy.to_be_bytes());
        }
        WingMsgType::PointerAbs => {
            out.extend_from_slice(&clamp01_f32(event.nx).to_be_bytes());
            out.extend_from_slice(&clamp01_f32(event.ny).to_be_bytes());
        }
        WingMsgType::Button => {
            out.extend_from_slice(&event.button.to_be_bytes());
            out.push(event.state);
        }
        WingMsgType::Key => {
            out.extend_from_slice(&event.keycode.to_be_bytes());
            out.push(event.state);
            let depressed = if event.depressed == 0 && event.modifiers != 0 {
                u32::from(event.modifiers)
            } else {
                event.depressed
            };
            out.extend_from_slice(&depressed.to_be_bytes());
        }
        WingMsgType::Modifiers => {
            out.extend_from_slice(&event.depressed.to_be_bytes());
            out.extend_from_slice(&event.latched.to_be_bytes());
            out.extend_from_slice(&event.locked.to_be_bytes());
        }
        WingMsgType::ReleaseAll => {}
    }
    Ok(out)
}

fn decode_payload(
    msg_type: WingMsgType,
    payload: &[u8],
    seq: u32,
    ts_ms: u32,
) -> Result<WingControlEvent, WingError> {
    let mut ev = WingControlEvent::empty(msg_type, seq, ts_ms);
    match msg_type {
        WingMsgType::Hello => {
            if payload.len() != 10 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid HELLO payload length".to_string(),
                });
            }
            ev.session_id = u64::from_be_bytes(payload[0..8].try_into().unwrap());
            ev.role_flags = u16::from_be_bytes(payload[8..10].try_into().unwrap());
        }
        WingMsgType::Ping | WingMsgType::Pong => {
            if payload.len() != 8 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid PING/PONG payload length".to_string(),
                });
            }
            ev.nonce_val = u64::from_be_bytes(payload[0..8].try_into().unwrap());
        }
        WingMsgType::Enter => {
            if payload.len() != 7 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid ENTER payload length".to_string(),
                });
            }
            ev.edge = Some(WingEdge::from_wire_code(payload[0])?);
            let pos = f32::from_be_bytes(payload[1..5].try_into().unwrap());
            ev.pos = clamp01_f32(pos);
            ev.modifiers = u16::from_be_bytes(payload[5..7].try_into().unwrap());
        }
        WingMsgType::Leave => {
            if payload.len() != 5 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid LEAVE payload length".to_string(),
                });
            }
            ev.edge = Some(WingEdge::from_wire_code(payload[0])?);
            let pos = f32::from_be_bytes(payload[1..5].try_into().unwrap());
            ev.pos = clamp01_f32(pos);
        }
        WingMsgType::PointerRel | WingMsgType::Scroll => {
            if payload.len() != 8 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid POINTER_REL/SCROLL payload length".to_string(),
                });
            }
            let dx = f32::from_be_bytes(payload[0..4].try_into().unwrap());
            let dy = f32::from_be_bytes(payload[4..8].try_into().unwrap());
            if !dx.is_finite() || !dy.is_finite() {
                return Err(WingError::InvalidPacket {
                    detail: "non-finite delta in packet".to_string(),
                });
            }
            ev.dx = dx;
            ev.dy = dy;
        }
        WingMsgType::PointerAbs => {
            if payload.len() != 8 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid POINTER_ABS payload length".to_string(),
                });
            }
            let nx = f32::from_be_bytes(payload[0..4].try_into().unwrap());
            let ny = f32::from_be_bytes(payload[4..8].try_into().unwrap());
            ev.nx = clamp01_f32(nx);
            ev.ny = clamp01_f32(ny);
        }
        WingMsgType::Button => {
            if payload.len() != 3 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid BUTTON payload length".to_string(),
                });
            }
            ev.button = u16::from_be_bytes(payload[0..2].try_into().unwrap());
            ev.state = payload[2];
        }
        WingMsgType::Key => {
            if payload.len() != 3 && payload.len() != 7 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid KEY payload length".to_string(),
                });
            }
            ev.keycode = u16::from_be_bytes(payload[0..2].try_into().unwrap());
            ev.state = payload[2];
            if payload.len() == 7 {
                let depressed = u32::from_be_bytes(payload[3..7].try_into().unwrap());
                ev.depressed = depressed;
                ev.modifiers = (depressed & 0xFFFF) as u16;
            } else {
                ev.depressed = 0;
                ev.modifiers = 0;
            }
        }
        WingMsgType::Modifiers => {
            if payload.len() != 12 {
                return Err(WingError::InvalidPacket {
                    detail: "invalid MODIFIERS payload length".to_string(),
                });
            }
            ev.depressed = u32::from_be_bytes(payload[0..4].try_into().unwrap());
            ev.latched = u32::from_be_bytes(payload[4..8].try_into().unwrap());
            ev.locked = u32::from_be_bytes(payload[8..12].try_into().unwrap());
        }
        WingMsgType::ReleaseAll => {
            if !payload.is_empty() {
                return Err(WingError::InvalidPacket {
                    detail: "invalid RELEASE_ALL payload length".to_string(),
                });
            }
        }
    }
    Ok(ev)
}

#[uniffi::export]
pub fn wing_encode_packet(
    event: WingControlEvent,
    lan_keys: Option<WingLanKeys>,
    epoch: u32,
) -> Result<Vec<u8>, WingError> {
    let payload = encode_payload(&event)?;
    let flags = if lan_keys.is_some() {
        OGC1_FLAG_ENCRYPTED
    } else {
        0
    };

    let mut header = [0u8; OGC1_HEADER_SIZE];
    header[0..4].copy_from_slice(&OGC1_MAGIC);
    header[4] = OGC1_VERSION;
    header[5] = flags;
    header[6] = event.msg_type.wire_code();
    header[7] = 0; // reserved
    header[8..12].copy_from_slice(&event.seq.to_be_bytes());
    header[12..16].copy_from_slice(&event.ts_ms.to_be_bytes());

    let Some(keys) = lan_keys else {
        let mut out = Vec::with_capacity(OGC1_HEADER_SIZE + payload.len());
        out.extend_from_slice(&header);
        out.extend_from_slice(&payload);
        return Ok(out);
    };

    if keys.enc_key.len() != 32 || keys.mac_key.len() != 32 {
        return Err(WingError::InvalidSecret {
            detail: "LAN keys must be 32 bytes each".to_string(),
        });
    }

    let mut nonce = [0u8; OGC1_NONCE_SIZE];
    nonce[0..4].copy_from_slice(&epoch.to_be_bytes());
    nonce[4..12].copy_from_slice(&(event.seq as u64).to_be_bytes());

    let keystream = ctr_keystream(&keys.enc_key, &nonce, payload.len());
    let ciphertext = xor_bytes(&payload, &keystream);

    let mut mac_input = Vec::with_capacity(OGC1_HEADER_SIZE + OGC1_NONCE_SIZE + ciphertext.len());
    mac_input.extend_from_slice(&header);
    mac_input.extend_from_slice(&nonce);
    mac_input.extend_from_slice(&ciphertext);
    let full_tag = hmac_sha256(&keys.mac_key, &mac_input);

    let mut out = Vec::with_capacity(mac_input.len() + OGC1_TAG_SIZE);
    out.extend_from_slice(&mac_input);
    out.extend_from_slice(&full_tag[..OGC1_TAG_SIZE]);
    Ok(out)
}

#[uniffi::export]
pub fn wing_decode_packet(
    raw: Vec<u8>,
    lan_keys: Option<WingLanKeys>,
    require_encrypted: bool,
    replay_window: Option<Arc<WingReplayWindow>>,
) -> Result<WingDecodedPacket, WingError> {
    if raw.len() < OGC1_HEADER_SIZE || raw.len() > OGC1_MAX_PACKET_BYTES {
        return Err(WingError::InvalidPacket {
            detail: format!("invalid packet length: {}", raw.len()),
        });
    }
    if raw[0..4] != OGC1_MAGIC {
        return Err(WingError::InvalidPacket {
            detail: "invalid OGC1 packet magic".to_string(),
        });
    }
    if raw[4] != OGC1_VERSION {
        return Err(WingError::InvalidPacket {
            detail: format!("unsupported OGC1 version: {}", raw[4]),
        });
    }

    let flags = raw[5];
    let msg_type = WingMsgType::from_wire_code(raw[6])?;
    let seq = u32::from_be_bytes(raw[8..12].try_into().unwrap());
    let ts_ms = u32::from_be_bytes(raw[12..16].try_into().unwrap());

    let encrypted = (flags & OGC1_FLAG_ENCRYPTED) != 0;
    if require_encrypted && !encrypted {
        return Err(WingError::AuthFailed {
            detail: "encrypted LAN packet required".to_string(),
        });
    }

    let body = &raw[OGC1_HEADER_SIZE..];
    let payload: Vec<u8> = if encrypted {
        let Some(keys) = lan_keys else {
            return Err(WingError::AuthFailed {
                detail: "received encrypted packet without LAN keys".to_string(),
            });
        };
        if keys.enc_key.len() != 32 || keys.mac_key.len() != 32 {
            return Err(WingError::InvalidSecret {
                detail: "LAN keys must be 32 bytes each".to_string(),
            });
        }
        if body.len() < OGC1_NONCE_SIZE + OGC1_TAG_SIZE {
            return Err(WingError::InvalidPacket {
                detail: "truncated encrypted packet".to_string(),
            });
        }
        let nonce_slice = &body[..OGC1_NONCE_SIZE];
        let mut nonce = [0u8; OGC1_NONCE_SIZE];
        nonce.copy_from_slice(nonce_slice);
        let ciphertext = &body[OGC1_NONCE_SIZE..body.len() - OGC1_TAG_SIZE];
        let tag = &body[body.len() - OGC1_TAG_SIZE..];

        let mac_input = &raw[..raw.len() - OGC1_TAG_SIZE];
        let expected_full = hmac_sha256(&keys.mac_key, mac_input);
        if !ct_eq(tag, &expected_full[..OGC1_TAG_SIZE]) {
            return Err(WingError::AuthFailed {
                detail: "invalid AEAD authentication tag".to_string(),
            });
        }

        if let Some(window) = replay_window {
            if !window.check_and_record(seq) {
                return Err(WingError::ReplayDetected { seq });
            }
        }

        let keystream = ctr_keystream(&keys.enc_key, &nonce, ciphertext.len());
        xor_bytes(ciphertext, &keystream)
    } else {
        body.to_vec()
    };

    let event = decode_payload(msg_type, &payload, seq, ts_ms)?;
    Ok(WingDecodedPacket {
        event,
        was_encrypted: encrypted,
    })
}

// ---------------------------------------------------------------------------
// DeskLayout & EmulatedCursorTracker (instant 0ms-friction crossing)
// ---------------------------------------------------------------------------

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingDisplayRect {
    pub name: String,
    pub width: f64,
    pub height: f64,
    pub scale: f64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingDeskLayout {
    pub host_display: WingDisplayRect,
    pub wing_display: WingDisplayRect,
    pub arrangement: WingArrangement,
    /// Vertical alignment offset in [-1.0, 1.0]. Positive shifts Wing downward relative to Host.
    pub vertical_offset: f64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingEdgeCrossing {
    pub from_monitor: WingMonitor,
    pub to_monitor: WingMonitor,
    pub exit_edge: WingEdge,
    pub entry_edge: WingEdge,
    pub normalized_pos: f64,
    pub entry_x: f64,
    pub entry_y: f64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingCursorPoint {
    pub x: f64,
    pub y: f64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WingCursorStep {
    pub x: f64,
    pub y: f64,
    pub nx: f64,
    pub ny: f64,
    pub crossing: Option<WingEdgeCrossing>,
}

fn sanitize_dim(v: f64) -> f64 {
    if v.is_finite() && v >= 1.0 {
        v
    } else {
        1.0
    }
}

fn sanitize_scale(scale: f64) -> f64 {
    if scale.is_finite() && scale > 0.0 {
        scale.clamp(0.25, 16.0)
    } else {
        1.0
    }
}

/// Normalizes a raw linear pointer delta `(dx, dy)` by `(wing_scale / host_scale)`
/// and applies a smooth, strictly monotonic velocity curve (precise sub-linear tracking
/// at low speeds, brisk bounded acceleration on fast flicks). Always finite and jump-free.
#[uniffi::export]
pub fn wing_scale_pointer_delta(
    dx: f64,
    dy: f64,
    host_scale: f64,
    wing_scale: f64,
    dt_ms: f64,
) -> WingCursorPoint {
    const MAX_ABS_DELTA: f64 = 1_000_000.0;
    const GAIN_MIN: f64 = 0.60;
    const GAIN_MAX: f64 = 2.75;
    const SPEED_MID: f64 = 1.15; // host points per ms
    const CURVE_EXP: f64 = 1.35;

    let safe_dx = if dx.is_finite() {
        dx.clamp(-MAX_ABS_DELTA, MAX_ABS_DELTA)
    } else {
        0.0
    };
    let safe_dy = if dy.is_finite() {
        dy.clamp(-MAX_ABS_DELTA, MAX_ABS_DELTA)
    } else {
        0.0
    };

    let dist = safe_dx.hypot(safe_dy);
    if dist == 0.0 || !dist.is_finite() {
        return WingCursorPoint { x: 0.0, y: 0.0 };
    }

    let safe_dt = if dt_ms.is_finite() && dt_ms > 0.0 {
        dt_ms.clamp(1.0, 100.0)
    } else {
        16.0
    };
    let scale_ratio = sanitize_scale(wing_scale) / sanitize_scale(host_scale);

    let speed = dist / safe_dt;
    let v_pow = speed.powf(CURVE_EXP);
    let mid_pow = SPEED_MID.powf(CURVE_EXP);
    let t = if v_pow.is_finite() {
        v_pow / (v_pow + mid_pow)
    } else {
        1.0
    };
    let gain = GAIN_MIN + (GAIN_MAX - GAIN_MIN) * t;
    let factor = gain * scale_ratio;

    WingCursorPoint {
        x: safe_dx * factor,
        y: safe_dy * factor,
    }
}

fn clamp_offset(v: f64) -> f64 {
    if v.is_finite() {
        v.clamp(-1.0, 1.0)
    } else {
        0.0
    }
}

fn clamp01_f64(v: f64) -> f64 {
    if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        0.5
    }
}

/// Maps a normalized Y coordinate `[0, 1]` across two vertically-offset displays.
fn map_vertical_pos(norm_y: f64, offset: f64) -> f64 {
    clamp01_f64(norm_y - clamp_offset(offset) * 0.5)
}

fn map_entry_xy(display: &WingDisplayRect, entry_edge: WingEdge, normalized_pos: f64, inset: f64) -> (f64, f64) {
    let w = sanitize_dim(display.width);
    let h = sanitize_dim(display.height);
    let pos = clamp01_f64(normalized_pos);
    let max_x = (w - 1.0).max(0.0);
    let max_y = (h - 1.0).max(0.0);
    let clamped_inset = inset.clamp(0.0, max_x / 2.0);
    match entry_edge {
        WingEdge::Left => (clamped_inset, pos * max_y),
        WingEdge::Right => ((max_x - clamped_inset).max(0.0), pos * max_y),
        WingEdge::Top => (pos * max_x, inset.clamp(0.0, max_y / 2.0)),
        WingEdge::Bottom => (pos * max_x, (max_y - inset.clamp(0.0, max_y / 2.0)).max(0.0)),
    }
}

/// Instant 0 ms-friction edge-crossing check from Host (Monitor 1) into Wing (Monitor 2).
/// Zero dwell, zero resistance barrier.
#[uniffi::export]
pub fn wing_check_edge_crossing(
    layout: WingDeskLayout,
    host_x: f64,
    host_y: f64,
    dx: f64,
    dy: f64,
) -> Option<WingEdgeCrossing> {
    if !host_x.is_finite() || !host_y.is_finite() || !dx.is_finite() || !dy.is_finite() {
        return None;
    }
    let host_w = sanitize_dim(layout.host_display.width);
    let host_h = sanitize_dim(layout.host_display.height);
    let max_x = (host_w - 1.0).max(0.0);
    let max_y = (host_h - 1.0).max(1.0);
    let next_x = host_x + dx;
    let next_y = (host_y + dy).clamp(0.0, max_y);

    match layout.arrangement {
        WingArrangement::WingOnRight => {
            if dx > 0.0 && next_x >= max_x {
                let host_norm_y = clamp01_f64(next_y / max_y);
                let wing_norm_y = map_vertical_pos(host_norm_y, layout.vertical_offset);
                let (entry_x, entry_y) = map_entry_xy(&layout.wing_display, WingEdge::Left, wing_norm_y, 2.0);
                return Some(WingEdgeCrossing {
                    from_monitor: WingMonitor::Host,
                    to_monitor: WingMonitor::Wing,
                    exit_edge: WingEdge::Right,
                    entry_edge: WingEdge::Left,
                    normalized_pos: wing_norm_y,
                    entry_x,
                    entry_y,
                });
            }
        }
        WingArrangement::WingOnLeft => {
            if dx < 0.0 && next_x <= 0.0 {
                let host_norm_y = clamp01_f64(next_y / max_y);
                let wing_norm_y = map_vertical_pos(host_norm_y, layout.vertical_offset);
                let (entry_x, entry_y) = map_entry_xy(&layout.wing_display, WingEdge::Right, wing_norm_y, 2.0);
                return Some(WingEdgeCrossing {
                    from_monitor: WingMonitor::Host,
                    to_monitor: WingMonitor::Wing,
                    exit_edge: WingEdge::Left,
                    entry_edge: WingEdge::Right,
                    normalized_pos: wing_norm_y,
                    entry_x,
                    entry_y,
                });
            }
        }
    }
    None
}

#[derive(Debug)]
struct CursorTrackerInner {
    layout: WingDeskLayout,
    x: f64,
    y: f64,
}

#[derive(uniffi::Object, Debug)]
pub struct WingCursorTracker {
    inner: Mutex<CursorTrackerInner>,
}

#[uniffi::export]
impl WingCursorTracker {
    #[uniffi::constructor]
    pub fn new(layout: WingDeskLayout) -> Arc<Self> {
        let w = sanitize_dim(layout.wing_display.width);
        let h = sanitize_dim(layout.wing_display.height);
        Arc::new(Self {
            inner: Mutex::new(CursorTrackerInner {
                layout,
                x: w / 2.0,
                y: h / 2.0,
            }),
        })
    }

    pub fn update_layout(&self, layout: WingDeskLayout) {
        let mut guard = self.inner.lock().expect("cursor tracker lock poisoned");
        let max_x = (sanitize_dim(layout.wing_display.width) - 1.0).max(0.0);
        let max_y = (sanitize_dim(layout.wing_display.height) - 1.0).max(0.0);
        guard.layout = layout;
        guard.x = guard.x.clamp(0.0, max_x);
        guard.y = guard.y.clamp(0.0, max_y);
    }

    pub fn enter_wing(&self, normalized_pos: f64) -> WingCursorPoint {
        let mut guard = self.inner.lock().expect("cursor tracker lock poisoned");
        let entry_edge = match guard.layout.arrangement {
            WingArrangement::WingOnRight => WingEdge::Left,
            WingArrangement::WingOnLeft => WingEdge::Right,
        };
        let wing_w = sanitize_dim(guard.layout.wing_display.width);
        let inset = 12.0_f64.min((wing_w / 4.0).max(0.0));
        let (x, y) = map_entry_xy(&guard.layout.wing_display, entry_edge, normalized_pos, inset);
        guard.x = x;
        guard.y = y;
        WingCursorPoint { x, y }
    }

    /// Advances the emulated remote cursor on Wing by `(dx, dy)` and immediately reports
    /// authoritative normalized `(nx, ny)` in `0.0..=1.0` plus reciprocal slide-back into Host.
    pub fn step_remote_cursor(&self, dx: f64, dy: f64) -> WingCursorStep {
        let mut guard = self.inner.lock().expect("cursor tracker lock poisoned");
        let safe_dx = if dx.is_finite() { dx } else { 0.0 };
        let safe_dy = if dy.is_finite() { dy } else { 0.0 };

        let wing_w = sanitize_dim(guard.layout.wing_display.width);
        let wing_h = sanitize_dim(guard.layout.wing_display.height);
        let max_x = (wing_w - 1.0).max(0.0);
        let max_y = (wing_h - 1.0).max(0.0);

        let raw_x = guard.x + safe_dx;
        let raw_y = (guard.y + safe_dy).clamp(0.0, max_y);

        let crossing = match guard.layout.arrangement {
            WingArrangement::WingOnRight => {
                if safe_dx < 0.0 && raw_x < 0.0 {
                    let wing_norm_y = if max_y > 0.0 {
                        clamp01_f64(raw_y / max_y)
                    } else {
                        0.5
                    };
                    let host_norm_y = map_vertical_pos(wing_norm_y, -guard.layout.vertical_offset);
                    let (entry_x, entry_y) =
                        map_entry_xy(&guard.layout.host_display, WingEdge::Right, host_norm_y, 2.0);
                    Some(WingEdgeCrossing {
                        from_monitor: WingMonitor::Wing,
                        to_monitor: WingMonitor::Host,
                        exit_edge: WingEdge::Left,
                        entry_edge: WingEdge::Right,
                        normalized_pos: host_norm_y,
                        entry_x,
                        entry_y,
                    })
                } else {
                    None
                }
            }
            WingArrangement::WingOnLeft => {
                if safe_dx > 0.0 && raw_x > max_x {
                    let wing_norm_y = if max_y > 0.0 {
                        clamp01_f64(raw_y / max_y)
                    } else {
                        0.5
                    };
                    let host_norm_y = map_vertical_pos(wing_norm_y, -guard.layout.vertical_offset);
                    let (entry_x, entry_y) =
                        map_entry_xy(&guard.layout.host_display, WingEdge::Left, host_norm_y, 2.0);
                    Some(WingEdgeCrossing {
                        from_monitor: WingMonitor::Wing,
                        to_monitor: WingMonitor::Host,
                        exit_edge: WingEdge::Right,
                        entry_edge: WingEdge::Left,
                        normalized_pos: host_norm_y,
                        entry_x,
                        entry_y,
                    })
                } else {
                    None
                }
            }
        };

        guard.x = raw_x.clamp(0.0, max_x);
        guard.y = raw_y;

        let nx = if max_x > 0.0 {
            clamp01_f64(guard.x / max_x)
        } else {
            0.0
        };
        let ny = if max_y > 0.0 {
            clamp01_f64(guard.y / max_y)
        } else {
            0.0
        };

        WingCursorStep {
            x: guard.x,
            y: guard.y,
            nx,
            ny,
            crossing,
        }
    }

    /// Applies DPI/scale normalization and the velocity curve to `(dx, dy)` before stepping
    /// the authoritative tracker, returning `(x, y)`, normalized `(nx, ny)`, and any crossing.
    pub fn step_remote_cursor_normalized(
        &self,
        dx: f64,
        dy: f64,
        host_scale: f64,
        wing_scale: f64,
        dt_ms: f64,
    ) -> WingCursorStep {
        let scaled = wing_scale_pointer_delta(dx, dy, host_scale, wing_scale, dt_ms);
        self.step_remote_cursor(scaled.x, scaled.y)
    }

    pub fn current_position(&self) -> WingCursorPoint {
        let guard = self.inner.lock().expect("cursor tracker lock poisoned");
        WingCursorPoint {
            x: guard.x,
            y: guard.y,
        }
    }

    pub fn current_normalized_position(&self) -> WingCursorPoint {
        let guard = self.inner.lock().expect("cursor tracker lock poisoned");
        let max_x = (sanitize_dim(guard.layout.wing_display.width) - 1.0).max(0.0);
        let max_y = (sanitize_dim(guard.layout.wing_display.height) - 1.0).max(0.0);
        WingCursorPoint {
            x: if max_x > 0.0 {
                clamp01_f64(guard.x / max_x)
            } else {
                0.0
            },
            y: if max_y > 0.0 {
                clamp01_f64(guard.y / max_y)
            } else {
                0.0
            },
        }
    }

    /// Snaps the tracker to authoritative normalized coordinates `(nx, ny)` in `0.0..=1.0`.
    pub fn set_normalized_position(&self, nx: f64, ny: f64) -> WingCursorPoint {
        let mut guard = self.inner.lock().expect("cursor tracker lock poisoned");
        let max_x = (sanitize_dim(guard.layout.wing_display.width) - 1.0).max(0.0);
        let max_y = (sanitize_dim(guard.layout.wing_display.height) - 1.0).max(0.0);
        guard.x = clamp01_f64(nx) * max_x;
        guard.y = clamp01_f64(ny) * max_y;
        WingCursorPoint {
            x: guard.x,
            y: guard.y,
        }
    }
}

// ---------------------------------------------------------------------------
// Wing Session FSM & 400 ms Watchdog
// ---------------------------------------------------------------------------

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingSessionState {
    Idle,
    Discovering,
    Pairing,
    Connected,
    ActiveOnHost,
    ActiveOnWing,
    Disconnected,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingEscapeReason {
    SuperMonitorSwitch,
    PanicChord,
    HostTouch,
    WatchdogTimeout,
    AppBackgroundOrLock,
    SocketError,
    RemoteLeave,
    ManualDisconnect,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WingSessionAction {
    pub state: WingSessionState,
    pub active_monitor: WingMonitor,
    pub emit_release_all: bool,
    pub reason: Option<WingEscapeReason>,
}

/// Returns true when the UDP heartbeat watchdog has elapsed (default 400 ms).
#[uniffi::export]
pub fn wing_should_auto_release(now_ms: u64, last_pong_ms: u64, timeout_ms: u64) -> bool {
    let limit = if timeout_ms == 0 {
        WING_WATCHDOG_TIMEOUT_MS
    } else {
        timeout_ms
    };
    now_ms.saturating_sub(last_pong_ms) > limit
}

#[derive(Debug)]
struct SessionFsmInner {
    state: WingSessionState,
    active_monitor: WingMonitor,
    last_pong_ms: u64,
    watchdog_timeout_ms: u64,
}

#[derive(uniffi::Object, Debug)]
pub struct WingSessionFsm {
    inner: Mutex<SessionFsmInner>,
}

#[uniffi::export]
impl WingSessionFsm {
    #[uniffi::constructor]
    pub fn new(watchdog_timeout_ms: u64) -> Arc<Self> {
        let timeout = if watchdog_timeout_ms == 0 {
            WING_WATCHDOG_TIMEOUT_MS
        } else {
            watchdog_timeout_ms
        };
        Arc::new(Self {
            inner: Mutex::new(SessionFsmInner {
                state: WingSessionState::Idle,
                active_monitor: WingMonitor::Host,
                last_pong_ms: 0,
                watchdog_timeout_ms: timeout,
            }),
        })
    }

    pub fn state(&self) -> WingSessionState {
        self.inner.lock().expect("fsm lock poisoned").state
    }

    pub fn active_monitor(&self) -> WingMonitor {
        self.inner.lock().expect("fsm lock poisoned").active_monitor
    }

    pub fn start_discovery(&self) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        let emit_release = g.state == WingSessionState::ActiveOnWing;
        g.state = WingSessionState::Discovering;
        g.active_monitor = WingMonitor::Host;
        WingSessionAction {
            state: g.state,
            active_monitor: g.active_monitor,
            emit_release_all: emit_release,
            reason: None,
        }
    }

    pub fn begin_pairing(&self) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        let emit_release = g.state == WingSessionState::ActiveOnWing;
        g.state = WingSessionState::Pairing;
        g.active_monitor = WingMonitor::Host;
        WingSessionAction {
            state: g.state,
            active_monitor: g.active_monitor,
            emit_release_all: emit_release,
            reason: None,
        }
    }

    pub fn on_connected(&self, now_ms: u64) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        g.state = WingSessionState::ActiveOnHost;
        g.active_monitor = WingMonitor::Host;
        g.last_pong_ms = now_ms;
        WingSessionAction {
            state: g.state,
            active_monitor: g.active_monitor,
            emit_release_all: false,
            reason: None,
        }
    }

    pub fn on_enter_wing(&self, now_ms: u64) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        match g.state {
            WingSessionState::Connected | WingSessionState::ActiveOnHost => {
                if wing_should_auto_release(now_ms, g.last_pong_ms, g.watchdog_timeout_ms) {
                    // Link is already stale; refuse to lock pointer on a dead Wing.
                    g.state = WingSessionState::ActiveOnHost;
                    g.active_monitor = WingMonitor::Host;
                    return WingSessionAction {
                        state: g.state,
                        active_monitor: g.active_monitor,
                        emit_release_all: true,
                        reason: Some(WingEscapeReason::WatchdogTimeout),
                    };
                }
                g.state = WingSessionState::ActiveOnWing;
                g.active_monitor = WingMonitor::Wing;
                WingSessionAction {
                    state: g.state,
                    active_monitor: g.active_monitor,
                    emit_release_all: false,
                    reason: None,
                }
            }
            WingSessionState::ActiveOnWing => WingSessionAction {
                state: g.state,
                active_monitor: g.active_monitor,
                emit_release_all: false,
                reason: None,
            },
            _ => WingSessionAction {
                state: g.state,
                active_monitor: WingMonitor::Host,
                emit_release_all: false,
                reason: None,
            },
        }
    }

    pub fn on_pong(&self, now_ms: u64) {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        if now_ms >= g.last_pong_ms {
            g.last_pong_ms = now_ms;
        }
    }

    pub fn on_watchdog_tick(&self, now_ms: u64) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        if g.state == WingSessionState::ActiveOnWing
            && wing_should_auto_release(now_ms, g.last_pong_ms, g.watchdog_timeout_ms)
        {
            g.state = WingSessionState::ActiveOnHost;
            g.active_monitor = WingMonitor::Host;
            return WingSessionAction {
                state: g.state,
                active_monitor: g.active_monitor,
                emit_release_all: true,
                reason: Some(WingEscapeReason::WatchdogTimeout),
            };
        }
        WingSessionAction {
            state: g.state,
            active_monitor: g.active_monitor,
            emit_release_all: false,
            reason: None,
        }
    }

    /// Always returns control safely to Host (or Disconnected on socket/manual disconnect)
    /// and emits ReleaseAll so no stuck pointer or held key can ever occur.
    pub fn on_escape(&self, reason: WingEscapeReason) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        let next_state = match reason {
            WingEscapeReason::SocketError | WingEscapeReason::ManualDisconnect => {
                WingSessionState::Disconnected
            }
            _ => match g.state {
                WingSessionState::ActiveOnWing
                | WingSessionState::ActiveOnHost
                | WingSessionState::Connected => WingSessionState::ActiveOnHost,
                other => other,
            },
        };
        g.state = next_state;
        g.active_monitor = WingMonitor::Host;
        WingSessionAction {
            state: g.state,
            active_monitor: g.active_monitor,
            emit_release_all: true,
            reason: Some(reason),
        }
    }

    pub fn on_disconnected(&self, reason: WingEscapeReason) -> WingSessionAction {
        let mut g = self.inner.lock().expect("fsm lock poisoned");
        g.state = WingSessionState::Disconnected;
        g.active_monitor = WingMonitor::Host;
        WingSessionAction {
            state: g.state,
            active_monitor: g.active_monitor,
            emit_release_all: true,
            reason: Some(reason),
        }
    }
}

// ---------------------------------------------------------------------------
// Wing TCP Control Channel JSON Envelopes
// ---------------------------------------------------------------------------

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingTerminalMode {
    SshAttach,
    PtyProxy,
}

#[derive(uniffi::Enum, Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "pane_kind", rename_all = "snake_case")]
pub enum WingPanePayload {
    Web {
        url: String,
        scroll_x: f64,
        scroll_y: f64,
        title: String,
        desktop_mode: bool,
        shields_enabled: bool,
    },
    Terminal {
        mode: WingTerminalMode,
        host: Option<String>,
        user: Option<String>,
        port: Option<u16>,
        attach_cmd: Option<String>,
        cwd: Option<String>,
        pty_stream_id: Option<String>,
        title: String,
    },
    Note {
        title: String,
        path: Option<String>,
        content: String,
    },
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingPtyFrameKind {
    Stdin,
    Stdout,
    Resize,
    Close,
}

#[derive(uniffi::Enum, Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WingControlEnvelope {
    Hello {
        device_name: String,
        os: String,
        width: u32,
        height: u32,
        scale: f64,
        mode: String,
    },
    ThemeSync {
        slug: String,
        name: String,
        is_dark: bool,
        palette_hex: HashMap<String, String>,
    },
    WorkspaceStripSync {
        host_workspaces: Vec<u32>,
        wing_workspaces: Vec<u32>,
        active_workspace: u32,
        active_monitor: WingMonitor,
    },
    ClipboardSync {
        mime_type: String,
        text: Option<String>,
        bytes_base64: Option<String>,
        sha256_hex: String,
        timestamp_ms: u64,
    },
    PaneThrow {
        pane_id: String,
        target_monitor: WingMonitor,
        target_workspace: Option<u32>,
        payload: WingPanePayload,
        #[serde(default)]
        start_drag: bool,
        #[serde(default)]
        drop_norm_y: Option<f64>,
    },
    PtyFrame {
        stream_id: String,
        kind: WingPtyFrameKind,
        data_base64: Option<String>,
        cols: Option<u16>,
        rows: Option<u16>,
    },
    Heartbeat {
        seq: u64,
        sent_at_ms: u64,
        rtt_ms: Option<f64>,
    },
    ReleaseAll {
        reason: String,
    },
    Disconnect {
        reason: String,
    },
    AutoPairRequest {
        device_name: String,
        os: String,
        width: u32,
        height: u32,
        scale: f64,
        transport: WingTransportKind,
    },
    AutoPairGrant {
        secret_b64: String,
        udp_port: u16,
        host_name: String,
        side: WingArrangement,
        vertical_align: f64,
        theme_slug: Option<String>,
        theme_name: Option<String>,
        theme_is_dark: Option<bool>,
        theme_palette_hex: Option<HashMap<String, String>>,
    },
    PairPending {
        host_name: String,
        peer_ip: String,
        expires_in_secs: u16,
    },
    AutoPairDenied {
        reason: String,
    },
    WorkspaceSwitch {
        target_monitor: WingMonitor,
        workspace: u32,
    },
    ThrowFocusedRequest {
        target_monitor: WingMonitor,
        target_workspace: Option<u32>,
    },
    LayoutSync {
        arrangement: WingArrangement,
        #[serde(default)]
        vertical_align: f64,
    },
    ScreensaverSync {
        active: bool,
        #[serde(default)]
        effect: String,
        #[serde(default)]
        seed: u64,
        #[serde(default)]
        started_at_ms: u64,
    },
    AppearanceSync {
        theme_slug: String,
        theme_name: String,
        is_dark: bool,
        #[serde(default)]
        palette_hex: HashMap<String, String>,
        #[serde(default)]
        wallpaper_id: Option<String>,
        #[serde(default)]
        bar_style: Option<String>,
        #[serde(default)]
        animations_enabled: Option<bool>,
        #[serde(default)]
        locked: Option<bool>,
    },
    CursorShape {
        #[serde(default = "default_cursor_shape")]
        shape: String,
    },
}

fn default_cursor_shape() -> String {
    "arrow".to_string()
}

#[uniffi::export]
pub fn wing_base64_encode(data: Vec<u8>) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((data.len() + 2) / 3 * 4);
    let mut i = 0;
    while i < data.len() {
        let b0 = data[i];
        let b1 = if i + 1 < data.len() { data[i + 1] } else { 0 };
        let b2 = if i + 2 < data.len() { data[i + 2] } else { 0 };
        out.push(TABLE[(b0 >> 2) as usize] as char);
        out.push(TABLE[(((b0 & 0x03) << 4) | (b1 >> 4)) as usize] as char);
        if i + 1 < data.len() {
            out.push(TABLE[(((b1 & 0x0f) << 2) | (b2 >> 6)) as usize] as char);
        } else {
            out.push('=');
        }
        if i + 2 < data.len() {
            out.push(TABLE[(b2 & 0x3f) as usize] as char);
        } else {
            out.push('=');
        }
        i += 3;
    }
    out
}

#[uniffi::export]
pub fn wing_base64_decode(raw: String) -> Result<Vec<u8>, WingError> {
    base64url_decode(&raw).map_err(|_| WingError::InvalidControlMessage {
        detail: "invalid base64 payload".to_string(),
    })
}

#[uniffi::export]
pub fn wing_encode_control_json(envelope: WingControlEnvelope) -> Result<String, WingError> {
    serde_json::to_string(&envelope).map_err(|err| WingError::InvalidControlMessage {
        detail: err.to_string(),
    })
}

#[uniffi::export]
pub fn wing_decode_control_json(raw: String) -> Result<WingControlEnvelope, WingError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(WingError::InvalidControlMessage {
            detail: "empty control envelope".to_string(),
        });
    }
    serde_json::from_str::<WingControlEnvelope>(trimmed).map_err(|err| {
        WingError::InvalidControlMessage {
            detail: err.to_string(),
        }
    })
}

// ---------------------------------------------------------------------------
// QR Pairing Payload Codec & Discovery Beacon Codec
// ---------------------------------------------------------------------------

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WingPairingPayload {
    pub version: u8,
    pub device_name: String,
    pub host_ips: Vec<String>,
    pub tcp_port: u16,
    pub udp_port: u16,
    pub secret: String,
    pub arrangement: WingArrangement,
    pub confirm_code: String,
}

#[uniffi::export]
pub fn wing_pairing_confirm_code(secret: String) -> String {
    let mut input = Vec::with_capacity(24 + secret.len());
    input.extend_from_slice(b"opad-wing-confirm-v1:");
    input.extend_from_slice(secret.trim().as_bytes());
    let digest = sha256(&input);
    let num = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]) % 1_000_000;
    format!("{num:06}")
}

fn base64url_encode(data: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity((data.len() * 4 + 2) / 3);
    let mut i = 0;
    while i < data.len() {
        let b0 = data[i];
        let b1 = if i + 1 < data.len() { data[i + 1] } else { 0 };
        let b2 = if i + 2 < data.len() { data[i + 2] } else { 0 };

        out.push(TABLE[(b0 >> 2) as usize] as char);
        out.push(TABLE[(((b0 & 0x03) << 4) | (b1 >> 4)) as usize] as char);
        if i + 1 < data.len() {
            out.push(TABLE[(((b1 & 0x0f) << 2) | (b2 >> 6)) as usize] as char);
        }
        if i + 2 < data.len() {
            out.push(TABLE[(b2 & 0x3f) as usize] as char);
        }
        i += 3;
    }
    out
}

fn base64url_decode(input: &str) -> Result<Vec<u8>, WingError> {
    let clean = input.trim().trim_end_matches('=');
    let mut vals = Vec::with_capacity(clean.len());
    for b in clean.bytes() {
        let v = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'-' | b'+' => 62,
            b'_' | b'/' => 63,
            _ => {
                return Err(WingError::InvalidPairingPayload {
                    detail: "invalid base64url character in pairing URI".to_string(),
                });
            }
        };
        vals.push(v);
    }
    if vals.len() % 4 == 1 {
        return Err(WingError::InvalidPairingPayload {
            detail: "invalid base64url length in pairing URI".to_string(),
        });
    }
    let mut out = Vec::with_capacity((vals.len() * 3) / 4);
    let mut i = 0;
    while i < vals.len() {
        let v0 = vals[i];
        let v1 = vals[i + 1];
        out.push((v0 << 2) | (v1 >> 4));
        if i + 2 < vals.len() {
            let v2 = vals[i + 2];
            out.push((v1 << 4) | (v2 >> 2));
            if i + 3 < vals.len() {
                let v3 = vals[i + 3];
                out.push((v2 << 6) | v3);
            }
        }
        i += 4;
    }
    Ok(out)
}

#[derive(Serialize, Deserialize)]
struct CompactQrJson {
    v: u8,
    n: String,
    ips: Vec<String>,
    tp: u16,
    up: u16,
    s: String,
    a: String,
}

#[uniffi::export]
pub fn wing_encode_pairing_uri(payload: WingPairingPayload) -> Result<String, WingError> {
    let secret = payload.secret.trim();
    if secret.is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "pairing secret must be non-empty".to_string(),
        });
    }
    let name = payload.device_name.trim();
    if name.is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "device_name must be non-empty".to_string(),
        });
    }
    let ips: Vec<String> = payload
        .host_ips
        .into_iter()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    if ips.is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "at least one host IP candidate is required".to_string(),
        });
    }
    if payload.tcp_port == 0 || payload.udp_port == 0 {
        return Err(WingError::InvalidPairingPayload {
            detail: "tcp_port and udp_port must be non-zero".to_string(),
        });
    }

    let compact = CompactQrJson {
        v: if payload.version == 0 {
            1
        } else {
            payload.version
        },
        n: name.to_string(),
        ips,
        tp: payload.tcp_port,
        up: payload.udp_port,
        s: secret.to_string(),
        a: match payload.arrangement {
            WingArrangement::WingOnLeft => "left".to_string(),
            WingArrangement::WingOnRight => "right".to_string(),
        },
    };
    let json_bytes = serde_json::to_vec(&compact).map_err(|err| WingError::InvalidPairingPayload {
        detail: err.to_string(),
    })?;
    Ok(format!("opad-wing://v1?d={}", base64url_encode(&json_bytes)))
}

#[uniffi::export]
pub fn wing_decode_pairing_uri(uri: String) -> Result<WingPairingPayload, WingError> {
    let trimmed = uri.trim();
    if trimmed.is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "empty pairing URI".to_string(),
        });
    }

    // Direct JSON fallback
    if trimmed.starts_with('{') {
        let mut parsed: WingPairingPayload =
            serde_json::from_str(trimmed).map_err(|err| WingError::InvalidPairingPayload {
                detail: err.to_string(),
            })?;
        if parsed.confirm_code.trim().is_empty() {
            parsed.confirm_code = wing_pairing_confirm_code(parsed.secret.clone());
        }
        return validate_pairing_payload(parsed);
    }

    let Some(rest) = trimmed.strip_prefix("opad-wing://") else {
        return Err(WingError::InvalidPairingPayload {
            detail: "URI must start with opad-wing://".to_string(),
        });
    };
    let Some((path, query)) = rest.split_once('?') else {
        return Err(WingError::InvalidPairingPayload {
            detail: "missing query string in opad-wing URI".to_string(),
        });
    };
    if path != "v1" && path != "v1/" {
        return Err(WingError::InvalidPairingPayload {
            detail: format!("unsupported pairing URI version: {path}"),
        });
    }

    let mut params: HashMap<String, String> = HashMap::new();
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            params.insert(k.to_string(), v.to_string());
        }
    }

    if let Some(encoded) = params.get("d") {
        let raw_bytes = base64url_decode(encoded)?;
        let compact: CompactQrJson = serde_json::from_slice(&raw_bytes).map_err(|err| {
            WingError::InvalidPairingPayload {
                detail: err.to_string(),
            }
        })?;
        let arrangement = match compact.a.as_str() {
            "left" => WingArrangement::WingOnLeft,
            "right" => WingArrangement::WingOnRight,
            other => {
                return Err(WingError::InvalidPairingPayload {
                    detail: format!("invalid arrangement: {other}"),
                });
            }
        };
        let confirm_code = wing_pairing_confirm_code(compact.s.clone());
        return validate_pairing_payload(WingPairingPayload {
            version: compact.v,
            device_name: compact.n,
            host_ips: compact.ips,
            tcp_port: compact.tp,
            udp_port: compact.up,
            secret: compact.s,
            arrangement,
            confirm_code,
        });
    }

    // Plain query parameter fallback (`ips=a,b&tcp=8493&udp=8492&secret=...&name=...&side=right`)
    let ips_raw = params.get("ips").or_else(|| params.get("host")).cloned().unwrap_or_default();
    let host_ips: Vec<String> = ips_raw
        .split(',')
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    let tcp_port = params
        .get("tcp")
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(WING_DEFAULT_TCP_PORT);
    let udp_port = params
        .get("udp")
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(WING_DEFAULT_UDP_PORT);
    let secret = params.get("secret").cloned().unwrap_or_default();
    let device_name = params
        .get("name")
        .cloned()
        .unwrap_or_else(|| "OPad Host".to_string());
    let arrangement = match params.get("side").map(String::as_str) {
        Some("left") => WingArrangement::WingOnLeft,
        _ => WingArrangement::WingOnRight,
    };
    let confirm_code = wing_pairing_confirm_code(secret.clone());
    validate_pairing_payload(WingPairingPayload {
        version: 1,
        device_name,
        host_ips,
        tcp_port,
        udp_port,
        secret,
        arrangement,
        confirm_code,
    })
}

fn validate_pairing_payload(payload: WingPairingPayload) -> Result<WingPairingPayload, WingError> {
    if payload.version != 1 {
        return Err(WingError::InvalidPairingPayload {
            detail: format!("unsupported pairing payload version: {}", payload.version),
        });
    }
    if payload.device_name.trim().is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "device_name must be non-empty".to_string(),
        });
    }
    if payload.host_ips.is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "host_ips must be non-empty".to_string(),
        });
    }
    if payload.secret.trim().is_empty() {
        return Err(WingError::InvalidPairingPayload {
            detail: "secret must be non-empty".to_string(),
        });
    }
    if payload.tcp_port == 0 || payload.udp_port == 0 {
        return Err(WingError::InvalidPairingPayload {
            detail: "ports must be non-zero".to_string(),
        });
    }
    Ok(payload)
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WingDiscoveryBeacon {
    pub node_id: String,
    pub device_name: String,
    pub os: String,
    pub tcp_port: u16,
    pub udp_port: u16,
    pub pairing_active: bool,
    pub arrangement: WingArrangement,
    pub hosts: Vec<String>,
}

#[derive(Serialize, Deserialize)]
struct WireBeaconJson {
    proto: String,
    id: String,
    name: String,
    os: String,
    tcp: u16,
    udp: u16,
    pair: bool,
    side: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    hosts: Vec<String>,
}

#[uniffi::export]
pub fn wing_encode_discovery_beacon(beacon: WingDiscoveryBeacon) -> Result<Vec<u8>, WingError> {
    if beacon.node_id.trim().is_empty() || beacon.device_name.trim().is_empty() {
        return Err(WingError::InvalidBeacon {
            detail: "node_id and device_name must be non-empty".to_string(),
        });
    }
    if beacon.tcp_port == 0 || beacon.udp_port == 0 {
        return Err(WingError::InvalidBeacon {
            detail: "tcp_port and udp_port must be non-zero".to_string(),
        });
    }
    let wire = WireBeaconJson {
        proto: WING_BEACON_PROTO.to_string(),
        id: beacon.node_id,
        name: beacon.device_name,
        os: beacon.os,
        tcp: beacon.tcp_port,
        udp: beacon.udp_port,
        pair: beacon.pairing_active,
        side: match beacon.arrangement {
            WingArrangement::WingOnLeft => "left".to_string(),
            WingArrangement::WingOnRight => "right".to_string(),
        },
        hosts: wing_rank_connect_addresses(beacon.hosts),
    };
    serde_json::to_vec(&wire).map_err(|err| WingError::InvalidBeacon {
        detail: err.to_string(),
    })
}

#[uniffi::export]
pub fn wing_decode_discovery_beacon(raw: Vec<u8>) -> Result<WingDiscoveryBeacon, WingError> {
    if raw.is_empty() || raw.len() > 2048 {
        return Err(WingError::InvalidBeacon {
            detail: format!("invalid beacon size: {}", raw.len()),
        });
    }
    let wire: WireBeaconJson =
        serde_json::from_slice(&raw).map_err(|err| WingError::InvalidBeacon {
            detail: err.to_string(),
        })?;
    if wire.proto != WING_BEACON_PROTO {
        return Err(WingError::InvalidBeacon {
            detail: format!("unexpected beacon proto: {}", wire.proto),
        });
    }
    if wire.id.trim().is_empty() || wire.name.trim().is_empty() || wire.tcp == 0 || wire.udp == 0 {
        return Err(WingError::InvalidBeacon {
            detail: "incomplete beacon metadata".to_string(),
        });
    }
    let arrangement = match wire.side.as_str() {
        "left" => WingArrangement::WingOnLeft,
        _ => WingArrangement::WingOnRight,
    };
    Ok(WingDiscoveryBeacon {
        node_id: wire.id,
        device_name: wire.name,
        os: wire.os,
        tcp_port: wire.tcp,
        udp_port: wire.udp,
        pairing_active: wire.pair,
        arrangement,
        hosts: wing_rank_connect_addresses(wire.hosts),
    })
}

// ---------------------------------------------------------------------------
// Offline-First Transport Interface Ranking (USB-C > Hotspot > LAN > Tailscale)
// ---------------------------------------------------------------------------

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingTransportKind {
    UsbTether,
    LocalHotspot,
    SharedLan,
    Tailscale,
    Other,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WingInterfaceCandidate {
    pub iface_name: String,
    pub ip: String,
    pub kind: WingTransportKind,
    pub priority: u32,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WingAutoTrustPolicy {
    UsbTether,
    TailscaleCgnat,
    PreviouslyPaired,
    RequireManualOrControlApi,
}

#[uniffi::export]
pub fn wing_is_tailscale_ipv4(ip: String) -> bool {
    is_tailscale_ipv4(ip.trim())
}

/// Evaluates whether a peer connecting on `(transport, peer_ip)` qualifies for zero-ceremony
/// auto-pairing (no QR scan or 6-digit PIN required):
/// - Physical USB-C tether (`UsbTether` or Android RNDIS `192.168.42.*`)
/// - WireGuard-authenticated Tailscale CGNAT (`100.64.0.0/10`, verified strictly from peer IP)
/// - Previously paired peer on any transport (`already_paired == true`)
/// Never trusts an untrusted LAN/Hotspot first-time peer even if it claims `Tailscale`.
#[uniffi::export]
pub fn wing_classify_auto_trust(
    transport: WingTransportKind,
    peer_ip: String,
    already_paired: bool,
) -> WingAutoTrustPolicy {
    if already_paired {
        return WingAutoTrustPolicy::PreviouslyPaired;
    }
    let ip_trim = peer_ip.trim();
    if is_tailscale_ipv4(ip_trim) {
        return WingAutoTrustPolicy::TailscaleCgnat;
    }
    if transport == WingTransportKind::UsbTether || ip_trim.starts_with("192.168.42.") {
        return WingAutoTrustPolicy::UsbTether;
    }
    if transport == WingTransportKind::Tailscale && ip_trim.is_empty() {
        return WingAutoTrustPolicy::TailscaleCgnat;
    }
    WingAutoTrustPolicy::RequireManualOrControlApi
}

#[uniffi::export]
pub fn wing_should_auto_pair(
    transport: WingTransportKind,
    peer_ip: String,
    already_paired: bool,
) -> bool {
    !matches!(
        wing_classify_auto_trust(transport, peer_ip, already_paired),
        WingAutoTrustPolicy::RequireManualOrControlApi
    )
}

fn is_tailscale_ipv4(ip: &str) -> bool {
    let mut parts = ip.split('.');
    let (Some(a), Some(b), Some(_), Some(_)) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return false;
    };
    if parts.next().is_some() {
        return false;
    }
    match (a.parse::<u8>(), b.parse::<u8>()) {
        (Ok(100), Ok(second)) => (64..=127).contains(&second),
        _ => false,
    }
}

fn is_rfc1918_172(ip: &str) -> bool {
    let mut parts = ip.split('.');
    let (Some(a), Some(b), Some(_), Some(_)) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return false;
    };
    if parts.next().is_some() {
        return false;
    }
    match (a.parse::<u8>(), b.parse::<u8>()) {
        (Ok(172), Ok(second)) => (16..=31).contains(&second),
        _ => false,
    }
}

fn is_usb_ethernet_apple_iface(lower: &str) -> bool {
    if let Some(rest) = lower.strip_prefix("en") {
        if let Ok(num) = rest.parse::<u32>() {
            // On iPadOS/iOS, en0 is Wi-Fi; USB-C Ethernet / Android USB tether appears on en2+
            return num >= 2;
        }
    }
    false
}

#[uniffi::export]
pub fn wing_classify_interface(iface_name: String, ip: String) -> WingTransportKind {
    let lower = iface_name.trim().to_ascii_lowercase();
    let ip_trim = ip.trim();

    if lower.starts_with("rndis")
        || lower.starts_with("usb")
        || lower.starts_with("ncm")
        || lower.starts_with("eth")
        || is_usb_ethernet_apple_iface(&lower)
        || ip_trim.starts_with("192.168.42.")
    {
        return WingTransportKind::UsbTether;
    }

    if lower.starts_with("ap")
        || lower.starts_with("swlan")
        || lower.starts_with("softap")
        || lower == "wlan1"
        || lower.starts_with("bridge")
        || ip_trim.starts_with("192.168.43.")
        || ip_trim.starts_with("192.168.49.")
        || ip_trim.starts_with("172.20.10.")
    {
        return WingTransportKind::LocalHotspot;
    }

    if lower.starts_with("tun")
        || lower.starts_with("utun")
        || lower.starts_with("tailscale")
        || is_tailscale_ipv4(ip_trim)
    {
        return WingTransportKind::Tailscale;
    }

    if lower.starts_with("wlan")
        || lower == "en0"
        || lower == "en1"
        || lower.starts_with("wifi")
        || ip_trim.starts_with("192.168.")
        || ip_trim.starts_with("10.")
        || is_rfc1918_172(ip_trim)
    {
        return WingTransportKind::SharedLan;
    }

    WingTransportKind::Other
}

fn transport_priority(kind: WingTransportKind) -> u32 {
    match kind {
        WingTransportKind::UsbTether => 10,
        WingTransportKind::LocalHotspot => 20,
        WingTransportKind::SharedLan => 30,
        WingTransportKind::Tailscale => 40,
        WingTransportKind::Other => 100,
    }
}

/// Filters invalid/loopback addresses, classifies each address, and returns its priority
/// strictly in LAN-first order: USB-C (10) < LocalHotspot (20) < SharedLan (30) < Tailscale (40) < Other (100).
fn connect_address_priority(ip: &str) -> u32 {
    if ip.starts_with("192.168.42.") {
        10 // USB-C RNDIS tether
    } else if ip.starts_with("172.20.10.")
        || ip.starts_with("192.168.43.")
        || ip.starts_with("192.168.49.")
    {
        20 // Local phone hotspot
    } else if ip.starts_with("192.168.") || ip.starts_with("10.") || is_rfc1918_172(ip) {
        30 // Shared LAN Wi-Fi
    } else if is_tailscale_ipv4(ip) {
        40 // WireGuard Tailscale 100.64.0.0/10 (automatic fallback)
    } else {
        100
    }
}

/// Filters loopback/invalid IPs, deduplicates, and ranks target peer addresses in
/// LAN-first connection order: USB-C > Hotspot > LAN > Tailscale (100.64.0.0/10) > Other.
#[uniffi::export]
pub fn wing_rank_connect_addresses(ips: Vec<String>) -> Vec<String> {
    let mut ranked: Vec<(u32, usize, String)> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for (idx, raw) in ips.into_iter().enumerate() {
        let ip = raw.trim().to_string();
        if ip.is_empty()
            || ip.starts_with("127.")
            || ip == "0.0.0.0"
            || ip == "::1"
            || ip.starts_with("169.254.")
            || ip.contains(' ')
        {
            continue;
        }
        if seen.insert(ip.clone()) {
            ranked.push((connect_address_priority(&ip), idx, ip));
        }
    }
    ranked.sort_by_key(|(prio, idx, _)| (*prio, *idx));
    ranked.into_iter().map(|(_, _, ip)| ip).collect()
}

#[uniffi::export]
pub fn wing_rank_interfaces(candidates: Vec<WingInterfaceCandidate>) -> Vec<WingInterfaceCandidate> {
    let mut ranked: Vec<WingInterfaceCandidate> = Vec::new();
    let mut seen_ips: HashSet<String> = HashSet::new();

    for cand in candidates {
        let ip = cand.ip.trim().to_string();
        if ip.is_empty()
            || ip.starts_with("127.")
            || ip == "0.0.0.0"
            || ip == "::1"
            || ip.contains(':')
        {
            continue;
        }
        let kind = wing_classify_interface(cand.iface_name.clone(), ip.clone());
        let priority = transport_priority(kind);
        ranked.push(WingInterfaceCandidate {
            iface_name: cand.iface_name,
            ip,
            kind,
            priority,
        });
    }

    ranked.sort_by(|a, b| {
        a.priority
            .cmp(&b.priority)
            .then_with(|| a.iface_name.cmp(&b.iface_name))
            .then_with(|| a.ip.cmp(&b.ip))
    });

    ranked.retain(|c| seen_ips.insert(c.ip.clone()));
    ranked
}

// ---------------------------------------------------------------------------
// Comprehensive Unit + Property / Fault-Injection Tests
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    fn ipad_display() -> WingDisplayRect {
        WingDisplayRect {
            name: "iPad Pro".to_string(),
            width: 1366.0,
            height: 1024.0,
            scale: 2.0,
        }
    }

    fn fold_unfolded_display() -> WingDisplayRect {
        WingDisplayRect {
            name: "Fold Unfolded".to_string(),
            width: 1224.0,
            height: 924.0,
            scale: 2.0,
        }
    }

    fn fold_cover_display() -> WingDisplayRect {
        WingDisplayRect {
            name: "Fold Cover".to_string(),
            width: 416.0,
            height: 986.0,
            scale: 3.0,
        }
    }

    #[test]
    fn sha256_and_hmac_match_nist_and_rfc_vectors() {
        assert_eq!(
            wing_sha256_hex(b"abc".to_vec()),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        // RFC 4231 Test Case 2: key = "Jefe", data = "what do ya want for nothing?"
        let mac = hmac_sha256(b"Jefe", b"what do ya want for nothing?");
        let hex: String = mac.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            hex,
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        );
    }

    #[test]
    fn ogc1_roundtrip_all_message_types_plaintext_and_aead() {
        let keys = wing_derive_lan_keys("test-wing-secret-2026".to_string()).unwrap();
        let events = vec![
            WingControlEvent {
                session_id: 0x1122334455667788,
                role_flags: 0x0003,
                ..WingControlEvent::empty(WingMsgType::Hello, 1, 100)
            },
            WingControlEvent {
                nonce_val: 0xdeadbeefcafebabe,
                ..WingControlEvent::empty(WingMsgType::Ping, 2, 101)
            },
            WingControlEvent {
                nonce_val: 0xdeadbeefcafebabe,
                ..WingControlEvent::empty(WingMsgType::Pong, 3, 102)
            },
            WingControlEvent {
                edge: Some(WingEdge::Left),
                pos: 0.42,
                modifiers: 0x05,
                ..WingControlEvent::empty(WingMsgType::Enter, 4, 103)
            },
            WingControlEvent {
                edge: Some(WingEdge::Right),
                pos: 0.75,
                ..WingControlEvent::empty(WingMsgType::Leave, 5, 104)
            },
            WingControlEvent {
                dx: -12.5,
                dy: 8.25,
                ..WingControlEvent::empty(WingMsgType::PointerRel, 6, 105)
            },
            WingControlEvent {
                nx: 0.25,
                ny: 0.875,
                ..WingControlEvent::empty(WingMsgType::PointerAbs, 7, 106)
            },
            WingControlEvent {
                button: BTN_LEFT,
                state: 1,
                ..WingControlEvent::empty(WingMsgType::Button, 8, 107)
            },
            WingControlEvent {
                dx: 0.0,
                dy: -3.5,
                ..WingControlEvent::empty(WingMsgType::Scroll, 9, 108)
            },
            WingControlEvent {
                keycode: KEY_ESC,
                state: 1,
                ..WingControlEvent::empty(WingMsgType::Key, 10, 109)
            },
            WingControlEvent {
                depressed: 0x01,
                latched: 0x02,
                locked: 0x04,
                ..WingControlEvent::empty(WingMsgType::Modifiers, 11, 110)
            },
            WingControlEvent::empty(WingMsgType::ReleaseAll, 12, 111),
        ];

        let window = WingReplayWindow::new(256);
        for ev in events {
            // Plaintext check (compact 16..28 byte wire size)
            let raw_plain = wing_encode_packet(ev.clone(), None, 0).unwrap();
            assert!((16..=28).contains(&raw_plain.len()));
            let decoded_plain = wing_decode_packet(raw_plain, None, false, None).unwrap();
            assert!(!decoded_plain.was_encrypted);
            assert_eq!(decoded_plain.event.msg_type, ev.msg_type);
            assert_eq!(decoded_plain.event.seq, ev.seq);
            assert_eq!(decoded_plain.event.ts_ms, ev.ts_ms);

            // AEAD check
            let raw_enc = wing_encode_packet(ev.clone(), Some(keys.clone()), 7).unwrap();
            let decoded_enc =
                wing_decode_packet(raw_enc, Some(keys.clone()), true, Some(window.clone()))
                    .unwrap();
            assert!(decoded_enc.was_encrypted);
            assert_eq!(decoded_enc.event, ev);
        }
    }

    #[test]
    fn fault_injection_corrupt_tampered_wrong_magic_version_and_replay() {
        let keys = wing_derive_lan_keys("wing-secret-aead".to_string()).unwrap();
        let ev = WingControlEvent {
            dx: 4.5,
            dy: -2.0,
            ..WingControlEvent::empty(WingMsgType::PointerRel, 100, 5000)
        };
        let valid = wing_encode_packet(ev.clone(), Some(keys.clone()), 1).unwrap();

        // 1. Truncated packets
        for cut in [0, 4, 15, 16, 20, valid.len() - 1] {
            let err = wing_decode_packet(valid[..cut].to_vec(), Some(keys.clone()), true, None);
            assert!(err.is_err(), "cut {cut} should fail");
        }

        // 2. Wrong magic
        let mut bad_magic = valid.clone();
        bad_magic[0] = b'X';
        assert!(matches!(
            wing_decode_packet(bad_magic, Some(keys.clone()), true, None),
            Err(WingError::InvalidPacket { .. })
        ));

        // 3. Wrong version
        let mut bad_ver = valid.clone();
        bad_ver[4] = 99;
        assert!(matches!(
            wing_decode_packet(bad_ver, Some(keys.clone()), true, None),
            Err(WingError::InvalidPacket { .. })
        ));

        // 4. Tampered ciphertext & tag (must not poison replay window!)
        let window = WingReplayWindow::new(256);
        let mut tampered_ct = valid.clone();
        let ct_idx = OGC1_HEADER_SIZE + OGC1_NONCE_SIZE + 1;
        tampered_ct[ct_idx] ^= 0x80;
        assert!(matches!(
            wing_decode_packet(
                tampered_ct,
                Some(keys.clone()),
                true,
                Some(window.clone())
            ),
            Err(WingError::AuthFailed { .. })
        ));

        let mut tampered_tag = valid.clone();
        let last = tampered_tag.len() - 1;
        tampered_tag[last] ^= 0x01;
        assert!(matches!(
            wing_decode_packet(
                tampered_tag,
                Some(keys.clone()),
                true,
                Some(window.clone())
            ),
            Err(WingError::AuthFailed { .. })
        ));

        // 5. Plaintext rejected when require_encrypted = true
        let plain = wing_encode_packet(ev.clone(), None, 0).unwrap();
        assert!(matches!(
            wing_decode_packet(plain, Some(keys.clone()), true, Some(window.clone())),
            Err(WingError::AuthFailed { .. })
        ));

        // 6. Valid packet succeeds even after tampered attempts on same seq
        let ok = wing_decode_packet(valid.clone(), Some(keys.clone()), true, Some(window.clone()));
        assert!(ok.is_ok());

        // 7. Immediate replay rejected
        assert!(matches!(
            wing_decode_packet(valid, Some(keys.clone()), true, Some(window.clone())),
            Err(WingError::ReplayDetected { seq: 100 })
        ));

        // 8. Out-of-order within 256-window accepted, duplicate rejected, >256 old rejected
        let w = WingReplayWindow::new(256);
        assert!(w.check_and_record(500));
        assert!(w.check_and_record(400)); // within 256
        assert!(!w.check_and_record(400)); // duplicate
        assert!(w.check_and_record(245)); // 500 - 256 = 244, so 245 is inside window
        assert!(!w.check_and_record(244)); // boundary excluded (<= max - 256)
        assert!(!w.check_and_record(10)); // far too old
        assert!(w.check_and_record(501));
        assert!(!w.check_and_record(245)); // now expired by window slide
    }

    #[test]
    fn layout_and_cursor_tracker_zero_friction_crossing_and_mismatched_resolutions() {
        // Wing on Right: iPad 1366x1024 -> Fold Unfolded 1224x924
        let layout_right = WingDeskLayout {
            host_display: ipad_display(),
            wing_display: fold_unfolded_display(),
            arrangement: WingArrangement::WingOnRight,
            vertical_offset: 0.0,
        };

        // Mid-screen movement does not cross
        assert!(wing_check_edge_crossing(layout_right.clone(), 500.0, 512.0, 10.0, 0.0).is_none());

        // Instant 0 ms crossing at right edge (1365.0 + 1.0 >= 1365.0)
        let cross = wing_check_edge_crossing(layout_right.clone(), 1364.5, 511.5, 1.0, 0.0)
            .expect("should cross immediately");
        assert_eq!(cross.from_monitor, WingMonitor::Host);
        assert_eq!(cross.to_monitor, WingMonitor::Wing);
        assert_eq!(cross.exit_edge, WingEdge::Right);
        assert_eq!(cross.entry_edge, WingEdge::Left);
        assert!((cross.normalized_pos - 0.5).abs() < 0.01);
        assert!((cross.entry_x - 2.0).abs() < 0.01);
        assert!((cross.entry_y - 461.5).abs() < 2.0);

        // Tracker enters Wing with crisp 12pt safe inset and slides smoothly, returning normalized (nx, ny)
        let tracker = WingCursorTracker::new(layout_right.clone());
        let entered = tracker.enter_wing(cross.normalized_pos);
        assert!((entered.x - 12.0).abs() < 0.01);

        let moved = tracker.step_remote_cursor(100.0, 2000.0);
        assert!(moved.crossing.is_none());
        assert!((moved.x - 112.0).abs() < 0.01);
        assert!((moved.y - 923.0).abs() < 0.01); // clamped to Wing height - 1
        assert!((moved.nx - (112.0 / 1223.0)).abs() < 1e-6);
        assert!((moved.ny - 1.0).abs() < 1e-6);

        // Slide back past x = 0 -> immediate return to Host Right edge
        let returned = tracker.step_remote_cursor(-150.0, 0.0);
        let back = returned.crossing.expect("should slide back to Host");
        assert_eq!(back.from_monitor, WingMonitor::Wing);
        assert_eq!(back.to_monitor, WingMonitor::Host);
        assert_eq!(back.exit_edge, WingEdge::Left);
        assert_eq!(back.entry_edge, WingEdge::Right);
        assert!((back.normalized_pos - 1.0).abs() < 0.01);
        assert!((back.entry_y - 1023.0).abs() < 0.01);
        assert!((returned.nx - 0.0).abs() < 1e-6);

        // Wing on Left with narrow secondary display (416x986) and vertical offset +0.5
        let layout_left = WingDeskLayout {
            host_display: ipad_display(),
            wing_display: fold_cover_display(),
            arrangement: WingArrangement::WingOnLeft,
            vertical_offset: 0.5,
        };
        let left_cross = wing_check_edge_crossing(layout_left.clone(), 0.5, 511.5, -1.0, 0.0)
            .expect("should cross left edge");
        assert_eq!(left_cross.exit_edge, WingEdge::Left);
        assert_eq!(left_cross.entry_edge, WingEdge::Right);
        // 0.5 - 0.5 * 0.5 = 0.25
        assert!((left_cross.normalized_pos - 0.25).abs() < 0.01);

        let tracker_left = WingCursorTracker::new(layout_left);
        let p = tracker_left.enter_wing(left_cross.normalized_pos);
        assert!((p.x - 403.0).abs() < 0.01);
        // -5.0 / +5.0 micro-jitter right after entry must NOT bounce back
        assert!(tracker_left.step_remote_cursor(5.0, 0.0).crossing.is_none());
        let back_right = tracker_left.step_remote_cursor(40.0, 0.0);
        let c = back_right.crossing.expect("should cross back right");
        assert_eq!(c.to_monitor, WingMonitor::Host);
        assert_eq!(c.entry_edge, WingEdge::Left);
        // Reciprocal offset restores ~0.5
        assert!((c.normalized_pos - 0.5).abs() < 0.02);
    }

    #[test]
    fn watchdog_and_panic_escape_fsm_invariants_zero_stuck_state() {
        assert!(!wing_should_auto_release(1400, 1000, 400));
        assert!(wing_should_auto_release(1401, 1000, 400));
        assert!(!wing_should_auto_release(1800, 1000, 0)); // 800ms Tailscale gap ok under 2000ms default
        assert!(wing_should_auto_release(3001, 1000, 0)); // past 2000ms default
        assert!(!wing_should_auto_release(900, 1000, 400)); // clock skew safe

        let fsm = WingSessionFsm::new(400);
        assert_eq!(fsm.state(), WingSessionState::Idle);
        fsm.start_discovery();
        assert_eq!(fsm.state(), WingSessionState::Discovering);
        fsm.begin_pairing();
        assert_eq!(fsm.state(), WingSessionState::Pairing);

        // Cannot enter wing before connected
        let blocked = fsm.on_enter_wing(1000);
        assert_eq!(blocked.active_monitor, WingMonitor::Host);

        fsm.on_connected(1000);
        assert_eq!(fsm.state(), WingSessionState::ActiveOnHost);

        // Enter Wing while heartbeat fresh
        let entered = fsm.on_enter_wing(1100);
        assert_eq!(entered.state, WingSessionState::ActiveOnWing);
        assert_eq!(entered.active_monitor, WingMonitor::Wing);
        assert!(!entered.emit_release_all);

        // Within 400 ms watchdog: stays on Wing
        let ok_tick = fsm.on_watchdog_tick(1399);
        assert_eq!(ok_tick.state, WingSessionState::ActiveOnWing);
        assert!(!ok_tick.emit_release_all);

        // Past 400 ms watchdog: auto-releases to Host + ReleaseAll
        let expired = fsm.on_watchdog_tick(1401);
        assert_eq!(expired.state, WingSessionState::ActiveOnHost);
        assert_eq!(expired.active_monitor, WingMonitor::Host);
        assert!(expired.emit_release_all);
        assert_eq!(expired.reason, Some(WingEscapeReason::WatchdogTimeout));

        // Fresh pong allows re-entry, then every escape trigger guarantees ReleaseAll + Host
        for reason in [
            WingEscapeReason::SuperMonitorSwitch,
            WingEscapeReason::PanicChord,
            WingEscapeReason::HostTouch,
            WingEscapeReason::AppBackgroundOrLock,
            WingEscapeReason::RemoteLeave,
        ] {
            fsm.on_pong(2000);
            assert_eq!(fsm.on_enter_wing(2050).state, WingSessionState::ActiveOnWing);
            let esc = fsm.on_escape(reason);
            assert_eq!(esc.state, WingSessionState::ActiveOnHost);
            assert_eq!(esc.active_monitor, WingMonitor::Host);
            assert!(esc.emit_release_all);
            assert_eq!(esc.reason, Some(reason));
        }

        // Sudden disconnect from ActiveOnWing guarantees Disconnected + Host + ReleaseAll
        fsm.on_pong(3000);
        assert_eq!(fsm.on_enter_wing(3050).state, WingSessionState::ActiveOnWing);
        let disc = fsm.on_disconnected(WingEscapeReason::SocketError);
        assert_eq!(disc.state, WingSessionState::Disconnected);
        assert_eq!(disc.active_monitor, WingMonitor::Host);
        assert!(disc.emit_release_all);
    }

    #[test]
    fn control_envelopes_qr_pairing_beacon_and_transport_ranking() {
        let mut palette = HashMap::new();
        palette.insert("background".to_string(), "#1a1b26".to_string());
        palette.insert("accent".to_string(), "#7aa2f7".to_string());

        let envelopes = vec![
            WingControlEnvelope::Hello {
                device_name: "iPad Pro".to_string(),
                os: "ipados".to_string(),
                width: 1366,
                height: 1024,
                scale: 2.0,
                mode: "host".to_string(),
            },
            WingControlEnvelope::ThemeSync {
                slug: "tokyo-night".to_string(),
                name: "Tokyo Night".to_string(),
                is_dark: true,
                palette_hex: palette,
            },
            WingControlEnvelope::WorkspaceStripSync {
                host_workspaces: vec![1, 2, 3],
                wing_workspaces: vec![4, 5],
                active_workspace: 4,
                active_monitor: WingMonitor::Wing,
            },
            WingControlEnvelope::ClipboardSync {
                mime_type: "text/plain".to_string(),
                text: Some("hello wing".to_string()),
                bytes_base64: None,
                sha256_hex: wing_sha256_hex(b"hello wing".to_vec()),
                timestamp_ms: 123456789,
            },
            WingControlEnvelope::PaneThrow {
                pane_id: "pane-web-1".to_string(),
                target_monitor: WingMonitor::Wing,
                target_workspace: Some(4),
                payload: WingPanePayload::Web {
                    url: "https://omarchy.org/manual".to_string(),
                    scroll_x: 0.0,
                    scroll_y: 420.5,
                    title: "Omarchy Manual".to_string(),
                    desktop_mode: true,
                    shields_enabled: true,
                },
                start_drag: true,
                drop_norm_y: Some(0.42),
            },
            WingControlEnvelope::PaneThrow {
                pane_id: "pane-term-1".to_string(),
                target_monitor: WingMonitor::Wing,
                target_workspace: Some(4),
                payload: WingPanePayload::Terminal {
                    mode: WingTerminalMode::PtyProxy,
                    host: None,
                    user: None,
                    port: None,
                    attach_cmd: None,
                    cwd: Some("/home/user/opad".to_string()),
                    pty_stream_id: Some("pty-local-1".to_string()),
                    title: "Linux Shell".to_string(),
                },
                start_drag: false,
                drop_norm_y: None,
            },
            WingControlEnvelope::PaneThrow {
                pane_id: "pane-note-1".to_string(),
                target_monitor: WingMonitor::Host,
                target_workspace: Some(2),
                payload: WingPanePayload::Note {
                    title: "Flight Notes".to_string(),
                    path: Some("Notes/flight.md".to_string()),
                    content: "# Offline notes".to_string(),
                },
                start_drag: false,
                drop_norm_y: None,
            },
            WingControlEnvelope::PtyFrame {
                stream_id: "pty-local-1".to_string(),
                kind: WingPtyFrameKind::Stdout,
                data_base64: Some(wing_base64_encode(b"\x1b[32mok\x1b[0m\r\n".to_vec())),
                cols: None,
                rows: None,
            },
            WingControlEnvelope::PtyFrame {
                stream_id: "pty-local-1".to_string(),
                kind: WingPtyFrameKind::Resize,
                data_base64: None,
                cols: Some(120),
                rows: Some(38),
            },
            WingControlEnvelope::Heartbeat {
                seq: 42,
                sent_at_ms: 1000,
                rtt_ms: Some(0.85),
            },
            WingControlEnvelope::ReleaseAll {
                reason: "panic_chord".to_string(),
            },
            WingControlEnvelope::Disconnect {
                reason: "user_closed".to_string(),
            },
        ];

        for env in envelopes {
            let encoded = wing_encode_control_json(env.clone()).unwrap();
            let decoded = wing_decode_control_json(encoded).unwrap();
            assert_eq!(decoded, env);
        }

        // QR pairing URI round-trip
        let payload = WingPairingPayload {
            version: 1,
            device_name: "iPad Pro".to_string(),
            host_ips: vec!["172.20.10.2".to_string(), "192.168.1.42".to_string()],
            tcp_port: 8493,
            udp_port: 8492,
            secret: "ephemeral-secret-xyz".to_string(),
            arrangement: WingArrangement::WingOnRight,
            confirm_code: wing_pairing_confirm_code("ephemeral-secret-xyz".to_string()),
        };
        let uri = wing_encode_pairing_uri(payload.clone()).unwrap();
        assert!(uri.starts_with("opad-wing://v1?d="));
        assert!(uri.len() < 192, "QR URI must stay compact for low-density QR");
        let parsed = wing_decode_pairing_uri(uri).unwrap();
        assert_eq!(parsed, payload);
        assert_eq!(parsed.confirm_code.len(), 6);

        // Discovery beacon round-trip (hosts normalized into LAN-first order)
        let beacon = WingDiscoveryBeacon {
            node_id: "node-1234".to_string(),
            device_name: "iPad Pro".to_string(),
            os: "ipados".to_string(),
            tcp_port: 8493,
            udp_port: 8492,
            pairing_active: true,
            arrangement: WingArrangement::WingOnLeft,
            hosts: vec!["192.168.1.40".to_string(), "100.64.0.22".to_string()],
        };
        let b_bytes = wing_encode_discovery_beacon(beacon.clone()).unwrap();
        let b_dec = wing_decode_discovery_beacon(b_bytes).unwrap();
        assert_eq!(b_dec, beacon);

        // LAN-first transport ranking: USB-C (10) < Hotspot (20) < LAN (30) < Tailscale (40) < Other (100)
        let ranked = wing_rank_interfaces(vec![
            WingInterfaceCandidate {
                iface_name: "tun0".to_string(),
                ip: "100.100.1.5".to_string(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "wlan0".to_string(),
                ip: "192.168.1.25".to_string(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "lo".to_string(),
                ip: "127.0.0.1".to_string(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "ap0".to_string(),
                ip: "192.168.43.1".to_string(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "rndis0".to_string(),
                ip: "192.168.42.129".to_string(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
            WingInterfaceCandidate {
                iface_name: "wan0".to_string(),
                ip: "203.0.113.10".to_string(),
                kind: WingTransportKind::Other,
                priority: 0,
            },
        ]);
        assert_eq!(ranked.len(), 5);
        assert_eq!(ranked[0].kind, WingTransportKind::UsbTether);
        assert_eq!(ranked[0].priority, 10);
        assert_eq!(ranked[1].kind, WingTransportKind::LocalHotspot);
        assert_eq!(ranked[1].priority, 20);
        assert_eq!(ranked[2].kind, WingTransportKind::SharedLan);
        assert_eq!(ranked[2].priority, 30);
        assert_eq!(ranked[3].kind, WingTransportKind::Tailscale);
        assert_eq!(ranked[3].priority, 40);
        assert_eq!(ranked[4].kind, WingTransportKind::Other);
        assert_eq!(ranked[4].priority, 100);

        // Emergency chord + evdev helpers
        assert!(wing_is_release_chord_pressed(wing_default_release_chord()));
        assert!(wing_is_release_chord_pressed(vec![
            KEY_RIGHTCTRL,
            KEY_RIGHTALT,
            KEY_RIGHTSHIFT,
            KEY_ESC
        ]));
        assert!(!wing_is_release_chord_pressed(vec![KEY_LEFTCTRL, KEY_ESC]));
        assert_eq!(wing_evdev_from_name("KEY_A".to_string()), Some(30));
        assert_eq!(wing_evdev_to_mac_keycode(30), Some(0));
        assert_eq!(wing_mac_to_evdev_keycode(0), Some(30));
    }

    #[test]
    fn wire_compatible_byte_for_byte_with_open_garden_vector() {
        let keys = wing_derive_lan_keys("opad-wing-wire-compat".to_string()).unwrap();
        let enc_hex: String = keys.enc_key.iter().map(|b| format!("{b:02x}")).collect();
        let mac_hex: String = keys.mac_key.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            enc_hex,
            "6ffb3f1670f73c76b5195dd5a03fefec153029c2c7e66dabf73e6ca5659a5efc"
        );
        assert_eq!(
            mac_hex,
            "322d3807524c81bd31a26dd8a75df394c9ec09924c70047230d2a634dcf5507b"
        );

        let ev = WingControlEvent {
            dx: -12.5,
            dy: 8.25,
            ..WingControlEvent::empty(WingMsgType::PointerRel, 42, 123_456)
        };
        let pkt = wing_encode_packet(ev.clone(), Some(keys.clone()), 3).unwrap();
        let pkt_hex: String = pkt.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            pkt_hex,
            "4f474331010120000000002a0001e24000000003000000000000002ae1f2368c8596bc9936f4a2ab99d1342b856bf7bb0543c712"
        );
        let decoded = wing_decode_packet(pkt, Some(keys), true, None).unwrap();
        assert!(decoded.was_encrypted);
        assert_eq!(decoded.event, ev);
    }

    #[test]
    fn multi_address_beacon_ranking_and_pair_pending_envelopes() {
        // Ranking prefers USB-C (10) > Hotspot (20) > LAN (30) > Tailscale (40) > Other (100), skipping loopback
        let ranked = wing_rank_connect_addresses(vec![
            "127.0.0.1".to_string(),
            "203.0.113.9".to_string(),
            "100.64.0.88".to_string(),
            "192.168.1.50".to_string(),
            "192.168.43.1".to_string(),
            "192.168.42.129".to_string(),
            "100.64.0.88".to_string(),
        ]);
        assert_eq!(
            ranked,
            vec![
                "192.168.42.129",
                "192.168.43.1",
                "192.168.1.50",
                "100.64.0.88",
                "203.0.113.9",
            ]
        );

        let beacon = WingDiscoveryBeacon {
            node_id: "ipad-node-1".to_string(),
            device_name: "iPad Pro".to_string(),
            os: "ipados".to_string(),
            tcp_port: 8493,
            udp_port: 8492,
            pairing_active: true,
            arrangement: WingArrangement::WingOnRight,
            hosts: vec!["100.64.0.88".to_string(), "192.168.1.50".to_string()],
        };
        let wire = wing_encode_discovery_beacon(beacon).unwrap();
        let decoded = wing_decode_discovery_beacon(wire).unwrap();
        assert_eq!(decoded.hosts, vec!["192.168.1.50", "100.64.0.88"]);

        // Backwards compatibility: beacon JSON without `hosts` field still decodes cleanly
        let legacy = format!(r#"{{"proto":"{WING_BEACON_PROTO}","id":"n1","name":"iPad","os":"ipados","tcp":8493,"udp":8492,"pair":true,"side":"right"}}"#);
        let legacy_dec = wing_decode_discovery_beacon(legacy.into_bytes()).unwrap();
        assert!(legacy_dec.hosts.is_empty());

        // PairPending -> AutoPairGrant / AutoPairDenied round-trip
        let pending = WingControlEnvelope::PairPending {
            host_name: "iPad Pro".to_string(),
            peer_ip: "192.168.1.77".to_string(),
            expires_in_secs: 30,
        };
        let pending_json = wing_encode_control_json(pending.clone()).unwrap();
        assert_eq!(wing_decode_control_json(pending_json).unwrap(), pending);

        let denied = WingControlEnvelope::AutoPairDenied {
            reason: "Declined on iPad".to_string(),
        };
        let denied_json = wing_encode_control_json(denied.clone()).unwrap();
        assert_eq!(wing_decode_control_json(denied_json).unwrap(), denied);
    }

    #[test]
    fn auto_pair_trust_policy_and_full_handshake_to_aead_udp() {
        // USB-C tether -> auto-paired
        assert!(wing_should_auto_pair(
            WingTransportKind::UsbTether,
            "172.20.10.2".to_string(),
            false
        ));
        assert!(wing_should_auto_pair(
            WingTransportKind::SharedLan,
            "192.168.42.129".to_string(),
            false
        ));
        // Tailscale 100.64.0.0/10 -> auto-paired; boundaries 100.63.* and 100.128.* rejected
        assert!(wing_should_auto_pair(
            WingTransportKind::Tailscale,
            "100.64.0.1".to_string(),
            false
        ));
        assert!(wing_should_auto_pair(
            WingTransportKind::Other,
            "100.127.255.254".to_string(),
            false
        ));
        assert!(!wing_should_auto_pair(
            WingTransportKind::Tailscale,
            "100.63.255.254".to_string(),
            false
        ));
        assert!(!wing_should_auto_pair(
            WingTransportKind::Tailscale,
            "100.128.0.1".to_string(),
            false
        ));
        // Untrusted first-time LAN / Hotspot rejected even if claiming Tailscale
        assert!(!wing_should_auto_pair(
            WingTransportKind::SharedLan,
            "192.168.1.50".to_string(),
            false
        ));
        assert!(!wing_should_auto_pair(
            WingTransportKind::SharedLan,
            "10.0.0.5".to_string(),
            false
        ));
        assert!(!wing_should_auto_pair(
            WingTransportKind::Tailscale,
            "192.168.1.50".to_string(),
            false
        ));
        // Previously paired peer trusted on any transport
        assert!(wing_should_auto_pair(
            WingTransportKind::SharedLan,
            "192.168.1.50".to_string(),
            true
        ));
        assert!(wing_should_auto_pair(
            WingTransportKind::LocalHotspot,
            "192.168.43.15".to_string(),
            true
        ));

        // Full AutoPairRequest -> AutoPairGrant -> AEAD OGC1 UDP round-trip
        let req = WingControlEnvelope::AutoPairRequest {
            device_name: "Fold Wing".to_string(),
            os: "android".to_string(),
            width: 1224,
            height: 924,
            scale: 2.0,
            transport: WingTransportKind::Tailscale,
        };
        let req_json = wing_encode_control_json(req.clone()).unwrap();
        assert_eq!(wing_decode_control_json(req_json).unwrap(), req);

        let secret = wing_base64_encode(b"0123456789abcdef0123456789abcdef".to_vec());
        let mut pal = HashMap::new();
        pal.insert("background".to_string(), "#1a1b26".to_string());
        pal.insert("accent".to_string(), "#7aa2f7".to_string());
        let grant = WingControlEnvelope::AutoPairGrant {
            secret_b64: secret.clone(),
            udp_port: 8492,
            host_name: "iPad Pro".to_string(),
            side: WingArrangement::WingOnRight,
            vertical_align: 0.0,
            theme_slug: Some("tokyo-night".to_string()),
            theme_name: Some("Tokyo Night".to_string()),
            theme_is_dark: Some(true),
            theme_palette_hex: Some(pal),
        };
        let grant_json = wing_encode_control_json(grant.clone()).unwrap();
        let decoded_grant = wing_decode_control_json(grant_json).unwrap();
        assert_eq!(decoded_grant, grant);

        let keys = wing_derive_lan_keys(secret).unwrap();
        let mut ev = WingControlEvent::empty(WingMsgType::PointerRel, 7, 1234);
        ev.dx = 12.5;
        ev.dy = -4.0;
        let wire = wing_encode_packet(ev.clone(), Some(keys.clone()), 0).unwrap();
        let rw = WingReplayWindow::new(256);
        let decoded = wing_decode_packet(wire, Some(keys), true, Some(rw)).unwrap();
        assert!(decoded.was_encrypted);
        assert_eq!(decoded.event.msg_type, WingMsgType::PointerRel);
        assert_eq!(decoded.event.dx, 12.5);
        assert_eq!(decoded.event.dy, -4.0);
    }

    #[test]
    fn property_randomized_replay_cursor_and_fsm_invariants() {
        // Deterministic xorshift64 PRNG for zero-dependency property testing
        let mut seed: u64 = 0x9e37_79b9_7f4a_7c15;
        let mut next_u64 = || -> u64 {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };

        // 1. Replay window never accepts duplicates or >256-old seqs across 1,000 samples
        let window = WingReplayWindow::new(256);
        let mut accepted: HashSet<u32> = HashSet::new();
        let mut max_seen: Option<u32> = None;
        for step in 0..1000u32 {
            let base = step.saturating_mul(2);
            let jitter = (next_u64() % 320) as u32;
            let seq = base.saturating_sub(jitter);
            let ok = window.check_and_record(seq);
            let expected = match max_seen {
                None => true,
                Some(m) if seq > m => true,
                Some(m) => {
                    let in_window = m.checked_sub(256).map_or(true, |cut| seq > cut);
                    in_window && !accepted.contains(&seq)
                }
            };
            assert_eq!(ok, expected, "replay invariant failed at step={step} seq={seq}");
            if ok {
                accepted.insert(seq);
                max_seen = Some(max_seen.map_or(seq, |m| m.max(seq)));
            }
        }

        // 2. Cursor tracker stays strictly within display bounds for all finite/non-finite deltas
        let layout = WingDeskLayout {
            host_display: ipad_display(),
            wing_display: fold_unfolded_display(),
            arrangement: WingArrangement::WingOnRight,
            vertical_offset: 0.25,
        };
        let tracker = WingCursorTracker::new(layout);
        tracker.enter_wing(0.5);
        for _ in 0..500 {
            let dx = ((next_u64() % 4000) as f64) - 2000.0;
            let dy = ((next_u64() % 4000) as f64) - 2000.0;
            let step = tracker.step_remote_cursor(dx, dy);
            assert!(step.x >= 0.0 && step.x <= 1223.0);
            assert!(step.y >= 0.0 && step.y <= 923.0);
            if let Some(cross) = step.crossing {
                assert_eq!(cross.to_monitor, WingMonitor::Host);
                assert!((0.0..=1.0).contains(&cross.normalized_pos));
            }
        }
        let non_finite = tracker.step_remote_cursor(f64::NAN, f64::INFINITY);
        assert!(non_finite.x.is_finite() && non_finite.y.is_finite());

        // 3. Watchdog + escape always leaves monitor on Host
        let fsm = WingSessionFsm::new(400);
        let mut now = 10_000u64;
        fsm.on_connected(now);
        for i in 0..200u64 {
            now += (next_u64() % 600) + 1;
            if i % 3 == 0 {
                fsm.on_pong(now);
                fsm.on_enter_wing(now);
            } else if i % 3 == 1 {
                let tick = fsm.on_watchdog_tick(now + 450);
                assert_eq!(tick.active_monitor, WingMonitor::Host);
            } else {
                let esc = fsm.on_escape(WingEscapeReason::PanicChord);
                assert_eq!(esc.active_monitor, WingMonitor::Host);
                assert!(esc.emit_release_all);
            }
        }
    }

    #[test]
    fn workspace_switch_and_throw_focused_request_roundtrip() {
        let ws_env = WingControlEnvelope::WorkspaceSwitch {
            target_monitor: WingMonitor::Wing,
            workspace: 4,
        };
        let ws_json = wing_encode_control_json(ws_env.clone()).unwrap();
        assert_eq!(wing_decode_control_json(ws_json).unwrap(), ws_env);

        let throw_env = WingControlEnvelope::ThrowFocusedRequest {
            target_monitor: WingMonitor::Host,
            target_workspace: Some(2),
        };
        let throw_json = wing_encode_control_json(throw_env.clone()).unwrap();
        assert_eq!(wing_decode_control_json(throw_json).unwrap(), throw_env);
    }

    #[test]
    fn tailscale_gap_replay_reset_and_entry_inset_micro_jitter_regression() {
        // 1. Default 2000ms watchdog survives 800ms Tailscale UDP jitter + TCP heartbeat refresh
        let fsm = WingSessionFsm::new(0);
        fsm.on_connected(10_000);
        let entered = fsm.on_enter_wing(10_800);
        assert_eq!(entered.active_monitor, WingMonitor::Wing);
        assert!(!entered.emit_release_all);
        let tick_800 = fsm.on_watchdog_tick(11_600);
        assert_eq!(tick_800.active_monitor, WingMonitor::Wing);
        fsm.on_pong(11_600); // TCP heartbeat refreshes watchdog
        let tick_after_hb = fsm.on_watchdog_tick(13_000);
        assert_eq!(tick_after_hb.active_monitor, WingMonitor::Wing);
        let expired = fsm.on_watchdog_tick(13_601);
        assert_eq!(expired.active_monitor, WingMonitor::Host);
        assert!(expired.emit_release_all);

        // 2. Reconnect after 1500 packets resets replay window cleanly so seq=1..20 are accepted
        let win = WingReplayWindow::new(256);
        for seq in 1..=1500u32 {
            assert!(win.check_and_record(seq));
        }
        assert!(!win.check_and_record(1)); // stale before reset
        win.reset();
        for seq in 1..=20u32 {
            assert!(win.check_and_record(seq), "fresh seq {} must be accepted after reset", seq);
        }

        // 3. Entry inset 12pt absorbs -5.0 micro-jitter; deliberate slide-back returns cleanly
        let layout = WingDeskLayout {
            host_display: ipad_display(),
            wing_display: fold_unfolded_display(),
            arrangement: WingArrangement::WingOnRight,
            vertical_offset: 0.0,
        };
        let tracker = WingCursorTracker::new(layout);
        let entry = tracker.enter_wing(0.5);
        assert!((entry.x - 12.0).abs() < 0.01);
        let jitter = tracker.step_remote_cursor(-5.0, 0.0);
        assert!(jitter.crossing.is_none());
        let deliberate = tracker.step_remote_cursor(-15.0, 0.0);
        let cross = deliberate.crossing.expect("deliberate slide-back should cross");
        assert_eq!(cross.to_monitor, WingMonitor::Host);
    }

    #[test]
    fn msg_key_atomic_modifiers_and_legacy_3byte_backwards_compat() {
        let keys = wing_derive_lan_keys("atomic-key-secret".to_string()).unwrap();

        // 1. 7-byte atomic encode/decode with depressed u32 (including upper 16 bits)
        let ev = WingControlEvent {
            keycode: 17, // KEY_W
            state: 1,
            depressed: 0x0002_0048,
            modifiers: 0x0048,
            ..WingControlEvent::empty(WingMsgType::Key, 10, 500)
        };
        let plain = wing_encode_packet(ev.clone(), None, 0).unwrap();
        assert_eq!(plain.len(), OGC1_HEADER_SIZE + 7);
        let dec_plain = wing_decode_packet(plain, None, false, None).unwrap();
        assert_eq!(dec_plain.event.keycode, 17);
        assert_eq!(dec_plain.event.state, 1);
        assert_eq!(dec_plain.event.depressed, 0x0002_0048);
        assert_eq!(dec_plain.event.modifiers, 0x0048);

        let aead = wing_encode_packet(ev.clone(), Some(keys.clone()), 2).unwrap();
        let dec_aead = wing_decode_packet(aead, Some(keys.clone()), true, None).unwrap();
        assert_eq!(dec_aead.event, ev);

        // 2. Fallback from modifiers (u16) when depressed == 0
        let mod_only = WingControlEvent {
            keycode: 30, // KEY_A
            state: 1,
            depressed: 0,
            modifiers: 0x0055,
            ..WingControlEvent::empty(WingMsgType::Key, 11, 510)
        };
        let raw_mod = wing_encode_packet(mod_only, Some(keys.clone()), 2).unwrap();
        let dec_mod = wing_decode_packet(raw_mod, Some(keys.clone()), true, None).unwrap();
        assert_eq!(dec_mod.event.depressed, 0x0055);
        assert_eq!(dec_mod.event.modifiers, 0x0055);

        // 3. Legacy 3-byte MSG_KEY plaintext packet decodes with depressed=0, modifiers=0
        let mut legacy_plain = vec![0u8; OGC1_HEADER_SIZE + 3];
        legacy_plain[0..4].copy_from_slice(&OGC1_MAGIC);
        legacy_plain[4] = OGC1_VERSION;
        legacy_plain[5] = 0; // plaintext
        legacy_plain[6] = WingMsgType::Key.wire_code();
        legacy_plain[8..12].copy_from_slice(&12u32.to_be_bytes());
        legacy_plain[12..16].copy_from_slice(&520u32.to_be_bytes());
        legacy_plain[16..18].copy_from_slice(&17u16.to_be_bytes());
        legacy_plain[18] = 1;
        let dec_legacy = wing_decode_packet(legacy_plain, None, false, None).unwrap();
        assert_eq!(dec_legacy.event.keycode, 17);
        assert_eq!(dec_legacy.event.state, 1);
        assert_eq!(dec_legacy.event.depressed, 0);
        assert_eq!(dec_legacy.event.modifiers, 0);

        // 4. Legacy 3-byte MSG_KEY AEAD packet also decodes cleanly
        let legacy_payload = [0u8, 28, 1]; // KEY_ENTER, down
        let mut hdr = [0u8; OGC1_HEADER_SIZE];
        hdr[0..4].copy_from_slice(&OGC1_MAGIC);
        hdr[4] = OGC1_VERSION;
        hdr[5] = OGC1_FLAG_ENCRYPTED;
        hdr[6] = WingMsgType::Key.wire_code();
        hdr[8..12].copy_from_slice(&13u32.to_be_bytes());
        hdr[12..16].copy_from_slice(&530u32.to_be_bytes());
        let mut nonce = [0u8; OGC1_NONCE_SIZE];
        nonce[0..4].copy_from_slice(&0u32.to_be_bytes());
        nonce[4..12].copy_from_slice(&13u64.to_be_bytes());
        let ks = ctr_keystream(&keys.enc_key, &nonce, legacy_payload.len());
        let ct = xor_bytes(&legacy_payload, &ks);
        let mut mac_in = Vec::new();
        mac_in.extend_from_slice(&hdr);
        mac_in.extend_from_slice(&nonce);
        mac_in.extend_from_slice(&ct);
        let tag = hmac_sha256(&keys.mac_key, &mac_in);
        let mut legacy_aead = mac_in;
        legacy_aead.extend_from_slice(&tag[..OGC1_TAG_SIZE]);
        let dec_legacy_aead = wing_decode_packet(legacy_aead, Some(keys), true, None).unwrap();
        assert_eq!(dec_legacy_aead.event.keycode, 28);
        assert_eq!(dec_legacy_aead.event.state, 1);
        assert_eq!(dec_legacy_aead.event.depressed, 0);
        assert_eq!(dec_legacy_aead.event.modifiers, 0);

        // 5. Invalid payload lengths (e.g. 2, 4, 8 bytes) rejected
        for bad_len in [0usize, 2, 4, 6, 8] {
            let mut bad = vec![0u8; OGC1_HEADER_SIZE + bad_len];
            bad[0..4].copy_from_slice(&OGC1_MAGIC);
            bad[4] = OGC1_VERSION;
            bad[6] = WingMsgType::Key.wire_code();
            assert!(matches!(
                wing_decode_packet(bad, None, false, None),
                Err(WingError::InvalidPacket { .. })
            ));
        }
    }

    #[test]
    fn pointer_velocity_curve_and_authoritative_normalized_zero_drift() {
        // Zero and non-finite inputs stay finite and safe
        assert_eq!(
            wing_scale_pointer_delta(0.0, 0.0, 2.0, 2.625, 16.0),
            WingCursorPoint { x: 0.0, y: 0.0 }
        );
        let nan_out = wing_scale_pointer_delta(f64::NAN, f64::INFINITY, f64::NAN, -1.0, 0.0);
        assert!(nan_out.x.is_finite() && nan_out.y.is_finite());

        // Slow precision tracking has lower gain than fast flicks (same 16ms frame)
        let slow = wing_scale_pointer_delta(1.0, 0.0, 2.0, 2.0, 16.0);
        let medium = wing_scale_pointer_delta(10.0, 0.0, 2.0, 2.0, 16.0);
        let fast = wing_scale_pointer_delta(50.0, 0.0, 2.0, 2.0, 16.0);
        assert!(slow.x > 0.0 && slow.x < 1.0, "slow precision should be sub-linear");
        assert!(medium.x / 10.0 > slow.x / 1.0);
        assert!(fast.x / 50.0 > medium.x / 10.0);
        assert!(fast.x / 50.0 <= 2.75);

        // Scale ratio proportionality: wing_scale=2.625 / host_scale=2.0 scales linearly
        let scaled_hi = wing_scale_pointer_delta(10.0, -6.0, 2.0, 2.625, 16.0);
        let scaled_1x = wing_scale_pointer_delta(10.0, -6.0, 2.0, 2.0, 16.0);
        assert!((scaled_hi.x / scaled_1x.x - (2.625 / 2.0)).abs() < 1e-9);
        assert!((scaled_hi.y / scaled_1x.y - (2.625 / 2.0)).abs() < 1e-9);

        // Authoritative tracker -> MSG_POINTER_ABS -> secondary tracker snap has zero drift
        let layout = WingDeskLayout {
            host_display: ipad_display(),
            wing_display: WingDisplayRect {
                name: "Secondary".to_string(),
                width: 2184.0,
                height: 1968.0,
                scale: 2.625,
            },
            arrangement: WingArrangement::WingOnRight,
            vertical_offset: 0.0,
        };
        let host_tracker = WingCursorTracker::new(layout.clone());
        let peer_tracker = WingCursorTracker::new(layout);
        host_tracker.enter_wing(0.5);

        let keys = wing_derive_lan_keys("zero-drift-secret".to_string()).unwrap();
        for (i, (dx, dy)) in [(8.0, 4.0), (24.0, -12.0), (15.0, 30.0), (-5.0, 10.0)]
            .into_iter()
            .enumerate()
        {
            let step = host_tracker.step_remote_cursor_normalized(dx, dy, 2.0, 2.625, 16.0);
            assert!((0.0..=1.0).contains(&step.nx));
            assert!((0.0..=1.0).contains(&step.ny));

            let abs_ev = WingControlEvent {
                nx: step.nx as f32,
                ny: step.ny as f32,
                ..WingControlEvent::empty(WingMsgType::PointerAbs, (i + 1) as u32, 1000)
            };
            let pkt = wing_encode_packet(abs_ev, Some(keys.clone()), 0).unwrap();
            let dec = wing_decode_packet(pkt, Some(keys.clone()), true, None).unwrap();
            let snapped = peer_tracker.set_normalized_position(dec.event.nx as f64, dec.event.ny as f64);
            assert!((snapped.x - step.x).abs() < 0.01);
            assert!((snapped.y - step.y).abs() < 0.01);
        }
    }

    #[test]
    fn continuity_control_envelopes_json_roundtrip_and_defaults() {
        let mut palette = HashMap::new();
        palette.insert("background".to_string(), "#1a1b26".to_string());
        palette.insert("foreground".to_string(), "#c0caf5".to_string());
        palette.insert("accent".to_string(), "#7aa2f7".to_string());

        let envelopes = vec![
            WingControlEnvelope::LayoutSync {
                arrangement: WingArrangement::WingOnLeft,
                vertical_align: -0.25,
            },
            WingControlEnvelope::ScreensaverSync {
                active: true,
                effect: "matrix".to_string(),
                seed: 0x1234_5678_9abc_def0,
                started_at_ms: 1_797_650_000_000,
            },
            WingControlEnvelope::AppearanceSync {
                theme_slug: "tokyo-night".to_string(),
                theme_name: "Tokyo Night".to_string(),
                is_dark: true,
                palette_hex: palette,
                wallpaper_id: Some("tokyo-night-01".to_string()),
                bar_style: Some("glassy".to_string()),
                animations_enabled: Some(true),
                locked: Some(false),
            },
            WingControlEnvelope::CursorShape {
                shape: "ibeam".to_string(),
            },
        ];

        for env in envelopes {
            let encoded = wing_encode_control_json(env.clone()).unwrap();
            let decoded = wing_decode_control_json(encoded).unwrap();
            assert_eq!(decoded, env);
        }

        // Verify exact snake_case JSON wire format & #[serde(default)] backwards compatibility
        let minimal_layout = wing_decode_control_json(
            r#"{"type":"layout_sync","arrangement":"wing_on_right"}"#.to_string(),
        )
        .unwrap();
        assert_eq!(
            minimal_layout,
            WingControlEnvelope::LayoutSync {
                arrangement: WingArrangement::WingOnRight,
                vertical_align: 0.0,
            }
        );

        let minimal_screensaver =
            wing_decode_control_json(r#"{"type":"screensaver_sync","active":false}"#.to_string())
                .unwrap();
        assert_eq!(
            minimal_screensaver,
            WingControlEnvelope::ScreensaverSync {
                active: false,
                effect: String::new(),
                seed: 0,
                started_at_ms: 0,
            }
        );

        let minimal_appearance = wing_decode_control_json(
            r#"{"type":"appearance_sync","theme_slug":"nord","theme_name":"Nord","is_dark":true,"palette_hex":{}}"#.to_string(),
        )
        .unwrap();
        assert_eq!(
            minimal_appearance,
            WingControlEnvelope::AppearanceSync {
                theme_slug: "nord".to_string(),
                theme_name: "Nord".to_string(),
                is_dark: true,
                palette_hex: HashMap::new(),
                wallpaper_id: None,
                bar_style: None,
                animations_enabled: None,
                locked: None,
            }
        );

        let minimal_cursor =
            wing_decode_control_json(r#"{"type":"cursor_shape"}"#.to_string()).unwrap();
        assert_eq!(
            minimal_cursor,
            WingControlEnvelope::CursorShape {
                shape: "arrow".to_string(),
            }
        );
    }

    #[test]
    fn pane_throw_serde_defaults_remain_backwards_compatible() {
        // Legacy PaneThrow JSON without start_drag / drop_norm_y must still decode cleanly
        let legacy_json = r#"{"type":"pane_throw","pane_id":"p1","target_monitor":"wing","target_workspace":4,"payload":{"pane_kind":"note","title":"Scratch","path":null,"content":"hi"}}"#;
        let decoded = wing_decode_control_json(legacy_json.to_string()).unwrap();
        match decoded {
            WingControlEnvelope::PaneThrow {
                pane_id,
                start_drag,
                drop_norm_y,
                ..
            } => {
                assert_eq!(pane_id, "p1");
                assert!(!start_drag);
                assert_eq!(drop_norm_y, None);
            }
            other => panic!("unexpected envelope: {other:?}"),
        }
    }
}
