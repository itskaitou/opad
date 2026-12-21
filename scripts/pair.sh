#!/usr/bin/env bash
# Zero-Form Agent Pairing companion for OPad (macOS & Linux, plus Local Linux on iPad).
# Fetches the iPad's ephemeral Ed25519 public key, installs it idempotently into
# ~/.ssh/authorized_keys, auto-detects host/LAN/Tailscale (or localhost SLiRP) addresses,
# optionally installs/starts opad-clip for Universal Clipboard (--with-clipboard),
# and sends a single pairing request for 1-key Enter confirmation on the iPad.
#
# Usage:
#   bash scripts/pair.sh [--with-clipboard | --no-clipboard] <ipad-ip>:<port> <6-digit-code> [ssh-port]
#   bash scripts/pair.sh --local [ssh-port] <target>:<port> <6-digit-code>
#   bash scripts/pair.sh <target>:<port> <6-digit-code> --local [ssh-port]
set -euo pipefail

usage() {
  echo "usage: $0 [--with-clipboard|--no-clipboard] [--local [ssh-port]] <ipad-ip>:<port> <6-digit-code> [ssh-port]" >&2
  exit 2
}

LOCAL_MODE=0
WITH_CLIPBOARD=0
EXPLICIT_SSH_PORT=""
POSITIONAL=()

while [ $# -gt 0 ]; do
  case "$1" in
    --with-clipboard)
      WITH_CLIPBOARD=1
      shift
      ;;
    --no-clipboard)
      WITH_CLIPBOARD=0
      shift
      ;;
    --local)
      LOCAL_MODE=1
      shift
      if [ $# -gt 0 ] && echo "$1" | grep -Eq '^[0-9]{2,5}$' && [ "$1" -le 65535 ]; then
        # Only consume as ssh-port if it is not a 6-digit pairing code
        if [ "${#1}" -ne 6 ]; then
          EXPLICIT_SSH_PORT="$1"
          shift
        fi
      fi
      ;;
    -h|--help)
      usage
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

set -- "${POSITIONAL[@]}"
[ $# -ge 2 ] || usage
TARGET="$1"
CODE="$2"
if [ -n "$EXPLICIT_SSH_PORT" ]; then
  SSH_PORT="$EXPLICIT_SSH_PORT"
elif [ $# -ge 3 ]; then
  SSH_PORT="$3"
elif [ "$LOCAL_MODE" -eq 1 ]; then
  SSH_PORT="${OPAD_PAIR_SSH_PORT:-2222}"
else
  SSH_PORT="${OPAD_PAIR_SSH_PORT:-}"
fi

case "$CODE" in
  [0-9][0-9][0-9][0-9][0-9][0-9]) ;;
  *) echo "error: pairing code must be 6 digits" >&2; exit 2 ;;
esac

if ! command -v curl >/dev/null 2>&1; then
  echo "error: curl is required" >&2
  exit 1
fi

# Strip accidental scheme prefix if someone pasted http://...
TARGET="${TARGET#http://}"
TARGET="${TARGET#https://}"
TARGET="${TARGET%/}"
TARGET_HOST="${TARGET%%:*}"

# 1. Fetch OPad's ephemeral Ed25519 public key.
PUBKEY_RAW="$(curl -fsS --connect-timeout 5 --max-time 10 "http://${TARGET}/pubkey?code=${CODE}")" || {
  echo "error: failed to fetch OPad public key from http://${TARGET} (check IP, port, and 6-digit code)" >&2
  exit 1
}
PUBKEY="$(printf '%s' "$PUBKEY_RAW" | tr -d '\r' | head -n 1)"

case "$PUBKEY" in
  "ssh-ed25519 "*) ;;
  *) echo "error: unexpected public key response from OPad" >&2; exit 1 ;;
esac

if [ "$(printf '%s\n' "$PUBKEY_RAW" | grep -c .)" -ne 1 ]; then
  echo "error: public key response must be a single line" >&2
  exit 1
fi

# 2. Install key idempotently into ~/.ssh/authorized_keys with strict permissions.
SSH_DIR="${HOME}/.ssh"
AUTH_KEYS="${SSH_DIR}/authorized_keys"
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
touch "$AUTH_KEYS"
chmod 600 "$AUTH_KEYS"

if ! grep -Fqx -- "$PUBKEY" "$AUTH_KEYS" 2>/dev/null; then
  if [ -s "$AUTH_KEYS" ] && [ -n "$(tail -c 1 "$AUTH_KEYS" 2>/dev/null || true)" ]; then
    printf '\n' >> "$AUTH_KEYS"
  fi
  printf '%s\n' "$PUBKEY" >> "$AUTH_KEYS"
fi
chmod 600 "$AUTH_KEYS"

