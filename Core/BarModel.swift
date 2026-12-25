import Foundation

/// Upstream bar behaviour (omarchy quattro `plugins/bar`), as pure logic.
enum BarWorkspaces {
    /// The first five workspaces always, plus any higher one that holds windows (upstream `workspaceIds`).
    static func slots(occupied: Set<Int>, total: Int) -> [Int] {
        (0..<total).filter { $0 < 5 || occupied.contains($0) }
    }
    /// Slot 10 is labelled "0".
    static func label(_ index: Int) -> String { String((index + 1) % 10) }
    static func glyph(for mode: WorkspaceLayoutMode) -> String {
        switch mode {
        case .tiling: return BarGlyph.layoutTiling
        case .scrolling: return BarGlyph.layoutScrolling
        case .floating: return BarGlyph.layoutFloating
        }
    }
    /// Steps along the row and holds at either end (no wrap). `steps > 0` moves to the next entry.
    static func scrollTarget(slots: [Int], active: Int, steps: Int) -> Int? {
        guard let at = slots.firstIndex(of: active) else { return nil }
        let to = min(max(at + steps, 0), slots.count - 1)
        return to == at ? nil : slots[to]
    }
    /// The active workspace shows its layout glyph only where its place in the row already tells which one it is
    /// (every workspace before it is shown); past a gap (on 8 with 7 hidden) it shows its number instead.
    static func activeShowsNumber(slots: [Int], active: Int) -> Bool {
        guard let at = slots.firstIndex(of: active) else { return true }
        return at != active
    }
    /// Opacity of a label: occupied or active at full strength, empty dimmed.
    static func opacity(occupied: Bool, active: Bool) -> Double { occupied || active ? 1 : 0.5 }
    static let cell: Double = 20, spacing: Double = 1, trailingGap: Double = 1.5
}

/// Upstream workspace-layout notification text (`default/i18n/en/cli.json`).
enum LayoutNotice {
    static let replaceKey = "workspace-layout"
    static let glyph = "\u{F10AC}"
    static func text(for mode: WorkspaceLayoutMode) -> String { "Workspace layout set to \(mode.rawValue)" }
}

/// ⌥M outside a floating workspace (R22b w-NEW-3 / d-N10).
enum MinimizeNotice {
    static let replaceKey = "minimize-floating-only"
    static let floatingOnly = "Minimize works on floating workspaces · ⌥L to switch layout"
}

/// Adds up small trackpad deltas until they make a wheel notch (upstream `Util.wheelSteps`).
struct WheelAccumulator {
    var notch: Double = 40
    private(set) var remainder: Double = 0
    /// Returns whole steps (sign follows delta); the leftover carries to the next call.
    mutating func add(_ delta: Double) -> Int {
        let total = remainder + delta
        let steps = Int((total / notch).rounded(.towardZero))
        remainder = total - Double(steps) * notch
        return steps
    }
    mutating func reset() { remainder = 0 }
}

/// The transparent bar's mist: `theme.bg` fading from the top edge over 1.5 bar heights (upstream `Bar.qml` near/top stops).
enum BarMist {
    static let stops: [(location: Double, alpha: Double)] = [
        (0.00, 0.62), (0.14, 0.61), (0.28, 0.54), (0.42, 0.40), (0.58, 0.24), (0.72, 0.10), (0.86, 0.02), (1.00, 0.00)]
    static let heightFactor = 1.5
}

/// The clock's label formats (upstream `panels/clock/Model.js`), Qt syntax, cycled by secondary click.
enum ClockFormat {
    static let presets = [
        "dddd HH:mm", "dddd h:mm AP", "dddd HH:mm:ss", "dddd h:mm:ss AP", "HH:mm", "h:mm AP",
        "ddd d MMM HH:mm", "ddd d MMM h:mm AP", "d MMMM 'W'ww yyyy", "yyyy-MM-dd HH:mm"]
    static let standard = presets[0]

