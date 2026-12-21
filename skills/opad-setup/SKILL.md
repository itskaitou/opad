---
name: opad-setup
description: Set up OPad on a USB-C-connected iPad end to end. Use when the user says "set up OPad on my iPad", "install OPad", or asks to connect OPad to their Omarchy/Linux host. Detects the iPad, signs and installs the app, seeds SSH keys and hosts, and watches the iPad screen so the user never has to read text off it.
---

# OPad setup (agent companion)

Works with any coding agent that can run shell commands (Claude Code, Codex, Gemini CLI, and others). Run everything from the repository root. Be terse with the user: do the work, then ask only for the physical steps listed under "Human steps".

## No Mac? Use SideStore or AltStore

Building OPad needs a Mac with Xcode. Without one, skip steps 2 and 3: download `OPad-v0.2.3.ipa` from [Releases](https://github.com/itskaitou/opad/releases) and have the user install it with SideStore or AltStore and a free Apple ID (human step). A free Apple ID's signature lasts 7 days, so SideStore or AltStore must refresh it.

For zero-form wireless pairing (no USB-C required after install), have the user open Terminal in OPad and press Enter on **SSH Host & Agent** in the Setup TUI, then run `scripts/pair.sh <ipad-ip>:<port> <code>` on their Mac or Linux machine (it fetches OPad's ephemeral Ed25519 key over `:8492`, appends it idempotently to `~/.ssh/authorized_keys`, and sends the host details so the user confirms with one Enter press on the iPad). USB-C seeding (`seed-ssh.sh` and `screen-ipad.sh`) also still works from Linux via pymobiledevice3.

## Rules

- Never print, commit or send private keys, passwords, team IDs or Wi-Fi secrets. `Local.xcconfig` and `local/` are gitignored; keep personal values there only.
- Ask the user for a value only when it cannot be detected (Apple team, the SSH host and user). Offer detected defaults first.
- After every step that changes what the iPad shows, capture the screen (step 5) and read it yourself.

## 0. Prepare the Mac, iPad and SSH host

Prepare signing and device pairing first. Test Local Network access after installing OPad and before starting Guided Access.

**Mac checks (agent runs and fixes):**
1. Xcode is installed and signed in (Xcode → Settings → Accounts). `xcodebuild -version` works; run `sudo xcodebuild -license accept` if a license prompt blocks it (human types the sudo password).
2. Apple Developer Program License Agreement is current. A build failing with a "must accept the latest agreement" style error means the account holder accepts it at developer.apple.com (human step), then retry.
3. Metal Toolchain: if the build reports a missing Metal toolchain, run `xcodebuild -downloadComponent MetalToolchain`.
4. `Local.xcconfig` exists (step 2).
5. SwiftPM build plugin trust: `setup-mac.sh` already passes `-skipPackagePluginValidation`. If you build from the Xcode GUI instead, the user must click **Trust & Enable** for the SwiftTerm build-info plugin once.

**Network and host (decide with the user, then verify now):**
6. Optional VPN or mesh network (a mesh VPN with stable hostnames): if the host is not on the iPad's Wi-Fi, install the VPN app on both the iPad and the host, sign in (human step), and use the host's stable VPN hostname instead of a raw IP address.
7. Confirm that the setup computer can reach the SSH host. Test the iPad connection in OPad after seeding (steps 4–6).

**iPad settings:**
8. Enable Developer Mode on the iPad and accept Trust This Computer if prompted.
9. Optional: map Caps Lock to Escape in Settings → General → Keyboard → Hardware Keyboard → Modifier Keys.
10. Optional (Magic Keyboard): turn off **Settings → General → Keyboard → Shortcuts** and **Predictive Text** (and **Settings → Accessibility → Hover Text → Hover Typing**, if enabled) to eliminate iPadOS's OS-level floating bar system-wide.

## 1. Detect the iPad

- macOS: `xcrun devicectl list devices`. Pick the connected iPad and note its identifier (`DEVICE_ID`).
- Linux: `pymobiledevice3 usbmux list`. Note the UDID (`DEVICE_UDID`).
- Nothing listed: ask the user to plug in with USB-C, unlock, and tap **Trust This Computer** (human step). On the iPad also check Settings → Privacy & Security → Developer Mode.

## 2. Configure signing (macOS)

1. If `Local.xcconfig` is missing, create it with:
   ```
   DEVELOPMENT_TEAM = <team id>
   PRODUCT_BUNDLE_IDENTIFIER = <reverse.dns.you.own>
   CODE_SIGN_STYLE = Automatic
   ```
   Use the team selected in Xcode’s Accounts settings. If several teams are available, ask which to use. A free Personal Team works. Choose a bundle identifier unlikely to collide.
2. If signing fails with rejected account details or no profile, the user must sign in again under Xcode → Settings → Accounts (human step), then retry.
3. Prerequisites: `brew install xcodegen`.

## 3. Build, sign and install

- macOS: `./scripts/setup-mac.sh --device "$DEVICE_ID"`
- Linux: build the signed IPA on a Mac first (`./scripts/setup-mac.sh --ipa-only`), copy it over, then `./scripts/setup-linux.sh --device "$DEVICE_UDID" --ipa ./OPad.ipa`. Install tools: `uv tool install 'pymobiledevice3==11.67.1'`.

**Release builds only on a physical iPad.** `setup-mac.sh` builds `-configuration Release`. If you run `xcodebuild` yourself for a device, use `-configuration Release` and pass `ENABLE_DEBUG_DYLIB=NO`. A Debug build splits the app into a stub plus a debug dylib meant for running under Xcode, which is the wrong thing to leave on an iPad that relaunches OPad on its own or sits in Guided Access.

Read any error in full. Fix what is fixable (missing XcodeGen, Developer Mode, expired profile) and retry. Stop and report if the cause is an Apple account problem.

## 4. Zero-touch SSH

Use the paired USB UDID as `DEVICE`. Set `HOST` and `SSH_USER` to an SSH destination the setup computer can reach with an existing login.

```sh
./scripts/seed-ssh.sh --device "$DEVICE" --host "$HOST" --user "$SSH_USER"
```

Use `--bundle ID` to select a particular OPad installation, `--port N` for another SSH port, `--name LABEL` for a display name, and `--attach COMMAND` to start a session such as tmux. If the iPad reaches the same server through a different network, use `--tailscale-host NAME` for the iPad-facing address.

The helper generates a dedicated Ed25519 key at `local/opad_ed25519` (once), authorizes it in the host's `~/.ssh/authorized_keys` via `ssh-copy-id`, verifies key login, writes `local/omarchy-pad.json`, copies `Documents/omarchy-pad.json` and `Documents/ssh-key.import` to the iPad over USB-C, and relaunches OPad. On launch OPad moves the key into the device-only Keychain and deletes the staging file. Never use the user's personal key.

## 4b. Optional: Linux GUI app streaming

After SSH seeding succeeds, ask the user whether they want to stream Linux GUI apps inside OPad tiles. If yes:

1. Detect installed streaming backends on the host (never install packages automatically without asking):
   ```sh
   ssh "${SSH_USER}@${HOST}" 'command -v xpra kasmvncserver selkies-gstreamer x11vnc'
   ```
   If none is installed, tell the user the package options (`xpra`, `kasmvncserver`, `selkies-gstreamer`, or `x11vnc` + `websockify` + `novnc` + `xorg-server-xvfb`) and wait for confirmation.
2. Offer to install the per-user helper (`scripts/host-gui-stream.sh`) to `~/.local/bin/opad-gui-stream` (mode `0755`, no root, no systemd):
   ```sh
   ssh "${SSH_USER}@${HOST}" 'mkdir -p "$HOME/.local/bin"'
   scp scripts/host-gui-stream.sh "${SSH_USER}@${HOST}:~/.local/bin/opad-gui-stream"
   ssh "${SSH_USER}@${HOST}" 'chmod 0755 "$HOME/.local/bin/opad-gui-stream"'
   ```
3. Run a loopback-only smoke test on the host and verify `ss -ltn` shows `127.0.0.1` only (never `0.0.0.0`, never change the host firewall, never expose ports):
   ```sh
   ssh "${SSH_USER}@${HOST}" '"$HOME/.local/bin/opad-gui-stream" start --name smoke -- xterm'
   ssh "${SSH_USER}@${HOST}" 'ss -ltn'
   ssh "${SSH_USER}@${HOST}" '"$HOME/.local/bin/opad-gui-stream" stop --name smoke'
   ```
4. Launch a GUI app tile in OPad (`Option+G`) and confirm the rendered tile with `./scripts/screen-ipad.sh --device "$DEVICE"`.

## 4c. Optional: check Sync, the Agents bar and Game Vibes

Do this only if the user runs Omarchy 4.6 on the host or asks for these features. Capture the screen after each check (step 5).

1. **Sync:** with the host connected, open Omarchy Menu (Option+Space) › Setup › Omarchy Sync › **Pull from Host**. A notification card lists what came in (theme, shell.json, web apps, notes, games). Push only after the user says yes, because it writes to the host.
2. **Agents bar:** `ssh "${SSH_USER}@${HOST}" 'ls ~/.local/state/omarchy/agents/usage/'`. If the files are there, the bar shows the Agents pill after connecting. If not, the pill stays hidden; that is expected, not an error.
3. **Game Vibes:** open AppGrid (Option+Shift+Space), pick a game, and confirm it draws in the current theme.

## 4d. Optional: dictation through the user's own speech server

Ask whether the user runs, or wants, a Whisper or Parakeet server. Without one, dictation uses Apple's on-device recognizer (see Human steps 2). With one:

1. Check that it answers from the setup computer:
   - whisper.cpp / Parakeet: `curl -s -F file=@clip.wav -F response_format=json -F language=en http://HOST:8178/inference`
   - OpenAI-compatible: `curl -s -F file=@clip.wav -F model=MODEL http://HOST:8000/v1/audio/transcriptions`
   Use any short 16 kHz WAV for `clip.wav`. A JSON reply with `text` means it works. Never start a server bound to a public interface without asking.
2. Add `"dictation": {"endpointURL": "http://HOST:8178", "language": "en"}` to `local/omarchy-pad.json`. Add `model` for the OpenAI path, and `fallbackEndpoints` for other servers. Re-run `seed-ssh.sh`, or have the user edit the file in Files and relaunch OPad. Plain `http://` works only for IP addresses, `.local` and bare hostnames and `*.ts.net`.
3. Have the user press Option–Shift–X in a terminal and say a sentence. Capture the screen and confirm the text appears. "Dictation server unreachable" means the URL or the network is wrong.

## 4c. Desktop notification mirror (optional, host → OPad)

If the user wants Linux desktop and browser Web Push notifications (Google Chrome, Chromium, Brave, Firefox, X, Discord, Slack) mirrored to OPad over LAN or Tailscale, install `tools/opad-notify-bridge` on their Omarchy host (`sudo pacman -S python-dbus python-gobject`, copy to `~/.local/bin/opad-notify-bridge`, generate the user service with `--host <ipad-ip> --print-service`, enable `control.enabled` + `allowMeshDrive` or `token` in `omarchy-pad.json`).

## 5. Look at the iPad screen

```sh
./scripts/screen-ipad.sh --device "$DEVICE"   # prints the PNG path under local/screens/
```

Install the capture tool on the setup computer with `uv tool install pymobiledevice3==11.67.1` if needed. Open the image and read it. Use it to confirm the splash and onboarding appear, to spot errors, and to catch iPadOS dialogs. The helper uses the rootless userspace tunnel in pymobiledevice3 11.67.1. With multiple iPads attached, pass the USB UDID. To choose an output path, supply it after the options. Take a fresh capture before telling the user a step is done.

## 6. Walk onboarding and prove the connection

Capture after each step. Connect to the host from a terminal tile and confirm a live shell in a screenshot; the Local Network dialog must already be answered. OPad skips satisfied keyboard and network steps and verifies usable seeded credentials automatically. What remains is physical.

## 6b. Trigger OPad's live Setup & Permissions TUI from SSH

If a user reports Face ID, Local Network, Photos, or Dictation permissions not working (or wants to toggle Backtick `->` Esc / Notes Autocorrect before Guided Access), open OPad's live Setup TUI right inside their connected SSH terminal without dropping the session:

```bash
printf '\033]777;opad;setup\007'
```

Or tell them to type `/setup` (or `/opad`) at the prompt, or open **Super + Space -> Setup -> Setup Checklist (TUI)**. Pressing `d` or `Esc` returns cleanly to the live shell.

## 7a. 30-second pre-flight (ask the user, before step 7)

Guided Access blocks iPadOS Settings, so confirm these first (details in the README's "30-Second Pre-Flight Checklist"):

1. **Wi-Fi:** the user's usual networks are joined, and iCloud Keychain plus Auto-Join Personal Hotspot are on.
2. **Bluetooth:** keyboard, mouse and headphones are paired under Settings → Bluetooth. Once paired, they reconnect inside Guided Access. Pairing a new one later means leaving Guided Access.
3. **Permissions:** Local Network, Microphone and Speech Recognition are allowed for OPad (Human steps 2).

## 7. Guided Access (strictly last)

Only after install, SSH seeding, the Allow dialog, a verified live shell and onboarding are done. Re-run `./scripts/screen-ipad.sh` to confirm no dialog is pending, then ask the user for the triple-click. Do not start it earlier: it blocks Settings, permission dialogs and fixes.

## Human steps (the only things to ask the user for)

Say exactly what to do, one at a time, and confirm with a fresh screenshot:

1. Tap **Trust This Computer** and enter the iPad passcode, if asked.
2. Tap **Allow** on the iPadOS **Local Network** dialog. If access is blocked, end Guided Access, enable OPad under **Settings → Privacy & Security → Local Network**, and retry the connection. Do this **before** Guided Access, because Guided Access blocks the dialog. If the screenshot shows the dialog, ask for the tap and re-capture.
   Do the same for voice dictation before Guided Access: press Option–Shift–X (or tap the mic in the bar) once, tap **Allow** on the Speech Recognition and Microphone dialogs, and confirm they are on under **Settings → Privacy & Security → Speech Recognition → OPad** and **Settings → Privacy & Security → Microphone → OPad**. Guided Access hides these dialogs and leaves Speech Recognition denied. Dictation also needs the on-device model: **Settings → General → Keyboard → Enable Dictation**.
3. Touch the screen with Apple Pencil when onboarding asks.
4. Press Option+Space on the Magic Keyboard when onboarding asks.
5. Triple-click the top (power) button to start Guided Access (step 7), last, once everything else works. OPad draws an arrow at the button. To leave, triple-click and enter the Guided Access passcode.

## Done when

A screenshot shows OPad on a single tile with a connected terminal on the host, no pending iPadOS dialogs. Report the outcome in two lines and list any step that still needs the user.