# 3. Auto-detect username, short hostname, LAN IPv4, and Tailscale IPv4.
USERNAME="${USER:-$(id -un)}"
SHORT_NAME="$(hostname -s 2>/dev/null || hostname)"
OS_NAME="$(uname -s 2>/dev/null || echo unknown)"

detect_lan_ip() {
  if [ "$OS_NAME" = "Darwin" ]; then
    for iface in en0 en1 en2 en3; do
      ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
      if [ -n "$ip" ]; then
        printf '%s' "$ip"
        return 0
      fi
    done
  else
    if command -v hostname >/dev/null 2>&1; then
      for ip in $(hostname -I 2>/dev/null || true); do
        case "$ip" in
          127.*|169.254.*|100.6[4-9].*|100.[7-9][0-9].*|100.1[0-1][0-9].*|100.12[0-7].*|*:*)
            continue
            ;;
          [0-9]*.[0-9]*.[0-9]*.[0-9]*)
            printf '%s' "$ip"
            return 0
            ;;
        esac
      done
    fi
    if command -v ip >/dev/null 2>&1; then
      ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
      if [ -n "$ip" ]; then
        printf '%s' "$ip"
        return 0
      fi
    fi
  fi
  return 0
}

LAN_IP="${OPAD_PAIR_LAN_IP:-$(detect_lan_ip)}"
TAILSCALE_IP="${OPAD_PAIR_TAILSCALE_IP:-}"
if [ -z "$TAILSCALE_IP" ] && command -v tailscale >/dev/null 2>&1; then
  TAILSCALE_IP="$(tailscale ip -4 2>/dev/null | head -n 1 | tr -d '\r\n' || true)"
fi

# Auto-detect Local Linux on iPad (SLiRP 10.0.2.2 target or 10.0.2.* guest NAT IP, or explicit --local)
if [ "$LOCAL_MODE" -eq 0 ]; then
  case "$TARGET_HOST" in
    10.0.2.2) LOCAL_MODE=1 ;;
  esac
  case "$LAN_IP" in
    10.0.2.*) LOCAL_MODE=1 ;;
  esac
fi

if [ -z "$SSH_PORT" ]; then
  if [ "$LOCAL_MODE" -eq 1 ]; then
    SSH_PORT=2222
  else
    SSH_PORT=22
  fi
fi

case "$SSH_PORT" in
  *[!0-9]*|"") echo "error: ssh port must be a number (1-65535)" >&2; exit 2 ;;
esac
if [ "$SSH_PORT" -lt 1 ] || [ "$SSH_PORT" -gt 65535 ]; then
  echo "error: ssh port must be between 1 and 65535" >&2
  exit 2
fi

if [ "$LOCAL_MODE" -eq 1 ]; then
  SHORT_NAME="Local Linux"
  HOST_FALLBACK="127.0.0.1"
  LAN_IP=""
  TAILSCALE_IP=""
  WITH_CLIPBOARD=0
elif [ -n "$LAN_IP" ]; then
  HOST_FALLBACK="$LAN_IP"
elif [ "$OS_NAME" = "Darwin" ]; then
  HOST_FALLBACK="${SHORT_NAME}.local"
else
  HOST_FALLBACK="$SHORT_NAME"
fi

# 4. Check whether SSH appears to be listening locally (never runs sudo!).
ssh_listening() {
  if command -v nc >/dev/null 2>&1; then
    nc -z -w 1 127.0.0.1 "$SSH_PORT" >/dev/null 2>&1 && return 0
  fi
  if (exec 3<>"/dev/tcp/127.0.0.1/${SSH_PORT}") >/dev/null 2>&1; then
    exec 3>&-
    return 0
  fi
  return 1
}

if ! ssh_listening; then
  if [ "$OS_NAME" = "Darwin" ]; then
    echo "Note: SSH (port ${SSH_PORT}) is not listening yet — enable System Settings -> General -> Sharing -> Remote Login."
  else
    echo "Note: SSH (port ${SSH_PORT}) is not listening yet — start sshd on port ${SSH_PORT}."
  fi
fi

