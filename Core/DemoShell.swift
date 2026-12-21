import Foundation

/// The hostless local terminal: what ⌥↵ opens before any SSH host exists. It is a tiny line shell, not a fake
/// Linux, so every command it prints is real and every chord it lists is a live OPad binding.
enum DemoShell {
    /// Stock Omarchy prompt shape: a blue `~` and an accent chevron.
    static let prompt = "\u{1b}[34m~\u{1b}[0m \u{1b}[35m❯\u{1b}[0m "
    static let clear = "\u{1b}[2J\u{1b}[H"

    /// The hostless welcome: who Super is, the chords that matter, three numbered steps to a working setup, and the
    /// commands to try now. Standard 16 ANSI colours only, so every theme paints it. Every line fits 72 columns.
    static func banner(leader: String) -> String {
        let b = "\u{1b}[1m", dim = "\u{1b}[90m", blue = "\u{1b}[34m", accent = "\u{1b}[35m", green = "\u{1b}[32m", off = "\u{1b}[0m"
        let superLine = leader == "⌥" ? "⌥ Option is Super \(dim)(iPadOS keeps ⌘ Command)\(off)"
                                     : "\(leader) is Super \(dim)(iPadOS keeps ⌘ Command)\(off)"
        func chord(_ key: String, _ name: String) -> String { accent + leader + " " + key + off + " " + name }
        func cmd(_ name: String) -> String { green + name + off }
        func step(_ n: Int) -> String { " \(b)\(accent)\(n)\(off)  " }
        let dot = " \(dim)·\(off) "
        return [
            "\(b)\(blue)OPad\(off)\(b) · Omarchy for iPad\(off)",
            "  " + superLine,
            "  " + [chord("Space", "Menu"), chord("Return", "Terminal"), chord("1-9", "Workspaces"), chord("W", "Close")]
                .joined(separator: dot),
            "",
            "\(b)Get started in 3 steps\(off)",
            step(1) + "Connect your Mac or Linux machine: type \(cmd("connect")) (scans Wi-Fi",
            "    + SSH key) or \(cmd("ssh user@host")) directly (works over LAN or Tailscale).",
            step(2) + "Launch your AI agent over SSH: run \(cmd("claude")), \(cmd("codex")) or \(cmd("opencode")),",
            "    then press \(leader) Space → 'Send OPad Setup to Agent' to let it",
            "    customize themes, web apps and keybindings.",
            step(3) + "Lock out iPadOS gestures (recommended): triple-click power for",
            "    Guided Access so the bottom Dock sits flush.",
            "",
            "Try right now: \(cmd("theme")) \(dim)(roll dark theme)\(off)" + dot + "\(cmd("esc")) \(dim)(map ` → Esc)\(off)",
            "  \(cmd("tour")) \(dim)(what OPad can do)\(off)" + dot + "\(cmd("keys")) \(dim)(\(leader) K)\(off)" + dot + "\(cmd("help"))",
            "",
        ].joined(separator: "\r\n") + "\r\n" + prompt
    }

    /// `tour`: the signature tricks a new user would not find alone.
    static func tour(leader: String) -> [String] {
        let b = "\u{1b}[1m", dim = "\u{1b}[90m", off = "\u{1b}[0m"
        return ["\(b)What OPad can do\(off)",
                "  Layouts     \(leader) L cycles Tiling → Floating → Scrolling (or click",
                "              the active workspace glyph); \(leader) T floats one window",
                "  Themes      \(leader) ⌃ T previews all 24 stock themes live",
                "  Waybar      double-click empty bar: Clear → Liquid Glass → Opaque",
                "  Files       Folio Files, Camera Roll and the Web File Picker",
                "  Games       Game Vibes: offline games in \(leader) A (AppGrid)",
                "  Kiosk       Guided Access: no Home swipe, the Dock sits flush",
                "\(dim)type guided for Guided Access steps, keys for every binding.\(off)"]
    }

    private static func pad(_ text: String, _ width: Int = 18) -> String {
        text.padding(toLength: max(width, text.count + 2), withPad: " ", startingAt: 0)
    }

