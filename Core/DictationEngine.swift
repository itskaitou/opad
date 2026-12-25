import Foundation

/// Which speech-to-text backend turns captured audio into text.
enum DictationEngineKind: String, Codable, Equatable, Sendable, CaseIterable {
    /// Audio is posted to a Parakeet-compatible HTTP server (`dictation.endpointURL`).
    case http
    /// Reserved for an on-device Parakeet (Core ML) engine; until it ships it behaves like `http`.
    case parakeetLocal = "parakeet-local"
    /// Apple's SFSpeechRecognizer. Opt-in or fallback only.
    case apple
}

/// `dictation` block of `omarchy-pad.json`. Fully generic: the endpoint is user config, never shipped.
struct DictationEngineConfig: Codable, Equatable, Sendable {
    var engine: String?
    var endpointURL: String?
    var model: String?
    /// Language hint sent with each request. Defaults to "en".
    var language: String?
    /// Servers tried in order when `endpointURL` cannot be reached (connection or timeout error) or answers 5xx.
    /// Optional; invalid entries are skipped. Without a valid `endpointURL` these are not used on their own.
    var fallbackEndpoints: [String]?

    /// Resolved engine. Unknown names fall back to the safe default for the given endpoint.
    var resolvedKind: DictationEngineKind {
        if let raw = engine?.lowercased(), let kind = DictationEngineKind(rawValue: raw) { return kind }
        return endpoint != nil ? .http : .apple
    }

    var endpoint: URL? { Self.httpURL(endpointURL) }

    /// The primary endpoint, then each valid fallback not already listed. Empty when the primary is missing or invalid.
    var endpoints: [URL] {
        guard let primary = endpoint else { return [] }
        var out = [primary]
        for raw in fallbackEndpoints ?? [] {
            if let url = Self.httpURL(raw), !out.contains(url) { out.append(url) }
        }
        return out
    }

    static func httpURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Engine actually used: remote kinds without an endpoint degrade to Apple.
    static func effectiveKind(_ config: DictationEngineConfig?) -> DictationEngineKind {
        let kind = config?.resolvedKind ?? .apple
        if kind != .apple, config?.endpoint == nil { return .apple }
        return kind == .parakeetLocal ? .http : kind
    }
}

/// Builds the HTTP request for a captured clip and parses the reply. Supports the OpenAI
/// `/v1/audio/transcriptions` shape and whisper.cpp-style `/inference` servers.
enum DictationHTTPTranscriber {
    static let timeout: TimeInterval = 20

    /// Scales request timeout with clip duration so a dead primary fails over promptly when fallbacks exist
    /// without cutting off long clips on slower links.
    static func timeout(forDuration seconds: TimeInterval, hasFallbacks: Bool) -> TimeInterval {
        let clamped = max(0, seconds)
        if hasFallbacks {
            return min(20, max(5, 4 + clamped * 0.4))
        }
        return min(30, max(10, 8 + clamped * 0.5))
    }

    /// How long the first try waits when there is only one server. A healthy server answers in well under a second, so
    /// a longer silence means the request was lost on the way (a tailnet route changing after a quiet spell): the same
    /// clip is then sent again on a new connection with the full `timeout(forDuration:hasFallbacks:)`.
    static func firstTryTimeout(forDuration seconds: TimeInterval) -> TimeInterval {
        min(10, 3 + max(0, seconds) * 0.1)
    }

    static func request(wav: Data, config: DictationEngineConfig, endpoint: URL? = nil,
                        boundary: String = "opad-" + UUID().uuidString,
                        timeoutInterval: TimeInterval = DictationHTTPTranscriber.timeout) -> URLRequest? {
        guard var url = endpoint ?? config.endpoint else { return nil }
        // A bare host or "/" means "the standard path for this server".
        if url.path.isEmpty || url.path == "/" { url.append(path: "inference") }
        let openAI = url.path.contains("/audio/transcriptions")
        var req = URLRequest(url: url, timeoutInterval: timeoutInterval)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n".utf8))
        field("response_format", "json")
        field("language", config.language ?? "en")
        if openAI { field("model", config.model ?? "parakeet") }
        else if let model = config.model, !model.isEmpty { field("model", model) }
        body.append(Data("--\(boundary)--\r\n".utf8))
        req.httpBody = body
        return req
    }

    /// Extracts the transcript from `{"text": ...}` JSON, or accepts a plain-text body.
    static func parse(_ data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let text = object["text"] as? String { return clean(text) }
            if let segments = object["segments"] as? [[String: Any]] {
                return clean(segments.compactMap { $0["text"] as? String }.joined(separator: " "))
            }
            return nil
        }
        return clean(String(decoding: data, as: UTF8.self))
    }

    private static func clean(_ text: String) -> String? {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }
}

