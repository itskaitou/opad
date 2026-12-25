import Foundation

/// Target surface for Fast Command / `/v1/steer` execution.
enum FastCommandTarget: Equatable, Sendable {
    case host
    case wing
    case background(String)

    var scopeName: String {
        switch self {
        case .host: return ControlScope.live
        case .wing: return ControlScope.wing
        case .background(let session): return ControlScope.background(session)
        }
    }

    var isBackground: Bool {
        if case .background = self { return true }
        return false
    }
}

/// Structured command produced by Tier-0 deterministic parser or Tier-1 VLM planner.
enum FastCommandAction: Equatable, Sendable {
    case switchWorkspace(Int)
    case nextWorkspace
    case prevWorkspace
    case focusDirection(String)          // "left" | "right" | "up" | "down"
    case focusMonitor(String)            // "host" | "wing"
    case throwToWing
    case throwToHost
    case scroll(direction: String, pixels: Int?) // "up" | "down" | "top" | "bottom"
    case openTerminal(host: String?)
    case openBrowser(url: String?)
    case closeTile
    case toggleSplit
    case toggleFullscreen
    case clickTarget(ref: Int?, label: String?)
    case typeText(String)
}

/// Tier-0 deterministic, offline, sub-millisecond natural command router (zero LLM calls).
enum FastCommandRouter {
    static func parse(_ raw: String) -> FastCommandAction? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
            .replacingOccurrences(of: "  ", with: " ")

        // Workspace commands
        if lower == "next workspace" || lower == "workspace next" || lower == "next ws" {
            return .nextWorkspace
        }
        if lower == "prev workspace" || lower == "previous workspace" || lower == "workspace prev" || lower == "prev ws" {
            return .prevWorkspace
        }
        for prefix in ["workspace ", "switch workspace ", "go to workspace ", "ws "] {
            if lower.hasPrefix(prefix) {
                let rest = lower.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                if let n = Int(rest), (1...10).contains(n) {
                    return .switchWorkspace(n)
                }
            }
        }

        // Cross-monitor focus & throw
        if lower == "focus wing" || lower == "switch to wing" || lower == "go to wing" || lower == "monitor 2" {
            return .focusMonitor("wing")
        }
        if lower == "focus host" || lower == "focus main" || lower == "switch to host" || lower == "monitor 1" {
            return .focusMonitor("host")
        }
        if lower == "throw to wing" || lower == "send to wing" || lower == "move to wing" {
            return .throwToWing
        }
        if lower == "throw to host" || lower == "send to host" || lower == "move to host" || lower == "return to host" {
            return .throwToHost
        }

        // Directional focus
        for dir in ["left", "right", "up", "down"] {
            if lower == "focus \(dir)" || lower == "move focus \(dir)" {
                return .focusDirection(dir)
            }
        }

        // Scrolling
        if lower == "scroll up" || lower == "page up" { return .scroll(direction: "up", pixels: 480) }
        if lower == "scroll down" || lower == "page down" { return .scroll(direction: "down", pixels: 480) }
        if lower == "scroll top" || lower == "scroll to top" { return .scroll(direction: "top", pixels: nil) }
        if lower == "scroll bottom" || lower == "scroll to bottom" { return .scroll(direction: "bottom", pixels: nil) }

        // Open terminal / browser
        if lower == "open terminal" || lower == "new terminal" || lower == "terminal" {
            return .openTerminal(host: nil)
        }
        if lower.hasPrefix("open terminal ") {
            let host = String(trimmed.dropFirst("open terminal ".count)).trimmingCharacters(in: .whitespaces)
            return .openTerminal(host: host.isEmpty ? nil : host)
        }
        if lower == "open browser" || lower == "new browser" || lower == "browser" {
            return .openBrowser(url: nil)
        }
        for prefix in ["open browser ", "open url ", "browse "] {
            if lower.hasPrefix(prefix) {
                let rawURL = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if rawURL.isEmpty { return .openBrowser(url: nil) }
                let normalized = rawURL.contains("://") ? rawURL : "https://\(rawURL)"
                return .openBrowser(url: normalized)
            }
        }

        // Window management
        if lower == "close tile" || lower == "close window" || lower == "close" {
            return .closeTile
        }
        if lower == "toggle split" || lower == "flip split" {
            return .toggleSplit
        }
        if lower == "fullscreen" || lower == "toggle fullscreen" {
            return .toggleFullscreen
        }