    static func help(leader: String) -> [String] {
        let chords: [(String, String)] = [
            ("↵", "new terminal"), ("Space", "Omarchy Menu"), ("A", "AppGrid"),
            (",", "Settings / Hosts"), ("⇧ B", "web tile"), ("⇧ W", "notes"), ("S", "scratchpad"),
            ("⌃ T", "themes"), ("L", "cycle layout"), ("T", "float window"),
            ("⌃ V", "clipboard history"), ("W", "close tile"), ("K", "all keybindings"),
        ]
        var lines = ["\u{1b}[1mCommands\u{1b}[0m",
                     "  /setup  connect  ssh user@host  agent  esc  theme  tour  guided  keys  welcome",
                     "  help  clear  pwd  date  whoami  echo <text>  stty size  palette",
                     "",
                     "\u{1b}[1mChords\u{1b}[0m"]
        for (key, name) in chords {
            let chord = leader + " " + key
            lines.append("  " + pad(chord, 12) + name)
        }
        lines += ["",
                  "\u{1b}[1mConnect an SSH host\u{1b}[0m",
                  "  \(leader) ,  Settings / Hosts → add user@host (SSH key or login)",
                  "  Omarchy Menu → Setup → Import ~/.ssh/config…",
                  "  Omarchy Menu → Setup → Run setup again (LAN scan + key install)"]
        return lines
    }

    /// `omarchy --palette` / `palette`: the 16 ANSI colours as the active theme paints them, plus what OPad is.
    static func palette(leader: String) -> [String] {
        func row(_ base: Int) -> String {
            (0..<8).map { i in "\u{1b}[\(base + i)m   \u{1b}[0m" }.joined(separator: " ")
        }
        return ["\u{1b}[1mOPad\u{1b}[0m  Omarchy-style tiling desktop for iPad",
                "",
                "  normal  " + row(40),
                "  bright  " + row(100),
                "",
                "  " + pad("Theme", 10) + "\(leader) ⌃ T to preview all 24 stock themes",
                "  " + pad("Menu", 10) + "\(leader) Space for the Omarchy Menu",
                "  " + pad("Keys", 10) + "\(leader) K for every binding"]
    }

