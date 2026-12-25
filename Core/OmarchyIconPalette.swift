import Foundation

/// Omarchy 4.6 app icon set (`omarchy icons set <name>`).
/// Papercraft is Omarchy 4.6's default theme-colored vector set; Arcade is its theme-colored pixel set;
/// Original uses the classic full-color static PNGs.
enum OmarchyIconSet: String, CaseIterable, Equatable, Codable, Sendable {
    case papercraft
    case arcade
    case original

    var title: String {
        switch self {
        case .papercraft: return "Papercraft"
        case .arcade: return "Arcade"
        case .original: return "Original"
        }
    }

    var subtitle: String {
        switch self {
        case .papercraft: return "Omarchy 4.6 default theme-colored icons"
        case .arcade: return "Theme-colored pixel art icons"
        case .original: return "Full-color original app logos"
        }
    }

    /// Subfolder inside `Resources/Icons/` holding `.svg.tpl` templates (nil for `.original`).
    var bundleSubdir: String? {
        switch self {
        case .papercraft: return "Icons/papercraft"
        case .arcade: return "Icons/arcade"
        case .original: return nil
        }
    }
}

/// Exact 1:1 port of Omarchy 4.6's `/usr/bin/omarchy-theme-icon-palette`.
/// Derives the 11 semantic `icon_*` color roles from a resolved `OmarchyPalette` so every bundled
/// Papercraft / Arcade `.svg.tpl` icon recolors identically to Omarchy desktop on every theme switch.
struct OmarchyIconPalette: Equatable, Hashable, Sendable {
    let main: UInt32
    let mainEnd: UInt32
    let mark: UInt32
    let paper: UInt32
    let body: UInt32
    let edge: UInt32
    let ink: UInt32
    let shadow: UInt32
    let contrast: UInt32
    let red: UInt32
    let orange: UInt32

    var tokens: [String: String] {
        [
            "icon_main": Self.hex(main),
            "icon_main_end": Self.hex(mainEnd),
            "icon_mark": Self.hex(mark),
            "icon_paper": Self.hex(paper),
            "icon_body": Self.hex(body),
            "icon_edge": Self.hex(edge),
            "icon_ink": Self.hex(ink),
            "icon_shadow": Self.hex(shadow),
            "icon_contrast": Self.hex(contrast),
            "icon_red": Self.hex(red),
            "icon_orange": Self.hex(orange)
        ]
    }

    var cacheKey: String {
        String(
            format: "%06x-%06x-%06x-%06x-%06x-%06x-%06x-%06x-%06x-%06x-%06x",
            main, mainEnd, mark, paper, body, edge, ink, shadow, contrast, red, orange
        )
    }

