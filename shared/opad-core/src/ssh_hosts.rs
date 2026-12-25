//! Shared cross-platform SSH host alias normalization, default host resolution,
//! managed `~/.ssh/config` generation, bare-word remote command routing, and
//! POSIX/bash `hosts` / `ssh-help` / `run-on` shell profile rendering.
//!
//! 100% open-source MIT, zero hardcoded private hostnames, IPs, or personal CLI names.

use std::collections::HashSet;

pub const SSH_CONFIG_BEGIN_MARKER: &str = "# BEGIN OPAD MANAGED HOSTS";
pub const SSH_CONFIG_END_MARKER: &str = "# END OPAD MANAGED HOSTS";

pub const EMPTY_HOSTS_GUIDANCE: &str =
    "No SSH hosts configured yet — add one in OPad Settings -> Hosts or Omarchy Menu -> Setup -> Import ~/.ssh/config.";

#[derive(uniffi::Error, thiserror::Error, Debug, Clone, PartialEq, Eq)]
pub enum SshHostError {
    #[error("Unsafe SSH field '{field}': {detail}")]
    UnsafeField { field: String, detail: String },
    #[error("Invalid remote command name '{command}': expected ^[A-Za-z0-9_.-]+$")]
    InvalidCommandName { command: String },
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct SshHostSpec {
    pub id: String,
    pub label: String,
    pub hostname: String,
    pub user: String,
    pub port: u16,
    pub explicit_alias: Option<String>,
    pub is_default: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct NormalizedSshHost {
    pub id: String,
    pub label: String,
    pub primary_alias: String,
    pub aliases: Vec<String>,
    pub hostname: String,
    pub user: String,
    pub port: u16,
    pub is_default: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct RemoteCommandResolution {
    pub ok: bool,
    pub target_alias: Option<String>,
    pub target_host: Option<NormalizedSshHost>,
    pub command: String,
    pub remote_args: Vec<String>,
    pub remote_exec: Option<String>,
    pub ssh_command_line: Option<String>,
    pub guidance: Option<String>,
}

fn contains_control_or_newline(s: &str) -> bool {
    s.chars()
        .any(|c| c == '\n' || c == '\r' || c == '\0' || c.is_control())
}

fn validate_ssh_token(field: &str, value: &str) -> Result<String, SshHostError> {
    if contains_control_or_newline(value) {
        return Err(SshHostError::UnsafeField {
            field: field.to_string(),
            detail: "newlines and control characters are forbidden".to_string(),
        });
    }
    let trimmed = value.trim();
    if trimmed.chars().any(char::is_whitespace) {
        return Err(SshHostError::UnsafeField {
            field: field.to_string(),
            detail: "whitespace is forbidden in SSH config tokens".to_string(),
        });
    }
    Ok(trimmed.to_string())
}

fn is_localhost_address(hostname: &str) -> bool {
    let lower = hostname.trim().to_ascii_lowercase();
    lower == "localhost"
        || lower == "127.0.0.1"
        || lower == "::1"
        || lower == "0.0.0.0"
        || lower.starts_with("127.")
}

/// Validates a bare-word command name against `^[A-Za-z0-9_.-]+$` (max 64 chars, no leading `-`).
#[uniffi::export]
pub fn is_valid_remote_command_name(command: String) -> bool {
    let trimmed = command.trim();
    if trimmed.is_empty() || trimmed.len() > 64 || trimmed.starts_with('-') {
        return false;
    }
    trimmed
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'.' || b == b'-')
}

/// POSIX single-quote escaping (`'` -> `'\''`).
#[uniffi::export]
pub fn posix_shell_quote(arg: String) -> String {
    let mut out = String::with_capacity(arg.len() + 2);
    out.push('\'');
    for ch in arg.chars() {
        if ch == '\'' {
            out.push_str("'\\''");
        } else {
            out.push(ch);
        }
    }
    out.push('\'');
    out
}

fn slug_compact(raw: &str) -> String {
    let out: String = raw
        .trim()
        .to_ascii_lowercase()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .take(48)
        .collect();
    out
}

fn slug_hyphen(raw: &str) -> String {
    let mut out = String::new();
    let mut prev_dash = false;
    for ch in raw.trim().to_ascii_lowercase().chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch);
            prev_dash = false;
        } else if !prev_dash && !out.is_empty() {
            out.push('-');
            prev_dash = true;
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    out.chars().take(48).collect()
}

fn sanitize_explicit_alias(raw: &str) -> String {
    let mut out = String::new();
    for ch in raw.trim().to_ascii_lowercase().chars() {
        if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_' || ch == '.' {
            out.push(ch);
        }
    }
    while out.starts_with('-') || out.starts_with('.') {
        out.remove(0);
    }
    while out.ends_with('-') {
        out.pop();
    }
    out.chars().take(48).collect()
}