/// 16-bit mono PCM WAV container.
enum WAVEncoder {
    static func encode(samples: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); u32(36 + byteCount)
        data.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        data.append(Data("data".utf8)); u32(byteCount)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

/// Fixed-length rolling PCM ring buffer (16 kHz mono Int16) kept warm while standby audio is running.
/// On key-down, its contents seed the new utterance so the onset of the first word is never clipped.
struct DictationPreRollBuffer: Equatable, Sendable {
    /// 250 ms at 16 kHz = 4,000 samples (8 KB): captures the onset consonant even if speech starts on key-down.
    static let defaultCapacity = DictationAudioBuffer.sampleRate / 4
    let capacity: Int
    private var ring: [Int16] = []
    private var writeIndex = 0
    private var filled = false

    init(capacity: Int = Self.defaultCapacity) {
        self.capacity = max(0, capacity)
    }

    var count: Int { filled ? capacity : writeIndex }
    var duration: TimeInterval { Double(count) / Double(DictationAudioBuffer.sampleRate) }

    mutating func append(_ chunk: [Int16]) {
        guard capacity > 0, !chunk.isEmpty else { return }
        if ring.count != capacity { ring = Array(repeating: 0, count: capacity) }
        if chunk.count >= capacity {
            ring = Array(chunk.suffix(capacity))
            writeIndex = 0
            filled = true
            return
        }
        let first = min(chunk.count, capacity - writeIndex)
        ring.replaceSubrange(writeIndex..<(writeIndex + first), with: chunk[0..<first])
        let rem = chunk.count - first
        if rem > 0 {
            ring.replaceSubrange(0..<rem, with: chunk[first..<chunk.count])
            writeIndex = rem
            filled = true
        } else {
            writeIndex += first
            if writeIndex >= capacity { writeIndex = 0; filled = true }
        }
    }

    /// Chronological samples currently in the ring.
    func drain() -> [Int16] {
        guard count > 0 else { return [] }
        if !filled { return Array(ring[0..<writeIndex]) }
        if writeIndex == 0 { return ring }
        return Array(ring[writeIndex..<capacity]) + Array(ring[0..<writeIndex])
    }

    mutating func clear() {
        writeIndex = 0
        filled = false
    }
}

/// Accumulates mono Int16 audio from the moment capture starts, so the first words are never lost.
struct DictationAudioBuffer: Equatable, Sendable {
    static let sampleRate = 16_000
    private(set) var samples: [Int16] = []
    /// Hard cap (5 minutes) so a stuck capture cannot grow without bound.
    static let maxSamples = sampleRate * 300

    init(initialSamples: [Int16] = []) {
        if !initialSamples.isEmpty { append(initialSamples) }
    }

    var duration: TimeInterval { Double(samples.count) / Double(Self.sampleRate) }

    mutating func append(_ chunk: [Int16]) {
        guard samples.count < Self.maxSamples else { return }
        samples.append(contentsOf: chunk.prefix(Self.maxSamples - samples.count))
    }

    /// Peak level 0...1, used to decide whether any speech was captured.
    var peak: Float { Float(samples.map { abs(Int32($0)) }.max() ?? 0) / Float(Int16.max) }

    func wav() -> Data { WAVEncoder.encode(samples: samples, sampleRate: Self.sampleRate) }
}

/// Decides when a live preview request may run while recording. One request at a time; every
/// request carries a generation token so a stale reply can never overwrite newer text or the
/// final commit, and `stop()` invalidates anything still in flight.
struct DictationPreviewScheduler: Equatable, Sendable {
    /// Minimum audio before the first preview, and minimum new audio between previews (16 kHz samples).
    static let minimumSamples = 8_000
    static let minimumGrowth = 4_800
    static let interval: TimeInterval = 0.45

    private(set) var generation = 0
    private(set) var isActive = false
    private(set) var inFlight = false
    private var lastSnapshot = 0

    mutating func begin() { generation += 1; isActive = true; inFlight = false; lastSnapshot = 0 }

    /// Returns a token when a preview request should start now, else nil.
    mutating func next(sampleCount: Int) -> Int? {
        guard isActive, !inFlight, sampleCount >= Self.minimumSamples,
              sampleCount - lastSnapshot >= Self.minimumGrowth else { return nil }
        inFlight = true
        lastSnapshot = sampleCount
        return generation
    }

    /// Text to show for a finished request, or nil when it is stale (stopped or superseded).
    mutating func complete(token: Int, text: String?) -> String? {
        guard token == generation else { return nil }
        inFlight = false
        guard isActive, let text, !text.isEmpty else { return nil }
        return text
    }

    /// Recording ended: nothing in flight may publish any more.
    mutating func stop() { generation += 1; isActive = false; inFlight = false }
}

/// Sends a clip to the primary dictation server and, when it cannot be reached or answers 5xx, to each fallback in
/// order. A 2xx or 4xx answer is final (the server is up; another would not answer better).
enum DictationFailover {
    enum Outcome: Equatable {
        /// A server answered (any status that is not retried, or the last server's 5xx).
        case answered(data: Data, status: Int, endpoint: URL)
        /// No server could be reached.
        case unreachable(attempts: Int)
        /// Nothing to send to (no valid endpoint).
        case notConfigured
    }

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// True when the next server should be tried after this error.
    static func retries(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let url = error as? URLError else { return (error as NSError).domain == NSURLErrorDomain }
        return url.code != .cancelled
    }
    static func retries(status: Int) -> Bool { (500...599).contains(status) }