    /// Substitute every `{{ icon_* }}` token in an Omarchy `.svg.tpl` template.
    func render(template: String) -> String {
        var out = template
        for (key, value) in tokens {
            out = out.replacingOccurrences(of: "{{ \(key) }}", with: value)
            out = out.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        return out
    }

    init(palette: OmarchyPalette) {
        let color = palette.values
        let rawKeys = palette.rawKeys
        let hasRaw = !rawKeys.isEmpty
        let bg = color["background"] ?? 0x1e1e2e
        let fg = color["foreground"] ?? 0xcdd6f4
        let accent = color["accent"] ?? 0x89b4fa

        // Derived neutrals matching omarchy-theme-icon-palette END block
        var paper: UInt32
        var body: UInt32
        var shadow: UInt32
        var contrast: UInt32

        if palette.light {
            paper = bg
            body = Self.distinct(color["lighter_background"], from: bg, apart: 0.02, fallback: Self.mix(bg, fg, 0.06))
            let darkBg = Self.distinct(color["dark_background"], from: bg, apart: 0.02, fallback: Self.mix(bg, fg, 0.1))
            shadow = Self.mix(darkBg, fg, 0.35)
            contrast = fg
        } else {
            paper = Self.distinct(color["bright_foreground"], from: bg, apart: 0.3, fallback: fg)
            body = bg
            if let darker = color["darker_background"], Self.light(darker) <= Self.light(bg) + 0.05 {
                shadow = darker
            } else {
                shadow = Self.mix(bg, 0x000000, 0.5)
            }
            contrast = shadow
        }

        if let v = color["icon_paper"] { paper = v }
        if let v = color["icon_body"] { body = v }
        if let v = color["icon_shadow"] { shadow = v }
        if !palette.light { contrast = shadow }

        var edge = color["muted"] ?? Self.mix(body, fg, 0.25)
        if Self.dist(edge, body) <= 0.08 || Self.dist(edge, paper) <= 0.15 || Self.dist(edge, fg) <= 0.05 {
            edge = Self.mix(body, fg, 0.25)
        }

        var ink = color["dark_foreground"] ?? Self.mix(paper, body, 0.55)
        if Self.dist(ink, paper) <= 0.15 {
            ink = Self.mix(paper, body, 0.55)
        }

        var main = accent
        if (Self.sat(main) < 0.2 || Self.dist(main, paper) <= 0.25), let blue = color["blue"] {
            main = blue
        }
        if let v = color["icon_main"] { main = v }

        let isBare: Bool = {
            let hueKeys = ["red", "orange", "yellow", "green", "cyan", "blue", "magenta",
                           "bright_red", "bright_yellow", "bright_green", "bright_cyan", "bright_blue", "bright_magenta"]
            if hasRaw {
                for k in hueKeys where rawKeys.contains(k) { return false }
                for i in 1...14 where i != 7 && i != 8 && rawKeys.contains("color\(i)") { return false }
                return true
            }
            if let r = color["red"], Self.dist(r, fg) > 0.05 { return false }
            for k in hueKeys {
                if let c = color[k], Self.sat(c) >= 0.2, Self.dist(c, accent) > 0.05 { return false }
            }
            return true
        }()

        func pick(_ keys: [String], _ lo: Double, _ hi: Double) -> UInt32? {
            for k in keys {
                guard let c = color[k] else { continue }
                if Self.sat(c) >= 0.12 && Self.hue(c) >= lo && Self.hue(c) <= hi && Self.gap(c, main) >= 25 {
                    return c
                }
            }
            return nil
        }

        func vivid() -> UInt32? {
            let list = ["red", "orange", "yellow", "green", "cyan", "blue", "magenta",
                        "bright_red", "bright_yellow", "bright_green", "bright_cyan", "bright_blue", "bright_magenta"]
            var best: UInt32?
            for k in list {
                guard let c = color[k] else { continue }
                let s = Self.sat(c), l = Self.light(c)
                if s >= 0.35 && Self.gap(c, main) >= 40 && l >= 0.3 && l <= 0.85 {
                    if best == nil || s > Self.sat(best!) { best = c }
                }
            }
            return best
        }

        func drawn(_ h: Double) -> UInt32 {
            var s = Self.sat(main); if s < 0.55 { s = 0.55 }
            var l = Self.light(main); if l < 0.5 { l = 0.5 }; if l > 0.65 { l = 0.65 }
            return Self.fromHLS(h, l, s)
        }

        var mark = pick(["bright_magenta", "magenta"], 245, 290)
            ?? pick(["yellow", "bright_yellow", "green", "orange"], 30, 55)
            ?? vivid()
        if mark == nil && isBare && Self.sat(main) >= 0.2 {
            mark = Self.fromHLS(Self.hue(main) + 40, Self.light(main), Self.sat(main))
        }
        var resolvedMark = mark ?? Self.mix(fg, edge, 0.5)
        if let v = color["icon_mark"] { resolvedMark = v }

        var red = color["red"] ?? drawn(355)
        if isBare && Self.sat(red) < 0.2 { red = drawn(355) }

        var orange: UInt32
        if let o = color["orange"], !(isBare && Self.sat(o) < 0.2) {
            orange = o
        } else {
            orange = drawn(25)
        }

        self.main = color["icon_main"] ?? main
        self.mainEnd = color["icon_main_end"] ?? Self.mix(main, paper, 0.3)
        self.mark = color["icon_mark"] ?? resolvedMark
        self.paper = color["icon_paper"] ?? paper
        self.body = color["icon_body"] ?? body
        self.edge = color["icon_edge"] ?? edge
        self.ink = color["icon_ink"] ?? ink
        self.shadow = color["icon_shadow"] ?? shadow
        self.contrast = color["icon_contrast"] ?? contrast
        self.red = color["icon_red"] ?? red
        self.orange = color["icon_orange"] ?? orange
    }

    // MARK: - Exact HLS & RGB math matching omarchy-theme-icon-palette awk script

    static func hex(_ rgb: UInt32) -> String {
        String(format: "#%06x", rgb & 0xFFFFFF)
    }

    private static func channels(_ rgb: UInt32) -> (Double, Double, Double) {
        (Double((rgb >> 16) & 255) / 255.0, Double((rgb >> 8) & 255) / 255.0, Double(rgb & 255) / 255.0)
    }

    private static func hls(_ rgb: UInt32) -> (h: Double, l: Double, s: Double) {
        let (r, g, b) = channels(rgb)
        let mx = max(r, max(g, b))
        let mn = min(r, min(g, b))
        let l = (mx + mn) / 2.0
        if mx == mn { return (0, l, 0) }
        let d = mx - mn
        let s = l <= 0.5 ? d / (mx + mn) : d / (2.0 - mx - mn)
        var h: Double
        if mx == r { h = (g - b) / d }
        else if mx == g { h = 2.0 + (b - r) / d }
        else { h = 4.0 + (r - g) / d }
        h = (h / 6.0) * 360.0
        if h < 0 { h += 360.0 }
        return (h, l, s)
    }

    private static func hue(_ rgb: UInt32) -> Double { hls(rgb).h }
    private static func light(_ rgb: UInt32) -> Double { hls(rgb).l }
    private static func sat(_ rgb: UInt32) -> Double { hls(rgb).s }

    private static func gap(_ a: UInt32, _ b: UInt32) -> Double {
        let d = abs(hue(a) - hue(b))
        return d > 180.0 ? 360.0 - d : d
    }

    private static func dist(_ a: UInt32, _ b: UInt32) -> Double {
        let ca = channels(a), cb = channels(b)
        let dr = ca.0 - cb.0, dg = ca.1 - cb.1, db = ca.2 - cb.2
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    private static func distinct(_ c: UInt32?, from: UInt32, apart: Double, fallback: UInt32) -> UInt32 {
        if let c, dist(c, from) > apart { return c }
        return fallback
    }

    private static func mix(_ a: UInt32, _ b: UInt32, _ p: Double) -> UInt32 {
        let ca = channels(a), cb = channels(b)
        let r = UInt32(max(0, min(255, Int((ca.0 * (1 - p) + cb.0 * p) * 255.0 + 0.5))))
        let g = UInt32(max(0, min(255, Int((ca.1 * (1 - p) + cb.1 * p) * 255.0 + 0.5))))
        let bl = UInt32(max(0, min(255, Int((ca.2 * (1 - p) + cb.2 * p) * 255.0 + 0.5))))
        return (r << 16) | (g << 8) | bl
    }

    private static func hueTo(_ p: Double, _ q: Double, _ tIn: Double) -> Double {
        var t = tIn
        if t < 0 { t += 1 }
        if t > 1 { t -= 1 }
        if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
        if t < 0.5 { return q }
        if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
        return p
    }

    private static func fromHLS(_ hIn: Double, _ l: Double, _ s: Double) -> UInt32 {
        var h = (hIn.truncatingRemainder(dividingBy: 360.0)) / 360.0
        if h < 0 { h += 1 }
        let r, g, b: Double
        if s == 0 {
            r = l; g = l; b = l
        } else {
            let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
            let p = 2.0 * l - q
            r = hueTo(p, q, h + 1.0 / 3.0)
            g = hueTo(p, q, h)
            b = hueTo(p, q, h - 1.0 / 3.0)
        }
        let ri = UInt32(max(0, min(255, Int(r * 255.0 + 0.5))))
        let gi = UInt32(max(0, min(255, Int(g * 255.0 + 0.5))))
        let bi = UInt32(max(0, min(255, Int(b * 255.0 + 0.5))))
        return (ri << 16) | (gi << 8) | bi
    }
}

/// Maps OPad app icons (`AppIcon`, bundled PNG names, stock app glyphs, and user app names) to their
/// verbatim Omarchy 4.6 `.svg.tpl` template names in `Resources/Icons/{papercraft,arcade}/`.
enum OmarchyIconCatalog {
    /// Bundled static PNG resource name (`appicon-*`) → Omarchy 4.6 `.svg.tpl` stem.
    static let imageTemplates: [String: String] = [
        "appicon-amap": "amap",
        "appicon-basecamp": "basecamp",
        "appicon-bilibili": "bilibili",
        "appicon-chatgpt": "chatgpt",
        "appicon-docker": "docker",
        "appicon-google-contacts": "google-contacts",
        "appicon-google-maps": "google-maps",
        "appicon-google-messages": "google-messages",
        "appicon-google-photos": "google-photos",
        "appicon-hey": "hey",
        "appicon-netflix": "netflix",
        "appicon-omarchy-agent-dsh": "omarchy-agent-dsh",
        "appicon-omarchy-agent-qwen": "omarchy-agent-qwen",
        "appicon-omarchy-browser": "omarchy-browser",
        "appicon-omarchy-discord": "omarchy-discord",
        "appicon-omarchy-spotify": "omarchy-spotify",
        "appicon-omarchy-terminal": "omarchy-terminal",
        "appicon-weibo": "weibo",
        "appicon-whatsapp": "whatsapp",
        "appicon-x": "x",
        "appicon-youtube": "youtube",
        "appicon-zoom": "zoom"
    ]

    /// Stock app Nerd Font glyph codepoint → Omarchy 4.6 `.svg.tpl` stem (used ONLY for app icons, never menu chrome).
    static let glyphTemplates: [UInt32: String] = [
        0xF04C5: "btop",                         // Activity Monitor
        0xF0430: "btop",                         // htop
        0xE6AE: "nvim",                          // Neovim
        0xF0256: "folio",                        // Files
        0xF06A9: "omarchy-agent-codex",          // Codex
        0xF00EC: "omacalc",                      // Calculator
        0xF082E: "omawrite",                     // New notes
        0xF0F49: "com.github.PintaProject.Pinta",// Sketch
        0xF02B4: "omarchy-game-vibes",           // Game Vibes
        0xF04D3: "steam",                        // Steam (120Hz)
        0xF04E5: "heroic",                       // Heroic (120Hz)
        0xF0379: "moonlight",                    // Remote Desktop (120Hz)
        0xF061A: "com.nvidia.geforcenow",        // GeForce NOW
        0xF05B9: "xbox-cloud-gaming",            // Xbox Cloud Gaming
        0xF05F9: "omarchy-browser",              // Private Browser
        0xF0EC0: "omarchy-terminal",             // Local Linux
        0xF31A: "omarchy"                        // Linux GUI app
    ]

    /// Additional well-known app names (custom web/GUI apps) → Omarchy 4.6 `.svg.tpl` stem.
    static let namedTemplates: [String: String] = [
        "1password": "1password",
        "alacritty": "Alacritty",
        "antigravity": "antigravity",
        "bitwarden": "bitwarden",
        "brave": "brave-desktop",
        "chrome": "google-chrome",
        "chromium": "chromium",
        "claude": "claude-desktop",
        "claude code": "omarchy-agent-claude",
        "cursor": "co.anysphere.cursor",
        "dropbox": "dropbox",
        "edge": "microsoft-edge",
        "emacs": "emacs",
        "firefox": "firefox",
        "foot": "foot",
        "ghostty": "com.mitchellh.ghostty",
        "grok": "grok-bot",
        "helix": "helix",
        "kitty": "kitty",
        "localsend": "localsend",
        "lutris": "net.lutris.Lutris",
        "minecraft": "minecraft-launcher",
        "moonlight": "moonlight",
        "mpv": "mpv",
        "notion": "com.notion.app.desktop.notion",
        "obs": "com.obsproject.Studio",
        "obs studio": "com.obsproject.Studio",
        "obsidian": "obsidian",
        "onedrive": "microsoft-onedrive",
        "opencode": "ai.opencode",
        "outlook": "microsoft-outlook",
        "perplexity": "perplexity",
        "pinta": "com.github.PintaProject.Pinta",
        "retroarch": "com.libretro.RetroArch",
        "signal": "signal-desktop",
        "slack": "slack",
        "sublime": "sublime-text",
        "sublime text": "sublime-text",
        "superwhisper": "superwhisper",
        "t3 code": "t3code",
        "tailscale": "tailscale",
        "teams": "microsoft-teams",
        "vs code": "vscode",
        "vscode": "vscode",
        "wechat": "wechat",
        "zed": "zed",
        "zen": "zen-browser",
        "zen browser": "zen-browser"
    ]

    /// Resolve the Omarchy 4.6 `.svg.tpl` stem for an `AppIcon` (and optional app name), or nil if none applies.
    static func templateName(for icon: AppIcon, appName: String? = nil, isAppIcon: Bool = true, set: OmarchyIconSet = .papercraft, in bundle: Bundle = .main) -> String? {
        guard isAppIcon, set != .original else { return nil }
        switch icon {
        case .file:
            // User's own custom PNG in Documents/icons/ always wins untouched.
            return nil
        case .image(let name):
            if let mapped = imageTemplates[name] { return mapped }
            let stripped = name.hasPrefix("appicon-") ? String(name.dropFirst("appicon-".count)) : name
            if templateURL(name: stripped, set: set, in: bundle) != nil { return stripped }
            return nil
        case .glyph(let glyph):
            if let scalar = glyph.unicodeScalars.first?.value, let mapped = glyphTemplates[scalar] {
                return mapped
            }
            if let appName, let mapped = templateForAppName(appName, set: set, in: bundle) {
                return mapped
            }
            return nil
        case .monogram:
            if let appName, let mapped = templateForAppName(appName, set: set, in: bundle) {
                return mapped
            }
            return nil
        }
    }

    static func templateForAppName(_ name: String, set: OmarchyIconSet = .papercraft, in bundle: Bundle = .main) -> String? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let mapped = namedTemplates[key] { return mapped }
        let slug = key.replacingOccurrences(of: " ", with: "-")
        if !slug.isEmpty, templateURL(name: slug, set: set, in: bundle) != nil { return slug }
        return nil
    }

    /// Bundle lookups by icon, misses included. Icon views ask on every redraw (each letter typed in the launcher, each
    /// dock pass) and a name with no template used to search the disk every time. The app bundle never changes while running.
    private nonisolated(unsafe) static let urlCache = NSCache<NSString, NSURL>()
    private static let missing = NSURL(string: "about:missing")!

    static func templateURL(name: String, set: OmarchyIconSet, in bundle: Bundle = .main) -> URL? {
        let key = "\(bundle.bundlePath)|\(set.rawValue)|\(name)" as NSString
        if let hit = urlCache.object(forKey: key) { return hit === missing ? nil : hit as URL }
        let found = findTemplateURL(name: name, set: set, in: bundle)
        urlCache.setObject(found.map { $0 as NSURL } ?? missing, forKey: key)
        return found
    }

    private static func findTemplateURL(name: String, set: OmarchyIconSet, in bundle: Bundle) -> URL? {
        guard let subdir = set.bundleSubdir else { return nil }
        if let direct = bundle.url(forResource: "\(name).svg", withExtension: "tpl", subdirectory: subdir) {
            return direct
        }
        return bundle.resourceURL?
            .appendingPathComponent(subdir, isDirectory: true)
            .appendingPathComponent("\(name).svg.tpl")
            .standardizedFileURL
            .takeIfExists()
    }
}

private extension URL {
    func takeIfExists() -> URL? {
        FileManager.default.fileExists(atPath: path) ? self : nil
    }
}
