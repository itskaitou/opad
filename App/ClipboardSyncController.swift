import Combine
import UIKit

/// Keeps the iPad pasteboard in step with a clipboard peer (see `ClipboardSyncClient`). Polls while the app is
/// active, syncs on foreground, and exposes manual push/pull. Loop prevention is by SHA-256 + timestamp.
@MainActor final class ClipboardSyncController: ObservableObject {
    var config = ClipboardSyncConfig() { didSet { if config != oldValue { restart() } } }
    var history: ClipboardHistoryStore?
    var notify: (String, NotificationKind) -> Void = { _, _ in }
    private(set) var state = ClipSyncState()
    @Published private(set) var lastError: String?
    @Published private(set) var lastSyncNote: String?
    private var timer: Timer?
    private var gate = PasteboardChangeGate(current: AppPasteboard.board.changeCount)
    private var observer: NSObjectProtocol?
    private var busy = false
    private var queuedManual: [Mode] = []
    /// Technical facts only (never clip contents): Documents/clipboard-sync.log, last ~200 lines.
    static func log(_ line: String) { ServiceLog.write(line) }
    var isReady: Bool { config.isEnabled && lastError == nil }

    init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.resumeTimerIfNeeded()
                self?.tick(foreground: true)
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pauseTimer() }
        }
        // A copy made inside OPad (Cmd+C, OSC 52, in-app copy) posts this; push right away instead of waiting for the poll.
        observer = NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick(foreground: false) }
        }
    }

    private func pauseTimer() {
        timer?.invalidate(); timer = nil
    }

    private func resumeTimerIfNeeded() {
        guard config.isEnabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: config.poll, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick(foreground: false) }
        }
        timer?.tolerance = min(1.0, config.poll * 0.25)
    }

    private func restart() {
        pauseTimer()
        guard config.isEnabled else { return }
        if UIApplication.shared.applicationState != .background {
            resumeTimerIfNeeded()
        }
        Self.log("started endpoint-host=\(config.endpoint?.host ?? "?") poll=\(config.poll)s")
        tick(foreground: true)
    }

    private func localClipAsync() async -> ClipPayload? {
        let pb = AppPasteboard.board
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if pb.hasImages, let image = pb.image {
            let png = await Task.detached(priority: .utility) { image.pngData() }.value
            if let png { return ClipPayload(kind: .image, data: png, at: now) }
        }
        if pb.hasStrings, let text = pb.string, !text.isEmpty { return ClipPayload(kind: .text, data: Data(text.utf8), at: now) }
        return nil
    }

    enum Mode { case auto, push, pull }
    /// `auto` pulls the peer's latest then pushes a changed local pasteboard; `push` / `pull` are the manual actions.
    func tick(foreground: Bool, mode: Mode = .auto) {
        if mode != .auto, !config.isEnabled { notify(FirstRunAdvice.clipboardNotConfigured, .info); return }
        guard config.isEnabled, UIApplication.shared.applicationState == .active else { return }
        switch ClipboardPollRace.admit(busy: busy, manual: mode != .auto) {
        case .run: break
        case .skip: return
        // Batch B r2 P0-5: a manual push or pull during a poll runs right after it, never silently dropped.
        case .queue: queuedManual = ClipboardPollRace.queued(queuedManual, adding: mode); return
        }
        busy = true
        let client = ClipboardSyncClient(config: config)
        // A dictation paste's own short-lived write (and its restore) is this device's alone: never pushed.
        // Decide and read before the network wait (see ClipboardPollRace): what lands mid-poll is the next poll's.
        let startCount = AppPasteboard.board.changeCount
        let changed = gate.shouldRead(startCount) && !AppPasteboard.transient.contains(startCount)
        // A manual pull takes the same snapshot: a copy the user just made is sent, never replaced (r2 P0-5).
        let shouldReadLocal = mode != .push && changed
        let manual = mode != .auto
        Task { @MainActor in
            defer {
                busy = false
                if !queuedManual.isEmpty { let next = queuedManual.removeFirst(); tick(foreground: false, mode: next) }
            }
            do {
                if mode == .push {
                    guard let out = await localClipAsync() else { notify("Clipboard is empty", .info); return }
                    await send(out, client: client, manual: true, handled: AppPasteboard.board.changeCount); return
                }
                let snapshot = shouldReadLocal ? await localClipAsync() : nil
                // r2 P0-4: a pending local copy goes out first and the peer's clip is never written over it.
                let localPending = snapshot.map { state.shouldSend($0) } ?? false
                var sentLocal = false
                if let out = snapshot, localPending { sentLocal = await send(out, client: client, manual: false, handled: startCount) }
                let remote = try await client.latest()
                let race = ClipboardPollRace.after(startCount: startCount, nowCount: AppPasteboard.board.changeCount,
                                                   localPending: localPending)
                if manual || lastError != nil { Self.log("poll ok remote=\(remote.map { "\($0.kind.rawValue) \($0.data.count)B from \($0.from ?? "?")" } ?? "none")") }
                var applied = false
                if let remote, state.shouldApply(remote), race.applyRemote {
                    apply(remote, manual: manual)   // marks its own write handled
                    applied = true
                } else if mode == .pull {
                    notify(sentLocal ? "Kept your newer copy and sent it" : localPending ? "Kept your newer copy" : "Clipboard already up to date", .info)
                }
                // A copy no peer took stays pending (unhandled) so the next poll sends it, and still never applies over it.
                if !applied, !localPending || sentLocal { gate.markHandled(race.handled) }
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                Self.log("poll failed: \(error.localizedDescription)")
                if manual { notify("Clipboard sync failed: " + error.localizedDescription, .error) }
            }
        }
    }

    @discardableResult
    private func send(_ clip: ClipPayload, client: ClipboardSyncClient, manual: Bool, handled: Int) async -> Bool {
        let peers = await client.peers()
        var sent = 0
        for peer in peers where await client.push(clip, to: peer, source: manual ? .copy : .watcher) { sent += 1 }
        Self.log("push \(clip.kind.rawValue) \(clip.data.count)B to \(sent)/\(peers.count) peers")
        if sent > 0 { state.note(clip); gate.markHandled(handled); lastError = nil; lastSyncNote = "Pushed \(clip.kind.rawValue) (\(clip.data.count) B)" }
        else { lastError = "no peer accepted the clip" }
        if manual { notify(sent > 0 ? "Clipboard sent to \(sent) device\(sent == 1 ? "" : "s")" : "Clipboard push failed", sent > 0 ? .confirmation : .error) }
        return sent > 0
    }

    private func apply(_ clip: ClipPayload, manual: Bool) {
        switch clip.kind {
        case .text:
            guard let text = String(data: clip.data, encoding: .utf8) else { return }
            AppPasteboard.board.string = text
            _ = history?.record(text, source: .pasteboardRead)
        case .image:
            guard let image = UIImage(data: clip.data) else { return }
            AppPasteboard.board.image = image
        }
        Self.log("applied \(clip.kind.rawValue) \(clip.data.count)B from \(clip.from ?? "?")")
        lastSyncNote = "Pulled \(clip.kind.rawValue) (\(clip.data.count) B)" + (clip.from.map { " from " + $0 } ?? "")
        state.note(clip)
        gate.markHandled(AppPasteboard.board.changeCount)
        if manual { notify("Clipboard pulled" + (clip.from.map { " from " + $0 } ?? ""), .confirmation) }
    }

    func pushNow() { tick(foreground: false, mode: .push) }
    func pullNow() { tick(foreground: false, mode: .pull) }
}