    static func next(after current: String) -> String {
        let at = presets.firstIndex(of: current) ?? -1
        return presets[(at + 1) % presets.count]
    }
    /// Quoted literals are skipped; an `s` outside them means seconds.
    static func needsSeconds(_ format: String) -> Bool {
        var inQuote = false
        for c in format {
            if c == "'" { inQuote.toggle() } else if !inQuote && c == "s" { return true }
        }
        return false
    }
    /// Translates a Qt format to a `DateFormatter` pattern; `ww` becomes the literal ISO week (Qt has no such specifier).
    static func dateFormat(qt: String, isoWeek: Int) -> String {
        var out = "", i = qt.startIndex
        while i < qt.endIndex {
            let c = qt[i]
            if c == "'" {
                var j = qt.index(after: i)
                while j < qt.endIndex && qt[j] != "'" { j = qt.index(after: j) }
                let end = j < qt.endIndex ? qt.index(after: j) : j
                out += qt[i..<end]; if j == qt.endIndex { out += "'" }
                i = end; continue
            }
            var j = i
            while j < qt.endIndex && qt[j] == c { j = qt.index(after: j) }
            let n = qt.distance(from: i, to: j)
            switch c {
            case "d" where n >= 4: out += "EEEE"
            case "d" where n == 3: out += "EEE"
            case "w": out += (isoWeek < 10 ? "0" : "") + "\(isoWeek)"   // digits are not pattern letters
            case "A" where qt[j...].hasPrefix("P"): out += "a"; j = qt.index(after: j)
            default: out += String(repeating: c, count: n)
            }
            i = j
        }
        return out
    }
    static func string(_ qt: String, from date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let cal = CalendarMonth.calendar(timeZone: timeZone)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone
        f.dateFormat = dateFormat(qt: qt, isoWeek: cal.component(.weekOfYear, from: date))
        return f.string(from: date)
    }
}

// MARK: - Bar dropdown panels (upstream `plugins/panels/{audio,network,power}`)

/// Top-bar dropdown panels. The raw value is the shell `panel` slot name.
enum BarPanelKind: String, CaseIterable {
    case audio = "Bar Audio", network = "Bar Network", power = "Bar Power", calendar = "Bar Calendar", agents = "Bar Agents", wing = "Bar Wing"
    var title: String { switch self { case .audio: "Audio"; case .network: "Network"; case .power: "Power"; case .calendar: "Calendar"; case .agents: "Agents"; case .wing: "Wing" } }
    /// Bar order, left to right: the centre clock's calendar, then upstream `config/omarchy/shell.json` bar.right (audio, network,
    /// power). Tab cycles in this order and wraps.
    static let trayOrder: [BarPanelKind] = [.calendar, .audio, .network, .power]
    /// Option+N ("Wi-Fi") opens the sharp network dropdown; the stock iOS Form panel is gone.
    static func panelName(for action: String) -> String { action == "Wi-Fi" ? BarPanelKind.network.rawValue : action }
    /// Tab / Shift-Tab inside a panel switch to the neighbouring tray panel, wrapping.
    func cycled(_ direction: Int, available: [BarPanelKind] = BarPanelKind.trayOrder) -> BarPanelKind {
        guard let index = available.firstIndex(of: self), !available.isEmpty else { return self }
        let count = available.count
        return available[((index + direction) % count + count) % count]
    }
}

enum BarPanelLayout {
    /// Upstream PopupCard width.
    static let width: CGFloat = 380
    /// The outside-click dismiss layer covers the stage below the bar only, so a tap on another bar icon reaches that
    /// icon and switches panels directly (upstream masks the bar out of the panel's input region).
    static func dismissRect(in size: CGSize, barVisible: Bool, barHeight: CGFloat = ShellGeometry.waybarHeight,
                            position: BarPosition = .top) -> CGRect {
        let bar = barVisible ? min(size.height, barHeight) : 0
        if position == .bottom { return CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height - bar)) }
        return CGRect(x: 0, y: bar, width: size.width, height: max(0, size.height - bar))
    }
    /// A bottom bar's panels open upward: the space kept under the panel so it ends 5 pt above the icon.
    static func bottomClearance(iconMinY: CGFloat, screenHeight: CGFloat) -> CGFloat {
        max(0, screenHeight - iconMinY + 5)
    }
    /// Panel x: centred under the icon, kept 5 pt inside the screen edges.
    static func originX(iconMidX: CGFloat, screenWidth: CGFloat, width: CGFloat = BarPanelLayout.width) -> CGFloat {
        max(5, min(iconMidX - width / 2, screenWidth - 5 - width))
    }
    /// Scale anchor for the open/close morph: the icon's x on the panel's top edge.
    static func scaleAnchorX(iconMidX: CGFloat, originX: CGFloat, width: CGFloat = BarPanelLayout.width) -> CGFloat {
        guard width > 0 else { return 0.5 }
        return max(0, min(1, (iconMidX - originX) / width))
    }
    /// Upstream morph: opacity + scale 0.97 -> 1, 180 ms in, 120 ms out, Style.easeOut (0.23, 1, 0.32, 1).
    static let morphScale: CGFloat = 0.97
    static let inMilliseconds: Double = 180
    static let outMilliseconds: Double = 120
}