fn allocate_unique_alias(base: &str, seen: &mut HashSet<String>) -> String {
    if seen.insert(base.to_string()) {
        return base.to_string();
    }
    let mut n: u32 = 2;
    loop {
        let candidate = format!("{base}-{n}");
        if seen.insert(candidate.clone()) {
            return candidate;
        }
        n += 1;
    }
}

/// Derives deterministic, collision-free short lowercase SSH aliases for every valid saved host.
///
/// Examples:
/// - `"Workstation"` -> primary `"workstation"`
/// - `"Dev Box"` -> primary `"devbox"`, secondary `"dev-box"`
/// - Duplicate `"Dev Box"` -> `"devbox-2"`, `"dev-box-2"`
#[uniffi::export]
pub fn normalize_host_aliases(hosts: Vec<SshHostSpec>) -> Vec<NormalizedSshHost> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut result: Vec<NormalizedSshHost> = Vec::new();

    for host in hosts {
        if contains_control_or_newline(&host.hostname) || contains_control_or_newline(&host.user) {
            continue;
        }
        let hostname = host.hostname.trim().to_string();
        if hostname.is_empty()
            || hostname.chars().any(char::is_whitespace)
            || is_localhost_address(&hostname)
        {
            continue;
        }
        let user = host.user.trim().to_string();
        if user.chars().any(char::is_whitespace) {
            continue;
        }
        let port = if host.port == 0 { 22 } else { host.port };
        let clean_label: String = host
            .label
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .collect();

        let explicit = host
            .explicit_alias
            .as_deref()
            .filter(|s| !contains_control_or_newline(s))
            .map(sanitize_explicit_alias)
            .filter(|s| !s.is_empty());

        let (primary_base, secondary_base) = if let Some(exp) = explicit {
            let hyph = slug_hyphen(&clean_label);
            let sec = if !hyph.is_empty() && hyph != exp {
                Some(hyph)
            } else {
                None
            };
            (exp, sec)
        } else {
            let compact = slug_compact(&clean_label);
            let hyph = slug_hyphen(&clean_label);
            if !compact.is_empty() {
                let sec = if !hyph.is_empty() && hyph != compact {
                    Some(hyph)
                } else {
                    None
                };
                (compact, sec)
            } else {
                let host_fallback = slug_hyphen(hostname.split('.').next().unwrap_or(&hostname));
                let base = if host_fallback.is_empty() {
                    "host".to_string()
                } else {
                    host_fallback
                };
                (base, None)
            }
        };

        let primary_alias = allocate_unique_alias(&primary_base, &mut seen);
        let mut aliases = vec![primary_alias.clone()];
        if let Some(sec_base) = secondary_base {
            let sec_alias = allocate_unique_alias(&sec_base, &mut seen);
            if sec_alias != primary_alias {
                aliases.push(sec_alias);
            }
        }

        result.push(NormalizedSshHost {
            id: host.id,
            label: if clean_label.is_empty() {
                primary_alias.clone()
            } else {
                clean_label
            },
            primary_alias,
            aliases,
            hostname,
            user,
            port,
            is_default: host.is_default,
        });
    }

    // Ensure at most one default flag is true (first marked default wins, else first host).
    if !result.is_empty() {
        let default_idx = result.iter().position(|h| h.is_default).unwrap_or(0);
        for (idx, h) in result.iter_mut().enumerate() {
            h.is_default = idx == default_idx;
        }
    }

    result
}