        // Click ref / label
        if lower.hasPrefix("click ") {
            let rest = String(trimmed.dropFirst("click ".count)).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty else { return nil }
            let refCandidate = rest.hasPrefix("#") ? String(rest.dropFirst()) : (rest.lowercased().hasPrefix("ref ") ? String(rest.dropFirst(4)) : rest)
            if let ref = Int(refCandidate), ref > 0 {
                return .clickTarget(ref: ref, label: nil)
            }
            return .clickTarget(ref: nil, label: rest)
        }

        // Type text
        if lower.hasPrefix("type ") {
            let text = String(trimmed.dropFirst("type ".count))
            return text.isEmpty ? nil : .typeText(text)
        }

        return nil
    }
}

/// User-configurable, provider-agnostic OpenAI-compatible VLM settings (disabled by default; zero hardcoded endpoints).
struct FastCommandVLMConfig: Equatable, Sendable {
    static let endpointKey = "control.fastCommand.endpointURL"
    static let modelKey = "control.fastCommand.model"
    static let enabledKey = "control.fastCommand.vlmEnabled"
    static let voiceCommandModeKey = "keyboard.fastCommandVoiceMode"

    var enabled: Bool = false
    var endpointURL: String = ""
    var model: String = ""
    var apiKey: String? = nil

    var isConfigured: Bool {
        enabled && !endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func load(defaults: UserDefaults = .standard, apiKey: String? = nil) -> FastCommandVLMConfig {
        FastCommandVLMConfig(
            enabled: defaults.bool(forKey: enabledKey),
            endpointURL: defaults.string(forKey: endpointKey) ?? "",
            model: defaults.string(forKey: modelKey) ?? "",
            apiKey: apiKey
        )
    }

    static func voiceCommandModeEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: voiceCommandModeKey)
    }
}

/// Builds OpenAI-compatible `/v1/chat/completions` payloads and parses structured actions offline.
enum FastCommandVLMProtocol {
    static func completionsURL(from base: String) -> URL? {
        let clean = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty else { return nil }
        if clean.hasSuffix("/chat/completions") { return URL(string: clean) }
        if clean.hasSuffix("/v1") { return URL(string: "\(clean)/chat/completions") }
        return URL(string: "\(clean)/v1/chat/completions")
    }

    static func buildRequestBody(
        model: String,
        command: String,
        sightSummary: String,
        frameEpoch: UInt64,
        jpegData: Data?
    ) -> Data? {
        var userContent: [[String: Any]] = [
            [
                "type": "text",
                "text": "Command: \(command)\nFrameEpoch: \(frameEpoch)\nSight: \(sightSummary)\nRespond ONLY with compact JSON: {\"action\":\"click|scroll|workspace|open_browser|open_terminal|close|toggle_split|fullscreen|type|focus\",\"ref\":1,\"label\":\"...\",\"direction\":\"down\",\"workspace\":1,\"url\":\"...\",\"text\":\"...\"}"
            ]
        ]
        if let jpegData, !jpegData.isEmpty {
            let b64 = jpegData.base64EncodedString()
            userContent.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64,\(b64)"]
            ])
        }
        let body: [String: Any] = [
            "model": model,
            "temperature": 0.0,
            "max_tokens": 180,
            "messages": [
                [
                    "role": "system",
                    "content": "You are a fast UI command planner. Return one strict JSON action object only."
                ],
                [
                    "role": "user",
                    "content": userContent
                ]
            ]
        ]
        return try? JSONSerialization.data(withJSONObject: body)
    }

    static func parseAction(fromResponseJSON data: Data) -> FastCommandAction? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { return nil }
        let cleaned = content
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let objData = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: objData) as? [String: Any],
              let action = (obj["action"] as? String)?.lowercased() else { return nil }
        switch action {
        case "workspace":
            guard let n = obj["workspace"] as? Int, (1...10).contains(n) else { return nil }
            return .switchWorkspace(n)
        case "scroll":
            let dir = (obj["direction"] as? String)?.lowercased() ?? "down"
            return .scroll(direction: dir, pixels: obj["pixels"] as? Int)
        case "click":
            return .clickTarget(ref: obj["ref"] as? Int, label: obj["label"] as? String)
        case "open_browser":
            return .openBrowser(url: obj["url"] as? String)
        case "open_terminal":
            return .openTerminal(host: obj["host"] as? String)
        case "close":
            return .closeTile
        case "toggle_split":
            return .toggleSplit
        case "fullscreen":
            return .toggleFullscreen
        case "focus":
            let dir = (obj["direction"] as? String)?.lowercased() ?? "right"
            if dir == "wing" || dir == "host" { return .focusMonitor(dir) }
            return .focusDirection(dir)
        case "type":
            guard let text = obj["text"] as? String, !text.isEmpty else { return nil }
            return .typeText(text)
        default:
            return nil
        }
    }
}