/// Panel keyboard cursor (upstream PanelKeyCatcher): the first arrow only shows the cursor, later ones move it.
struct BarPanelCursor: Equatable {
    private(set) var index: Int?
    var active: Bool { index != nil }
    mutating func move(_ dy: Int, count: Int) {
        guard count > 0 else { index = nil; return }
        guard let current = index else { index = 0; return }
        index = max(0, min(count - 1, current + dy))
    }
    mutating func clamp(count: Int) { if let current = index { index = count > 0 ? min(current, count - 1) : nil } }
    mutating func reset() { index = nil }
}

/// What a hardware key does inside an open bar panel (routed by the shell key handler as `modal-*` actions).
enum BarPanelKeyAction: String, Equatable {
    case up = "modal-up", down = "modal-down", left = "modal-left", right = "modal-right", activate = "modal-return"
    case nextPanel = "modal-tab", previousPanel = "modal-shift-tab", mute = "modal-mute"
    /// Calendar only: `[ ] { }` step a month / a year, `t` returns to today, `w` flips the week start.
    case prevMonth = "modal-prev-month", nextMonth = "modal-next-month", prevYear = "modal-prev-year", nextYear = "modal-next-year"
    case today = "modal-today", weekStart = "modal-week-start"
}

/// Upstream `plugins/panels/audio`: level names (`Model.js` outputVolumeName) and the 0.05 slider step.
enum AudioPanelModel {
    static let step = 0.05
    static func levelName(volume: Double, muted: Bool) -> String {
        if muted { return "Muted" }
        let p = Int((volume * 100).rounded())
        if p == 0 { return "Silenced" }
        if p >= 100 { return "Concert hall" }
        if p >= 85 { return "Party mode" }
        if p >= 70 { return "Cranked up" }
        if p >= 50 { return "Steady groove" }
        if p >= 30 { return "Easy listening" }
        if p >= 15 { return "Murmur" }
        return "Whisper"
    }
    static func caption(volume: Double, muted: Bool) -> String { levelName(volume: volume, muted: muted).uppercased() }
    static func percent(_ volume: Double) -> String { "\(Int((max(0, min(1, volume)) * 100).rounded()))%" }
    /// Left/Right arrow: one 0.05 step, clamped, snapped to the step grid.
    static func stepped(_ volume: Double, by direction: Int) -> Double {
        let next = (volume / step).rounded() * step + Double(direction) * step
        return max(0, min(1, (next * 100).rounded() / 100))
    }
    /// Upstream `outputIcon`: headphones, or the Font Awesome speaker by level, crossed when muted or at 0.
    static func heroGlyph(volume: Double, muted: Bool, headphones: Bool) -> String {
        if headphones { return "\u{F02CB}" }
        if muted { return "\u{EEE8}" }
        if volume >= 0.67 { return "\u{F028}" }
        if volume >= 0.34 { return "\u{F027}" }
        if volume > 0 { return "\u{F026}" }
        return "\u{EEE8}"
    }
    /// Upstream `Model.js` sinkGlyph / sourceGlyph from the device name.
    static func outputGlyph(name: String, headphones: Bool) -> String {
        if headphones { return "\u{F02CB}" }
        let n = name.lowercased()
        if n.contains("bluetooth") || n.contains("airpods") { return "\u{F00AF}" }
        if n.contains("hdmi") || n.contains("display") || n.contains("airplay") { return "\u{F0379}" }
        return "\u{F04C3}"
    }
    static func inputGlyph(name: String) -> String {
        let n = name.lowercased()
        if n.contains("headset") { return "\u{F02CB}" }
        if n.contains("bluetooth") || n.contains("airpods") { return "\u{F00AF}" }
        if n.contains("webcam") || n.contains("camera") { return "\u{F0100}" }
        return "\u{F036C}"
    }
}

