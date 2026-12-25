import CoreGraphics
import Foundation

/// Opt-in live co-pilot HUD snapshot (strictly click-through on live ShellView; NEVER shown for `opad-ctl bg`).
struct CoPilotHUDState: Equatable, Sendable {
    var visible: Bool = false
    var runId: String? = nil
    var label: String = ""
    var tapPoint: CGPoint? = nil
    var rippleSeq: UInt64 = 0
    var spotlightRect: CGRect? = nil
}

/// Shared DisplayFrameFence & hardware input preemption (`input.nack`).
///
/// Invariants:
/// 1. Every state, screen, and event payload reports the monotonic `frameEpoch`.
/// 2. Mutating actions supplying `expectedFrameEpoch < currentFrameEpoch` are rejected with HTTP 409 (`stale_frame_epoch`).
/// 3. Live co-pilot runs register `activeLiveRunId`. Any physical touch, mouse, or keyboard input immediately
///    cancels `activeLiveRunId`, bumps `frameEpoch`, and emits SSE `event: input.nack` (HTTP 409 to subsequent calls).
/// 4. Background `bg:<session>` runs NEVER register as `activeLiveRunId` and are NEVER preempted by foreground physical input.
final class DisplayFrameFence: @unchecked Sendable {
    static let shared = DisplayFrameFence(dirtyTracker: .shared)

    enum PreemptSource: String, Sendable {
        case touch
        case mouse
        case keyboard
    }

    private struct PreemptRecord {
        let runId: String
        let source: String
        let frameEpoch: UInt64
    }

    let dirtyTracker: ControlDirtyTracker
    private let lock = NSLock()
    private var _activeLiveRunId: String? = nil
    private var _activeLiveHudEnabled: Bool = false
    private var preempted: [String: PreemptRecord] = [:]
    private var preemptOrder: [String] = []
    private let maxPreemptHistory = 64

    /// Optional main-actor hook invoked when a live run is preempted so the live HUD dismisses immediately.
    var onLivePreempted: (@Sendable (_ runId: String, _ source: String, _ frameEpoch: UInt64) -> Void)?

    init(dirtyTracker: ControlDirtyTracker = ControlDirtyTracker()) {
        self.dirtyTracker = dirtyTracker
    }

    var currentFrameEpoch: UInt64 {
        dirtyTracker.frameEpoch
    }

    var activeLiveRunId: String? {
        lock.lock()
        defer { lock.unlock() }
        return _activeLiveRunId
    }

    var activeLiveHudEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _activeLiveRunId != nil && _activeLiveHudEnabled
    }

    @discardableResult
    func beginLiveRun(runId: String, hudEnabled: Bool = false) -> UInt64 {
        lock.lock()
        _activeLiveRunId = runId
        _activeLiveHudEnabled = hudEnabled
        preempted.removeValue(forKey: runId)
        lock.unlock()

        let epoch = dirtyTracker.frameEpoch
        let gen = dirtyTracker.dirtyGen(for: ControlScope.live)
        dirtyTracker.eventHub.publish(
            event: "copilot",
            scope: ControlScope.live,
            dirtyGen: gen,
            frameEpoch: epoch,
            reason: "run_started",
            runId: runId
        )
        return epoch
    }

    func finishLiveRun(runId: String?) {
        let endedId: String?
        lock.lock()
        if let runId {
            if _activeLiveRunId == runId {
                endedId = runId
                _activeLiveRunId = nil
                _activeLiveHudEnabled = false
            } else {
                endedId = nil
            }
        } else {
            endedId = _activeLiveRunId
            _activeLiveRunId = nil
            _activeLiveHudEnabled = false
        }
        lock.unlock()

        if let endedId {
            let epoch = dirtyTracker.frameEpoch
            let gen = dirtyTracker.dirtyGen(for: ControlScope.live)
            dirtyTracker.eventHub.publish(
                event: "copilot",
                scope: ControlScope.live,
                dirtyGen: gen,
                frameEpoch: epoch,
                reason: "run_finished",
                runId: endedId
            )
        }
    }

    /// Called on physical touch, mouse, or keyboard input in foreground `ShellWindow`.
    /// Immediately cancels any active live co-pilot run, bumps `frameEpoch`, and emits `input.nack`.
    /// Never affects `bg:<session>` runs.
    @discardableResult
    func handlePhysicalInput(source: PreemptSource) -> (preemptedRunId: String?, frameEpoch: UInt64) {
        let canceled: String?
        let callback: (@Sendable (String, String, UInt64) -> Void)?

        lock.lock()
        canceled = _activeLiveRunId
        if canceled != nil {
            _activeLiveRunId = nil
            _activeLiveHudEnabled = false
        }
        callback = onLivePreempted
        lock.unlock()

        guard let runId = canceled else {
            // Still bump live dirty/epoch only if needed; keep overhead near zero when no live run is active.
            return (nil, dirtyTracker.frameEpoch)
        }

        let (gen, epoch) = dirtyTracker.markDirty(
            scope: ControlScope.live,
            reason: "physical_input_\(source.rawValue)",
            bumpFrameEpoch: true,
            eventName: "input.nack",
            runId: runId,
            source: source.rawValue
        )
        _ = gen

        lock.lock()
        preempted[runId] = PreemptRecord(runId: runId, source: source.rawValue, frameEpoch: epoch)
        preemptOrder.append(runId)
        if preemptOrder.count > maxPreemptHistory {
            let oldest = preemptOrder.removeFirst()
            preempted.removeValue(forKey: oldest)
        }
        lock.unlock()

        callback?(runId, source.rawValue, epoch)
        return (runId, epoch)
    }

    /// Validates `expectedFrameEpoch` and live `runId` preemption before executing a Control API mutation.
    /// Background sessions (`isBackground == true`) are NEVER preempted by foreground physical input.
    func validateAction(
        expectedFrameEpoch: UInt64?,
        runId: String?,
        isBackground: Bool
    ) -> ControlReply? {
        if !isBackground, let runId, !runId.isEmpty {
            lock.lock()
            let record = preempted[runId]
            lock.unlock()
            if let record {
                return ControlReply(status: 409, body: [
                    "ok": false,
                    "error": "input.nack",
                    "runId": record.runId,
                    "source": record.source,
                    "frameEpoch": record.frameEpoch
                ])
            }
        }
        if let expectedFrameEpoch {
            let current = currentFrameEpoch
            if expectedFrameEpoch < current {
                return ControlReply(status: 409, body: [
                    "ok": false,
                    "error": "stale_frame_epoch",
                    "expectedFrameEpoch": expectedFrameEpoch,
                    "currentFrameEpoch": current
                ])
            }
        }
        return nil
    }
}