# 5. Optional Universal Clipboard companion setup (--with-clipboard, user-space only, zero sudo).
CLIP_URL=""
CLIP_TOKEN=""
if [ "$WITH_CLIPBOARD" -eq 1 ]; then
  CLIP_PORT="${OPAD_PAIR_CLIP_PORT:-8480}"
  case "$CLIP_PORT" in
    *[!0-9]*|"") echo "error: clipboard port must be a number (1-65535)" >&2; exit 2 ;;
  esac
  if [ "$CLIP_PORT" -lt 1 ] || [ "$CLIP_PORT" -gt 65535 ]; then
    echo "error: clipboard port must be between 1 and 65535" >&2
    exit 2
  fi

  CLIP_CONFIG_DIR="${HOME}/.config/opad-clip"
  CLIP_TOKEN_FILE="${OPAD_PAIR_CLIP_TOKEN_FILE:-${CLIP_CONFIG_DIR}/token}"
  CLIP_BIN="${OPAD_PAIR_CLIP_BIN:-${HOME}/.local/bin/opad-clip}"
  CLIP_SCRIPT_URL="${OPAD_PAIR_CLIP_SCRIPT_URL:-https://raw.githubusercontent.com/itskaitou/opad/main/tools/opad-clip/opad-clip}"

  # Ensure opad-clip exists locally in user-space (~/.local/bin/opad-clip).
  if [ ! -x "$CLIP_BIN" ]; then
    mkdir -p "$(dirname "$CLIP_BIN")"
    LOCAL_CHECKOUT_CLIP=""
    if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
      SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
      if [ -f "${SCRIPT_DIR}/../tools/opad-clip/opad-clip" ]; then
        LOCAL_CHECKOUT_CLIP="${SCRIPT_DIR}/../tools/opad-clip/opad-clip"
      fi
    fi
    if [ -n "$LOCAL_CHECKOUT_CLIP" ]; then
      cp "$LOCAL_CHECKOUT_CLIP" "$CLIP_BIN"
      chmod 755 "$CLIP_BIN"
    else
      curl -fsSL --connect-timeout 5 --max-time 15 "$CLIP_SCRIPT_URL" -o "${CLIP_BIN}.tmp" && \
        chmod 755 "${CLIP_BIN}.tmp" && \
        mv "${CLIP_BIN}.tmp" "$CLIP_BIN" || {
          rm -f "${CLIP_BIN}.tmp"
          echo "Note: could not install opad-clip; continuing with SSH pairing only." >&2
          WITH_CLIPBOARD=0
        }
    fi
  fi

  if [ "$WITH_CLIPBOARD" -eq 1 ]; then
    # Ensure persistent 0600 bearer token exists (NEVER echo token to stdout or stderr!).
    mkdir -p "$(dirname "$CLIP_TOKEN_FILE")"
    chmod 700 "$(dirname "$CLIP_TOKEN_FILE")" 2>/dev/null || true
    if [ ! -s "$CLIP_TOKEN_FILE" ]; then
      (
        umask 077
        if command -v python3 >/dev/null 2>&1; then
          python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > "${CLIP_TOKEN_FILE}.tmp"
        elif command -v openssl >/dev/null 2>&1; then
          openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\r\n' > "${CLIP_TOKEN_FILE}.tmp"
          printf '\n' >> "${CLIP_TOKEN_FILE}.tmp"
        else
          od -An -N32 -tx1 /dev/urandom | tr -d ' \r\n' > "${CLIP_TOKEN_FILE}.tmp"
          printf '\n' >> "${CLIP_TOKEN_FILE}.tmp"
        fi
        chmod 600 "${CLIP_TOKEN_FILE}.tmp"
        mv "${CLIP_TOKEN_FILE}.tmp" "$CLIP_TOKEN_FILE"
      )
    fi
    chmod 600 "$CLIP_TOKEN_FILE" 2>/dev/null || true
    CLIP_TOKEN="$(tr -d '\r\n' < "$CLIP_TOKEN_FILE")"

    # Start opad-clip in user-space if not already responding on CLIP_PORT (and not suppressed for tests).
    if [ "${OPAD_PAIR_CLIP_NO_DAEMON:-0}" != "1" ]; then
      if ! curl -fsS --connect-timeout 1 --max-time 2 "http://127.0.0.1:${CLIP_PORT}/v1/health" >/dev/null 2>&1; then
        PYTHON_BIN="$(command -v python3 || true)"
        if [ -n "$PYTHON_BIN" ]; then
          STARTED_DAEMON=0
          if [ "$OS_NAME" = "Darwin" ] && command -v launchctl >/dev/null 2>&1; then
            PLIST_DIR="${HOME}/Library/LaunchAgents"
            PLIST_PATH="${PLIST_DIR}/org.omarchypad.opad-clip.plist"
            mkdir -p "$PLIST_DIR" "$CLIP_CONFIG_DIR"
            cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>org.omarchypad.opad-clip</string>
  <key>ProgramArguments</key>
  <array>
    <string>${PYTHON_BIN}</string>
    <string>${CLIP_BIN}</string>
    <string>--port</string><string>${CLIP_PORT}</string>
    <string>--token-file</string><string>${CLIP_TOKEN_FILE}</string>
    <string>--quiet</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>${CLIP_CONFIG_DIR}/opad-clip.log</string>
  <key>StandardErrorPath</key><string>${CLIP_CONFIG_DIR}/opad-clip.log</string>
