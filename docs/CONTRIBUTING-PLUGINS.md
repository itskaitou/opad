# Contributing Plugins to OPad

OPad's Plugin Store is backed directly by [`catalog/plugins.json`](../catalog/plugins.json) in this repository.
Anyone can publish a **Theme**, **Waybar Host Widget**, or **Web App** with a single-file pull request — once merged, every OPad install sees it immediately with zero app rebuild.

## 1-File PR: Themes, Widgets & Web Apps

1. Fork `itskaitou/opad` and edit `catalog/plugins.json`.
2. Copy `catalog/plugins.json` to `Resources/Catalog/plugins.json` so offline builds carry the updated catalog too.
3. Add a new object to the `plugins` array following the schema below.
4. Validate locally with `cargo test` inside `shared/opad-core/`:
   ```bash
   cd shared/opad-core && cargo test
   ```
5. Open a pull request. CI verifies every slug, `colors.toml` palette, widget definition, and URL using `opad-core`.

### Schema Reference (`schemaVersion: 1`)

Every plugin entry requires:

| Field | Rules |
|---|---|
| `slug` | Unique lowercase `[a-z0-9-]`, 1–64 chars, no leading/trailing `-`, no `/` or `..`. |
| `name` | Human-readable display title. |
| `kind` | `"theme"`, `"widget"`, or `"web-app"`. |
| `version` | Semantic version string (e.g. `"1.0.0"`). |
| `author` | GitHub handle or community credit. |
| `summary` | Short one-line description shown in the Plugin Store. |
| `icon` | Optional Nerd Font glyph. |
| `tags` | Optional array of lowercase search keywords. |

#### Theme (`"kind": "theme"`)

Include `"colorsToml"` with a valid Omarchy `colors.toml` containing `#RRGGBB` hex colors for `background`, `foreground`, `accent`, and `color0`..`color15` (plus optional `mode = "dark"` or `"light"`, `cursor`, `selection_background`, `selection_foreground`).

#### Waybar Host Widget (`"kind": "widget"`)

Include `"widget"`:
```json
"widget": {
  "name": "my-pill",
  "exec": "sh -c 'printf \"{\\\"text\\\":\\\"ok\\\",\\\"tooltip\\\":\\\"Host healthy\\\"}\"'",
  "returnType": "json",
  "interval": 10,
  "onClick": "btop"
}
```
Commands execute over the user's configured SSH host session and follow Waybar's `custom/*` JSON contract (`{"text", "tooltip", "class"}`). Keep commands fast, non-destructive, and POSIX-shell compatible.

#### Web App (`"kind": "web-app"`)

Include `"webApp"`:
```json
"webApp": {
  "name": "My App",
  "url": "https://example.com"
}
```
Only `https://` or `http://` URLs are accepted.

## Installing Unlisted Plugins from a URL

Users can also paste any raw single-plugin manifest JSON URL directly into **Plugin Store → Install from URL**. OPad validates the slug, payload size, and schema through `shared/opad-core` before touching `omarchy-pad.json` or `Documents/Themes/`.

## Native Swift / Kotlin Modules (Code PRs)

Features that require native UIKit/SwiftUI views, Android Compose views, or new shared Rust logic land as code PRs:
- Pure cross-platform logic goes in `shared/opad-core/src/` with `#[uniffi::export]` and `cargo test` coverage.
- Regenerate bindings with `scripts/build-core.sh`.
- Wire platform UI in `App/` (iPadOS) or the Android shell, and expose user-facing toggles in **Plugin Store → Built-in** and `Setup → Plugins`.
