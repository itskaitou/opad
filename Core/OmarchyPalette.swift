import Foundation

/// Omarchy's flat colors.toml, including numbered ANSI and named-color formats.
struct OmarchyPalette: Equatable {
    let values: [String: UInt32]
    /// Keys explicitly written in `colors.toml` (for exact `omarchy-theme-icon-palette` bare-palette parity).
    let rawKeys: Set<String>
    let ansi: [UInt32]
    let light: Bool
    /// Precomputed once at parse time so UI accesses never allocate dictionaries or run iterative WCAG loops.
    let legibleFgMutedRGB: Int
    let legibleAccentRGB: Int

    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    init(_ text: String) throws {
        guard text.utf8.count <= 256 * 1024 else { throw Invalid(message: "Theme exceeds 256 KiB.") }
        let ansiNames = ["background", "red", "green", "yellow", "blue", "magenta", "cyan", "foreground",
                         "muted", "bright_red", "bright_green", "bright_yellow", "bright_blue", "bright_magenta", "bright_cyan", "bright_foreground"]
        let extraKeys = [
            "accent", "cursor", "selection", "selection_background", "selection_foreground",
            "dark_background", "darker_background", "lighter_background",
            "dark_foreground", "light_foreground", "orange", "brown",
            "border", "background_alt",
            "icon_main", "icon_main_end", "icon_mark", "icon_paper", "icon_body",
            "icon_edge", "icon_ink", "icon_shadow", "icon_contrast", "icon_red", "icon_orange"
        ]
        let keys = Set(ansiNames + extraKeys + (0...15).map { "color\($0)" })
        var colors: [String: UInt32] = [:]
        var seen = Set<String>()
        var mode: String?
        var topLevel = true
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { topLevel = false; continue }
            guard topLevel, let equal = line.firstIndex(of: "=") else { continue }
            let key = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard keys.contains(key) || key == "mode" else { continue }
            let text = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            guard seen.insert(key).inserted, let quote = text.first, quote == "\"" || quote == "'",
                  let end = text.dropFirst().firstIndex(of: quote) else {
                throw Invalid(message: "Invalid or duplicate \(key) on line \(index + 1).")
            }
            let tail = text[text.index(after:end)...].trimmingCharacters(in: .whitespaces)
            guard tail.isEmpty || tail.hasPrefix("#") else { throw Invalid(message: "Unexpected text after \(key).") }
            let value = String(text[text.index(after:text.startIndex)..<end])
            if key == "mode" { mode = value; continue }
            guard value.utf8.count == 7, value.hasPrefix("#"),
                  value.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }), let rgb = UInt32(value.dropFirst(), radix: 16) else {
                throw Invalid(message: "\(key) must be a quoted #RRGGBB color.")
            }
            colors[key] = rgb
        }
        rawKeys = seen
        func required(_ key: String) throws -> UInt32 {
            guard let color = colors[key] else { throw Invalid(message: "Missing theme color: \(key).") }
            return color
        }
        let background = try required("background")
        _ = try required("foreground")
        _ = try required("accent")
        if colors.keys.contains(where: { $0.hasPrefix("color") }) {
            let numbered = try (0..<16).map { try required("color\($0)") }
            for (name, value) in zip(ansiNames, numbered) where colors[name] == nil { colors[name] = value }
            colors["dark_foreground"] = colors["dark_foreground"] ?? numbered[8]
            if colors["lighter_background"] == nil {
                let foreground = try required("foreground")
                var mix: UInt32 = 0
                for shift in [0, 8, 16] {
                    let a = Double((background >> shift) & 255)
                    let b = Double((foreground >> shift) & 255)
                    mix |= UInt32((a * 0.94 + b * 0.06).rounded()) << shift
                }
                colors["lighter_background"] = mix
            }
        }
        for field in ["lighter_background", "muted", "dark_foreground", "red", "green", "yellow", "blue", "magenta", "cyan"] {
            _ = try required(field)
        }
        for field in ["red", "green", "yellow", "blue", "magenta", "cyan", "foreground"] where colors["bright_" + field] == nil {
            colors["bright_" + field] = colors[field]
        }
        colors["selection"] = colors["selection"] ?? colors["selection_background"] ?? colors["muted"]
        colors["cursor"] = colors["cursor"] ?? colors["bright_foreground"]
        ansi = try ansiNames.map(required)
        values = colors
        let luminance = Double(background >> 16) * 0.2126 + Double(background >> 8 & 255) * 0.7152 + Double(background & 255) * 0.0722
        light = mode == "light" || (mode != "dark" && luminance >= 128)
        let bgRGB = Int(background)
        let fgRGB = Int(colors["foreground"]!)
        let surfaceRGB = Int(colors["lighter_background"]!)
        let darkFgRGB = Int(colors["dark_foreground"]!)
        let accentRGB = Int(colors["accent"]!)
        legibleFgMutedRGB = ThemeContrast.legible(darkFgRGB, anchor: fgRGB, on: [bgRGB, surfaceRGB], minimum: 4.5)
        legibleAccentRGB = ThemeContrast.legible(accentRGB, anchor: fgRGB, on: [bgRGB], minimum: 3)
    }
}
