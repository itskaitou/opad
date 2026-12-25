import Foundation

/// Pure models, validation, capabilities schema, and terminal key encoding for OPad Use (Control API v2).
/// Never reads or writes secrets (PINs, passwords, SSH private keys, cookies, or private-tab content).

// MARK: - Settings Schema & Patch

enum ControlSettingKey: String, CaseIterable, Sendable {
    // Idle & Power
    case screensaverIdleSeconds
    case stayAwake

    // Appearance & Bar
    case theme
    case wallpaperIndex
    case animations
    case showTileHeaders
    case hostStats
    case agentsPill
    case doNotDisturb
    case mogCapStyle
    case mogCapPalette
    case dockBottomClearance

    // Keyboard & Terminal
    case superKey
    case graveAsEscape
    case dictationHotkey
    case instantDictation
    case focusFollowsPointer
    case passOptionArrows
    case allowRemoteClipboardWrite
    case persistClipboard
    case gpuTerminal
    case predictiveEcho
    case bellNotifications
    case cleanupUploads
    case terminalFontSize

    // Browser
    case adBlock
    case popupAllowlist
    case searchEngine
    case webPointerLock

    // Lock (safe toggles only — never reads or writes secret hash/salt)
    case lockIdleSeconds
    case lockBiometric
    case lockOnScreensaverWake
    case lockOnReopen

    // GameStream (120Hz)
    case gameStreamBitrateMbps
    case gameStreamResolution
    case gamingQuietMode
    case cloudGamingVideoZoom

    // On-Device Linux (MIT TinyEMU riscv64)
    case onDeviceLinuxKeepAlive
    case onDeviceLinuxRamMB
    case defaultTerminalLocalLinux

    // Diagnostics
    case gestureLog

    var section: String {
        switch self {
        case .screensaverIdleSeconds, .stayAwake:
            return "idleAndPower"
        case .theme, .wallpaperIndex, .animations, .showTileHeaders, .hostStats, .agentsPill, .doNotDisturb, .mogCapStyle, .mogCapPalette, .dockBottomClearance:
            return "appearanceAndBar"
        case .superKey, .graveAsEscape, .dictationHotkey, .instantDictation, .focusFollowsPointer,
             .passOptionArrows, .allowRemoteClipboardWrite, .persistClipboard, .gpuTerminal,
             .predictiveEcho, .bellNotifications, .cleanupUploads, .terminalFontSize:
            return "keyboardAndTerminal"
        case .adBlock, .popupAllowlist, .searchEngine, .webPointerLock:
            return "browser"
        case .lockIdleSeconds, .lockBiometric, .lockOnScreensaverWake, .lockOnReopen:
            return "lock"
        case .gameStreamBitrateMbps, .gameStreamResolution, .gamingQuietMode, .cloudGamingVideoZoom:
            return "gameStream"
        case .onDeviceLinuxKeepAlive, .onDeviceLinuxRamMB, .defaultTerminalLocalLinux:
            return "onDeviceLinux"
        case .gestureLog:
            return "diagnostics"
        }
    }

    var valueType: String {
        switch self {
        case .screensaverIdleSeconds, .wallpaperIndex, .terminalFontSize, .lockIdleSeconds, .gameStreamBitrateMbps, .onDeviceLinuxRamMB:
            return "int"
        case .theme, .superKey, .dictationHotkey, .searchEngine, .gameStreamResolution, .cloudGamingVideoZoom, .mogCapStyle, .mogCapPalette, .lockOnReopen, .dockBottomClearance:
            return "string"
        case .popupAllowlist:
            return "string[]"
        default:
            return "bool"
        }
    }

