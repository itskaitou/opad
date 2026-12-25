import Foundation

/// Canonical scope names for zero-render dirty tracking and SSE event streams.
enum ControlScope {
    static let live = "live"
    static let wing = "wing"
    static func background(_ session: String) -> String { "bg:\(session)" }

    static func matches(filter: String, scope: String) -> Bool {
        let f = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if f.isEmpty || f == "all" || f == "*" { return true }
        return f == scope.lowercased()
    }
}

/// One structured event emitted over `GET /v1/events` (`text/event-stream`).
struct ControlEvent: Sendable, Equatable {
    var id: UInt64
    var event: String          // "dirty" | "wing" | "fence" | "input.nack" | "copilot"
    var scope: String          // "live" | "wing" | "bg:<session>"
    var dirtyGen: UInt64
    var frameEpoch: UInt64
    var reason: String
    var runId: String? = nil
    var source: String? = nil
    var tsMs: Int64

    func jsonObject() -> [String: Any] {
        var obj: [String: Any] = [
            "id": id,
            "type": event,
            "scope": scope,
            "dirtyGen": dirtyGen,
            "frameEpoch": frameEpoch,
            "reason": reason,
            "tsMs": tsMs
        ]
        if let runId { obj["runId"] = runId }
        if let source { obj["source"] = source }
        return obj
    }

    func sseFormatted() -> Data {
        let jsonData = (try? JSONSerialization.data(withJSONObject: jsonObject(), options: [.sortedKeys])) ?? Data("{}".utf8)
        let jsonText = String(data: jsonData, encoding: .utf8) ?? "{}"
        return Data("id: \(id)\nevent: \(event)\ndata: \(jsonText)\n\n".utf8)
    }
}

/// Thread-safe, lock-protected SSE pub/sub event hub with bounded replay buffer for `Last-Event-ID`.
final class ControlEventHub: @unchecked Sendable {
    private struct Subscriber {
        let scopeFilter: String
        let callback: @Sendable (ControlEvent) -> Void
    }

    private let lock = NSLock()
    private var nextId: UInt64 = 1
    private var history: [ControlEvent] = []
    private let maxHistory = 128
    private var subscribers: [UUID: Subscriber] = [:]

    @discardableResult
    func publish(
        event: String,
        scope: String,
        dirtyGen: UInt64,
        frameEpoch: UInt64,
        reason: String,
        runId: String? = nil,
        source: String? = nil
    ) -> ControlEvent {
        let tsMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let targets: [@Sendable (ControlEvent) -> Void]
        let created: ControlEvent

        lock.lock()
        created = ControlEvent(
            id: nextId,
            event: event,
            scope: scope,
            dirtyGen: dirtyGen,
            frameEpoch: frameEpoch,
            reason: reason,
            runId: runId,
            source: source,
            tsMs: tsMs
        )
        nextId &+= 1
        history.append(created)
        if history.count > maxHistory {
            history.removeFirst(history.count - maxHistory)
        }
        targets = subscribers.values.compactMap { sub in
            ControlScope.matches(filter: sub.scopeFilter, scope: scope) ? sub.callback : nil
        }
        lock.unlock()

        for cb in targets {
            cb(created)
        }
        return created
    }

    func subscribe(
        scopeFilter: String = "all",
        lastEventId: UInt64? = nil,
        onEvent: @escaping @Sendable (ControlEvent) -> Void
    ) -> UUID {
        let id = UUID()
        let replay: [ControlEvent]
        lock.lock()
        if let lastEventId {
            replay = history.filter { $0.id > lastEventId && ControlScope.matches(filter: scopeFilter, scope: $0.scope) }
        } else {
            replay = []
        }
        subscribers[id] = Subscriber(scopeFilter: scopeFilter, callback: onEvent)
        lock.unlock()

        for ev in replay {
            onEvent(ev)
        }
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.lock()
        subscribers.removeValue(forKey: id)
        lock.unlock()
    }

    var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return subscribers.count
    }
}