/// Returns the host explicitly marked `is_default == true`, else falls back to the first saved host.
#[uniffi::export]
pub fn resolve_default_host(hosts: Vec<SshHostSpec>) -> Option<NormalizedSshHost> {
    let normalized = normalize_host_aliases(hosts);
    normalized
        .iter()
        .find(|h| h.is_default)
        .or_else(|| normalized.first())
        .cloned()
}

/// Renders the non-secret managed `# BEGIN/END OPAD MANAGED HOSTS` block for `~/.ssh/config`.
/// Strictly rejects newlines or control characters in any host field to prevent SSH config injection.
#[uniffi::export]
pub fn render_managed_ssh_config(hosts: Vec<SshHostSpec>) -> Result<String, SshHostError> {
    for h in &hosts {
        let _ = validate_ssh_token("hostname", &h.hostname)?;
        if !h.user.trim().is_empty() {
            let _ = validate_ssh_token("user", &h.user)?;
        }
        if let Some(alias) = &h.explicit_alias {
            if !alias.trim().is_empty() {
                let _ = validate_ssh_token("explicit_alias", alias)?;
            }
        }
        if contains_control_or_newline(&h.label) {
            return Err(SshHostError::UnsafeField {
                field: "label".to_string(),
                detail: "newlines and control characters are forbidden".to_string(),
            });
        }
    }

    let normalized = normalize_host_aliases(hosts);
    let mut lines: Vec<String> = Vec::new();
    lines.push(SSH_CONFIG_BEGIN_MARKER.to_string());

    for h in normalized {
        lines.push(format!("Host {}", h.aliases.join(" ")));
        lines.push(format!("    HostName {}", h.hostname));
        if !h.user.is_empty() {
            lines.push(format!("    User {}", h.user));
        }
        lines.push(format!("    Port {}", h.port));
        lines.push("    ServerAliveInterval 30".to_string());
        lines.push("    ServerAliveCountMax 3".to_string());
        lines.push("    StrictHostKeyChecking accept-new".to_string());
    }

    lines.push(SSH_CONFIG_END_MARKER.to_string());
    Ok(lines.join("\n") + "\n")
}

/// Losslessly merges a `# BEGIN/END OPAD MANAGED HOSTS` block into an existing `~/.ssh/config`,
/// preserving all custom user stanzas outside the markers.
#[uniffi::export]
pub fn merge_managed_ssh_config(existing: String, managed: String) -> String {
    let block = managed.trim_matches('\n');
    if let Some(start) = existing.find(SSH_CONFIG_BEGIN_MARKER) {
        if let Some(end_rel) = existing[start..].find(SSH_CONFIG_END_MARKER) {
            let end = start + end_rel + SSH_CONFIG_END_MARKER.len();
            let before = &existing[..start];
            let after = &existing[end..];
            let mut merged = format!("{before}{block}{after}");
            if !merged.ends_with('\n') {
                merged.push('\n');
            }
            return merged;
        }
    }
    let trimmed = existing.trim();
    if trimmed.is_empty() {
        format!("{block}\n")
    } else {
        format!("{trimmed}\n\n{block}\n")
    }
}