    var schema: [String: Any] {
        var out: [String: Any] = ["type": valueType, "section": section]
        switch self {
        case .screensaverIdleSeconds, .wallpaperIndex, .lockIdleSeconds:
            out["min"] = 0
        case .terminalFontSize:
            out["min"] = TerminalZoom.minSize
            out["max"] = TerminalZoom.maxSize
            out["clamped"] = true
        case .superKey:
            out["allowed"] = WMLeader.allCases.map(\.rawValue)
        case .dictationHotkey:
            out["allowed"] = DictationHotkey.allCases.map(\.rawValue)
        case .popupAllowlist:
            out["defaults"] = BrowserShield.defaultAllowedPopupHosts
        case .searchEngine:
            out["allowed"] = URLInputParser.Engine.allCases.map(\.rawValue)
        case .gameStreamBitrateMbps:
            out["allowed"] = GameStreamBitrate.tiers
        case .gameStreamResolution:
            out["allowed"] = GameStreamResolution.allCases.map(\.rawValue)
        case .cloudGamingVideoZoom:
            out["allowed"] = ["fill", "fit", "1.00..1.35"]
        case .mogCapStyle:
            out["allowed"] = MogCapStyle.allCases.map(\.rawValue)
        case .mogCapPalette:
            out["allowed"] = MogCapMogNetPalette.allCases.map(\.rawValue)
        case .lockOnReopen:
            out["allowed"] = LockReopenPolicy.allCases.map(\.rawValue)
        case .dockBottomClearance:
            out["allowed"] = DockBottomClearance.allCases.map(\.rawValue)
        case .onDeviceLinuxRamMB:
            out["min"] = Int(OnDeviceLinux.minRAMMiB)
            out["max"] = Int(OnDeviceLinux.maxRAMMiB)
            out["clamped"] = true
        default:
            break
        }
        return out
    }
}

enum ControlSettingValue: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case string(String)
    case stringArray([String])

    var jsonValue: Any {
        switch self {
        case .bool(let v): return v
        case .int(let v): return v
        case .string(let v): return v
        case .stringArray(let v): return v
        }
    }
}

struct ControlSettingsPatch: Equatable, Sendable {
    var values: [ControlSettingKey: ControlSettingValue]

    var orderedKeys: [ControlSettingKey] {
        ControlSettingKey.allCases.filter { values[$0] != nil }
    }