/// Upstream `plugins/panels/network` hero and InfoPair grid, with what iPadOS can supply.
enum NetworkPanelModel {
    /// `network.phrase1...7`, rotated every 2.8 s while connected.
    static let phrases = ["Wiring bits", "Handling packets", "Sorting frames", "Hauling bytes", "Routing crumbs", "Counting collisions", "Bending light"]
    static let phraseInterval: TimeInterval = 2.8
    static let unavailable = "—"
    static let qrGlyph = "\u{F0432}", speedGlyph = "\u{F04C5}"

    static func title(ssid: String?) -> String {
        guard let ssid, !ssid.trimmingCharacters(in: .whitespaces).isEmpty else { return "Wi-Fi" }
        return ssid
    }
    static func caption(connected: Bool, phraseIndex: Int) -> String {
        guard connected else { return "NOT CONNECTED" }
        return phrases[((phraseIndex % phrases.count) + phrases.count) % phrases.count].uppercased()
    }

    struct InfoPair: Equatable { var label: String; var value: String; var copyable: Bool }
    struct Sample: Equatable {
        var pingMs: Double?
        var probes = 0
        var failedProbes = 0
        var receivedPerSecond: Double?
        var sentPerSecond: Double?
        var receivedTotal: UInt64?
        var sentTotal: UInt64?
        var ip: String?
        var gateway: String?
    }

    /// Upstream order: Ping, Packet Loss / Receiving, Sending / Downloaded, Uploaded / IP Address, Gateway.
    static func grid(_ s: Sample) -> [InfoPair] {
        let loss: String = s.probes > 0 ? "\(Int((Double(s.failedProbes) / Double(s.probes) * 100).rounded()))%" : unavailable
        return [
            InfoPair(label: "Ping", value: s.pingMs.map(formatPing) ?? (s.probes > 0 ? "Timeout" : unavailable), copyable: false),
            InfoPair(label: "Packet Loss", value: loss, copyable: false),
            InfoPair(label: "Receiving", value: s.receivedPerSecond.map(formatRate) ?? unavailable, copyable: false),
            InfoPair(label: "Sending", value: s.sentPerSecond.map(formatRate) ?? unavailable, copyable: false),
            InfoPair(label: "Downloaded", value: s.receivedTotal.map { formatBytes(Double($0)) } ?? unavailable, copyable: false),
            InfoPair(label: "Uploaded", value: s.sentTotal.map { formatBytes(Double($0)) } ?? unavailable, copyable: false),
            InfoPair(label: "IP Address", value: s.ip ?? unavailable, copyable: s.ip != nil),
            InfoPair(label: "Gateway", value: s.gateway ?? unavailable, copyable: s.gateway != nil),
        ]
    }

    /// Upstream `Model.js` formatBytes / formatRate / formatPingLatency.
    static func formatBytes(_ bytes: Double) -> String {
        let n = bytes.isFinite && bytes > 0 ? bytes : 0
        if n < 1024 { return "\(Int(n.rounded())) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", n / 1024) }
        if n < 1024 * 1024 * 1024 { return String(format: "%.1f MB", n / (1024 * 1024)) }
        return String(format: "%.2f GB", n / (1024 * 1024 * 1024))
    }
    static func formatRate(_ bytesPerSecond: Double) -> String { formatBytes(bytesPerSecond) + "/s" }
    static func formatPing(_ ms: Double) -> String {
        guard ms.isFinite, ms >= 0 else { return "Timeout" }
        return ms > 0 && ms < 10 ? String(format: "%.1f ms", ms) : "\(Int(ms.rounded())) ms"
    }
    /// Byte counters wrap at 2^32 on Darwin's `if_data`; a wrap reads as the remainder, never negative.
    static func rate(previous: UInt64, current: UInt64, seconds: Double, wrap: UInt64 = 1 << 32) -> Double {
        guard seconds > 0 else { return 0 }
        let delta = current >= previous ? current - previous : (wrap - previous) + current
        return Double(delta) / seconds
    }
}

