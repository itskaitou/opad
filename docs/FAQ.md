# OPad FAQ

Short answers to common questions. For setup, see [skills/opad-setup/SKILL.md](../skills/opad-setup/SKILL.md). For building and extending OPad, see [AGENTS.md](../AGENTS.md).

## Install and accounts

### Do I need a paid Apple Developer account?

No. A free Apple ID installs OPad, either from `OPad-v0.1.1.ipa` in [Releases](https://github.com/itskaitou/opad/releases) through AltStore or SideStore, or by building the `OPad` scheme in Xcode.

| | Free Apple ID | Paid Apple Developer account |
|---|---|---|
| Install and run OPad | Yes | Yes |
| How long the signature lasts | 7 days; AltStore, SideStore or Xcode re-signs it | 1 year |
| Wi-Fi panel | Link status only (`OPAD_MANAGED_WIFI = NO`, the default) | Can add `OPAD_MANAGED_WIFI = YES` to `Local.xcconfig` for the live network name and in-app joining of saved networks |

Everything else, including SSH, themes, Sync, Game Vibes and the browser, is the same on both.

### Can I install without a Mac?

Yes. Download the IPA from Releases and install it with SideStore or AltStore. Building from source needs Xcode on a Mac. From Linux, `scripts/setup-linux.sh` installs an IPA that was built on a Mac.

### Why should a device build be Release?

`scripts/setup-mac.sh` builds `-configuration Release`. A Debug build splits the app into a stub plus a debug dylib meant for running under Xcode. If you call `xcodebuild` yourself for an iPad, use `-configuration Release ENABLE_DEBUG_DYLIB=NO`.

## Guided Access, Wi-Fi and Bluetooth

### Can I change Wi-Fi inside Guided Access?

Partly. iPadOS does not let any app scan for or list nearby networks. Join your usual networks in Settings before you start Guided Access (see the README's "30-Second Pre-Flight Checklist"). Networks you have joined before reconnect on their own. With iCloud Keychain, networks you join on your iPhone or Mac sync to the iPad too. Builds with `OPAD_MANAGED_WIFI = YES` can also switch to a saved network from inside OPad. Captive portals (hotels, airports) still need a hotspot or a quick exit from Guided Access.

### Can I pair Bluetooth devices inside Guided Access?

Not new ones. Pair keyboards, mice and headphones once under Settings → Bluetooth. Paired devices reconnect on their own inside Guided Access, and the bar's audio picker (Apple's `AVRoutePickerView`) switches between paired outputs. AirPods and Beats sync through iCloud. A Magic Keyboard, a wired USB-C device or a USB-C dongle (Logi Bolt or Unifying) needs no pairing at all.

OPad can't do Bluetooth pairing for you because Apple gives apps no general pairing API:

- **AccessorySetupKit** pairs only accessories that the app declares ahead of time by their Bluetooth service or name. It is meant for an app that ships with its own accessory, not for any keyboard or headset.
- **EAAccessoryManager** only talks to MFi accessories that declare the app's protocol, and its picker covers those accessories only.

Neither one pairs a mouse or headphones from another vendor, so a new device means a one-time trip: leave Guided Access, open Settings → Bluetooth, and come back.

## Sync, games and the Agents bar

### What does Two-Way Omarchy 4.6 Sync do?

It copies your setup between OPad and an Omarchy host over the SSH sign-in you already have. Open **Settings › Omarchy Sync** or **Omarchy Menu › Setup › Omarchy Sync**:

- **Pull from Host** reads the current theme, your themes, `shell.json`, web app launchers, `~/Notes` and `~/Games/vibes`.
- **Push to Host** writes them back. Only OPad's own `shell.json` keys are written: bar, dock, lock and screensaver.
- **Apply Theme on Host** also runs `omarchy-theme-set`.
- **Export Bundle** shares everything as one folder.

Each button runs once and finishes; nothing syncs in the background. If both sides changed an item since the last sync, both copies are kept, as `<name>-ipad` on the host or `<name>-host` on the iPad. Nothing is written over. Omarchy 4.6 paths (`~/.local/state/omarchy/current/`) come first, then the 3.x paths (`~/.config/omarchy/current/`).

### What is Game Vibes?

Omarchy 4.6's small offline browser games. Cards, Checkmate, Death Wish and Neon Swarm ship inside OPad and play from AppGrid (Option–A) or **Omarchy Menu › Apps › Game Vibes**. Each game opens in the current theme's colors. Sync carries `~/Games/vibes/` both ways, so games you add on the host show up on the iPad. To add one by hand, copy its folder into Files › On My iPad › OPad › Games/vibes/. Games run from local files with no network access. To write your own, see the Game Vibes recipe in [AGENTS.md](../AGENTS.md).

### What is the Agents bar?

A bar pill that shows coding-agent usage reported by an Omarchy 4.6 host. It shows the fullest limit, turning to the warning color at 75% and the error color at 90%. Tap it for today's tokens and prompts, plus each agent's limits and reset times. OPad reads the files in `~/.local/state/omarchy/agents/usage/` over your SSH session: up to 32 files, 256 KB each. It skips symlinks and never decodes account fields such as email or name. If the host has no usage files, the pill stays hidden. Turn it off in Settings › Appearance or **Omarchy Menu › Style › Bar**.

## Browser and privacy

### Does the browser block ads?

Yes, through Shields, which is on by default. Community filter lists (EasyList, EasyPrivacy and others) are downloaded from their publishers and compiled into content-blocking rules on the iPad. Shields also blocks popups and redirects and strips tracking parameters from links. **Clear Website Data** in the Shields panel removes cookies and site storage for every web tile after you confirm.

### Where do my sign-ins live?

Every web tile shares one persistent WebKit data store, so one sign-in covers every tile and survives relaunches. The Private Browser keeps nothing. Password AutoFill works on login fields.

### Do web apps get notifications?

While OPad is open, yes. A small shim gives web pages the standard Notification API, delivered through the `opadNotify` message handler to OPad's own notification cards. Each site has to ask, the prompt is per origin and from the main page only, and nothing is granted silently. iPadOS does not give WKWebView background Web Push, so notifications stop when OPad is suspended.

### Why is OPad a WKWebView browser and not Chrome or Firefox?

iPadOS requires apps to use WebKit (WKWebView) for web content. Extensions from other browsers don't run, which is why Shields uses WebKit content-blocking rules.

### How do I leave a fullscreen video?

Press Esc. Keyboards without Esc can use the grave key (`` ` ``) instead. WebKit shows fullscreen in its own window, so OPad watches the hardware keys directly.

### Can I use my own Whisper or Parakeet server for dictation?

Yes, and it is the better path. Apple's on-device recognizer is only the zero-config fallback for when `dictation.endpointURL` is unset. OPad speaks two protocols:

- **whisper.cpp style:** `POST /inference`, used by `whisper-server` and Parakeet servers with the same API. Example: `whisper-server -m models/ggml-base.en.bin --host 0.0.0.0 --port 8178`. A bare `http://HOST:PORT` URL gets `/inference` added.
- **OpenAI-compatible:** `POST /v1/audio/transcriptions`, for example speaches (formerly faster-whisper-server) or LocalAI. Give the full URL and set `model`, because OPad sends `parakeet` otherwise.

Each clip is a 16 kHz mono WAV sent as multipart `file`, with `response_format=json` and `language`. OPad sends no API key. Add this to `omarchy-pad.json`:

```json
"dictation": { "endpointURL": "http://192.168.1.20:8178", "model": "base.en", "language": "en", "fallbackEndpoints": [] }
```

Plain `http://` works for IP addresses, `.local` and bare hostnames and `*.ts.net`; other hostnames need `https://`. See the README section "Voice dictation: bring your own Whisper or Parakeet server" for the full recipe. The hotkey (Option–Shift–X, a Control tap, a Right Option tap or Caps Lock) and Instant dictation are in Settings.

### Why do I see the orange dot?

iPadOS shows an orange dot whenever an app has the microphone open. If you use your own speech server (`dictation.endpointURL`), **Settings › Instant dictation (keeps mic open)** is on by default: it keeps the mic warm while OPad is in front (for up to 180 seconds after the last activity) so the first words are never cut off, and the top bar shifts clear of the dot. Turn it off in Settings to open the mic only while you dictate (it closes 18 seconds after). Without a speech server configured (Apple on-device dictation), the mic opens only while you dictate. When a web page uses the mic, the bar shows a mic indicator too.

### What happens when I switch apps?

iPadOS suspends any app about 30 seconds after it leaves the screen, and suspended SSH connections drop. Run your work inside tmux on the host; OPad reconnects and reattaches when you return.

### Does OPad send telemetry?

No. The public build has no analytics or crash reporting. It connects only to the hosts and sites you open, the filter-list publishers when Shields updates its lists, and any server you set up yourself in `omarchy-pad.json` (such as a dictation endpoint, off by default). "Host Stats" in the bar is the CPU, RAM and GPU of your own host, read over your SSH session.