    static func parse(_ object: [String: Any]) -> Result<ControlSettingsPatch, ControlAction.Bad> {
        var parsed: [ControlSettingKey: ControlSettingValue] = [:]
        for rawKey in object.keys.sorted() {
            guard let key = ControlSettingKey(rawValue: rawKey) else {
                return .failure(.init(message: "unknown setting: \(rawKey)"))
            }
            let raw = object[rawKey]!
            switch key {
            // Strict Bool settings
            case .stayAwake, .animations, .showTileHeaders, .hostStats, .agentsPill, .doNotDisturb,
                 .graveAsEscape, .instantDictation, .focusFollowsPointer, .passOptionArrows,
                 .allowRemoteClipboardWrite, .persistClipboard, .gpuTerminal, .predictiveEcho,
                 .bellNotifications, .cleanupUploads, .adBlock, .webPointerLock, .gamingQuietMode, .lockBiometric, .lockOnScreensaverWake, .onDeviceLinuxKeepAlive, .defaultTerminalLocalLinux, .gestureLog:
                guard let b = ControlJSONType.strictBool(raw) else {
                    return .failure(.init(message: "\(rawKey) must be a boolean"))
                }
                parsed[key] = .bool(b)

            // Non-negative Int settings
            case .screensaverIdleSeconds, .wallpaperIndex, .lockIdleSeconds:
                guard let n = ControlJSONType.strictInt(raw) else {
                    return .failure(.init(message: "\(rawKey) must be an integer"))
                }
                guard n >= 0 else {
                    return .failure(.init(message: "\(rawKey) must be >= 0"))
                }
                parsed[key] = .int(n)

            case .terminalFontSize:
                guard let n = ControlJSONType.strictInt(raw) else {
                    return .failure(.init(message: "\(rawKey) must be an integer"))
                }
                parsed[key] = .int(TerminalZoom.clamp(n))

            case .onDeviceLinuxRamMB:
                guard let n = ControlJSONType.strictInt(raw) else {
                    return .failure(.init(message: "\(rawKey) must be an integer"))
                }
                parsed[key] = .int(Int(OnDeviceLinux.clampRAMMiB(n)))

            case .gameStreamBitrateMbps:
                guard let n = ControlJSONType.strictInt(raw) else {
                    return .failure(.init(message: "\(rawKey) must be an integer"))
                }
                guard GameStreamBitrate.tiers.contains(n) else {
                    let allowed = GameStreamBitrate.tiers.map(String.init).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .int(n)

            // String settings
            case .theme:
                guard let s = ControlJSONType.nonEmptyString(raw) else {
                    return .failure(.init(message: "\(rawKey) must be a non-empty string"))
                }
                parsed[key] = .string(s)

            case .superKey:
                guard let s = ControlJSONType.nonEmptyString(raw), WMLeader(rawValue: s) != nil else {
                    let allowed = WMLeader.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(s)

            case .dictationHotkey:
                guard let s = ControlJSONType.nonEmptyString(raw), DictationHotkey(rawValue: s) != nil else {
                    let allowed = DictationHotkey.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(s)

            case .popupAllowlist:
                guard let items = raw as? [Any] else {
                    return .failure(.init(message: "\(rawKey) must be an array of domain strings"))
                }
                var hosts: [String] = []
                for item in items {
                    guard let s = item as? String, let host = ShieldsSettings.normalizeHost(s) else {
                        return .failure(.init(message: "\(rawKey) entries must be valid domain names"))
                    }
                    if !hosts.contains(host) { hosts.append(host) }
                }
                parsed[key] = .stringArray(hosts.sorted())

            case .searchEngine:
                guard let s = ControlJSONType.nonEmptyString(raw), URLInputParser.Engine(rawValue: s) != nil else {
                    let allowed = URLInputParser.Engine.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(s)

            case .gameStreamResolution:
                guard let s = ControlJSONType.nonEmptyString(raw), GameStreamResolution(rawValue: s) != nil else {
                    let allowed = GameStreamResolution.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(s)

            case .cloudGamingVideoZoom:
                guard let s = ControlJSONType.nonEmptyString(raw), let norm = CloudGamingVideoZoom.normalize(s) else {
                    return .failure(.init(message: "\(rawKey) must be 'fill', 'fit', or a scale from 1.00 to 1.35"))
                }
                parsed[key] = .string(norm)

            case .mogCapStyle:
                guard let s = ControlJSONType.nonEmptyString(raw), let style = MogCapStyle.parse(s) else {
                    let allowed = MogCapStyle.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(style.rawValue)

            case .mogCapPalette:
                guard let s = ControlJSONType.nonEmptyString(raw), let pal = MogCapMogNetPalette.parse(s) else {
                    let allowed = MogCapMogNetPalette.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(pal.rawValue)

            case .lockOnReopen:
                guard let s = ControlJSONType.nonEmptyString(raw), let policy = LockReopenPolicy(rawValue: s) else {
                    let allowed = LockReopenPolicy.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(policy.rawValue)

            case .dockBottomClearance:
                guard let s = ControlJSONType.nonEmptyString(raw), let clearance = DockBottomClearance(rawValue: s) else {
                    let allowed = DockBottomClearance.allCases.map(\.rawValue).joined(separator: ", ")
                    return .failure(.init(message: "\(rawKey) must be one of: \(allowed)"))
                }
                parsed[key] = .string(clearance.rawValue)
            }
        }
        return .success(ControlSettingsPatch(values: parsed))
    }
}

/// Strict JSON primitive extractors that never coerce `true` <-> `1` or `1.5` -> `1`.
enum ControlJSONType {
    static func strictBool(_ raw: Any) -> Bool? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    static func strictInt(_ raw: Any) -> Int? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        guard d.isFinite, d.rounded() == d, d >= Double(Int.min), d <= Double(Int.max) else { return nil }
        return num.intValue
    }

    static func strictDouble(_ raw: Any) -> Double? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }

    static func nonEmptyString(_ raw: Any) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Allowlisted Shell Actions (`POST /v1/action`)

enum ControlShellAction: String, CaseIterable, Sendable {
    // WM / Focus / Layout
    case fullscreen = "fullscreen"
    case float = "float"
    case toggleSplit = "toggle-split"
    case swapNext = "swap-next"
    case swapPrev = "swap-prev"
    case focusLeft = "focus-left"
    case focusRight = "focus-right"
    case focusUp = "focus-up"
    case focusDown = "focus-down"
    case scratchpad = "scratchpad"
    case popoutToggle = "popout-toggle"
    case popoutPin = "popout-pin"
    case dismiss = "dismiss"
    case wake = "wake"
    case lock = "lock"
    case setupLock = "setup-lock"
    case startScreensaver = "start-screensaver"
    case cycleWallpaper = "cycle-wallpaper"
    case captureRecord = "capture-record"
    case pointerUnlock = "pointer-unlock"
    case captureWindow = "capture-window"
    case captureWorkspace = "capture-workspace"
    case captureRegion = "capture-region"
    case captureLong = "capture-long"
    case captureReview = "capture-review"
    case captureQuick = "capture-quick"
    case captureHotkey = "capture-hotkey"
    case mogCapStyleOmarchy = "mogcap-style-omarchy"
    case mogCapStyleMogNet = "mogcap-style-mognet"
    case mogCapStyleToggle = "mogcap-style-toggle"
    case toggleDND = "toggle-dnd"
    case mediaPlayPause = "media-play-pause"
    case toggleStayAwake = "toggle-stay-awake"
    case terminalZoomIn = "terminal-zoom-in"
    case terminalZoomOut = "terminal-zoom-out"
    case terminalZoomReset = "terminal-zoom-reset"
    case volumeUp = "volume-up"
    case volumeDown = "volume-down"
    case volumeMute = "volume-mute"
    case brightnessUp = "brightness-up"
    case brightnessDown = "brightness-down"

    // Panels
    case panelThemes = "panel:Themes"
    case panelBackgrounds = "panel:Backgrounds"
    case panelSettings = "panel:Settings"
    case panelOmarchyMenu = "panel:Omarchy Menu"
    case panelAppGrid = "panel:AppGrid"
    case panelPluginStore = "panel:Plugin Store"
    case panelLocalLinux = "panel:Local Linux"
    case panelSetup = "panel:Setup"
    case panelLockSetup = "panel:Lock Setup"
    case panelNone = "panel:none"

    // Sync
    case syncPull = "sync-pull"
    case syncPush = "sync-push"
    case wingFocusToggle = "wing-focus-toggle"

    var countsAsActivity: Bool {
        self != .startScreensaver && self != .lock
    }
}

// MARK: - Terminal Input (`POST /v1/terminal/input`)

enum ControlTerminalKey: String, CaseIterable, Sendable {
    case enter = "enter"
    case esc = "esc"
    case tab = "tab"
    case backspace = "backspace"
    case space = "space"
    case up = "up"
    case down = "down"
    case left = "left"
    case right = "right"
    case ctrlC = "ctrl-c"
    case ctrlD = "ctrl-d"
    case ctrlL = "ctrl-l"
    case ctrlZ = "ctrl-z"
    case ctrlA = "ctrl-a"
    case ctrlE = "ctrl-e"
    case ctrlU = "ctrl-u"
    case ctrlW = "ctrl-w"

    var bytes: Data {
        switch self {
        case .enter: return Data([0x0d])
        case .esc: return Data([0x1b])
        case .tab: return Data([0x09])
        case .backspace: return Data([0x7f])
        case .space: return Data([0x20])
        case .up: return Data([0x1b, 0x5b, 0x41])
        case .down: return Data([0x1b, 0x5b, 0x42])
        case .right: return Data([0x1b, 0x5b, 0x43])
        case .left: return Data([0x1b, 0x5b, 0x44])
        case .ctrlC: return Data([0x03])
        case .ctrlD: return Data([0x04])
        case .ctrlL: return Data([0x0c])
        case .ctrlZ: return Data([0x1a])
        case .ctrlA: return Data([0x01])
        case .ctrlE: return Data([0x05])
        case .ctrlU: return Data([0x15])
        case .ctrlW: return Data([0x17])
        }
    }
}

struct ControlTerminalInput: Equatable, Sendable {
    static let minWaitIdleMs = 50
    static let maxWaitIdleMs = 3_000
    static let defaultTimeoutMs = 3_000
    static let minTimeoutMs = 100
    static let maxTimeoutMs = 10_000

    var id: String?
    var text: String?
    var key: ControlTerminalKey?
    var newline: Bool
    var reconnect: Bool
    var waitIdleMs: Int? = nil
    var timeoutMs: Int = defaultTimeoutMs

    var payloadBytes: Data {
        var data = Data()
        if let text, !text.isEmpty {
            data.append(Data(text.utf8))
            if newline { data.append(0x0d) }
        } else if newline && key == nil {
            data.append(0x0d)
        }
        if let key {
            data.append(key.bytes)
        }
        return data
    }

    static func parse(_ object: [String: Any]) -> Result<ControlTerminalInput, ControlAction.Bad> {
        let id = ControlJSONType.nonEmptyString(object["id"] as Any)
        if object["id"] != nil && id == nil {
            return .failure(.init(message: "id must be a non-empty string"))
        }

        let text: String?
        if let rawText = object["text"] {
            guard let s = rawText as? String else {
                return .failure(.init(message: "text must be a string"))
            }
            text = s.isEmpty ? nil : s
        } else {
            text = nil
        }

        let key: ControlTerminalKey?
        if let rawKey = object["key"] {
            guard let s = ControlJSONType.nonEmptyString(rawKey)?.lowercased(),
                  let parsed = ControlTerminalKey(rawValue: s) else {
                let allowed = ControlTerminalKey.allCases.map(\.rawValue).joined(separator: ", ")
                return .failure(.init(message: "unknown key; allowed: \(allowed)"))
            }
            key = parsed
        } else {
            key = nil
        }

        let newline: Bool
        if let rawNewline = object["newline"] {
            guard let b = ControlJSONType.strictBool(rawNewline) else {
                return .failure(.init(message: "newline must be a boolean"))
            }
            newline = b
        } else {
            newline = false
        }

        let reconnect: Bool
        if let rawReconnect = object["reconnect"] {
            guard let b = ControlJSONType.strictBool(rawReconnect) else {
                return .failure(.init(message: "reconnect must be a boolean"))
            }
            reconnect = b
        } else {
            reconnect = false
        }

        let waitIdleMs: Int?
        if let rawWaitIdle = object["waitIdleMs"] {
            guard let n = ControlJSONType.strictInt(rawWaitIdle), n > 0 else {
                return .failure(.init(message: "waitIdleMs must be a positive integer"))
            }
            waitIdleMs = min(maxWaitIdleMs, max(minWaitIdleMs, n))
        } else {
            waitIdleMs = nil
        }

        let timeoutMs: Int
        if let rawTimeout = object["timeoutMs"] {
            guard let n = ControlJSONType.strictInt(rawTimeout), n > 0 else {
                return .failure(.init(message: "timeoutMs must be a positive integer"))
            }
            timeoutMs = min(maxTimeoutMs, max(minTimeoutMs, n))
        } else {
            timeoutMs = defaultTimeoutMs
        }

        guard text != nil || key != nil || newline || reconnect else {
            return .failure(.init(message: "text, key, newline, or reconnect is required"))
        }

        return .success(ControlTerminalInput(id: id, text: text, key: key, newline: newline, reconnect: reconnect,
                                             waitIdleMs: waitIdleMs, timeoutMs: timeoutMs))
    }
}

/// Pure Foundation helper computing newly produced terminal lines between a pre-send snapshot and a post-idle snapshot.
enum ControlTerminalDiff {
    static func newLines(before: String, after: String) -> [String] {
        let a = normalizeLines(before)
        let b = normalizeLines(after)
        if a == b { return [] }
        if a.isEmpty { return b }
        let maxOverlap = min(a.count, b.count)
        for overlap in stride(from: maxOverlap, through: 1, by: -1) {
            if Array(a.suffix(overlap)) == Array(b.prefix(overlap)) {
                return Array(b.dropFirst(overlap))
            }
        }
        var common = 0
        while common < a.count && common < b.count && a[common] == b[common] {
            common += 1
        }
        return Array(b.dropFirst(common))
    }

    private static func normalizeLines(_ text: String) -> [String] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        return lines
    }
}

// MARK: - Web Scroll & Key Press Helpers

enum ControlWebScrollDirection: String, CaseIterable, Sendable {
    case up, down, top, bottom
}

enum ControlWebPressKey: String, CaseIterable, Sendable {
    case enter = "Enter"
    case escape = "Escape"
    case tab = "Tab"
    case space = "Space"
    case arrowUp = "ArrowUp"
    case arrowDown = "ArrowDown"

    static func parse(_ raw: String) -> ControlWebPressKey? {
        if let exact = ControlWebPressKey(rawValue: raw) { return exact }
        switch raw.lowercased() {
        case "enter", "return": return .enter
        case "escape", "esc": return .escape
        case "tab": return .tab
        case "space", " ": return .space
        case "arrowup": return .arrowUp
        case "arrowdown": return .arrowDown
        default: return nil
        }
    }

    var domKey: String {
        self == .space ? " " : rawValue
    }

    var domCode: String {
        rawValue
    }

    var keyCode: Int {
        switch self {
        case .enter: return 13
        case .escape: return 27
        case .tab: return 9
        case .space: return 32
        case .arrowUp: return 38
        case .arrowDown: return 40
        }
    }
}

// MARK: - Tile Resize Clamping

enum ControlTileResize {
    static let maxDelta: Double = 0.4
    static func clamp(_ delta: Double) -> Double {
        min(maxDelta, max(-maxDelta, delta))
    }
}

// MARK: - On-Device Action Chains (`POST /v1/batch`)

struct ControlBatchStep: Equatable, Sendable {
    var route: ControlRoute
    var action: ControlAction
}

struct ControlBatchRequest: Equatable, Sendable {
    static let maxSteps = 20
    static let maxDelayMs = 2000

    var steps: [ControlBatchStep]
    var stopOnError: Bool
    var delayMs: Int
    var atomic: Bool = true
    var restoreFocus: Bool? = nil

    /// True when every step is a pure synchronous WM/settings/chrome action (no web/terminal/wait I/O).
    var isPureWMBatch: Bool {
        steps.allSatisfy { step in
            switch step.action {
            case .workspace, .focus, .close, .layout, .tileMove, .tileFullscreen, .tileResize,
                 .patchSettings, .shellAction, .toast, .barWidget, .notify, .configReload, .getSettings, .getKeybindings, .mutateKeybindings, .themes, .what,
                 .fingerprint, .gestures, .bgSessions, .bgTiles, .bgClipGet, .bgClipSet, .bgClean, .pencilDraw, .wingStatus, .wingStartHost, .wingDisconnect, .wingAction, .copilotRun, .copilotHud:
                return true
            case .open(let spec), .bgOpen(_, let spec):
                return (spec.waitReadyMs ?? 0) == 0
            case .web, .bgWeb, .tileContent, .bgContent, .terminalInput, .bgTerminalInput, .batch, .bgBatch, .steer:
                return false
            }
        }
    }

    /// Effective restore-focus policy: explicit `restoreFocus` if provided, else `true` for pure WM atomic batches.
    var effectiveRestoreFocus: Bool {
        restoreFocus ?? (atomic && isPureWMBatch)
    }

    static func parse(_ object: [String: Any], defaultSession: String? = nil) -> Result<ControlBatchRequest, ControlAction.Bad> {
        guard let rawSteps = object["steps"] as? [Any], !rawSteps.isEmpty else {
            return .failure(.init(message: "steps must be a non-empty array"))
        }
        guard rawSteps.count <= maxSteps else {
            return .failure(.init(message: "steps cannot exceed \(maxSteps)"))
        }

        let stopOnError: Bool
        if let rawStop = object["stopOnError"] {
            guard let b = ControlJSONType.strictBool(rawStop) else {
                return .failure(.init(message: "stopOnError must be a boolean"))
            }
            stopOnError = b
        } else {
            stopOnError = true
        }

        let delayMs: Int
        if let rawDelay = object["delayMs"] {
            guard let n = ControlJSONType.strictInt(rawDelay) else {
                return .failure(.init(message: "delayMs must be an integer"))
            }
            delayMs = min(maxDelayMs, max(0, n))
        } else {
            delayMs = 0
        }

        let atomic: Bool
        if let rawAtomic = object["atomic"] {
            guard let b = ControlJSONType.strictBool(rawAtomic) else {
                return .failure(.init(message: "atomic must be a boolean"))
            }
            atomic = b
        } else {
            atomic = true
        }

        let restoreFocus: Bool?
        if let rawRestore = object["restoreFocus"] {
            guard let b = ControlJSONType.strictBool(rawRestore) else {
                return .failure(.init(message: "restoreFocus must be a boolean"))
            }
            restoreFocus = b
        } else {
            restoreFocus = nil
        }

        var parsedSteps: [ControlBatchStep] = []
        parsedSteps.reserveCapacity(rawSteps.count)

        for (index, item) in rawSteps.enumerated() {
            guard let stepObj = item as? [String: Any] else {
                return .failure(.init(message: "step \(index) must be an object"))
            }
            guard let rawRoute = ControlJSONType.nonEmptyString(stepObj["route"] as Any) else {
                return .failure(.init(message: "step \(index): route is required"))
            }
            let routeParts = rawRoute.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            let path = String(routeParts[0])
            let inlineQuery = routeParts.count > 1 ? String(routeParts[1]) : ""
            guard let route = ControlRoute.find(path) else {
                return .failure(.init(message: "step \(index): unknown route \(path)"))
            }
            if route == .batch || route == .bgBatch {
                return .failure(.init(message: "step \(index): recursive batch is not allowed"))
            }

            let method: String
            if let rawMethod = stepObj["method"] {
                guard let m = ControlJSONType.nonEmptyString(rawMethod)?.uppercased(), route.methods.contains(m) else {
                    return .failure(.init(message: "step \(index): unsupported method for \(route.rawValue)"))
                }
                method = m
            } else {
                method = route.methods.contains("POST") ? "POST" : "GET"
            }

            let query: String
            if let rawQuery = stepObj["query"] {
                guard let q = rawQuery as? String else {
                    return .failure(.init(message: "step \(index): query must be a string"))
                }
                query = q
            } else {
                query = inlineQuery
            }

            let bodyData: Data
            if let rawBody = stepObj["body"] {
                guard let dict = rawBody as? [String: Any],
                      let encoded = try? JSONSerialization.data(withJSONObject: dict) else {
                    return .failure(.init(message: "step \(index): body must be a JSON object"))
                }
                bodyData = encoded
            } else {
                bodyData = Data()
            }

            var effectiveRoute = route
            var effectiveQuery = query
            var effectiveBody = bodyData
            if let defaultSession {
                switch route {
                case .tileOpen: effectiveRoute = .bgOpen
                case .web: effectiveRoute = .bgWeb
                case .terminalInput: effectiveRoute = .bgTerminalInput
                case .tileContent: effectiveRoute = .bgContent
                default: break
                }
                if effectiveRoute == .bgOpen || effectiveRoute == .bgWeb || effectiveRoute == .bgTerminalInput || effectiveRoute == .bgContent || effectiveRoute == .bgClip || effectiveRoute == .bgClean || effectiveRoute == .bgTiles {
                    if !effectiveQuery.contains("session=") {
                        effectiveQuery = effectiveQuery.isEmpty ? "session=\(defaultSession)" : "\(effectiveQuery)&session=\(defaultSession)"
                    }
                    if var bObj = (try? JSONSerialization.jsonObject(with: effectiveBody) as? [String: Any]), bObj["session"] == nil {
                        bObj["session"] = defaultSession
                        if let encoded = try? JSONSerialization.data(withJSONObject: bObj) {
                            effectiveBody = encoded
                        }
                    }
                }
            }
            switch ControlAction.parse(effectiveRoute, method: method, query: effectiveQuery, body: effectiveBody) {
            case .failure(let bad):
                return .failure(.init(message: "step \(index) (\(route.rawValue)): \(bad.message)"))
            case .success(let action):
                parsedSteps.append(ControlBatchStep(route: route, action: action))
            }
        }

        return .success(ControlBatchRequest(steps: parsedSteps, stopOnError: stopOnError, delayMs: delayMs, atomic: atomic, restoreFocus: restoreFocus))
    }
}

// MARK: - Capabilities Catalog (`GET /v1/capabilities`)

enum ControlCapabilities {
    static var json: [String: Any] {
        let routes: [[String: Any]] = ControlRoute.allCases.map { route in
            var entry: [String: Any] = [
                "path": route.rawValue,
                "methods": route.methods.sorted()
            ]
            if route == .settings {
                entry["access"] = ["GET": "read", "POST": "drive"]
            } else {
                entry["access"] = route.access == .read ? "read" : "drive"
            }
            return entry
        }

        var settings: [String: Any] = [:]
        for key in ControlSettingKey.allCases {
            settings[key.rawValue] = key.schema
        }

        return [
            "ok": true,
            "version": 2,
            "routes": routes,
            "settings": settings,
            "actions": ControlShellAction.allCases.map(\.rawValue),
            "tileKinds": ControlAction.OpenKind.allCases.map(\.rawValue),
            "webVerbs": ControlAction.WebVerb.allCases.map(\.rawValue),
            "webScrollDirections": ControlWebScrollDirection.allCases.map(\.rawValue),
            "webPressKeys": ControlWebPressKey.allCases.map(\.rawValue),
            "terminalKeys": ControlTerminalKey.allCases.map(\.rawValue),
            "gameStreamApps": ["steam", "heroic", "desktop", "test-pattern"],
            "batchMaxSteps": ControlBatchRequest.maxSteps,
            "batchMaxDelayMs": ControlBatchRequest.maxDelayMs,
            "fastControl": [
                "dirtyGen304",
                "jpegMaxDim",
                "sseEvents",
                "frameFence",
                "inputNack",
                "wingMonitorTargeting",
                "steerTier0"
            ]
        ]
    }
}