/// Pure Foundation, lock-protected dirty-generation & frame-epoch tracker.
/// Zero MainActor hop on read: enables < 2 ms `304 Not Modified` on `/v1/screen`, `/v1/screenshot`,
/// and `/v1/bg/screen` without touching UIKit or running any image encoder.
final class ControlDirtyTracker: @unchecked Sendable {
    static let shared = ControlDirtyTracker()

    let eventHub: ControlEventHub
    private let lock = NSLock()
    private var scopeGenerations: [String: UInt64] = [
        ControlScope.live: 1,
        ControlScope.wing: 1
    ]
    private var _frameEpoch: UInt64 = 1

    init(eventHub: ControlEventHub = ControlEventHub()) {
        self.eventHub = eventHub
    }

    var frameEpoch: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _frameEpoch
    }

    func dirtyGen(for scope: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return scopeGenerations[scope] ?? 1
    }

    func snapshotMeta(for scope: String) -> (dirtyGen: UInt64, frameEpoch: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (scopeGenerations[scope] ?? 1, _frameEpoch)
    }

    @discardableResult
    func markDirty(
        scope: String,
        reason: String,
        bumpFrameEpoch: Bool = false,
        eventName: String? = nil,
        runId: String? = nil,
        source: String? = nil
    ) -> (dirtyGen: UInt64, frameEpoch: UInt64) {
        lock.lock()
        let nextGen = (scopeGenerations[scope] ?? 1) &+ 1
        scopeGenerations[scope] = nextGen
        if bumpFrameEpoch || scope == ControlScope.live || scope == ControlScope.wing {
            _frameEpoch &+= 1
        }
        let epoch = _frameEpoch
        lock.unlock()

        let kind = eventName ?? (scope == ControlScope.wing ? "wing" : "dirty")
        eventHub.publish(
            event: kind,
            scope: scope,
            dirtyGen: nextGen,
            frameEpoch: epoch,
            reason: reason,
            runId: runId,
            source: source
        )
        return (nextGen, epoch)
    }

    @discardableResult
    func bumpFrameEpoch(scope: String = ControlScope.live, reason: String) -> UInt64 {
        lock.lock()
        _frameEpoch &+= 1
        let epoch = _frameEpoch
        let gen = (scopeGenerations[scope] ?? 1) &+ 1
        scopeGenerations[scope] = gen
        lock.unlock()

        eventHub.publish(
            event: "fence",
            scope: scope,
            dirtyGen: gen,
            frameEpoch: epoch,
            reason: reason
        )
        return epoch
    }

    /// Computes a deterministic weak-free quoted ETag from scope, dirty generation, and screen query options.
    /// Zero MainActor hop and zero image rendering.
    func dirtyETag(scope: String, query: ControlScreenQuery) -> (etag: String, dirtyGen: UInt64, frameEpoch: UInt64) {
        let (gen, epoch) = snapshotMeta(for: scope)
        let qInt = Int((query.quality * 100.0).rounded())
        let parts = [
            scope,
            "g\(gen)",
            "f\(query.format.rawValue)",
            "w\(query.maxWidth)",
            "d\(query.maxDim ?? 0)",
            "q\(qInt)",
            "s\(query.som ? 1 : 0)",
            "r\(query.gridStep ?? 0)",
            "t\(query.tab ?? 0)",
            "win\(query.window ?? "")"
        ].joined(separator: "-")
        return ("\"dg-\(parts)\"", gen, epoch)
    }

    /// Evaluates `If-None-Match` directly against the current dirty generation on the HTTP thread.
    func checkNotModified(
        ifNoneMatch: String?,
        scope: String,
        query: ControlScreenQuery
    ) -> (matched: Bool, etag: String, dirtyGen: UInt64, frameEpoch: UInt64) {
        let info = dirtyETag(scope: scope, query: query)
        if query.force {
            return (false, info.etag, info.dirtyGen, info.frameEpoch)
        }
        let matched = ControlSightETag.matches(ifNoneMatch: ifNoneMatch, etag: info.etag)
        return (matched, info.etag, info.dirtyGen, info.frameEpoch)
    }
}
