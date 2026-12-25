import Foundation
import CoreGraphics

/// High-frequency transient shell state split out of `WindowManager` so 120 Hz workspace drags,
/// pointer drag ghosts, drop previews, OSD updates, and bar notices only invalidate their tiny
/// dedicated overlays instead of all 70+ views observing `WindowManager`.
@MainActor final class ShellTransientState: ObservableObject {
    /// Live 3-finger touchscreen drag offset (pt) of the workspace strip; 0 when no drag is in flight.
    @Published var workspaceDrag: CGFloat = 0
    /// Lifted tile ghost frame during Option+drag pointer moves.
    @Published var pointerDragGhost: WindowManager.PointerDragGhost?
    /// Live drop-zone preview during Option+drag reparenting.
    @Published var tileDropPreview: TileDropPreview?
    /// Edge highlight when dragging a tile toward a connected Wing monitor.
    @Published var wingDragEdgeHighlight: Bool = false
    /// The bar message shown in place of the clock. R22b p-N5: every message clears itself (`BarNotice.lifetime`).
    @Published var notice: String = "" {
        didSet { scheduleNoticeClear() }
    }
    @Published var osd = OSDState()
    @Published var bellToast: String?

    private var noticeClear: Task<Void, Never>?

    private func scheduleNoticeClear() {
        noticeClear?.cancel()
        guard let life = BarNotice.lifetime(for: notice) else { return }
        let shown = notice
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(life))
            guard !Task.isCancelled, let self, self.notice == shown else { return }
            self.notice = ""
        }
    }
}

/// Whether an auto-hidden dock is slid out. Only `DockView` observes it, so the pointer crossing the bottom edge
/// redraws the dock and nothing else.
@MainActor final class DockRevealState: ObservableObject {
    @Published var revealed = false {
        didSet {
        }
    }
}

/// Dedicated store for live per-tile titles/hosts (`OSC 0/2`, web document titles, Files/Notes paths).
/// Kept off `WindowManager` so frequent TUI title/spinner updates and background web-tab title changes
/// never trigger `WindowManager.objectWillChange` across all 70 observing views.
@MainActor final class TileContextStore: ObservableObject {
    @Published private(set) var contexts: [UUID: TileContext] = [:]

    func set(_ context: TileContext?, for id: UUID) {
        if contexts[id] != context {
            contexts[id] = context
        }
    }

    func remove(_ id: UUID) {
        contexts.removeValue(forKey: id)
    }
}
