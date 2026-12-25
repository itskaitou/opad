# OPad — Design Spec

MIT-licensed. OPad is an open-source Omarchy tiling shell for iPad: a native SwiftUI/Metal, full-screen Hyprland-style shell for M1+ iPad Pro, Magic Keyboard and Apple Pencil. Everything here is deterministic: if a value is not stated, it is a bug in the spec, not a free choice.

Target reference device: iPad Pro 11" landscape, 1194 x 834 pt (2388 x 1668 px @2x), ProMotion 120 Hz. All layouts must also work on 13" (1376 x 1032 pt) by the same rules; nothing is hard-coded to 1194.

Users configure their own SSH hosts and pinned web apps. The app ships with no hosts, no accounts and no network endpoints.

---

## 1. Visual system

### 1.1 Themes — stock Omarchy only

OPad ships **only the stock themes from upstream Omarchy** (`basecamp/omarchy`, `themes/<name>/colors.toml`), with their palettes unmodified. The app adds no theme, preset or palette of its own. Default theme: `tokyo-night`.

Built-in set (a subset of upstream; hex values below are copied verbatim from each stock `colors.toml`, lowercased):

| Token | colors.toml key | tokyo-night (default) | catppuccin | gruvbox | nord | everforest | kanagawa | rose-pine | matte-black | ristretto |
|---|---|---|---|---|---|---|---|---|---|---|
| bg | `background` | #1a1b26 | #1e1e2e | #282828 | #2e3440 | #2d353b | #1f1f28 | #faf4ed | #121212 | #2c2525 |
| surface | `lighter_background` | #24283b | #313244 | #3c3836 | #3b4252 | #343f44 | #223249 | #f2e9e1 | #1e1e1e | #3d2f2a |
| borderInactive | `muted` | #414868 | #585b70 | #665c54 | #4c566a | #475258 | #54546d | #cecacd | #333333 | #72696a |
| borderActive | `accent` | #7aa2f7 | #89b4fa | #7daea3 | #81a1c1 | #7fbbb3 | #dcd7ba | #56949f | #e68e0d | #f38d70 |
| fg | `foreground` | #a9b1d6 | #cdd6f4 | #d4be98 | #d8dee9 | #d3c6aa | #dcd7ba | #575279 | #bebebe | #e6d9db |
| fgMuted | `dark_foreground` | #565f89 | #6c7086 | #7c6f64 | #667080 | #4f585e | #727169 | #9893a5 | #555555 | #72696a |
| accent | `accent` | #7aa2f7 | #89b4fa | #7daea3 | #81a1c1 | #7fbbb3 | #dcd7ba | #56949f | #e68e0d | #f38d70 |
| ok | `green` | #9ece6a | #a6e3a1 | #a9b665 | #a3be8c | #a7c080 | #76946a | #286983 | #ffc107 | #adda78 |
| warn | `yellow` | #e0af68 | #f9e2af | #d8a657 | #ebcb8b | #dbbc7f | #c0a36e | #ea9d34 | #b91c1c | #f9cc6c |
| err | `red` | #f7768e | #f38ba8 | #ea6962 | #bf616a | #e67e80 | #c34043 | #b4637a | #d35f5f | #fd6883 |
| mode | `mode` | dark | dark | dark | dark | dark | dark | light | dark | dark |

Semantic token mapping (fixed; the same mapping is applied to every theme, built-in or imported):

| UI token | Omarchy key |
|---|---|
| bg | `background` |
| surface | `lighter_background` |
| borderInactive | `muted` |
| borderActive, accent | `accent` |
| fg | `foreground` |
| fgMuted | `dark_foreground` |
| ok / warn / err | `green` / `yellow` / `red` |
| selection | `selection` |

Terminal palette follows upstream's own terminal templates (`default/themed/alacritty.toml.tpl`): ANSI normal black = `background`, red/green/yellow/blue/magenta/cyan = the same-named keys, white = `foreground`; bright black = `muted`, bright red/green/yellow/blue/magenta/cyan = the `bright_*` keys, bright white = `bright_foreground`; cursor = `bright_foreground`, cursor text = `background`; selection background = `selection`.

**Pinned upstream.** Source: `github.com/basecamp/omarchy`, default branch `quattro`, commit `894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83` (2026-11-28). Bundled roster (exactly these 9 folders, copied verbatim from `themes/` at that commit): `tokyo-night`, `catppuccin`, `gruvbox`, `nord`, `everforest`, `kanagawa`, `rose-pine`, `matte-black`, `ristretto`. Other stock themes (e.g. `catppuccin-latte`, `hackerman`, `vantablack`, `white`) are not bundled but import cleanly as user themes. Bumping the pin is a deliberate commit that re-copies the files.

**Import formats.** The loader accepts both: (1) current named-key `colors.toml` (`background`, `accent`, `red`, ... as above); (2) legacy `colors.toml` from the older `master` branch with `color0`..`color15` plus `background`/`foreground`/`accent`/`cursor`/`selection_*`. Legacy mapping: `red`=color1, `green`=color2, `yellow`=color3, `blue`=color4, `magenta`=color5, `cyan`=color6, `bright_X`=color9..14, `muted`=color8, `dark_foreground`=color8, `lighter_background`=background lightened 6% toward `foreground` (computed in sRGB), `bright_foreground`=color15. Named keys win when both are present.

**Bundled files.** Each built-in theme is a verbatim copy of upstream `colors.toml` in `Resources/Themes/<name>/colors.toml`, parsed by the same loader as user themes; there are no hand-written Swift color constants. Upstream license/attribution for the copied files goes in `THIRD_PARTY.md`. Theme metadata (display name) is derived from the folder name (`tokyo-night` -> `Tokyo Night`).

**Drop-in themes ("build the computer you want").** Any standard Omarchy theme works without code changes:
- Users place a folder `<name>/colors.toml` (the stock Omarchy format, e.g. a copy of an upstream theme or a community theme) in the app's Documents/`Themes/` directory (visible in the Files app; `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`), or import via Settings -> Themes -> Import (document picker accepting a `colors.toml` file or a folder).
- Required keys: `background`, `foreground`, `accent`, `lighter_background`, `muted`, `dark_foreground`, `red`, `green`, `yellow`, `blue`, `magenta`, `cyan`. Optional: `selection`, `bright_*`, `bright_foreground`, `mode`. Missing optional keys fall back as: `selection` -> `muted`; `bright_X` -> `X`; `bright_foreground` -> `foreground`; `mode` -> derived from `background` luminance. A file missing a required key is rejected with a one-line error naming the key; the previous theme stays active.
- Hex values accepted as `#rrggbb` (case-insensitive); other keys are ignored, never an error.
- Imported themes appear in the theme switcher (Option+Ctrl+T) and palette alongside built-ins, sorted alphabetically with the built-ins first. Selection persists in `UserDefaults` `theme.id` (`builtin:<name>` or `user:<name>`); a missing theme falls back to `tokyo-night`.
- Switching themes re-renders at 0 ms. No gradients, blur, shadows or translucency in any theme. Light themes (`mode = "light"`) use the same mapping; nothing is inverted by the app.

### 1.2 Geometry tokens (pt)

| Token | Value |
|---|---|
| waybarHeight | 26 |
| outerGap (`gaps_out`) | 10 |
| innerGap (`gaps_in`) | 5 |
| borderWidth (`border_size`, active and inactive) | 2 |
| cornerRadius (`rounding`) | 0 |
| tileHeaderHeight (only when headers are toggled on) | 22 |
| waybarHorizontalPadding | 10 |
| pillHeight | 20, pill horizontal padding 8, pill gap 6 |
| minTileSize | 160 x 100 |

**Locked to upstream.** `outerGap`, `innerGap`, `borderWidth` and `cornerRadius` are the stock Omarchy Hyprland defaults from `default/hypr/looknfeel.lua` in `basecamp/omarchy` at the pinned commit (section 1.1): `gaps_in = 5`, `gaps_out = 10`, `border_size = 2`, `rounding = 0`, expressed 1:1 in points. They are constants, not user settings; changing them is a deliberate spec change.

Layout area on 1194 x 834: x = 10, y = 28 + 10 = 38, width = 1174, height = 834 - 38 - 10 = 786. The Waybar is flush to the top and left/right edges (0 gap on the bar itself); the 10 pt outerGap surrounds the tile area. Bottom gap = 10 + home-indicator safe area inset (read at runtime, never assumed). Tile borders are drawn inside the tile rect so they never change layout. Active and inactive borders are both 2 pt wide (only color differs: `borderActive` vs `borderInactive`), so focus changes never move a pixel. All corners are square.

### 1.3 Typography

Monospace everywhere, including chrome. Stack in order: JetBrains Mono (bundled, SIL OFL, if present) -> SF Mono -> Menlo.

| Role | Size / weight |
|---|---|
| Waybar text | 12 pt, regular |
| Waybar active workspace number | 12 pt, semibold |
| Tile header title | 11 pt, regular |
| Command palette input | 15 pt |
| Command palette rows | 13 pt |
| Modal title | 13 pt, semibold |
| Terminal default | 13 pt (user range 9–24), line height 1.15 |

