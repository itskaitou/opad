import Foundation
import Network

/// Small NWListener wrapper with `TCP_NODELAY` and persistent HTTP/1.1 Keep-Alive (30 s idle timeout).
/// Preserves full compatibility with `HTTP/1.0` and one-shot `Connection: close` clients.
@MainActor final class HTTPListener {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse
    /// Optional Server-Sent Events handler. Return a cleanup closure if the connection was claimed as an SSE stream,
    /// or `nil` to fall through to the normal request/response `Handler`.
    typealias SSEHandler = @Sendable (
        _ req: HTTPRequest,
        _ sendChunk: @escaping @Sendable (Data) -> Void,
        _ closeStream: @escaping @Sendable () -> Void
    ) -> (@Sendable () -> Void)?
    private var listener: NWListener?
    private let queue: DispatchQueue
    private let tracker = ConnectionTracker()
    private(set) var isReady = false
    private(set) var lastError: String?
    var label: String
    static let idleTimeoutSeconds: TimeInterval = 30

    init(label: String) { self.label = label; queue = DispatchQueue(label: "opad." + label) }

    func start(port: UInt16, sseHandler: SSEHandler? = nil, handler: @escaping Handler) {
        stop()
        do {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcp)
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            let name = label
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: self?.isReady = true; self?.lastError = nil; ServiceLog.write("\(name) ready port=\(port)")
                    case .failed(let e): self?.isReady = false; self?.lastError = e.localizedDescription; ServiceLog.write("\(name) failed \(e)")
                    default: break
                    }
                }
            }
            let queue = self.queue
            let tracker = self.tracker
            l.newConnectionHandler = { c in
                let loop = ConnectionLoop(conn: c, queue: queue, tracker: tracker, sseHandler: sseHandler, handler: handler)
                tracker.add(loop)
                loop.start()
            }
            l.start(queue: queue)
            listener = l
        } catch { lastError = error.localizedDescription }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isReady = false
        let tracker = self.tracker
        queue.async { tracker.closeAll() }
    }

    /// Retains active keep-alive connections strictly on `queue` until each closes or the listener stops.
    private final class ConnectionTracker: @unchecked Sendable {
        private var loops: [ObjectIdentifier: ConnectionLoop] = [:]

        func add(_ loop: ConnectionLoop) {
            loops[ObjectIdentifier(loop)] = loop
        }

        func remove(_ loop: ConnectionLoop) {
            loops.removeValue(forKey: ObjectIdentifier(loop))
        }

        func closeAll() {
            let current = Array(loops.values)
            loops.removeAll()
            for loop in current { loop.closeNow() }
        }
    }

    /// Per-connection state mutated strictly on `queue`.
    private final class ConnectionLoop: @unchecked Sendable {
        let conn: NWConnection
        let queue: DispatchQueue
        let tracker: ConnectionTracker
        let sseHandler: SSEHandler?
        let handler: Handler
        var buffer = Data()
        var closed = false
        var idleTimer: DispatchWorkItem?
        var sseKeepaliveTimer: DispatchSourceTimer?
        var sseCleanup: (@Sendable () -> Void)?
        var peerDone = false

        init(conn: NWConnection, queue: DispatchQueue, tracker: ConnectionTracker, sseHandler: SSEHandler?, handler: @escaping Handler) {
            self.conn = conn
            self.queue = queue
            self.tracker = tracker
            self.sseHandler = sseHandler
            self.handler = handler
        }

        func start() {
            conn.start(queue: queue)
            resetIdleTimer()
            readMore()
        }

        private func resetIdleTimer() {
            idleTimer?.cancel()
            guard !closed else { return }
            let item = DispatchWorkItem { [weak self] in
                self?.closeNow()
            }
            idleTimer = item
            queue.asyncAfter(deadline: .now() + HTTPListener.idleTimeoutSeconds, execute: item)
        }

        func closeNow() {
            guard !closed else { return }
            closed = true
            idleTimer?.cancel()
            idleTimer = nil
            sseKeepaliveTimer?.cancel()
            sseKeepaliveTimer = nil
            let cleanup = sseCleanup
            sseCleanup = nil
            cleanup?()
            tracker.remove(self)
            conn.cancel()
        }

        private func readMore() {
            guard !closed else { return }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
                guard let self, !self.closed else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.resetIdleTimer()
                }
                if done { self.peerDone = true }
                if error != nil && self.buffer.isEmpty {
                    self.closeNow()
                    return
                }
                self.drainBuffer()
            }
        }

        private func drainBuffer() {
            guard !closed else { return }
            switch HTTPRequest.parse(buffer) {
            case .invalid:
                let resp = HTTPResponse.json(400, ["error": "bad request"]).serialized(head: false, keepAlive: false)
                sendAndFinish(resp, keepAlive: false)
            case .request(var req, let consumed):
                buffer.removeFirst(consumed)
                buffer = buffer.isEmpty ? Data() : Data(buffer)
                req.peer = ControlPeer.address(of: conn.endpoint)
                let keepAlive = req.wantsKeepAlive && !peerDone
                let head = req.method == "HEAD"
                idleTimer?.cancel()
                if let sseHandler {
                    let sendChunk: @Sendable (Data) -> Void = { [weak self] chunk in
                        guard let self else { return }
                        self.queue.async { [weak self] in
                            guard let self, !self.closed else { return }
                            self.conn.send(content: chunk, contentContext: .defaultMessage, isComplete: false, completion: .contentProcessed { [weak self] err in
                                if err != nil { self?.closeNow() }
                            })
                        }
                    }
                    let closeStream: @Sendable () -> Void = { [weak self] in
                        guard let self else { return }
                        self.queue.async { [weak self] in self?.closeNow() }
                    }
                    if let cleanup = sseHandler(req, sendChunk, closeStream) {
                        self.sseCleanup = cleanup
                        let timer = DispatchSource.makeTimerSource(queue: queue)
                        timer.schedule(deadline: .now() + 15, repeating: 15)
                        timer.setEventHandler { [weak self] in
                            guard let self, !self.closed else { return }
                            sendChunk(Data(": keepalive\n\n".utf8))
                        }
                        self.sseKeepaliveTimer = timer
                        timer.resume()
                        // Watch socket EOF so client disconnects immediately unsubscribe without leaking.
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, err in
                            if done || err != nil { self?.closeNow() }
                        }
                        return
                    }
                }
                Task { [weak self] in
                    guard let self else { return }
                    let response = await self.handler(req)
                    let bytes = response.serialized(head: head, keepAlive: keepAlive)
                    self.queue.async { [weak self] in
                        self?.sendAndFinish(bytes, keepAlive: keepAlive)
                    }
                }
            case .need:
                if peerDone {
                    closeNow()
                } else {
                    readMore()
                }
            }
        }

        private func sendAndFinish(_ bytes: Data, keepAlive: Bool) {
            guard !closed else { return }
            if keepAlive {
                conn.send(content: bytes, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
                    guard let self, !self.closed else { return }
                    if error != nil {
                        self.closeNow()
                        return
                    }
                    self.resetIdleTimer()
                    if !self.buffer.isEmpty {
                        self.drainBuffer()
                    } else if self.peerDone {
                        self.closeNow()
                    } else {
                        self.readMore()
                    }
                })
            } else {
                closed = true
                idleTimer?.cancel()
                idleTimer = nil
                tracker.remove(self)
                let c = conn
                c.send(content: bytes, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    c.cancel()
                })
            }
        }
    }
}

extension ControlPeer {
    /// The connection's remote IP as text (`127.0.0.1`, `::1`, `::ffff:100.64.0.1`), scope id dropped.
    nonisolated static func address(of endpoint: NWEndpoint) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        let raw: String
        switch host {
        case .ipv4(let a): raw = "\(a)"
        case .ipv6(let a): raw = "\(a)"
        case .name(let n, _): raw = n
        @unknown default: return nil
        }
        return raw.split(separator: "%", maxSplits: 1).first.map(String.init)
    }
}
