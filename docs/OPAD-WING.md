# OPad Wing Mode — Dual-Monitor iPad ↔ Android Foldable / Tablet Setup

OPad Wing turns an **iPad (Monitor 1)** and an **Android foldable or tablet (Monitor 2)** into a native 120 Hz dual-monitor Hyprland desktop with **zero video compression** and **zero internet required**.

- **Instant `0 ms`-friction crossing:** Move the pointer across the shared inner edge (or press `Super + ← / →`) with zero artificial dwell or resistance barrier.
- **Native 120 Hz rendering:** Panes thrown with `Super + Shift + ← / →` render natively on the second display (WebView with restored scroll position, native SSH/`tmux` terminal, or offline local Linux PTY proxy into `xterm.js`).
- **100% standalone preservation:** Every Android foldable/tablet ships with a 1-tap **`Standalone OPad`** toggle that returns to the full independent OPad desktop unchanged.

---

## Offline-First Travel Links (Auto-Ranked)

OPad Wing probes active network interfaces automatically and picks the lowest-latency link without requiring internet access:

| Priority | Transport | Typical RTT | Travel / Airplane Setup |
| --- | --- | --- | --- |
| 1 | **USB-C Direct Tether** | `< 0.5 ms` | Plug a single USB-C cable between iPad Pro and Android, then enable **USB Tethering** in Android Settings. Works in full Airplane Mode. |
| 2 | **Android Local Wi-Fi Hotspot** | `< 2 ms` | Enable Android **Mobile Hotspot** (no cellular data needed; works in Airplane Mode with Wi-Fi enabled) and join the SSID from iPad. |
| 3 | **Shared LAN Wi-Fi** | `< 2 ms` | Both devices on the same Wi-Fi network; automatic discovery via mDNS (`_opad-wing._tcp`) and UDP beacon (`239.255.84.88:8489`). |
| 4 | **Tailscale Fallback** | Varies | Automatic fallback when devices sit on different networks on a shared tailnet. |

---

## Supported Android Devices (API 31+)

`WingDeskLayout` and `WingCursorTracker` scale dynamically across mismatched resolutions, aspect ratios, and live rotation / fold state changes:

- **Galaxy Z Fold** (Unfolded landscape & Cover screen — preserves live TCP/UDP link on fold/rotate)
- **Google Pixel Fold / Pixel Pro Fold**
- **OnePlus Open**
- **Android Tablets** (Samsung Galaxy Tab S9 / S10, Lenovo Legion Tab, Pixel Tablet, etc.)

---

## Quick Pairing & Arrangement

1. On **iPad OPad (Monitor 1)**, start Wing hosting (`OPad › Wing`) to display the QR code / pairing URI (`opad-wing://v1?d=...`) and 6-digit visual confirm code.
2. On **Android OPad (Monitor 2)**, choose whether the foldable sits **Left of iPad** or **Right of iPad** and align **Top / Center / Bottom**.
3. Tap **Pair** on the nearby discovered iPad (confirming the 6-digit code) or paste/scan the QR URI.
4. Once connected:
   - Omarchy themes synchronize automatically from iPad to Wing.
   - Unified Waybar displays `[1 2 3] | [4 5]` with a 2 dp accent bar indicating the active monitor and a live `Wing · X.Xms` latency pill.
   - Copy/paste syncs text and images directly over the authenticated local Wing TCP link.

---

## Never-Trap Safety Interlocks

Four independent escape hatches guarantee the cursor can never get trapped on Monitor 2:

1. **`Super + ← / →`** (always handled locally on iPad first).
2. **Panic chord `Ctrl + Option + Shift + Esc`** immediately returns control to iPad and sends `MSG_RELEASE_ALL`.
3. **Any direct touch on the iPad touchscreen** immediately recalls the cursor.
4. **400 ms UDP heartbeat watchdog + app background/lock detection** auto-unlocks the pointer, releases all held keys/buttons, and displays a `"Cursor returned to iPad"` toast.

---

## Wire Protocol & Security

- **Control Channel (TCP `:8493`):** Newline-delimited JSON (`Hello`, `ThemeSync`, `WorkspaceStripSync`, `PaneThrow`, `PtyFrame`, `ClipboardSync`, `Heartbeat`, `ReleaseAll`, `Disconnect`).
- **Input Channel (UDP `:8492`):** Compact `OGC1` binary protocol (16-byte header + 0–12 B payload), encrypted over LAN/USB/Hotspot with Encrypt-then-MAC AEAD (`HKDF-SHA256` derived keys, 12 B nonce, SHA-256 CTR cipher, 16 B HMAC-SHA256 tag, 256-packet sliding replay window).
- **Single Source of Truth:** All protocol framing, crypto, layout geometry, cursor tracking, and session FSM invariants live in `shared/opad-core/src/wing.rs` and compile to both Swift (iPadOS) and Kotlin (Android) via UniFFI.