</dict>
</plist>
PLIST
            if launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH" >/dev/null 2>&1 || \
               launchctl kickstart -k "gui/$(id -u)/org.omarchypad.opad-clip" >/dev/null 2>&1; then
              STARTED_DAEMON=1
            fi
          elif [ "$OS_NAME" = "Linux" ] && command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
            UNIT_DIR="${HOME}/.config/systemd/user"
            UNIT_PATH="${UNIT_DIR}/opad-clip.service"
            mkdir -p "$UNIT_DIR"
            cat > "$UNIT_PATH" <<UNIT
[Unit]
Description=OPad Universal Clipboard Companion
After=network-online.target

[Service]
ExecStart=${PYTHON_BIN} ${CLIP_BIN} --port ${CLIP_PORT} --token-file ${CLIP_TOKEN_FILE} --quiet
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
UNIT
            if systemctl --user daemon-reload >/dev/null 2>&1 && \
               systemctl --user enable --now opad-clip.service >/dev/null 2>&1; then
              STARTED_DAEMON=1
            fi
          fi

          if [ "$STARTED_DAEMON" -eq 0 ]; then
            mkdir -p "$CLIP_CONFIG_DIR"
            nohup "$PYTHON_BIN" "$CLIP_BIN" --port "$CLIP_PORT" --token-file "$CLIP_TOKEN_FILE" --quiet \
              >>"${CLIP_CONFIG_DIR}/opad-clip.log" 2>&1 </dev/null &
            echo "$!" > "${CLIP_CONFIG_DIR}/opad-clip.pid"
          fi
        fi
      fi
    fi

    # Pick advertised clipboard host matching the pairing route (Tailscale if target is 100.x, else LAN/TS/fallback).
    CLIP_HOST=""
    case "$TARGET_HOST" in
      100.6[4-9].*|100.[7-9][0-9].*|100.1[0-1][0-9].*|100.12[0-7].*)
        CLIP_HOST="${TAILSCALE_IP:-${LAN_IP:-$HOST_FALLBACK}}"
        ;;
      *)
        CLIP_HOST="${LAN_IP:-${TAILSCALE_IP:-$HOST_FALLBACK}}"
        ;;
    esac
    if [ -n "$CLIP_HOST" ]; then
      CLIP_URL="http://${CLIP_HOST}:${CLIP_PORT}"
    fi
  fi
fi

# 6. Build JSON payload safely (no external JSON tool required) and POST to /pair.
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\r\n'
}

ESC_CODE="$(json_escape "$CODE")"
ESC_NAME="$(json_escape "$SHORT_NAME")"
ESC_HOST="$(json_escape "$HOST_FALLBACK")"
ESC_USER="$(json_escape "$USERNAME")"

PAYLOAD="{\"code\":\"${ESC_CODE}\",\"name\":\"${ESC_NAME}\",\"hostname\":\"${ESC_HOST}\",\"username\":\"${ESC_USER}\",\"port\":${SSH_PORT}"
if [ -n "$LAN_IP" ]; then
  PAYLOAD="${PAYLOAD},\"lanIp\":\"$(json_escape "$LAN_IP")\""
fi
if [ -n "$TAILSCALE_IP" ]; then
  PAYLOAD="${PAYLOAD},\"tailscaleIp\":\"$(json_escape "$TAILSCALE_IP")\""
fi
if [ -n "$CLIP_URL" ]; then
  ESC_CLIP_URL="$(json_escape "$CLIP_URL")"
  if [ -n "$CLIP_TOKEN" ]; then
    ESC_CLIP_TOKEN="$(json_escape "$CLIP_TOKEN")"
    PAYLOAD="${PAYLOAD},\"clipboard\":{\"url\":\"${ESC_CLIP_URL}\",\"token\":\"${ESC_CLIP_TOKEN}\"}"
  else
    PAYLOAD="${PAYLOAD},\"clipboard\":{\"url\":\"${ESC_CLIP_URL}\"}"
  fi
fi
PAYLOAD="${PAYLOAD}}"

curl -fsS --connect-timeout 5 --max-time 10 \
  -X POST \
  -H "Content-Type: application/json" \
  --data "$PAYLOAD" \
  "http://${TARGET}/pair" >/dev/null || {
  echo "error: failed to send pairing request to http://${TARGET}/pair" >&2
  exit 1
}

if [ -n "$CLIP_URL" ]; then
  echo "✓ Sent pairing request (+ Universal Clipboard) to OPad — press Enter on your iPad to confirm!"
else
  echo "✓ Sent pairing request to OPad — press Enter on your iPad to confirm!"
fi