/// Resolves a bare-word remote TUI command `<command> [alias] [args...]` to its target host
/// and POSIX-safe `ssh -t` invocation.
#[uniffi::export]
pub fn resolve_remote_command(
    command: String,
    args: Vec<String>,
    hosts: Vec<SshHostSpec>,
) -> Result<RemoteCommandResolution, SshHostError> {
    let cmd = command.trim().to_string();
    if !is_valid_remote_command_name(cmd.clone()) {
        return Err(SshHostError::InvalidCommandName { command });
    }

    let normalized = normalize_host_aliases(hosts);
    if normalized.is_empty() {
        return Ok(RemoteCommandResolution {
            ok: false,
            target_alias: None,
            target_host: None,
            command: cmd,
            remote_args: args,
            remote_exec: None,
            ssh_command_line: None,
            guidance: Some(EMPTY_HOSTS_GUIDANCE.to_string()),
        });
    }

    let (target, remote_args) = if let Some(first) = args.first() {
        let needle = first.trim().to_ascii_lowercase();
        if let Some(matched) = normalized
            .iter()
            .find(|h| h.aliases.iter().any(|a| a.eq_ignore_ascii_case(&needle)))
        {
            (matched.clone(), args[1..].to_vec())
        } else {
            let def = normalized
                .iter()
                .find(|h| h.is_default)
                .unwrap_or(&normalized[0])
                .clone();
            (def, args)
        }
    } else {
        let def = normalized
            .iter()
            .find(|h| h.is_default)
            .unwrap_or(&normalized[0])
            .clone();
        (def, Vec::new())
    };

    let mut exec_parts = vec![
        "export PATH=\"$HOME/.local/bin:$PATH\"; exec".to_string(),
        cmd.clone(),
    ];
    for a in &remote_args {
        exec_parts.push(posix_shell_quote(a.clone()));
    }
    let remote_exec = exec_parts.join(" ");
    let ssh_line = format!(
        "ssh -t {} {}",
        target.primary_alias,
        posix_shell_quote(remote_exec.clone())
    );

    Ok(RemoteCommandResolution {
        ok: true,
        target_alias: Some(target.primary_alias.clone()),
        target_host: Some(target),
        command: cmd,
        remote_args,
        remote_exec: Some(remote_exec),
        ssh_command_line: Some(ssh_line),
        guidance: None,
    })
}

fn clean_remote_command_list(remote_commands: &[String]) -> Vec<String> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for raw in remote_commands {
        let c = raw.trim();
        if is_valid_remote_command_name(c.to_string()) && seen.insert(c.to_string()) {
            out.push(c.to_string());
        }
    }
    out
}

/// Renders the POSIX/bash shell profile (`/etc/profile.d/opad-hosts.sh` on iPad TinyEMU,
/// `$HOME/.opad-hosts.sh` on Android proot) providing:
/// - `OPAD_DEFAULT_HOST`
/// - `hosts` (and `alias ssh-help=hosts`) with `--plain` tabular view & interactive TTY picker
/// - `run-on [alias] <cmd> [args...]`
/// - Dynamic bare-word shell functions for every configured remote command + `~/.config/opad/remote-commands`
#[uniffi::export]
pub fn render_hosts_shell_profile(
    hosts: Vec<SshHostSpec>,
    remote_commands: Vec<String>,
) -> String {
    let normalized = normalize_host_aliases(hosts);
    let default_alias = normalized
        .iter()
        .find(|h| h.is_default)
        .or_else(|| normalized.first())
        .map(|h| h.primary_alias.clone())
        .unwrap_or_default();
    let valid_cmds = clean_remote_command_list(&remote_commands);

    let mut host_rows = String::new();
    for h in &normalized {
        let def_flag = if h.is_default { "1" } else { "0" };
        let safe_label = h.label.replace('|', "/").replace('\n', " ");
        host_rows.push_str(&format!(
            "{}|{}|{}|{}|{}|{}|{}\n",
            h.primary_alias,
            h.aliases.join(","),
            h.user,
            h.hostname,
            h.port,
            def_flag,
            safe_label
        ));
    }

    let cmds_line = valid_cmds.join(" ");

    let mut script = String::new();
    script.push_str("# Managed by OPad (opad-core). Do not store secrets here.\n");
    script.push_str(&format!(
        "export OPAD_DEFAULT_HOST={}\n",
        posix_shell_quote(default_alias)
    ));
    script.push_str(&format!(
        "_OPAD_CONFIGURED_REMOTE_CMDS={}\n",
        posix_shell_quote(cmds_line)
    ));
    script.push_str("_OPAD_HOSTS_TABLE='");
    script.push_str(&host_rows.replace('\'', "'\\''"));
    script.push_str("'\n\n");

    script.push_str(
        r#"_opad_quote_arg() {
  local s="$1"
  local q="'\\''"
  printf "'"
  while :; do
    case "$s" in
      *"'"*)
        printf "%s%s" "${s%%\'*}" "$q"
        s="${s#*\'}"
        ;;
      *)
        printf "%s'" "$s"
        break
        ;;
    esac
  done
}