/// Upstream `plugins/panels/power` (Panel.qml + Model.js) with what iPadOS can supply: hero caption phrases, the 8 pt
/// battery bar, and an InfoPair grid of level, state, Low Power Mode and thermal state.
enum PowerPanelModel {
    /// UIDevice.BatteryState, kept Foundation-only.
    enum Battery: Equatable { case unknown, unplugged, charging, full }

    /// `power.chargingPhrase1...9` / `power.dischargingPhrase1...9`, rotated every 2.8 s while current flows.
    static let chargingPhrases = ["Pumping power", "Injecting electrons", "Pouring juice", "Amassing watts", "Hoarding joules",
                                  "Sucking volts", "Topping reserves", "Soaking amps", "Inhaling kilowatts"]
    static let dischargingPhrases = ["Slurping power", "Spending joules", "Draining watts", "Burning electrons", "Sipping juice",
                                     "Spending coulombs", "Bleeding amps", "Guzzling volts", "Munching reserves"]
    static let phraseInterval: TimeInterval = 2.8
    static let title = "Battery"
    static let unavailable = "—"

    /// Upstream bar: 8 pt tall, radius height / 2, track fg @ 0.12, FOREGROUND fill whose width animates over 320 ms.
    static let barHeight: Double = 8
    static let barRadius: Double = 4
    static let barSlot: Double = 12
    static let trackAlpha: Double = 0.12
    static let fillMilliseconds: Double = 320

    /// Hero caption (already uppercased like upstream `heroStatus`): a rotating phrase while charging or on battery.
    static func caption(_ battery: Battery, percent: Int?, phraseIndex: Int) -> String {
        guard percent != nil else { return "NO BATTERY" }
        let phrases: [String]
        switch battery {
        case .full: return "FULLY CHARGED"
        case .charging where (percent ?? 0) >= 100: return "FULLY CHARGED"
        case .charging: phrases = chargingPhrases
        case .unplugged: phrases = dischargingPhrases
        case .unknown: return stateLabel(battery, percent: percent).uppercased()
        }
        return phrases[((phraseIndex % phrases.count) + phrases.count) % phrases.count].uppercased()
    }
    /// The phrase only rotates while current is flowing (upstream `rotatingPhrases`).
    static func rotates(_ battery: Battery, percent: Int?) -> Bool {
        guard let percent else { return false }
        return battery == .unplugged || (battery == .charging && percent < 100)
    }

    /// Upstream `modeLabel`: On battery / Charging / Fully charged.
    static func stateLabel(_ battery: Battery, percent: Int?) -> String {
        guard percent != nil else { return unavailable }
        switch battery {
        case .unplugged: return "On battery"
        case .full: return "Fully charged"
        case .charging: return (percent ?? 0) >= 100 ? "Fully charged" : "Charging"
        case .unknown: return "Unknown"
        }
    }
    static func percentText(_ percent: Int?) -> String { percent.map { "\(max(0, min(100, $0)))%" } ?? unavailable }

    /// Upstream `batteryFraction`: 0...1, 0 without a battery.
    static func fraction(_ percent: Int?) -> Double { percent.map { max(0, min(1, Double($0) / 100)) } ?? 0 }
    /// Upstream `barFill.width`: `max(bar height, track * fraction)`; nothing at all without a battery.
    static func fillWidth(track: Double, percent: Int?) -> Double {
        guard percent != nil, track > 0 else { return 0 }
        return min(track, max(barHeight, track * fraction(percent)))
    }