    /// Output for one entered line, already terminated with a fresh prompt.
    /// `size` is the live grid (rows, cols) so `stty size` answers like a real tty, which the R24 audit used to measure tiles.
    static func run(_ raw: String, leader: String, now: Date = Date(), size: (rows: Int, cols: Int)? = nil) -> String {
        let line = raw.trimmingCharacters(in: .whitespaces)
        let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let body: [String]
        switch words.first ?? "" {
        case "": return "\r\n" + prompt
        case "clear": return clear + prompt
        case "help", "?": body = help(leader: leader)
        case "welcome": return clear + banner(leader: leader)
        case "guided": body = guided
        case "tour": body = tour(leader: leader)
        case "palette": body = palette(leader: leader)
        case "omarchy" where words.dropFirst().first == "--palette": body = palette(leader: leader)
        case "pwd": body = ["/home/guest"]
        case "whoami": body = ["guest"]
        case "date": body = [now.formatted(date: .abbreviated, time: .standard)]
        case "echo": body = [words.dropFirst().joined(separator: " ")]
        case "stty":
            if words.dropFirst().first == "size", let size { body = ["\(size.rows) \(size.cols)"] }
            else { body = ["usage: stty size"] }
        case "ssh":
            if let target = words.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                body = ["No SSH host saved for \(target) yet.",
                        "Press \(leader) , (Settings / Hosts) and add \(target), then open a terminal with \(leader) ↵."]
            } else { body = ["usage: ssh user@host"] }
        default: body = ["\(words[0]): not available until an SSH host is connected. Type help."]
        }
        return "\r\n" + body.joined(separator: "\r\n") + "\r\n" + prompt
    }

    // MARK: Onboarding commands

    /// A line the demo shell hands to OPad instead of answering itself.
    enum Command: Equatable {
        case setup, connect, agent, esc, theme, keys
        case ssh(SSHTarget)
    }

    /// `ssh [-p port] user@host[:port]`, parsed as far as the demo shell needs.
    struct SSHTarget: Equatable {
        var user: String
        var host: String
        var port: Int?
        var label: String { user + "@" + host + (port.map { ":\($0)" } ?? "") }
    }

    /// The OPad action an entered line asks for, else nil (the shell answers it with `run`).
    static func command(_ raw: String) -> Command? {
        let words = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
        switch words.first ?? "" {
        case "setup", "/setup", "/opad": return .setup
        case "connect": return .connect
        case "agent": return .agent
        case "esc": return .esc
        case "theme": return .theme
        case "keys": return .keys
        case "ssh": return sshTarget(Array(words.dropFirst())).map(Command.ssh)
        default: return nil
        }
    }

    static func sshTarget(_ args: [String]) -> SSHTarget? {
        var port: Int?
        var target: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "-p", i + 1 < args.count { port = Int(args[i + 1]); i += 2; continue }
            if a.hasPrefix("-p"), let p = Int(a.dropFirst(2)) { port = p; i += 1; continue }
            if !a.hasPrefix("-"), target == nil { target = a }
            i += 1
        }
        guard let target, let at = target.lastIndex(of: "@") else { return nil }
        let user = String(target[..<at])
        var host = String(target[target.index(after: at)...])
        if let colon = host.lastIndex(of: ":"), !host.contains("]"), host.filter({ $0 == ":" }).count == 1,
           let p = Int(host[host.index(after: colon)...]) {
            port = p
            host = String(host[..<colon])
        }
        guard !user.isEmpty, !host.isEmpty, user.allSatisfy({ !$0.isWhitespace }) else { return nil }
        if let p = port, !(1...65535).contains(p) { return nil }
        return SSHTarget(user: user, host: host, port: port == 22 ? nil : port)
    }

    /// Output lines plus a fresh prompt, as every command ends.
    static func reply(_ lines: [String]) -> String { "\r\n" + lines.joined(separator: "\r\n") + "\r\n" + prompt }

    static func connectOpened(leader: String) -> [String] {
        ["Opening Settings / Hosts: pick a nearby LAN host or type one in,",
         "then add a password or tap Generate key and copy its one-line install.",
         "\u{1b}[90mBack here any time with \(leader) ↵.\u{1b}[0m"]
    }

    static func escToggled(_ on: Bool) -> [String] {
        on ? ["\u{1b}[32m✓\u{1b}[0m ` is now Esc. ⇧ ` still types ~, ⌥ ` types a literal `.",
              "\u{1b}[90mType esc again to turn it off (also in Settings / Hosts → Keyboard).\u{1b}[0m"]
           : ["` types a backtick again.", "\u{1b}[90mType esc to map it to Esc.\u{1b}[0m"]
    }

    /// The new theme's name and its 16 colours.
    static func themeSwitched(_ name: String, leader: String) -> [String] {
        func row(_ base: Int) -> String { (0..<8).map { "\u{1b}[\(base + $0)m  \u{1b}[0m" }.joined() }
        return ["Theme: \u{1b}[1m\(name)\u{1b}[0m", "  " + row(40), "  " + row(100),
                "\u{1b}[90mtheme again for another, \(leader) ⌃ T to browse them all.\u{1b}[0m"]
    }

    static let guided = [
        "\u{1b}[1mKiosk mode\u{1b}[0m: iPad Settings → Accessibility → Guided Access → On.",
        "In OPad, triple-click the top (or Home) button and tap Start: no Home swipe, no app switcher,",
        "the Dock sits flush at the bottom. Triple-click again to leave.",
    ]

    static let keysOpened = ["Opening the keybindings sheet."]

    static func agentCopied(leader: String) -> [String] {
        ["\u{1b}[32m✓\u{1b}[0m Copied! Connect SSH first (Step 1), start claude/codex, and paste — or use \(leader) Space -> Send OPad Setup to Agent directly inside SSH."]
    }

    /// A ready-to-paste prompt for a coding agent on the user's own computer. Generic: no names, hosts or addresses.
    static let agentPrompt = """
    I'm setting up OPad, an Omarchy-style iPad shell that works over SSH \
    (https://github.com/itskaitou/opad). Please:
    1. Make sure an SSH server is running on this machine, and tell me its hostname, its LAN address \
    (and its Tailscale 100.x address if Tailscale is installed) and my username.
    2. If my iPad isn't connected yet, tell me how to add its SSH public key to ~/.ssh/authorized_keys \
    (OPad shows a one-line install command under Settings / Hosts → Generate key).
    3. If this is Linux with Omarchy, confirm ~/.config/omarchy and the theme folder exist so OPad can \
    sync my theme.
    4. Read AGENTS.md and docs/FAQ.md in the OPad repo, then help me customize my themes, web apps, \
    Waybar widgets and keybindings in omarchy-pad.json.
    Don't change firewall or SSH security settings without asking me first.
    """

    /// The prompt as one line, for typing straight into a live agent: a newline would submit it early.
    static var agentPromptLine: String {
        agentPrompt.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func sshPasswordPrompt(_ target: SSHTarget) -> String { "\r\n\(target.label)'s password: " }
    static func sshCancelled() -> String { "^C\r\n" + prompt }
}