_opad_resolve_alias() {
  local needle
  needle="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  local primary aliases user host port is_def label
  while IFS='|' read -r primary aliases user host port is_def label; do
    [ -z "$primary" ] && continue
    local IFS_SAVE="$IFS"
    IFS=','
    for a in $aliases; do
      if [ "$a" = "$needle" ]; then
        IFS="$IFS_SAVE"
        printf '%s' "$primary"
        return 0
      fi
    done
    IFS="$IFS_SAVE"
  done <<EOF_OPAD_ALIAS
$_OPAD_HOSTS_TABLE
EOF_OPAD_ALIAS
  return 1
}

_opad_collect_remote_cmds() {
  local out=""
  local c
  for c in $_OPAD_CONFIGURED_REMOTE_CMDS; do
    if printf '%s' "$c" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
      case " $out " in *" $c "*) ;; *) out="$out $c" ;; esac
    fi
  done
  local f
  for f in "${HOME:-/root}/.config/opad/remote-commands" "/root/.config/opad/remote-commands" "/workspace/.config/opad/remote-commands"; do
    [ -f "$f" ] || continue
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%%#*}"
      line="$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
      [ -z "$line" ] && continue
      if printf '%s' "$line" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
        case " $out " in *" $line "*) ;; *) out="$out $line" ;; esac
      fi
    done < "$f"
  done
  printf '%s' "${out# }"
}