    static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return unavailable
        }
    }

    /// The InfoPair grid, row-major in two columns: Level, State / Low-Power Mode, Thermal state.
    static func grid(percent: Int?, battery: Battery, lowPower: Bool, thermal: ProcessInfo.ThermalState) -> [NetworkPanelModel.InfoPair] {
        [
            .init(label: "Level", value: percentText(percent), copyable: false),
            .init(label: "State", value: stateLabel(battery, percent: percent), copyable: false),
            .init(label: "Low-Power Mode", value: lowPower ? "On" : "Off", copyable: false),
            .init(label: "Thermal state", value: thermalLabel(thermal), copyable: false),
        ]
    }

    /// Keyboard rows: the Stay-awake switch is the only control (upstream panels have no extra buttons).
    static let rowIDs = ["awake"]
}

/// The bar's trailing edge. While the microphone is live iPadOS draws its orange privacy dot in the screen's top-right
/// corner, over the battery; a top bar then keeps that corner clear. A bottom bar never meets the dot.
enum BarTrailingInset {
    static let standard: Double = 8
    static let micLive: Double = 24
    static func trailing(position: BarPosition, micLive live: Bool) -> Double {
        position == .top && live ? micLive : standard
    }
}

/// Bar power widget (upstream `Ui/BarIconButton.qml`): the optional percentage sits LEFT of the glyph, 6 pt apart, and the
/// slot widens by the label with no trailing pad.
enum BarBatteryLayout {
    static let spacing: Double = 6
    static let trailingPad: Double = 0
    enum Item: Hashable { case label(String), icon }
    static func items(percent: Int, showPercent: Bool) -> [Item] {
        showPercent ? [.label("\(max(0, min(100, percent)))%"), .icon] : [.icon]
    }
}

/// Bar audio widget (upstream `plugins/panels/audio/Panel.qml` BarIconButton): secondary click toggles mute, a wheel or
/// trackpad scroll steps the output ±5 % and shows the volume OSD. iPadOS cannot mute the system output, so mute parks
/// the volume at 0 and restores the previous level.
enum BarVolume {
    static let step = 0.05

    /// One scroll gesture of `steps` wheel notches (positive = louder). While muted it steps from the level mute will
    /// restore. Clamped to 0...1 and snapped to whole percent.
    static func scrolled(volume: Double, steps: Int, mute: MuteState = MuteState()) -> Double {
        let base = mute.muted ? mute.restore : volume
        let next = base + Double(steps) * step
        return max(0, min(1, (next * 100).rounded() / 100))
    }
    /// The OSD a scroll shows (`showVolumeOsd`): the new level, crossed out at 0.
    static func scrollOSD(volume: Double) -> OSDEvent {
        .volume(percent: Int((max(0, min(1, volume)) * 100).rounded()), muted: false)
    }

    struct MuteState: Equatable {
        var muted = false
        /// Level to restore on unmute.
        var restore = 0.5
        /// Toggle mute from the current output level; returns the level to apply to the system output.
        mutating func toggle(current: Double) -> Double {
            if muted {
                muted = false
                return restore
            }
            if current > 0 { restore = current }
            muted = true
            return 0
        }
    }
}

/// Hardware-keyboard screen brightness stepping (±5 %, snapped to 5 % grid) and OSD payload.
enum ScreenBrightness {
    static let step = 0.05

    static func stepped(_ brightness: Double, by direction: Int) -> Double {
        let clamped = max(0, min(1, brightness))
        let next = (clamped / step).rounded() * step + Double(direction) * step
        return max(0, min(1, (next * 100).rounded() / 100))
    }

    static func osd(brightness: Double) -> OSDEvent {
        .brightness(percent: Int((max(0, min(1, brightness)) * 100).rounded()))
    }
}

/// R22b p-N5: bar messages are transient. A status clears after a few seconds; an in-progress one ("Lock…") waits longer
/// for its result, which replaces it and restarts the clock.
enum BarNotice {
    static let status: Double = 6
    static let inProgress: Double = 30
    static func lifetime(for text: String) -> Double? {
        if text.isEmpty { return nil }
        return text.hasSuffix("…") ? inProgress : status
    }
}

/// R22b d-N6: QuickKeys at launch. GCKeyboard.coalesced is nil for the first frames even with a keyboard attached.
enum KeyboardPresenceLaunch {
    static let grace: Double = 1.5
    static func initial(coalesced: Bool, lastKnown: Bool) -> Bool { coalesced || lastKnown }
}
