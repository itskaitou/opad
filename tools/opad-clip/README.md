# opad-clip (Universal Clipboard Companion)

100% MIT-licensed, zero-dependency Python 3 companion daemon for OPad Universal Clipboard.

## Quick Start

**macOS / Linux:**
```bash
curl -fsSL https://raw.githubusercontent.com/itskaitou/opad/main/tools/opad-clip/opad-clip | python3 -
```

**Windows (PowerShell):**
```powershell
irm https://raw.githubusercontent.com/itskaitou/opad/main/tools/opad-clip/opad-clip | python -
```

On first launch, `opad-clip` generates a random bearer token, saves it to `~/.config/opad-clip/token` (`0600`), and prints the endpoint URL + token once. Enter both in **OPad -> Settings (`Option + ,`) -> Universal Clipboard**.

## Native OS Backends
- **macOS:** `pbcopy` / `pbpaste` + `osascript` PNG
- **Linux Wayland:** `wl-copy` / `wl-paste`
- **Linux X11:** `xclip` (or `xsel` for text)
- **Windows:** PowerShell `System.Windows.Forms.Clipboard` / `clip`

## HTTP Protocol
- `GET /v1/clip/latest` — `204` when empty, else raw UTF-8 text or PNG bytes with `X-Clip-Kind`, `X-Clip-At`, `X-Clip-From`
- `POST /v1/clip?kind=text|image&at=MS` — writes text or PNG to the local clipboard
- `GET /v1/devices` — JSON device list for peer discovery
- `GET /v1/health` — unauthenticated liveness check