    static func send(wav: Data, config: DictationEngineConfig, endpoints overrideEndpoints: [URL]? = nil,
                     timeoutInterval: TimeInterval = DictationHTTPTranscriber.timeout,
                     firstTryTimeout: TimeInterval? = nil,
                     boundary: String = "opad-" + UUID().uuidString,
                     transport: Transport, attempt: (@Sendable (URL, String) -> Void)? = nil) async throws -> Outcome {
        var endpoints = overrideEndpoints ?? config.endpoints
        guard !endpoints.isEmpty else { return .notConfigured }
        // One server and no fallback: it gets a short first try, then the same clip once more.
        let retriesSame = firstTryTimeout != nil && endpoints.count == 1
        if retriesSame { endpoints.append(endpoints[0]) }
        var last: Outcome = .unreachable(attempts: 0)
        for (index, endpoint) in endpoints.enumerated() {
            guard let request = DictationHTTPTranscriber.request(wav: wav, config: config, endpoint: endpoint,
                                                                 boundary: boundary,
                                                                 timeoutInterval: retriesSame && index == 0
                                                                     ? min(firstTryTimeout ?? timeoutInterval, timeoutInterval)
                                                                     : timeoutInterval)
            else { continue }
            let isLast = index == endpoints.count - 1
            do {
                let (data, response) = try await transport(request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                attempt?(endpoint, "status=\(status)")
                last = .answered(data: data, status: status, endpoint: endpoint)
                if !retries(status: status) || isLast { return last }
            } catch {
                attempt?(endpoint, "error=\((error as NSError).domain) \((error as NSError).code)")
                guard retries(error) else { throw error }
                // A 5xx from an earlier server beats "unreachable" from a later one: say what really answered.
                if case .answered = last {} else { last = .unreachable(attempts: index + 1) }
            }
            // A refused or dropped connection fails at once: give the route a moment before the same server again.
            if retriesSame, !isLast { try await Task.sleep(nanoseconds: 300_000_000) }
        }
        return last
    }
}


/// Remembers recently failed dictation endpoints across live previews and finals so a dead primary
/// does not stall every subsequent take before falling over. Cooled-down servers are tried last
/// (never permanently excluded) so recovery still happens automatically if all servers fail or after cooldown.
struct DictationEndpointHealth: Equatable, Sendable {
    static let defaultCooldown: TimeInterval = 60
    let cooldown: TimeInterval
    private var cooledUntil: [URL: TimeInterval] = [:]

    init(cooldown: TimeInterval = Self.defaultCooldown) {
        self.cooldown = cooldown
    }

    mutating func markFailed(_ endpoint: URL, at now: TimeInterval) {
        cooledUntil[endpoint] = now + cooldown
    }

    mutating func markHealthy(_ endpoint: URL) {
        cooledUntil.removeValue(forKey: endpoint)
    }

    mutating func reset() {
        cooledUntil.removeAll()
    }

    /// Returns healthy endpoints first (in configured order), followed by any still-cooled endpoints as a last resort.
    mutating func ordered(_ endpoints: [URL], at now: TimeInterval) -> [URL] {
        guard !endpoints.isEmpty else { return [] }
        for (url, until) in cooledUntil where now >= until {
            cooledUntil.removeValue(forKey: url)
        }
        let healthy = endpoints.filter { cooledUntil[$0] == nil }
        let cooled = endpoints.filter { cooledUntil[$0] != nil }
        return healthy + cooled
    }
}

/// Releases completed dictation takes in strict FIFO capture order even when overlapping HTTP requests
/// return out of order, so back-to-back sentences never scramble or drop spacing.
struct DictationCommitQueue<Payload> {
    private var order: [Int] = []
    private var ready: [Int: Payload?] = [:]

    var isEmpty: Bool { order.isEmpty }
    var count: Int { order.count }

    mutating func enqueue(_ id: Int) {
        guard !order.contains(id) else { return }
        order.append(id)
    }

    /// Marks `id` finished with `payload` (or nil if cancelled/empty) and drains every consecutive ready head.
    mutating func complete(_ id: Int, payload: Payload?) -> [(Int, Payload)] {
        guard order.contains(id) else { return [] }
        ready[id] = payload
        var out: [(Int, Payload)] = []
        while let head = order.first, let box = ready[head] {
            order.removeFirst()
            ready.removeValue(forKey: head)
            if let value = box {
                out.append((head, value))
            }
        }
        return out
    }

    mutating func cancelAll() {
        order.removeAll()
        ready.removeAll()
    }
}