_opad_run_remote() {
  local cmd="$1"
  shift || true
  if [ -z "$OPAD_DEFAULT_HOST" ]; then
    printf '%s\n' 'No SSH hosts configured yet — add one in OPad Settings -> Hosts or Omarchy Menu -> Setup -> Import ~/.ssh/config.' >&2
    return 1
  fi
  local target="$OPAD_DEFAULT_HOST"
  if [ $# -ge 1 ]; then
    local matched
    if matched="$(_opad_resolve_alias "$1")"; then
      target="$matched"
      shift
    fi
  fi
  local remote_cmd='export PATH="$HOME/.local/bin:$PATH"; exec '"$cmd"
  local arg
  for arg in "$@"; do
    remote_cmd="$remote_cmd $(_opad_quote_arg "$arg")"
  done
  ssh -t "$target" "$remote_cmd"
}

run-on() {
  if [ $# -lt 1 ]; then
    printf 'Usage: run-on [alias] <cmd> [args...]\n' >&2
    return 2
  fi
  if [ -z "$OPAD_DEFAULT_HOST" ]; then
    printf '%s\n' 'No SSH hosts configured yet — add one in OPad Settings -> Hosts or Omarchy Menu -> Setup -> Import ~/.ssh/config.' >&2
    return 1
  fi
  local target="$OPAD_DEFAULT_HOST"
  local matched
  if [ $# -ge 2 ] && matched="$(_opad_resolve_alias "$1")"; then
    target="$matched"
    shift
  fi
  local cmd="$1"
  shift
  if ! printf '%s' "$cmd" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
    printf 'Invalid remote command: %s\n' "$cmd" >&2
    return 2
  fi
  local remote_cmd='export PATH="$HOME/.local/bin:$PATH"; exec '"$cmd"
  local arg
  for arg in "$@"; do
    remote_cmd="$remote_cmd $(_opad_quote_arg "$arg")"
  done
  ssh -t "$target" "$remote_cmd"
}

_opad_probe_hosts_table() {
  if [ "${OPAD_HOSTS_NO_PROBE:-0}" = "1" ]; then
    local primary aliases user host port is_def label
    while IFS='|' read -r primary aliases user host port is_def label; do
      [ -z "$primary" ] && continue
      printf '%s|-\n' "$primary"
    done <<EOF_NOPROBE
$_OPAD_HOSTS_TABLE
EOF_NOPROBE
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    _OPAD_HOSTS_TABLE="$_OPAD_HOSTS_TABLE" python3 - <<'PY_OPAD_PROBE'
import concurrent.futures, os, socket, time

rows = [ln.split("|") for ln in os.environ.get("_OPAD_HOSTS_TABLE", "").splitlines() if ln.strip()]
def probe(r):
    alias, host, port = r[0], r[3], int(r[4] or 22)
    t0 = time.monotonic()
    try:
        s = socket.create_connection((host, port), timeout=0.35)
        s.close()
        ms = (time.monotonic() - t0) * 1000.0
        return alias, f"up {ms:.1f}ms"
    except OSError:
        return alias, "down"

with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, min(8, len(rows)))) as ex:
    for alias, status in ex.map(probe, rows):
        print(f"{alias}|{status}")
PY_OPAD_PROBE
  else
    local primary aliases user host port is_def label
    while IFS='|' read -r primary aliases user host port is_def label; do
      [ -z "$primary" ] && continue
      if command -v nc >/dev/null 2>&1 && nc -z -w 1 "$host" "$port" >/dev/null 2>&1; then
        printf '%s|up\n' "$primary"
      else
        printf '%s|down\n' "$primary"
      fi
    done <<EOF_FALLBACK
$_OPAD_HOSTS_TABLE
EOF_FALLBACK
  fi
}

hosts() {
  local plain=0
  if [ "${1:-}" = "--plain" ] || [ ! -t 0 ] || [ ! -t 1 ]; then
    plain=1
  fi
  if [ -z "$_OPAD_HOSTS_TABLE" ]; then
    printf '%s\n' 'No SSH hosts configured yet — add one in OPad Settings -> Hosts or Omarchy Menu -> Setup -> Import ~/.ssh/config.'
    return 0
  fi

  local probe_out
  probe_out="$(_opad_probe_hosts_table 2>/dev/null || true)"
  local remote_cmds
  remote_cmds="$(_opad_collect_remote_cmds)"

  local aliases_arr=()
  local targets_arr=()
  local def_arr=()
  local status_arr=()
  local primary aliases user host port is_def label
  while IFS='|' read -r primary aliases user host port is_def label; do
    [ -z "$primary" ] && continue
    aliases_arr+=("$primary")
    local tgt="${user:+${user}@}${host}"
    [ "$port" != "22" ] && tgt="${tgt}:${port}"
    targets_arr+=("$tgt")
    def_arr+=("$is_def")
    local st
    st="$(printf '%s\n' "$probe_out" | awk -F'|' -v k="$primary" '$1==k {print $2; exit}')"
    status_arr+=("${st:--}")
  done <<EOF_OPAD_LIST
$_OPAD_HOSTS_TABLE
EOF_OPAD_LIST

  local count="${#aliases_arr[@]}"
  if [ "$count" -eq 0 ]; then
    printf '%s\n' 'No SSH hosts configured yet — add one in OPad Settings -> Hosts or Omarchy Menu -> Setup -> Import ~/.ssh/config.'
    return 0
  fi

  _opad_print_hosts() {
    local sel="${1:--1}"
    printf '%-2s %-16s %-30s %-12s %s\n' '#' 'ALIAS' 'TARGET' 'STATUS' 'COMMANDS'
    local i=0
    while [ "$i" -lt "$count" ]; do
      local num=$((i + 1))
      local a="${aliases_arr[$i]}"
      local t="${targets_arr[$i]}"
      local d="${def_arr[$i]}"
      local s="${status_arr[$i]}"
      local badge=" "
      [ "$d" = "1" ] && badge="★"
      local marker=" "
      [ "$i" -eq "$sel" ] && marker=">"
      local cmds="ssh $a"
      local rc
      for rc in $remote_cmds; do
        cmds="$cmds  |  $rc $a"
      done
      printf '%s%d %s %-14s %-30s %-12s %s\n' "$marker" "$num" "$badge" "$a" "$t" "$s" "$cmds"
      i=$((i + 1))
    done
  }

  if [ "$plain" -eq 1 ]; then
    _opad_print_hosts -1
    return 0
  fi

  local idx=0
  while true; do
    printf '\033[2J\033[H'
    printf 'OPad SSH Hosts (default: ★ %s)\n\n' "$OPAD_DEFAULT_HOST"
    _opad_print_hosts "$idx"
    printf '\n[1-%d / ↑↓ + Enter to connect, q to quit] ' "$count"
    local key=""
    IFS= read -rsn1 key || return 0
    if [ "$key" = "q" ] || [ "$key" = "Q" ]; then
      printf '\n'
      return 0
    elif [ "$key" = "" ]; then
      printf '\n'
      ssh "${aliases_arr[$idx]}"
      return $?
    elif [ "$key" = $'\x1b' ]; then
      local seq=""
      IFS= read -rsn2 -t 0.1 seq || true
      if [ "$seq" = "[A" ]; then
        idx=$(( (idx - 1 + count) % count ))
      elif [ "$seq" = "[B" ]; then
        idx=$(( (idx + 1) % count ))
      elif [ -z "$seq" ]; then
        printf '\n'
        return 0
      fi
    elif printf '%s' "$key" | grep -Eq '^[1-9]$'; then
      local pick=$((key - 1))
      if [ "$pick" -lt "$count" ]; then
        printf '\n'
        ssh "${aliases_arr[$pick]}"
        return $?
      fi
    fi
  done
}

alias ssh-help=hosts

_opad_register_remote_commands() {
  local rc
  for rc in $(_opad_collect_remote_cmds); do
    if printf '%s' "$rc" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
      eval "${rc}() { _opad_run_remote \"${rc}\" \"\$@\"; }"
    fi
  done
}
_opad_register_remote_commands
"#,
    );

    script
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_hosts() -> Vec<SshHostSpec> {
        vec![
            SshHostSpec {
                id: "dev@workstation.local:22".to_string(),
                label: "Workstation".to_string(),
                hostname: "workstation.local".to_string(),
                user: "dev".to_string(),
                port: 22,
                explicit_alias: None,
                is_default: false,
            },
            SshHostSpec {
                id: "alice@192.168.1.50:2222".to_string(),
                label: "Dev Box".to_string(),
                hostname: "192.168.1.50".to_string(),
                user: "alice".to_string(),
                port: 2222,
                explicit_alias: None,
                is_default: true,
            },
        ]
    }

    #[test]
    fn normalizes_aliases_deduplicates_collisions_and_skips_localhost() {
        let hosts = vec![
            SshHostSpec {
                id: "a".to_string(),
                label: "Dev Box".to_string(),
                hostname: "192.168.1.10".to_string(),
                user: "dev".to_string(),
                port: 22,
                explicit_alias: None,
                is_default: false,
            },
            SshHostSpec {
                id: "b".to_string(),
                label: "Dev Box!".to_string(),
                hostname: "192.168.1.11".to_string(),
                user: "dev".to_string(),
                port: 22,
                explicit_alias: None,
                is_default: false,
            },
            SshHostSpec {
                id: "local".to_string(),
                label: "Local".to_string(),
                hostname: "127.0.0.1".to_string(),
                user: "root".to_string(),
                port: 2222,
                explicit_alias: None,
                is_default: false,
            },
        ];

        let norm = normalize_host_aliases(hosts);
        assert_eq!(norm.len(), 2);
        assert_eq!(norm[0].primary_alias, "devbox");
        assert_eq!(norm[0].aliases, vec!["devbox", "dev-box"]);
        assert!(norm[0].is_default, "falls back to first host when none marked default");
        assert_eq!(norm[1].primary_alias, "devbox-2");
        assert_eq!(norm[1].aliases, vec!["devbox-2", "dev-box-2"]);
        assert!(!norm[1].is_default);
    }

    #[test]
    fn resolves_explicit_default_host_and_fallback() {
        let def = resolve_default_host(sample_hosts()).expect("default host");
        assert_eq!(def.primary_alias, "devbox");
        assert!(def.is_default);

        assert!(resolve_default_host(vec![]).is_none());
    }

    #[test]
    fn renders_and_merges_managed_ssh_config_rejecting_injection() {
        let bad = vec![SshHostSpec {
            id: "bad".to_string(),
            label: "Evil".to_string(),
            hostname: "192.168.1.9\nProxyCommand sh".to_string(),
            user: "dev".to_string(),
            port: 22,
            explicit_alias: None,
            is_default: false,
        }];
        assert!(matches!(
            render_managed_ssh_config(bad),
            Err(SshHostError::UnsafeField { .. })
        ));

        let managed = render_managed_ssh_config(sample_hosts()).unwrap();
        assert!(managed.contains(SSH_CONFIG_BEGIN_MARKER));
        assert!(managed.contains("Host workstation"));
        assert!(managed.contains("Host devbox dev-box"));
        assert!(managed.contains("Port 2222"));
        assert!(managed.contains("ServerAliveInterval 30"));
        assert!(managed.contains("ServerAliveCountMax 3"));
        assert!(!managed.contains("IdentityFile"));

        let existing = "Host custom-top\n    HostName top.example.net\n\n# BEGIN OPAD MANAGED HOSTS\nHost stale\n# END OPAD MANAGED HOSTS\n\nHost custom-bottom\n    HostName bot.example.net\n";
        let merged = merge_managed_ssh_config(existing.to_string(), managed);
        assert!(merged.contains("Host custom-top"));
        assert!(merged.contains("Host custom-bottom"));
        assert!(!merged.contains("Host stale"));
        assert!(merged.contains("Host devbox dev-box"));
    }

    #[test]
    fn resolves_bare_alias_and_flag_remote_commands_safely() {
        // 1. Empty hosts guidance
        let empty = resolve_remote_command("mycli".to_string(), vec![], vec![]).unwrap();
        assert!(!empty.ok);
        assert!(empty.guidance.unwrap().contains("No SSH hosts configured yet"));

        // 2. Bare invocation -> default host (devbox)
        let bare = resolve_remote_command("mycli".to_string(), vec![], sample_hosts()).unwrap();
        assert!(bare.ok);
        assert_eq!(bare.target_alias.as_deref(), Some("devbox"));
        assert_eq!(
            bare.ssh_command_line.as_deref(),
            Some("ssh -t devbox 'export PATH=\"$HOME/.local/bin:$PATH\"; exec mycli'")
        );

        // 3. Explicit host alias first arg -> routes to workstation with remaining args
        let targeted = resolve_remote_command(
            "mycli".to_string(),
            vec![
                "workstation".to_string(),
                "--tag".to_string(),
                "it's ok".to_string(),
            ],
            sample_hosts(),
        )
        .unwrap();
        assert_eq!(targeted.target_alias.as_deref(), Some("workstation"));
        assert_eq!(targeted.remote_args, vec!["--tag", "it's ok"]);
        assert!(targeted
            .remote_exec
            .as_deref()
            .unwrap()
            .contains("exec mycli '--tag' 'it'\\''s ok'"));

        // 4. Secondary hyphen alias matches cleanly
        let secondary = resolve_remote_command(
            "mux".to_string(),
            vec!["dev-box".to_string(), "attach".to_string()],
            sample_hosts(),
        )
        .unwrap();
        assert_eq!(secondary.target_alias.as_deref(), Some("devbox"));
        assert_eq!(secondary.remote_args, vec!["attach"]);

        // 5. Non-host flag arg -> routes to default host with all args preserved
        let flagged = resolve_remote_command(
            "mycli".to_string(),
            vec!["--status".to_string(), "all".to_string()],
            sample_hosts(),
        )
        .unwrap();
        assert_eq!(flagged.target_alias.as_deref(), Some("devbox"));
        assert_eq!(flagged.remote_args, vec!["--status", "all"]);

        // 6. Unsafe command name rejected
        assert!(matches!(
            resolve_remote_command("bad;rm -rf /".to_string(), vec![], sample_hosts()),
            Err(SshHostError::InvalidCommandName { .. })
        ));
    }

    #[test]
    fn renders_hosts_shell_profile_with_default_and_dynamic_remote_commands() {
        let script = render_hosts_shell_profile(
            sample_hosts(),
            vec!["mycli".to_string(), "bad;cmd".to_string(), "mux".to_string()],
        );
        assert!(script.contains("export OPAD_DEFAULT_HOST='devbox'"));
        assert!(script.contains("_OPAD_CONFIGURED_REMOTE_CMDS='mycli mux'"));
        assert!(!script.contains("bad;cmd"));
        assert!(script.contains("alias ssh-help=hosts"));
        assert!(script.contains("run-on()"));
        assert!(script.contains("remote-commands"));
    }
}