Dynamic Type is not applied to chrome (fixed tokens). Terminal font size is a setting. Minimum hit target for touch is 44 pt: Waybar pills keep 20 pt visual height but their hit region extends to 44 pt tall (full bar + 8 pt below is not used; region clipped at bar bottom edge so the extension goes into the bar's own vertical padding via `contentShape`).

### 1.4 Motion — stock Omarchy, verbatim

> **Owner exception — workspace slide.** Switching workspaces (chords, gestures, waybar) slides the tile stage horizontally: the outgoing workspace leaves toward the side opposite the destination (to a higher workspace it moves left, to a lower one right) while the new one enters from the other side. 240 ms, cubic-bezier(0.23, 1, 0.32, 1), 120 Hz. Waybar and wallpaper stay still; the stage is clipped to the desktop area. All workspaces stay live in one strip (x-offset only), so terminals and web views are never rebuilt. `wm.workspaceTransition: "none"` or Reduce Motion / `animations.enabled` off gives the old instant swap. Everything else below stays fade-only.

OPad animates exactly as stock Omarchy does and nothing else. Source: `default/hypr/looknfeel.lua` in `basecamp/omarchy`, branch `quattro`, commit `894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83`. Hyprland animation `speed` is in deciseconds (1 = 100 ms); values below are converted. There is no slide-in, slide-from-right, spring, bounce or overshoot anywhere in OPad (no `NavigationStack` pushes, no `.sheet`/`.popover`/`.transition(.move)`/`.slide`; lint rule fails CI on `.spring`, `.bouncy`, `.snappy`, `.move(edge:)`, `.slide`).

Curves (all cubic Béziers, SwiftUI `UnitCurve.bezier(startControlPoint:endControlPoint:)`):

| Name | Control points |
|---|---|
| easeOutQuint | (0.23, 1), (0.32, 1) |
| linear | (0, 0), (1, 1) |
| almostLinear | (0.5, 0.5), (0.75, 1.0) |
| quick | (0.15, 0), (0.1, 1) |
| (easeInOutCubic is defined upstream but unused by any animation line) | (0.65, 0.05), (0.36, 1) |

Animation table (upstream leaf -> OPad meaning):

| Upstream leaf | Setting | OPad behavior |
|---|---|---|
| `workspaces` | **disabled** | Workspace switch is instant (0 ms, no slide). |
| `fadeSwitch` | **disabled** | No crossfade when switching focus/content. |
| `monitorAdded` | **disabled** | External display appearing never animates. |
| `windowsIn` | 328 ms, easeOutQuint, `popin 87%` | A new tile (and a tile entering from the scratchpad) scales 0.87 -> 1.0 about its center. |
| `fadeIn` | 138 ms, almostLinear | Opacity 0 -> 1 on the same new tile, concurrent with `windowsIn`. |
| `windowsOut` | 119 ms, linear, `popin 87%` | A closing tile scales 1.0 -> 0.87 about its center. |
| `fadeOut` | 117 ms, almostLinear | Opacity 1 -> 0 on the same closing tile, concurrent with `windowsOut`. |
| `windows` | 303 ms, easeOutQuint | Tiles whose frame changes (sibling opened/closed, swap, monocle toggle, divider released/ratio snap) animate the frame from old to new. While a divider is being dragged the tile follows the touch with no animation. |
| `border` | 431 ms, easeOutQuint | Border color transitions between `borderInactive` and `borderActive` on focus change. |
| `layersIn` | 320 ms, easeOutQuint, style `fade` | Layer surfaces fade in: the command palette, Wi-Fi modal, theme switcher, toasts, and the Waybar when it first appears. Opacity only: no scale, no movement. |
| `layersOut` | 120 ms, linear, style `fade` | The same surfaces fade out. |
| `fadeLayersIn` | 143 ms, almostLinear | Companion fade-in alpha for layer surfaces. |
| `fadeLayersOut` | 111 ms, almostLinear | Companion fade-out alpha for layer surfaces. |
| `fade`, `layers`, `global` | 242 ms quick / 305 ms easeOutQuint / 800 ms default | Fallback leaves; OPad has no surface that uses them (no inactive-tile dimming, no shadows, no blur). |

Content-level changes that stock Omarchy does not animate stay at **0 ms**: theme change, typing, command-palette list selection and scrolling, Waybar pill/hover/pressed states, text and status updates, workspace pill state, step changes in onboarding, tool changes in the Pencil tile.

Rules:
- **Wallpaper intros.** A wallpaper with an `intros/<wallpaper>.mp4` beside it (or in the theme's own `intros/`) plays that clip once, muted, when it arrives: the old wallpaper fades off it over 420 ms, and at the last frame the clip fades into the still over 420 ms. Clip and still share one scale and crop and nothing moves at the handoff, so a clip whose shape is not the still's (0.5% tolerance) is never played. It plays on a wallpaper or theme change and at launch once the boot cover and lock are gone, never on later unlocks, and the player is released as soon as the fade ends. OPad ships no clips of its own (the four Pistachio ones were removed 2026-12-24). Sync Themes pulls a host theme's clips with its wallpapers, and removes the ones it pulled once the host no longer has them. Reduce Motion / `animations.enabled` off: straight to the still.
- Setting `animations.enabled` (default on) mirrors stock `omarchy-toggle-animations`; when off, every row above becomes 0 ms. iPadOS Reduce Motion forces it off.
- Animations are interruptible: re-triggering retargets from the current value.
- Animate only `opacity` and `transform` for appear/disappear, and the frame (`position`/`size`) for `windows`; nothing else.
- Scrim behind layer surfaces: none. Layer surfaces carry the 2 pt `borderActive` border (section 1.2) instead.

Rendering budget: every interaction frame under 8.3 ms (120 Hz). Set `CADisableMinimumFrameDurationOnPhone`-equivalent iPad key (`CADisableMinimumFrameDurationOnPhone` is phone-only; iPad ProMotion is automatic) and use `CAMetalDisplayLink` / `preferredFrameRateRange = 120` for the Pencil canvas and terminal views.

---

## 2. Waybar top strip

Height 28 pt, full width, `surface` background, 1 pt `borderInactive` line along the bottom edge (inside the 28). Status-bar area: the app hides the iPadOS status bar (`prefersStatusBarHidden = true`), so the Waybar is the only top chrome. Three zones, laid out with a `ZStack`: left aligned leading, center truly centered on screen (not between neighbours), right aligned trailing. If center text would overlap, center truncates tail first (middle-truncate for URLs).

**Left — launcher + workspaces 1–9**
- Far-left: Omarchy launcher icon button, 28 x 28 pt hit area (44 pt touch region), opens the command palette.
- Nine 18 x 20 pt cells, number glyph 1–9, no gap beyond cell width.
- Active workspace: number in `accent`, semibold, with a 2 pt-high `accent` underline bar 10 pt wide beneath the glyph.
- Occupied (has >= 1 tile, not active): number in `fg`, plus a 3 pt `fgMuted` dot centered below.
- Empty: number in `fgMuted`, no dot.
- Tap switches workspace (0 ms). Long-press is unused.

**Center — focused context**
- Format: `<tile title> · <host>` e.g. `vim main.go · devbox`, `Hacker News · web`, `Sketch · pencil`. Host is the SSH host alias for terminal tiles, the registrable domain for web tiles, `pencil` for canvas tiles, `—` when the workspace is empty.
- 12 pt `fg` for title, `fgMuted` for the separator and host. Max width 50% of screen.

**Right (leading -> trailing, 6 pt gaps)**
1. **Wi-Fi pill** — icon + SSID (truncated at 14 chars), `ok` when connected, `warn` when connected without internet, `err`/slashed when off. Tap or Option+Ctrl+N opens the in-shell Wi-Fi modal (see 5.2).
2. **Audio pill** — speaker glyph; the pill hosts a transparent `AVRoutePickerView` over it so a tap opens the system route picker. Glyph reflects output route (speaker / headphones / AirPlay).
3. **Theme pill** — theme name, colored dot in `accent`. Tap or Option+Ctrl+T opens the theme switcher.
4. **Battery** — `NN%` with a 12 x 6 pt battery glyph; `warn` <= 20%, `err` <= 10%, `ok` when charging. Uses `UIDevice.batteryLevel`, updated on notification.
5. **Clock** — `EEE d MMM  HH:mm` in the device 24h/12h preference, refreshed on the minute boundary via a timer aligned to `:00`.

Pills: `surface` bg, `fg` text, no border, radius = `cornerRadius`. Pressed state: bg swaps to `borderInactive` for the duration of the touch (0 ms).

---

## 3. Layout engine (Hyprland dwindle BSP)

- Each workspace holds a binary tree. Opening a tile splits the **focused** tile along its longer side (width >= height -> vertical split, left/right; else top/bottom). New tile goes second (right/bottom) and receives focus. Split ratio 0.5.
- Gap math: leaf rects computed from the layout area; two siblings are separated by exactly `innerGap` (5 pt), each giving 2.5 pt. Outer edges use the layout area edge (outerGap already applied). Pixel-snap all frames to 0.5 pt.
- If a split would produce a child below `minTileSize`, the new tile is rejected with a 0 ms Waybar center flash in `warn` for 600 ms — except via the web `target=_blank` path, which instead opens in the **next workspace with room** (or replaces nothing).
- Close tile: sibling absorbs the space.
- Swap (Option+Shift+arrows): swap the focused leaf with the nearest leaf in that direction; focus follows the tile.
- Focus move (Option+arrows): choose the neighbour whose rect overlaps the focused rect's edge in that direction, tie-break by overlap length then most recently focused. If none, no-op (no wraparound).
- Monocle (Option+F): focused tile fills the layout area (outerGap respected, innerGap not applicable). Toggle again restores the tree. Other tiles stay alive but hidden.
- Max 9 workspaces, max 8 tiles per workspace.
- State (trees, tiles, hosts, URLs, scroll position of terminals via tmux) persisted to disk on every structural change; restored on cold launch.

---

## 4. Keyboard

Leader is **Option (Alt)**, chosen because it never collides with iPadOS system shortcuts (Cmd+H, Cmd+Tab, Cmd+Space, Globe key combos).

### 4.1 Chord map

| Chord | Action |
|---|---|
| Option+Return | New SSH terminal tile (default host; picker if several and none default) |
| Option+Shift+B (or Option+B) | New web tile (opens URL bar focused) |
| Option+P | New Apple Pencil canvas tile |
| Option+Space | Omarchy Menu |
| Option+A | AppGrid |
| Option+1 … 9 | Switch to workspace N |
| Option+Shift+1 … 9 | Move focused tile to workspace N |
| Option+Left / Down / Up / Right | Focus left / down / up / right |
| Option+Shift+arrows | Swap focused tile left / down / up / right |
| Option+Ctrl+arrows (Option+Ctrl+Shift+arrows) | Resize focused tile 5% (1%) |
| Option+F / Option+Ctrl+F | True fullscreen / monocle |
| Option+T / Option+O | Float or tuck the focused tile / float and pin it |
| Option+L | Cycle layout: tiling, floating, scrolling |
| Option+J (or Option+\\) | Toggle split direction |
| Option+M / Option+Shift+M | Minimize / restore |
| Option+Ctrl+M / Option+Ctrl+Shift+M | Focus / move to the external display |
| Option+W (or Option+Q) | Close focused tile (terminals: confirm only if a foreground process other than the shell is detected) |
| Option+Shift+W | Notes |
| Option+Ctrl+T | Theme switcher |
| Option+Ctrl+N (or Option+N) | Wi-Fi modal |
| Option+Ctrl+L | Lock screen |
| Option+Ctrl+V | Clipboard history |
| Option+Ctrl+A | Attach a file to the focused web page or terminal |
| Option+Shift+Space | Show or hide the bar |
| Option+, | Settings / Hosts |
| Option+U | Toggle tile headers on/off (default off; see 5.1) |
| Option+D, or three fingers on the trackpad in Guided Access | Liftoff: every workspace side by side with its live windows (click, drag to a workspace or +, type to find, 1-0, Esc) |
| Option+K (or Option+Shift+/) | Show keybinding cheat sheet |
| Esc | Dismiss any modal |

### 4.2 Implementation rules (determinism)

- Match by **HID usage code** (`UIKey.keyCode`), not by produced characters, because Option rewrites characters (Option+, -> `≤`, Option+B -> `∫`). Handle in `pressesBegan` on a root `UIViewController` that is first responder-adjacent, plus `UIKeyCommand` entries with `wantsPriorityOverSystemBehavior = true` so the chords win over focused text views.
- The WM intercepts a chord **before** it reaches the terminal, web view or canvas. Option+key combinations **not** in the table pass through to the terminal as Meta (ESC-prefixed) so Alt-based shell/vim/emacs bindings keep working. Option+Left/Right with no Shift also remain WM focus keys; users who need word-jump in a shell use Ctrl+Left/Right or a Settings toggle "Option+Arrows pass to terminal".
- Chords act on key-down only, repeat allowed for focus and swap, ignored for all others.
- No dependency on the on-screen keyboard; it is never shown while a hardware keyboard is attached (`inputView = UIView()` stub for terminal).
- Caps Lock remapped to Escape or Ctrl: left to iPadOS Settings; documented in onboarding.

### 4.3 Command palette

- Option+Space, centered horizontally, top at 96 pt, width 520 pt, max height 420 pt. `surface`, 1 pt `borderActive`, radius = `cornerRadius`.
- Input row 40 pt, rows 32 pt. Fuzzy match over: actions (every chord above), hosts ("ssh devbox"), pinned web apps, themes, workspaces, open tiles.
- Up/Down or Ctrl+N/Ctrl+P move selection (0 ms), Return runs, Esc closes. Selected row: `accent` text on `bg`, 2 pt `accent` leading bar. Right-aligned chord hint in `fgMuted`.

---

## 5. Tile chrome and tile types

### 5.1 Common chrome

- Tile = 2 pt border (color by focus) around the body, square corners. **Default: headerless, border-only**, exactly like stock Hyprland (no titlebars). The focused tile title and host live in the Waybar center (section 2).
- **Option+U toggles tile headers on** (and off again) for all tiles; the choice persists (`chrome.headers`, default off). Everything below about the header applies only while headers are on.
- **Header 22 pt**, `surface`: [icon 12 pt] [title 11 pt, `fg`, tail truncation, fills] [focus indicator] [close ×].
  - Icon: terminal `>_`, web globe, pencil `✎`; `fgMuted`, `accent` when focused.
  - Focus indicator: 6 pt filled circle in `accent` when focused; hidden otherwise (no empty outline).
  - Close button: 22 x 22 pt hit area (44 pt on touch via `contentShape`), `×` glyph in `fgMuted`, `err` on press. Hidden on hardware-keyboard-only use? No — always shown in tiled mode, **hidden in monocle**.
- **Monocle**: header collapses to 0 pt (title shown in the Waybar center only); only the 2 pt `borderActive` border remains.
- **Headerless mode** (the default): no header, no close button, no per-tile icons. Close via Option+W or a two-finger tap on the tile. Terminal host/tmux badges and the Web tile URL bar are shown as transient 22 pt strips overlaying the top edge of the tile body (URL bar only while Cmd+L is active; host/tmux info only in the Waybar center), never shifting layout.
- Touch on a tile body focuses it (0 ms) before passing the touch through.

### 5.2 Modals

Wi-Fi (Option+Ctrl+N), Theme switcher (Option+Ctrl+T), Palette (Option+Space) share modal chrome: centered 420 x up-to-360 pt, `surface`, 2 pt `borderActive`, entrance per 1.4 (`layersIn`/`fadeLayersIn`: fade only).
- **Wi-Fi modal**: iOS provides no public API to scan or join arbitrary networks, so the modal is honest: it shows current SSID/IP/link state (via `NWPathMonitor` and `NEHotspotNetwork.fetchCurrent` with the Access Wi-Fi Information entitlement), a "Open Wi-Fi settings" row (`App-Prefs:root=WIFI` is **not** used because it is rejected in review; use `UIApplication.openSettingsURLString`), and a list of "known" networks only if the user opts in to `NEHotspotConfiguration` to join named networks they type (SSID + passphrase, stored in Keychain). Up/Down selects, Return acts.
- **Theme switcher**: list of all built-in and imported themes with a 5-swatch strip each (bg, surface, accent, ok, err). Up/Down **previews live at 0 ms**, Return commits, Esc reverts.

### 5.3 Terminal tile

- Engine: SwiftTerm over SSH (libssh2 or SwiftNIO-SSH; implementation choice recorded in the repo README). Retina-sharp monospace, ligatures off, bold as bright, cursor block (blink off by default).
- Auth: keys in Keychain / Secure Enclave where possible; password fallback; known_hosts pinning with TOFU prompt that blocks connect until accepted.
- **Badge** (header right of title when headers are on; otherwise in the Waybar center next to the host): `host` chip (`fgMuted`) and, if tmux is detected (`TERM` in session or `tmux` prefix), a `tmux:<session>` chip in `accent`.
- Optional "attach tmux on connect" per host (`tmux new-session -A -s <name>`).
- **Reconnect pill**: shown only after automatic reconnect (Law 4) has failed. A 20 pt pill in `warn` reading `Disconnected — Return to reconnect` is pinned bottom-center of the tile; Return (tile focused) or tap retries; `err` if auth fails. Output is always kept; reconnect with tmux restores the session. Never a modal, never a blank tile.
- Keep-alive: SSH `ServerAliveInterval` equivalent every 30 s. Survives app background up to the iPadOS limit; on foreground, auto-reconnect once.
- Scrollback 10,000 lines. Selection with pointer/touch; Cmd+C / Cmd+V are copy/paste (Cmd is unused by the WM).

### 5.4 Web tile

- `WKWebView`, persistent data store per pinned app (user-defined; none bundled).
- **URL bar**: 24 pt, appears only when the tile is focused **and** toggled with Cmd+L or when the tile is first created; otherwise hidden to reclaim space. With headers on it replaces the title in the header; in the default headerless mode it is a 24 pt overlay strip on the tile's top edge. Either way layout never shifts. Return navigates, Esc hides.
- `target="_blank"` / `window.open` links are trapped via `WKUIDelegate.createWebViewWith` and open in a **new BSP tile** (split from the source tile, new tile focused). Cmd+click behaves the same. Link in the same domain with no target navigates in place.
- Cmd+[ / Cmd+] back/forward, Cmd+R reload. Title in header = `document.title`, falling back to host.
- Content blocking: none shipped. User-agent: desktop Safari (`preferredContentMode = .desktop`).

### 5.5 Pencil tile

- `PKCanvasView` with `drawingPolicy = .anyInput` (finger also draws; setting `pencilOnly`).
- Compact 28 pt tool strip at the tile's bottom edge, `surface`: pen, marker, eraser, lasso, undo, redo, clear. Pencil double-tap and squeeze switch pen <-> eraser (`UIPencilInteraction`). The system `PKToolPicker` is **not** shown.
- Runs on a 120 Hz layer with Pencil prediction on; no animation on tool change (0 ms).
- Ink color maps to theme: default ink = `fg`; dark/light inversion on theme switch is done by rendering with `PKInterfaceStyle` matching the theme (light themes use the light interface style).
- Drawings autosave per tile as `PKDrawing` data; export PNG via the palette ("Export canvas").

---

## 6. First run and Guided Access onboarding

> **Superseded by section 12** (splash screen and first-run onboarding). The step content below remains as background; where it differs, section 12 wins.

Full-screen, uses the same theme (Tokyo Night), mono type, no animation except none. Single column checklist, 520 pt wide, vertically centered; each row has a status glyph (`ok` check / `warn` circle / `err` cross) and Return/Space to act, Down/Up to move. Auto-advances rows as conditions become true, evaluated live.

1. **Magic Keyboard** — detected via `GCKeyboard.coalesced` and `GCKeyboardDidConnect`. Not found: "Attach a Magic Keyboard or pair a Bluetooth keyboard." Offers touch-only mode ("Continue without keyboard") which enables an on-screen chord bar.
2. **Apple Pencil** — detected on first Pencil touch (`UITouch.type == .pencil`) with the prompt "Touch the screen with your Pencil." Optional; row can be skipped.
3. **Network** — shows Wi-Fi state; if disconnected, opens the Wi-Fi modal.
4. **First host** — choose "Add SSH host" (alias, hostname, port, user, key import / generate) or "Skip, add later (Option+,)". "Test connection" runs a real connect and shows ok/err inline. Optional "Add pinned web app" (name + URL).
5. **Option key check** — user is asked to press Option+Space; confirms the leader chord works and explains Option behaves as Meta in the terminal.
6. **Full-screen kiosk (Guided Access)** — instructions: Settings -> Accessibility -> Guided Access -> On; set a passcode; then in OPad **triple-click the top/power button** to start Guided Access, which locks the app full-screen, hides the home indicator interactions and blocks system gestures. Triple-click again plus passcode to exit. Row shows `warn` until `UIAccessibility.isGuidedAccessEnabled` becomes true, then `ok`. Alternative for Mac-tethered setups: `./scripts/setup-mac.sh --kiosk` (generic; it only applies settings it can and prints the manual steps for the rest). Row is skippable (the shell works without it); alternative note: "Or skip and use the app as a normal full-screen app."
7. **Done** — "Press Option+Return to open your first terminal" and the workspace opens with one tile (a terminal if a host exists, otherwise the Settings/Hosts tile).

First-run state flag: `onboarding.completed`. Re-run from the palette ("Run setup again"). Detection must never block: any row can be skipped with Esc and revisited later.

---

## 7. Settings / Hosts (Option+,)

Opens as a tile type (not a modal), list/detail: Hosts, Pinned web apps, Terminal (font, size, scrollback), Keyboard (Option+Arrows passthrough), Chrome (tile headers, show seconds), About/licenses. Edits apply live.

---

## 8. Architecture and non-goals

- SwiftUI for chrome and layout; Metal-backed terminal rendering where SwiftTerm exposes it, otherwise Core Text at 120 Hz with dirty-rect updates; `PKCanvasView` and `WKWebView` are UIKit views hosted via representables.
- Single `WindowManager` (`@Observable`) owns workspaces, trees and focus; views are pure functions of it. Layout is a pure function `(tree, area, gaps) -> [TileID: CGRect]` with unit tests (golden rects for 1194 x 834 and 1376 x 1032).
- Tests: layout goldens, chord matching by HID code, `colors.toml` loader tests (every bundled stock theme maps all tokens; import fallbacks; missing-required-key rejection), a lint check forbidding spring animations and literal colors in views, UI test confirming focus/workspace switch produce no animation transactions.
- Non-goals: multi-window / Stage Manager (the app requests full-screen, `UIRequiresFullScreen = YES`), floating tiles, iPhone, any telemetry, any cloud account.
- License: MIT. Bundled fonts retain their own licenses (JetBrains Mono: SIL OFL 1.1).

## 9. Acceptance checklist

- [ ] Layout area is exactly 1174 x 786 pt (plus safe-area bottom adjustment) on the 11" in landscape; inner gap 5 pt, outer gap 10 pt, borders 2 pt, 0 pt radius, tiles headerless by default and Option+U shows headers.
- [ ] Waybar is exactly 28 pt with the three zones above.
- [ ] Every animation matches the 1.4 table (durations, curves, popin 87%); workspace switch is instant; nothing slides in from any edge.
- [ ] Every chord in 4.1 works with the hardware keyboard and wins over the focused tile.
- [ ] All 9 bundled stock themes load from verbatim upstream `colors.toml` files; a user-dropped `colors.toml` theme appears in Option+Ctrl+T.
- [ ] `target=_blank` opens a new tile; Pencil canvas holds 120 Hz while drawing.
- [ ] First-run completes with a seeded or quick-added host and detects Guided Access.

---

## 10. UX Immersion Laws (binding)

Pinned by project decision. Every law is a build-contract requirement with a test or manual check; where an earlier section conflicts, this section wins.

1. **Option-key intercept and Escape.** All WM chords are intercepted in `UIKeyCommand` (priority over system behavior) and `pressesBegan` by HID code **before** UIKit produces accented characters (`˙ ∆ ˚ ¬` for Option+H/J/K/L); a consumed chord never reaches a text input. `Ctrl+[` and `Cmd+.` act as `Escape` everywhere, including inside the terminal (the 11" Magic Keyboard has no physical Esc). Onboarding and Settings document remapping Caps Lock -> Escape (Settings -> General -> Keyboard -> Hardware Keyboard -> Modifier Keys).
2. **Kill iPadOS input chrome.** Every text-capable view (terminal, URL bar, palette input): set `inputAssistantItem.leadingBarButtonGroups = []` and `trailingBarButtonGroups = []` (no floating predictive/undo bar); `autocorrectionType = .no`, `smartQuotesType = .no`, `smartDashesType = .no`, `smartInsertDeleteType = .no`, `spellCheckingType = .no`, `autocapitalizationType = .none` on terminals. Apply `.focusEffectDisabled(true)` so only OPad's border shows focus.
3. **No trackpad magnetic blob.** `.hoverEffectDisabled(true)` on Waybar and all tile chrome. Pointer hover shows an instant (0 ms) highlight: pill/close/launcher background swaps to `borderInactive`, tile borders do not change on hover. Cursor stays the system arrow (I-beam over terminal/URL text).
4. **Zero-jolt wake.** Keep the last terminal framebuffer painted across background/sleep. On `scenePhase == .active`, silently reconnect SSH (and Mosh if configured) into the tmux session, buffer keystrokes typed during reconnect and flush on success, and show at most a 4 pt `warn` dot in the Waybar (left of the clock) while reconnecting. Never show a red disconnect modal or blank the screen; the 5.3 reconnect pill appears only if automatic retries (3 attempts, 1/2/4 s backoff) fail.
5. **Seamless OSC 52 clipboard.** SwiftTerm handler for OSC 52 write sequences sets `UIPasteboard.general.string` (base64-decoded, size cap 1 MB, ignore read requests `?`), so a yank in remote nvim/tmux pastes into Web tiles with Cmd+V. Setting "Allow remote clipboard write" defaults on.
6. **No white WKWebView flash.** `webView.isOpaque = false`, `webView.backgroundColor` and `scrollView.backgroundColor` = active theme `bg` before first load; on dark themes also set `overrideUserInterfaceStyle = .dark` and inject at document start a user script adding `color-scheme: dark` and `html{background:<bg>}`. Theme switch updates these live.
7. **In-shell BEL urgency.** BEL (`\a`) in a terminal on a non-visible workspace marks that workspace urgent: its Waybar number/pill takes `accent` fill (cleared when the workspace is shown) plus a 1.5 s in-shell toast (surface, 1 pt `borderActive`, top-right under the Waybar, fade per 1.4). No iPadOS banners or local notifications. BEL on the focused tile does nothing visible.
8. **Detached tablet / Pencil ergonomics.** Workspace cells and the launcher icon have 44 pt touch regions. Finger or Pencil can drag tile dividers (5 pt visual gap, 24 pt touch target) to resize the split ratio (clamped by `minTileSize`, snaps to 0.5 within 12 pt, 0 ms feedback). A slim 36 pt quick-key strip `ESC | TAB | CTRL | OPT | ← ↓ ↑ →` appears bottom-center **only** when `GCKeyboard.coalesced == nil`, and disappears the instant a hardware keyboard connects; CTRL/OPT are sticky one-shot modifiers. This is the only on-screen keyboard surface; the system keyboard is never shown for terminals.

---

## 11. Slice 2 — Full Native Immersion

All additions follow sections 1–10: stock Omarchy look and stock animations (section 1.4), no bounce, no extra chrome. New chords use the WM leader (section 11.1). Nothing here adds a theme, preset or opinionated default beyond what is stated; every behavior marked "setting" is user-configurable in Settings.

### 11.1 Configurable WM leader

Setting `wm.leader` (Settings -> Keyboard), values:

| Value | Leader | Notes |
|---|---|---|
| `option` (default) | either Option key | Section 4 behavior unchanged. |
| `rightOption` | Right Option only (HID usage 0xE6) | Left Option then passes through to the terminal as Meta for every chord, including the ones in section 4.1. |
| `cmdOption` | Cmd + Option together | Cmd-only chords (Cmd+C/V/L/R/[ /]) keep working because the WM requires both modifiers. |

Rules:
- Matching stays by HID usage code. `UIKey.modifierFlags` does not distinguish left from right, so Right Option is detected by tracking key-down/up of usage 0xE6 in `pressesBegan`/`pressesEnded` and clearing the state on `pressesCancelled` and scene deactivation (no stuck leader).
- Shift extends the leader exactly as in 4.1 (swap, move-to-workspace).
- The change applies immediately, with no restart; command-palette hints and the cheat sheet re-render glyphs (`⌥`, `⌥R`, `⌘⌥`).
- A chord that the system claims in `cmdOption` mode is listed as unavailable in the cheat sheet instead of failing silently; the user can switch leader.
- Every other chord in sections 4 and 11 is written below with the default leader name "Opt".

### 11.2 Terminal link tunnels

Goal: clicking a dev-server URL printed in an SSH terminal just works.

- Detection (in SwiftTerm link handling, on pointer click, touch tap, or Cmd+click): `http(s)://localhost:PORT[/path]`, `http(s)://127.0.0.1:PORT[/path]`, `http(s)://[::1]:PORT[/path]`, `http(s)://0.0.0.0:PORT[/path]`, and bare `localhost:PORT` / `127.0.0.1:PORT`. Plain `https://` links to any other host open as-is (no tunnel).
- Action for loopback targets on an SSH terminal tile: open a local port forward over the tile's existing SSH connection (Citadel/NIO-SSH direct-tcpip channel) from `127.0.0.1:<L>` on the iPad to `127.0.0.1:PORT` on the host, then open `http://127.0.0.1:<L>/path` in a Web tile.
  - `<L>` = `PORT` if free, else an OS-assigned ephemeral port. Listener binds loopback only, never `0.0.0.0`.
  - One forward per (host, PORT); reused by later clicks; closed when the last Web tile using it closes, when the SSH connection ends, or on app termination. The Waybar center host label shows `host -> :PORT` while a Web tile bound to a tunnel is focused.
- Placement: the Web tile opens as a BSP split of the source terminal tile (same rule as `target=_blank`, section 5.4), second child, and takes focus. If there is no room (`minTileSize`), it opens in the next workspace with room, with a toast.
- On a local (non-SSH) terminal tile, loopback links open directly in a Web tile with no forward.
- Failure (remote port closed, channel refused): the Web tile shows a theme-colored error page with host, port and a Retry key (Return); never an iPadOS alert.
- Web content from a tunnel is treated like any web tile; origin is `127.0.0.1:<L>` (documented caveat: apps that hard-code a different origin may need the same port, hence the same-port preference).

### 11.3 Image to remote path (clipboard and Pencil)

Goal: put an image on the host and type its path, for CLI tools that take image paths.

- Trigger A: Cmd+V in a focused SSH terminal tile when the pasteboard holds an image and no plain text. Trigger B: palette command "Send image to terminal" and, in a Pencil tile, the tool-strip action "Send to terminal" (renders the canvas at 2x to PNG).
- Flow: encode PNG, upload over SFTP to `/tmp/opad-<yyyyMMdd-HHmmss-SSS>.png` on the connected host (file mode 0600), then type the absolute path followed by one space into the focused terminal (never Return). Pencil trigger targets the most recently focused SSH terminal tile in the current workspace; if there are several and none was focused, a one-row picker appears.
- Limits: max 25 MB (downscale to fit, else reject with toast); progress is a 0–100% fill on the tile's reconnect/host chip; failure is a Waybar toast naming the cause (no SFTP subsystem, permission, size). Files are not deleted by OPad; documented, and a setting "Clean up /tmp/opad-* older than 7 days on connect" defaults off.
- Not available on local terminal tiles; Cmd+V with an image then does nothing and shows a one-line toast.

### 11.4 Floating scratchpad

Hyprland-style special workspace, one per display (scene).

- **Opt+S** toggles scratchpad visibility. If the scratchpad is empty, it opens a new terminal tile inside it. Showing it focuses its tile; hiding it returns focus to the previously focused BSP tile.
- **Opt+Shift+S** moves the focused tile into the scratchpad (replacing nothing; the scratchpad holds at most one tile, extra moves swap it back into the tree), or, if the focused tile is the scratchpad tile, moves it back into the BSP tree at the position it left (else as a split of the focused tile).
- Geometry: 75% of layout-area width and height, centered in the layout area (section 1.2), pixel-snapped. Chrome: same tile chrome, 2 pt `borderActive` border, no shadow, no dimming of tiles behind it.
- Behavior: the scratchpad tile appears/disappears with the 1.4 `windowsIn`/`fadeIn` and `windowsOut`/`fadeOut` treatment (stock Hyprland defines no special-workspace animation of its own; this reuses the window leaves), moves to/from the BSP tree use the `windows` frame animation, and nothing else animates; the BSP tree is not modified while the scratchpad is shown or hidden, tiles behind it stay live. Focus keys (Opt+H/J/K/L) act on the BSP tiles while the scratchpad is hidden; while it is shown they are ignored except Opt+W (close), Opt+F (monocle toggle), Opt+S (hide). Scratchpad survives workspace switches (it floats over whichever workspace is shown). Persisted with the rest of the state.
- Waybar: a 3 pt `fgMuted` dot left of the clock when the scratchpad holds a tile and is hidden.

### 11.5 Focus follows mouse and hover scroll

- Setting `pointer.followFocus` (default **off**): when on, moving the trackpad pointer onto a tile focuses it (0 ms, no delay, no animation). Ignored while a modal is open, while a tile divider is being dragged, and for the scratchpad when hidden. Implemented with `UIHoverGestureRecognizer` on tile containers; focus changes only on pointer *entry*, not on every move.
- Hover scroll (always on): two-finger trackpad scroll and discrete mouse-wheel scroll act on the tile under the pointer even when that tile is not focused, and do not change focus (unless `followFocus` is on). Implemented with a pan recognizer (`allowedScrollTypesMask = [.continuous, .discrete]`, zero touches required) on each tile that forwards to the terminal scrollback, `WKWebView.scrollView` or canvas. Scroll applies immediately with no momentum difference from a focused tile. Terminal scroll in alternate-screen apps sends arrow/mouse-wheel sequences as SwiftTerm already defines.

### 11.6 Dual display (USB-C external monitor)

- Support a secondary `UIWindowScene` (`UIWindowSceneSessionRoleExternalDisplayNonInteractive` or the interactive role when available) bound to the external `UIScreen`; it hosts its own Waybar and layout area computed from the external screen bounds with the same tokens (28 pt bar, 10/5 pt gaps).
- Workspace split: external display owns workspaces **1–5**, the iPad display owns **6–9** (the iPad Waybar shows only 6–9, the external only 1–5). Opt+1…5 switch the external display's workspace and focus it; Opt+6…9 do the same for the iPad. The Pencil tile lives on the iPad display by default; opening a Pencil tile (Opt+P) always targets the iPad display, because only it accepts Pencil input.
- Cross-display: **Opt+M** moves focus to the other display's focused tile; **Opt+Shift+M** moves the focused tile to the other display's current workspace (a Pencil tile is refused with a toast). Focus keys do not cross displays implicitly.
- Hot-plug: connecting the monitor activates the external scene with a restored or empty workspace; disconnecting moves its workspaces' tiles into iPad workspaces 6–9 in order, never discarding a tile (overflow beyond 8 per workspace goes to the next workspace with room) and the external workspace state is remembered for the next connection.
- Keyboard/pointer focus remains with the iPad scene's responder chain; the external scene is non-interactive unless the OS provides input to it. Theme, wallpaper and settings are shared.
- With one display connected, behavior is exactly sections 1–10 (workspaces 1–9 on the iPad).

### 11.7 Live host Omarchy sync

Optional, per host (setting `host.syncTheme`, default **off**).

- Source files on the host over SFTP (read-only, never executes remote commands): `~/.config/omarchy/current/theme/colors.toml` and the wallpaper at `~/.config/omarchy/current/background` (resolved with SFTP `realpath`). Both paths are editable per host in case a host uses a different layout.
- On connect (and then every 30 s while a tile of that host is focused, compared by remote modification time and size), fetch `colors.toml`; parse with the section 1.1 loader (both formats); register it as user theme `host:<alias>`. Fetch the wallpaper only when its size/mtime changed, cap 20 MB, cache in app storage per host.
- Application: setting `host.followTheme` (default off) makes the focused terminal tile's host theme the active theme (0 ms swap, with the wallpaper); switching focus to a tile of another host swaps to that host's theme, to a tile without sync it restores the user's selected theme. Failures (missing file, parse error, no SFTP) keep the current theme and show one Waybar toast per connection.
- Privacy: only these two files are read; nothing is sent to the host besides the SFTP requests; synced themes can be removed in Settings -> Themes.

### 11.8 Web DevTools drawer

- **Opt+I** toggles a console drawer inside the focused Web tile (no-op on other tile types). Drawer: bottom 40% of the tile body, `surface` background, 1 pt `borderInactive` top rule, mono 11 pt, 0 ms toggle; the page area above resizes (layout change, no animation).
- Capture (main frame, injected with a `WKUserScript` at document start, messaged through a `WKScriptMessageHandler`): `console.log/info/warn/error/debug` (arguments serialized, circular-safe, depth 3, 2 KB per entry), `window.onerror`, `unhandledrejection`, and `fetch`/`XMLHttpRequest` (method, URL, status, duration ms; failures in `err`). Ring buffer of 1000 entries per tile, kept across navigations until cleared.
- Rows: `fg` for log/info/debug, `warn` for warnings, `err` for errors and failed requests, `fgMuted` for timestamps/URLs. Newest at the bottom; pinned to bottom unless the user scrolls up.
- Controls (header strip 24 pt): level filter (all / warn+err / err), text filter field, **Copy** (copies the visible rows as plain text; with a selection, only that), **Clear**. Keyboard: Esc closes the drawer, Cmd+C copies the selection.
- No JavaScript REPL and no network body inspection in this slice. The drawer never ships data anywhere; it exists only in memory.

### 11.9 Acceptance additions

- [ ] `wm.leader` switches among option / rightOption / cmdOption at runtime; no stuck leader after backgrounding.
- [ ] Clicking `localhost:PORT` in an SSH terminal opens a Web tile beside it through a loopback-only forward; closing the tile closes the forward.
- [ ] Cmd+V of a pasteboard image in an SSH terminal uploads `/tmp/opad-<ts>.png` (mode 0600) and types its path without Return.
- [ ] Opt+S / Opt+Shift+S: scratchpad is 75% centered, uses the 1.4 window animations, BSP tree unchanged (golden test on tree before/after).
- [ ] `pointer.followFocus` off by default; hover scroll works on an unfocused tile without focusing it.
- [ ] With an external display: workspaces 1–5 there, 6–9 on iPad; unplug loses no tile.
- [ ] Host sync reads only the two files; a bad `colors.toml` keeps the current theme.
- [ ] Opt+I shows console, errors and fetch rows with working Copy.

---

## 12. Splash screen and first-run onboarding

A new install must feel like booting an Omarchy machine, not like opening an app that has already dropped you on a desktop. Section 12 replaces section 6. All surfaces use the active theme tokens (default `tokyo-night`), monospace type, 0 pt corner radius, 2 pt borders, and no system `Form`, `List`, `NavigationStack`, sheet or alert chrome anywhere in this flow (build with plain `View`s and the section 1 tokens).

### 12.1 Splash

- **Launch screen (static, `UILaunchScreen`)**: solid `#1a1b26` (Tokyo Night `background`), no image, no text, so there is zero white or gray flash. A static launch screen cannot be themed at runtime; it stays Tokyo Night for every theme.
- **In-app splash (first frame after launch)**: identical background, then the wordmark centered: the Omarchy logo glyph (the Nerd Font glyph used by the Waybar launcher, 56 pt, `accent`) above the text `OPad` in the bundled mono font, 40 pt semibold, `fg`, with a static `accent` block cursor `▌` after it (no blinking). Nothing else: no spinner, no tagline, no progress bar. The wordmark is positioned so the launch-to-splash handoff does not move any pixel (static background in both).
- **Timing**:
  - Returning launch: shown only until saved state is restored and the first workspace frame is ready; hard cap 400 ms, no artificial minimum. Handoff to the desktop is the 1.4 `layersOut` fade (120 ms linear) of the splash, with the Waybar and tiles already in place underneath.
  - First run: the splash holds 700 ms, then the splash fades out (`layersOut`) while onboarding fades in (`layersIn`, opacity only) as step 1; the wallpaper fades in under it at the same time.
- Reduce Motion (or `animations.enabled` off): all fades become 0 ms.

### 12.2 First-run container

- Shown when `onboarding.version` in `UserDefaults` is below the current value (or after Settings -> Setup / palette "Run setup again").
- Full-screen. Background = the active theme's stock wallpaper (section 1.1 pins; first run is `tokyo-night/0-liftoff`) drawn aspect-fill, no dimming and no blur. **No Waybar, no status bar, no tiles, no workspace pills, no desktop of any kind is rendered behind or beside onboarding** (the window manager is not instantiated until the flow ends).
- The flow follows the **zero-busywork rule** (12.3a): anything the app can detect or that is pre-seeded is skipped silently, and the user interacts only with genuinely physical steps. A single centered panel: width 560 pt (max 90% of screen width), height fits content (max 80% of screen height), `surface` background, 2 pt `borderActive`, 0 pt radius, 24 pt inner padding. Panel header line (mono 12 pt, `fgMuted`): `[ N/M ] <Step name>` where M is the number of steps that will actually be shown (12.3a); skipped steps never appear in the count. Footer hint line (mono 11 pt, `fgMuted`): `⏎ continue   esc back   s skip` (glyphs follow `wm.leader` only where chords are mentioned).
- Buttons are bordered rectangles: 2 pt `borderInactive`, 0 radius, label `fg`, 36 pt minimum height (44 pt touch region); the default action is outlined in `accent`; pressed = `borderInactive` background (0 ms). Selection in lists is an `accent` 2 pt leading bar with `accent` text, as in the command palette.
- Navigation (hardware keyboard): Return = primary action / next, Esc = back, `s` = skip step, Up/Down/Tab move among options, Space toggles. Touch: every option and button is tappable; the quick-key strip (Law 8) is available when no hardware keyboard is attached. Cmd/Option WM chords are inactive during onboarding except Opt+Space is disabled; only the keys above apply.
- Step changes are 0 ms (no slide, no fade). Progress is saved after each step (`onboarding.step`, plus each step's results); relaunch resumes at the saved step. Every step is skippable and nothing blocks continuing; skipped or failed items are listed in step 7 and can be finished later in Settings -> Setup.

### 12.3 Steps

1. **Welcome and theme.** Title `Welcome to OPad`, one line: `An Omarchy tiling shell for iPad. Build the computer you want.` Below it, the stock theme list (section 1.1) with a 5-swatch strip each (`bg`, `surface`, `accent`, `ok`, `err`); `tokyo-night` preselected. Up/Down or tap **previews live at 0 ms**: panel, borders and the wallpaper switch to that theme's stock wallpaper. Return keeps the highlighted theme. Imported `colors.toml` themes can be added here ("Import theme...").
2. **Keyboard and Pencil.** *Magic Keyboard* is auto-detected (`GCKeyboard.coalesced`): when present its row is never shown. If absent, a row offers `Continue in touch mode` (enables the quick-key strip) and turns `ok` and disappears when a keyboard connects. *Apple Pencil* cannot be detected without a touch, so this step shows one row, `Touch the screen with your Pencil`, which turns `ok` on the first Pencil touch (`UITouch.type == .pencil`) and advances; `s` skips for users without a Pencil.
3. **Network.** Auto-skipped when `NWPathMonitor` reports a satisfied path with internet reachability. Otherwise it shows current network state (`NWPathMonitor`): SSID when available, link state, whether the internet is reachable. Actions: `Open Wi-Fi settings` (`UIApplication.openSettingsURLString`) and, if the user types an SSID + passphrase, `Join` via `NEHotspotConfiguration` (passphrase kept in Keychain). The step turns `ok` automatically when online. No scanning list (iOS does not provide one).
4. **First SSH host.** Auto-skipped when at least one host is pre-seeded (12.3a); the seeded host's connection test then runs silently in the background and the step appears only if it fails. Otherwise, options (list): `Add with password`, `Add with Ed25519 key`, `Skip for now`. Fields (alias, hostname or IP, port default 22, user) are mono text inputs with all iPadOS input chrome removed (section 10, Law 2).
   - *Password*: password field (stored in Keychain with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`). Copy under it: `Keys are safer. You can switch later in Settings.`
   - *Ed25519 key*: choices `Generate a new key` (default) or `Import a key` (Files picker, optional passphrase). Generate creates the key pair on device (private key in Keychain, never leaves the device). The panel then shows the public key as a single line in a selectable mono block with **Copy** and **Share** buttons, and the ready-made line `ssh-copy-id`-equivalent: `echo '<public key>' >> ~/.ssh/authorized_keys` that the user can paste into an existing session; the step offers `I added it, test connection`.
   - **Test connection** performs a real connect. The first connect shows the host key fingerprint (SHA256) in the panel with `Trust` / `Cancel` (TOFU); trust is pinned in the app's `known_hosts`. Result is inline: `ok` with `Connected as user@host` or `err` with a one-line cause (unreachable, auth failed, host key changed). Failure keeps the entered fields and offers `Retry` and `Skip`.
   - Resolve the configured host’s SSH test, including the iPadOS Local Network prompt and host-key trust, before offering Guided Access. Explicitly skipping SSH permits offline setup. If Guided Access is already active and a LAN connection fails, explain how to leave Guided Access and enable Local Network in iPad Settings.
   - Skipping leaves zero hosts; the first tile then is a local terminal (12.5).
5. **Leader.** The physical test: `Press Option+Space` (the leader shown is the current `wm.leader`) turns `ok` on detection and advances (the palette itself is not opened). This step is shown only when a hardware keyboard is connected; it is never auto-skipped, because key behavior cannot be detected without the keypress. A small `change leader` link offers `Option` (default), `Right Option`, `Cmd + Option` (section 11.1) and re-runs the test. One non-interactive hint line (never required, never blocking): `No Esc key? Caps Lock -> Escape: Settings -> General -> Keyboard -> Hardware Keyboard -> Modifier Keys. Ctrl+[ and Cmd+. also work as Escape.`
6. **Guided Access.** Auto-skipped when `UIAccessibility.isGuidedAccessEnabled` is already true. Otherwise it explains the full-screen kiosk in three lines: Settings -> Accessibility -> Guided Access -> On, set a passcode, then triple-click the top button inside OPad to start; triple-click again with the passcode to exit. Row status follows `UIAccessibility.isGuidedAccessEnabled`: `warn` (not running) -> `ok` (running). `Open Settings` button. The Mac kiosk alternative lives in the setup documentation. Always skippable. While this step is shown, a **power-button edge pointer** (12.3b) is drawn on the screen edge nearest the physical top button.
7. **Ready.** Always shown. A compact checklist of steps 1–6 (`ok`, `auto` for items detected or pre-seeded, `warn`, `skipped`) with `Fix` on any non-ok item, and the primary action `Enter OPad` (Return). This is the only screen a user with a keyboard, network and pre-seeded host must press anything on besides the physical steps.

### 12.3a Zero-busywork rule

- Every step has a predicate that is evaluated before the step would be shown. If it holds, the step is skipped silently: no screen, no flash, 0 ms, not counted in `N/M`, and listed as `auto` on Ready. Predicates are also re-evaluated live while a step is on screen (e.g. a keyboard connects, Wi-Fi comes up); when one becomes true the step advances after a 300 ms debounce.
- Always shown on first run: step 1 (theme; Return accepts the preselected theme) and step 7. Physical steps (Pencil touch, Option+Space, Guided Access) are shown unless already satisfied as stated above.
- **Pre-seeded host sources**, checked in order, all optional and merged: (1) Managed App Configuration (`com.apple.configuration.managed` user defaults, key `opad.hosts`: array of `{alias, host, port, user, keyRef}`); (2) a `hosts.json` file with the same schema in the app's `Documents/` directory (visible in Files); (3) hosts imported earlier in the same install. Passwords and private keys are never read from these sources in plain text: managed configuration may carry a Keychain-backed key reference or a one-time public key to authorize, and otherwise the user adds the credential in Settings -> Hosts. A pre-seeded host without a usable credential counts as not pre-seeded for the purpose of skipping step 4.
- Skipping never suppresses a failure: if an auto-detected thing later fails (host unreachable, network drops) the normal runtime handling applies (Law 4, toasts), not a re-opened onboarding.
- The minimum interaction on a fully prepared setup is: Return (theme), Pencil touch (or `s`), Option+Space, Return (Enter OPad), plus the Guided Access triple-click only if it is not already running.

### 12.3b Power-button edge pointer (Guided Access step)

An orientation-aware arrow that hugs the exact screen edge beside the iPad's top (power) button, so the user does not have to hunt for it.

- **Layer.** A full-screen, non-interactive overlay (`allowsHitTesting(false)`) above the onboarding panel and wallpaper, ignoring safe areas so it can touch the true screen edge. Shown only on the Guided Access step and removed the instant `UIAccessibility.isGuidedAccessEnabled` becomes true or the step is left.
- **Orientation mapping** (read from `UIWindowScene.interfaceOrientation`, re-evaluated on every scene geometry change, applied at 0 ms; the physical top button sits on the device's top edge near its right end when held in portrait, so it moves with rotation):

| Interface orientation | Button edge on screen | Position along that edge |
|---|---|---|
| `portrait` | top edge | near the right end |
| `landscapeRight` (home indicator at right; **the usual Magic Keyboard landscape**) | left edge | near the top end |
| `landscapeLeft` | right edge | near the bottom end |
| `portraitUpsideDown` | bottom edge | near the left end |

- **Placement.** Distance along the edge from the corner = 12% of that edge's length (tunable constant `powerButtonInset`, to be verified against the real button on the 11" and 13" models; the pointer tolerates a few points of error because the label names the button). The arrow tip stops 4 pt from the screen edge.
- **Arrow.** Drawn with `Path`, 2 pt `accent` stroke, square line caps and joins (no rounding): a 40 pt shaft ending in a 10 pt chevron head, pointing at the edge. Static: no pulse, bounce or animation of any kind.
- **Label.** `TRIPLE-CLICK POWER BUTTON` in the bundled mono font, 13 pt bold, letter-spacing +0.5, `accent` text on a `surface` box with a 2 pt `accent` border, 0 pt radius, 8 x 4 pt padding. The label is always horizontal (never rotated), placed 8 pt from the arrow's tail on the side away from the edge, and clamped inside the screen with a 10 pt margin so it is never cut off.
- **Copy under the step text.** `Press the top button three times quickly, then enter your Guided Access passcode.`
- With Reduce Motion or Increase Contrast nothing changes (the overlay is already static and 2 pt/`accent`). VoiceOver reads the label text.
- Not shown when Guided Access is already running (step auto-skipped, 12.3a).

### 12.4 Transition into the desktop

The wallpaper is already on screen and continuous, so the reveal is the shell appearing on top of it, using only the stock animations of section 1.4 (nothing slides):

1. Panel: fades out with `layersOut` (120 ms, linear) plus `fadeLayersOut` (111 ms, almostLinear).
2. Waybar: fades in with `layersIn` (320 ms, easeOutQuint) plus `fadeLayersIn` (143 ms), starting when the panel is gone; it does not move.
3. First tile (12.5): appears with `windowsIn` (328 ms, easeOutQuint, `popin 87%`) plus `fadeIn` (138 ms), starting together with the Waybar fade-in; its 2 pt border is part of the tile.
Total about 450 ms. After the transition `onboarding.version` is saved and the window manager is live; the splash and onboarding views are deallocated. Reduce Motion / `animations.enabled` off: instant swap.

### 12.5 First workspace after onboarding

Workspace 1 opens with **exactly one tile**, focused, so the user lands in a clean Omarchy desktop, not a demo layout:
- A host was added: an SSH terminal tile connecting to it (Law 4 behavior; the transition above runs while it connects, the terminal framebuffer appears when ready).
- No host (skipped): a local terminal tile whose first lines state, in `fgMuted`, `No host configured. Press <leader>+, to add one.`
No browser or Pencil tile is created automatically. Waybar is shown only from this point on.

### 12.6 Returning to setup

Settings (Option+,) -> Setup lists the seven steps with their last status; `Run setup again` and the palette command `Run setup again` re-enter the flow at step 1 over the current wallpaper with the Waybar hidden and tiles preserved but not rendered; finishing returns to the unchanged desktop with the 12.4 transition. Cancelling (Esc on step 1) leaves everything as it was.

### 12.7 Constraints

- No analytics, accounts, network calls (other than the user's own host test and Wi-Fi join), or default-selected personal choices beyond the stock Omarchy defaults named above.
- VoiceOver labels on every control; Dynamic Type is not applied (fixed tokens, as for the shell chrome); Reduce Motion supported everywhere (12.1, 12.4).
- Must also run correctly with no hardware keyboard and no Pencil attached.

### 12.8 Motion summary (onboarding only)

| Change | Animation (section 1.4) |
|---|---|
| Launch screen -> splash | none (identical background) |
| Splash -> onboarding step 1 (first run) | `layersOut` on splash, `layersIn` on onboarding |
| Splash -> desktop (returning) | `layersOut` (120 ms linear) |
| Step to step, list selection, theme preview | none (0 ms) |
| Onboarding -> desktop | 12.4: panel `layersOut`, Waybar `layersIn`, first tile `windowsIn` + `fadeIn` |
Reduce Motion / `animations.enabled` off: 0 ms everywhere.

### 12.9 Acceptance

- [ ] Cold launch shows `#1a1b26` immediately, then the OPad wordmark; no white frame.
- [ ] First run shows the Tokyo Night stock wallpaper with the onboarding panel only: no Waybar, tiles or pills anywhere.
- [ ] No system Form/List/Sheet/Alert chrome; panel is 2 pt bordered, square, themed, mono.
- [ ] A user can reach Enter OPad with every step skipped, with hardware keyboard only, and with touch only.
- [ ] With keyboard attached, network online and a pre-seeded host: steps 2 (keyboard), 3, 4 do not appear and the counter excludes them; Ready lists them as `auto`.
- [ ] A pending host check survives relaunch and prevents entering Guided Access until the user verifies the host or skips SSH.
- [ ] Guided Access already running: step 6 does not appear.
- [ ] Guided Access step shows the `TRIPLE-CLICK POWER BUTTON` arrow on the upper-left edge in Magic Keyboard landscape (`landscapeRight`), and re-targets the correct edge on each of the four orientations without animation.
- [ ] Password and Ed25519 flows both test a real connection; an unknown host key requires Trust before authentication.
- [ ] Entering OPad plays the 12.4 stock-animation sequence (no slide) and lands on exactly one tile.
- [ ] Relaunch mid-onboarding resumes at the saved step; completed onboarding never reappears except via Run setup again.

## 13. S7 — Omarchy Alive: widgets, menu, stock web apps, TUI tiles

Upstream reference: `basecamp/omarchy` branch `quattro` @ `894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83`. Everything here reuses stock names, ids and ordering. Every visual follows 1.2 and 1.4 (0 radius, 2pt borders, fade-only motion, no slide).

Upstream note: on `quattro` the bar is the Quickshell plugin `omarchy.bar` (indicators plus widgets), not Waybar, and the menu is the first-party `omarchy.menu` plugin. OPad's bar stays visually identical to stock (section 2). The custom-widget contract below uses Waybar's JSON module format because it is the widely shared portable format; the term "Waybar" in this section means that format.

### 13.1 Portable custom widgets (`custom/*`)

A widget definition is standard Waybar module JSON, keyed `custom/<name>`:

| Field | Meaning |
|---|---|
| `exec` | Shell command run on the **active SSH host** in a non-interactive session (exec channel, no PTY, 5 s timeout, output capped at 4 KiB, stderr discarded) |
| `return-type` | `"json"`: output is one JSON object per run (last line wins). Anything else: the trimmed stdout is the text |
| `interval` | Seconds between runs; minimum 2, default 10. Pauses while the app is backgrounded, the host disconnected, or the bar hidden. Never two overlapping runs per widget |
| `on-click` | Command opened as a TUI tile (13.4) when the pill is clicked or Pencil-tapped. `on-click-right` is accepted and opens the same command in the scratchpad (11.4) |
| `format` | Optional template, `{}` is the text |

Parsed output: `{"text": "...", "tooltip": "...", "class": "ok|warn|err|<custom>", "percentage": 0-100}`. `text` is the pill label, `tooltip` appears on hover or long-press as a fade-in panel (1.4 layersIn), `class` maps to stock tokens: `ok`→green, `warn`→yellow, `err`/`critical`→red, absent→fg. Unknown classes render fg. Failure states render as a muted `…` pill (never an alert, never a toast); three consecutive failures render `err` with the tooltip `last error`.

- Pills are styled exactly like the stock right-side indicators: no fill, bar background, theme fg/ok/warn/err only, Nerd Font glyph allowed in `text`.
- **Import:** optional `waybar.import: true` in a host entry reads `~/.config/waybar/config.jsonc` over SFTP at connect and every 30 s while focused (same cadence as theme sync, 11.7). Only `custom/*` modules named in `modules-left/center/right` are imported; built-in Waybar modules (`clock`, `battery`, `hyprland/*`, `pulseaudio`, `tray`, …) are ignored. Imported widgets appear in the right group in config order, after OPad's own pills.
- **Local definition:** `widgets` array in `omarchy-pad.json` takes the same objects plus `name` and `host` (optional host alias; default active host). Local wins over imported on the same `name`.
- **Built-in host stats pill** (on by default, `widgets.telemetry: false` to disable): one pill `CPU 12% · RAM 3.1G` (plus `GPU 40%` when `nvidia-smi`, `rocm-smi` or `/sys/class/drm/*/device/gpu_busy_percent` is readable). It runs one POSIX-sh probe reading `/proc/stat`, `/proc/meminfo` and the GPU source above; no package is installed on the host. Class is `warn` ≥ 80 % and `err` ≥ 95 % on any metric. Click opens `btop` as a TUI tile; right-click opens it in the scratchpad.
- **Security:** `exec` strings come only from the local config file or an imported file the user enabled; they are never taken from terminal output, OSC sequences or web pages. A widget runs only on its host, over the already authenticated SSH connection, with the account's normal permissions.

### 13.2 Omarchy Menu

Trigger: the launcher glyph at the left of the bar, or `Option+Shift+Space` (a leader chord, section 4). The menu is a keyboard-first panel in the same family as the palette (section 4): 2pt `borderActive`, 0 radius, `surface` fill, mono type, appears with stock layersIn and leaves with layersOut (fade only). Placement follows the palette placement.

Hierarchy (upstream `default/i18n/en/menu.json`): the root is titled `Go` and lists, in this order:

`Apps · Learn · Appearance · Trigger · Setup · Install · Remove · Update · System`

OPad implements these groups and omits rows that have no iPad equivalent (hardware, kernel, firmware, package installs on the local device). Each omitted row is absent, never disabled. Required rows:

- **Apps**: stock web apps (13.3), TUI apps (13.4), `Terminal`, `Browser`, `Sketch`, and the GUI stream launcher (14).
- **Learn**: `Keybindings` (opens the chord map), `Omarchy`, `Hyprland` (open the upstream manuals in a web tile).
- **Appearance**: `Theme` (the nine themes, live preview on highlight as in 11.7), `Background`, `Menu Bar` → `Hide Bar` / `Show Bar` / `Bar Indicators`.
- **Trigger**: `Toggle` (headers, scratchpad, monocle), `Capture` (screenshot of the active tile), `Share`, `Clipboard History`, `Emoji`.
- **Setup**: `Network`, `Input`, `Keyboard` (leader), `Plugins` (13.1 widgets), `Config` (opens Settings), `Run setup again` (12.6).
- **Install / Remove / Update**: `Web App`, `TUI` (add or remove entries in `omarchy-pad.json`), `Omarchy` (on the active host, runs `omarchy-update` in a TUI tile).
- **System**: `About` (fastfetch TUI tile), `Lock`, `Screensaver`, `Suspend`, `Reboot`, `Shutdown` (these act on the active host, each behind a one-line confirm), `Logout`.

Behavior: type to filter (substring, then prefix, scoring like upstream `MenuModel.js`), Up/Down to move, Return to run or enter a submenu, Left/Backspace to go up, Esc to close. Breadcrumb header uses ` › ` between labels (`Go › Appearance › Theme`). `checked` rows append ` ✓`.

**Extension compatibility:** OPad reads the same JSONC as upstream (`~/.config/omarchy/extensions/omarchy-menu.jsonc` on the host, imported with the same cadence as 13.1, plus an optional local `menu` object in `omarchy-pad.json`). Fields `icon`, `label`, `action`, `target`, `aliases`, `description` are honored; an `action` runs as a command in a TUI tile on the active host. `provider`, `when`, `checked` and `alt` are ignored if they cannot be evaluated off the host.

### 13.3 Stock web apps

The stock set shipped by upstream `applications/*.desktop` (each `Exec=omarchy-launch-webapp <url>`) is bundled as data, not code, and editable in `omarchy-pad.json` under `webApps`:

ChatGPT `https://chatgpt.com` · DeepSeek `https://chat.deepseek.com/` · Discord `https://discord.com/channels/@me` · Google Contacts `https://contacts.google.com/` · Google Maps `https://maps.google.com` · Google Messages `https://messages.google.com/web/conversations` · Google Photos `https://photos.google.com/` · HEY (upstream uses a `mailto` handler; opens `https://app.hey.com`) · Netflix `https://www.netflix.com/` · Spotify `https://open.spotify.com/` · WhatsApp `https://web.whatsapp.com/` · X `https://x.com/` · YouTube `https://youtube.com/` · Zoom (upstream uses a `zoommtg` handler; opens `https://zoom.us/signin`) · Basecamp `https://launchpad.37signals.com` · Qwen `https://www.qianwen.com/` · Amap `https://www.amap.com/` · Bilibili `https://www.bilibili.com/` · Weibo `https://weibo.com/`

Rules: all are listed under `Apps` in the palette and menu but **none is pinned or open by default**; the first workspace stays one tile (12.5). The user's `webApps` list replaces the stock list per entry name. Each launches as a chromeless Web tile (5.x, headerless by default) in the persistent default `WKWebsiteDataStore`, so logins survive relaunch; HTTPS only. A tile opened this way behaves like upstream's `--app=` window: no address bar, no tabs, `Cmd+L` still edits the address (browser tiles), links to other origins open in a new Web tile.

### 13.4 TUI app tiles

Stock behavior (upstream `omarchy-launch-tui <cmd>`): the command runs alone in a dedicated terminal window with app id `org.omarchy.<cmd>`.

- A TUI tile is a Terminal tile (5.x) that opens an **exec channel with a PTY** on the active host running exactly the given command string (no login banner, no shell prompt, the user's login environment loaded first). No shell remains afterward.
- **Launch-or-focus:** like `omarchy-launch-or-focus-tui`, launching a command that already has a tile focuses it (same workspace switch rules as 11.6) instead of opening a second.
- **Exit:** when the process ends, the tile closes with stock windowsOut (1.4). A non-zero exit within 2 s of launch keeps the tile open showing the last output and the exit status in the muted header-less footer line, so a missing command is readable (`command not found: lazygit`).
- Resize: debounced SIGWINCH as for every terminal tile; scrollback, OSC 52 and mouse reporting work as in terminals.
- Stock entry: `Activity Monitor` → `btop` (the only stock TUI `.desktop`). The rest of the bundled catalog is an OPad addition, editable under `tuiApps`: `btop`, `nvim`, `lazygit`, `lazydocker`, `yazi`, `fastfetch` (runs `fastfetch; read -k 1` style hold so output stays readable), `htop`, `k9s`. Each entry is `{ "name", "command", "host"? }`. Rows are listed under `Apps` and in the palette; a command missing on the host surfaces only through the exit rule above.
- `omarchy-pad.json` fields `webApps`, `tuiApps`, `widgets`, `menu` seed on a fresh install and are re-read at launch like the existing fields.

### 13.5 Acceptance (S7)

- [ ] A host with the sample `custom/uptime` module (`return-type: json`, `interval: 5`) shows a themed pill within 6 s; `class: warn` renders yellow, `err` red; killing the SSH link turns the pill into the muted `…` form, never an alert.
- [ ] Telemetry pill shows CPU and RAM on a host with no GPU tool, adds GPU when one is readable, and click opens btop in a TUI tile.
- [ ] Importing a host `~/.config/waybar/config.jsonc` shows only its `custom/*` modules and ignores built-ins.
- [ ] Clicking the launcher glyph and `Option+Shift+Space` open the same menu; root order matches 13.2; Theme preview changes the live palette; every motion is fade-only (no slide).
- [ ] `Apps` lists the stock web apps; opening ChatGPT shows a chromeless tile with no address bar; none is open on first launch.
- [ ] Launching `lazygit` twice focuses the existing tile; quitting it closes the tile; a missing command stays open with its error.
- [ ] 0 slide, spring or bounce anywhere (lint 1.4).

## 14. S8 — Linux GUI app streaming tile

Goal: run a real Linux GUI application on the user's own host and use it inside a tile, with no port exposed beyond the SSH connection.

### 14.1 Tile and launcher

- New tile type **Remote Display** (`kind: "remote-display"`), a chromeless Web tile (WKWebView, 120 Hz, same data-store rules as 13.3) pointed at `http://127.0.0.1:<local port>/` where the local port is an SSH local forward (11.2) to a host-side stream server. The forward binds **127.0.0.1 on the iPad only** and closes with the tile.
- Palette / menu entry `Apps › Linux GUI app…` (also `Option+G`, leader chord) opens a small prompt: pick a configured session or type a command (`blender`, `gimp`, `obsidian`, `hyprland` headless, …). Configured sessions live under `guiApps` in `omarchy-pad.json`: `{ "name", "command", "backend"?: "selkies|kasm|xpra|novnc", "host"? }`.
- Launch flow: (1) over SSH run `host-gui-stream.sh start --name N -- COMMAND` (14.2); (2) read the one JSON line it prints, `{"port":N,"token":"...","backend":"..."}`; (3) open the forward to `127.0.0.1:N` and load the page; (4) closing the tile runs `host-gui-stream.sh stop --name N`. Reopening a running session attaches instead of starting another.
- Errors are shown in the tile in the Terminal-style muted footer, never as an iOS alert: `no streaming backend installed on host`, with the exact install hint line the helper prints.

### 14.2 Host helper contract: `scripts/host-gui-stream.sh`

Generic Arch/Omarchy Linux shell helper, MIT, no private values; it ships in the repository and OPad copies it to the host only when the user chooses `Install helper` (SFTP to `~/.local/bin/opad-gui-stream`, mode 0755, shown for review first).

- `start --name N [--backend B] [--size WxH] -- COMMAND…` starts, if needed, a **per-user** virtual display plus the chosen backend, launches COMMAND on it, and prints exactly one JSON line to stdout: `{"port":<int>,"token":"<random>","backend":"<name>"}`. All diagnostics go to stderr. Exit non-zero with a one-line install hint on stderr if no backend is available.
- `stop --name N`, `status [--name N]` (JSON list), `list`.
- **Binding:** every listener binds `127.0.0.1` only (explicit `--bind 127.0.0.1` / `--interface lo` per backend), never `0.0.0.0`, never a LAN address. The helper refuses to start if it cannot prove that and exits with `refusing non-loopback bind`. Ports are chosen from the ephemeral range and checked free. The per-session `token` is required by the stream page (backend auth or a URL path secret) so another local user cannot attach.
- Backends, auto-selected in this order when installed (`--backend` forces one): `selkies` (Selkies-GStreamer, WebRTC), `kasm` (KasmVNC), `xpra` (HTML5 client), `novnc` (TigerVNC/x11vnc plus noVNC). Nothing is installed automatically; the helper prints the package names to install.
- Session lifetime: state in `$XDG_RUNTIME_DIR/opad-gui/<name>/` (pid files, token mode 0600). The helper reaps the display and children on `stop`, when COMMAND exits, and after 10 minutes with no client connected.
- No root, no systemd units, no firewall changes, no writes outside `$XDG_RUNTIME_DIR`, `~/.local/bin` and the backend's own config.

### 14.3 Input and display

- Magic Keyboard keys are forwarded as HID codes, not characters, so layouts and the Option leader keep working: the leader chord set (section 4) is **intercepted by OPad first** and never sent to the remote app; all other keys, including Cmd and Ctrl combinations, go to the remote app while the tile is focused. `Escape` is delivered to the app; to leave the tile use the leader chords.
- Trackpad: pointer move, buttons, two-finger scroll and pinch map to the stream's mouse and wheel events. Apple Pencil maps to pointer with pressure when the backend supports it (Selkies, Xpra), else plain pointer.
- Resolution follows the tile size at 1x logical points and re-sends a resize debounced 150 ms after layout settles; the stream targets the display's refresh up to 120 Hz where the backend allows, otherwise its own rate. Clipboard is not synced unless the user enables `Sync clipboard` for that session.
- Stream pages are loaded from the loopback forward only; WebKit navigation to any other origin opens a separate Web tile, so a remote app cannot navigate the tile away.

### 14.4 Docs integration

- `README.md`: a short `Run Linux GUI apps` section describing the tile, `Install helper`, and the loopback-only guarantee.
- `skills/opad-setup/SKILL.md`: an optional step after SSH seeding: ask whether the user wants GUI streaming; if yes, run `ssh HOST 'command -v xpra kasmvncserver selkies-gstreamer x11vnc'` to detect a backend, offer the helper install, run a `host-gui-stream.sh start -- xterm` smoke test, and confirm with a screen capture (`scripts/screen-ipad.sh`). Never expose ports; never change the host firewall.

### 14.5 Acceptance (S8)

- [ ] On a host with at least one backend, `Linux GUI app… › gimp` opens a chromeless tile showing the app within 10 s; the iPad listener is bound to `127.0.0.1` (verified with a connect attempt from another device failing).
- [ ] On the host, `ss -ltn` shows the stream port on `127.0.0.1` only and no new `0.0.0.0` or LAN listener.
- [ ] Typing, Cmd+C inside the app, trackpad scroll and Pencil strokes reach the app; the leader chords still control OPad and are not sent to the app.
- [ ] Closing the tile stops the session; reopening starts fresh; a still-running session reattaches.
- [ ] With no backend installed the tile shows the muted install hint and nothing else.
- [ ] All motion fade-only; no iOS alert, sheet or popover appears (lint 1.4).

## 15. Floating layout, dock, lock screen (Omarchy 4.6)

Portable rules live in `docs/SHARED-WM-CONTRACT.md`; this section records the iPad behaviour.

- **Floating layout** (⌥L cycles tiling/floating/scrolling per workspace; `wm.workspaceLayout` sets the default). 30 pt titlebar above each frame, drag to move, 44 pt grip to resize, minimize (⌥M) / unminimize (⌥⇧M). New windows cascade 36 pt x4.
- **Dock** (⌥⌃D reveals): shown on floating workspaces only; pinned apps, tap to launch/restore, drag to snap to the nearest edge, `dock.visibility` always|first-app|hidden|off.
- **Lock screen** (⌥⌃L as upstream SUPER+CTRL+L, palette "Lock Screen", `wm.lock.afterMinutes` idle). Blurred wallpaper over an opaque base, centred 381x67 field, 3 pt border (`borderActive`, error on failure). Unlock: Face ID/Touch ID (with device passcode fallback) if `lock.biometric`; else optional PIN; else a plain tap/keypress. No auth is forced unless configured. While locked all hotkeys, gestures, dictation and control-API commands are dropped.
- **Motion**: the wrong-answer shake (250 ms, x -14/12/-8/4/0) is the one owner-approved lock motion and uses `keyframeAnimator`; the lock overlay itself uses the stock layer transition.
