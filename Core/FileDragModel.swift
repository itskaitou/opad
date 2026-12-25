import CoreGraphics
import Foundation

/// A file dragged out of the web file picker's tile onto another tile (`opadFileDrag`, docs/WEB-FILE-PICKER.md): the
/// messages, which tile takes the drop, and the way between page and window coordinates.
enum FileDragModel {
    enum Phase: String, Sendable { case start, move, end }

    struct Message: Equatable, Sendable {
        var phase: Phase
        /// Always there on `start`.
        var file: WebFilePicker.RemoteFileDescriptor?
        /// The pointer in the sending page's viewport (CSS pixels). It may lie outside the page.
        var point: CGPoint
        var cancelled = false
    }

    /// Nil for anything unusable. An `end` without a usable point still ends the drag, as a cancelled one.
    static func parse(_ body: Any, base: URL? = nil) -> Message? {
        guard let dict = body as? [String: Any], let phase = (dict["phase"] as? String).flatMap(Phase.init) else { return nil }
        let point = number(dict["x"]).flatMap { x in number(dict["y"]).map { CGPoint(x: x, y: $0) } }
        let file = dict["file"].flatMap { WebFilePicker.parseDescriptor($0, base: base) }
        switch phase {
        case .start:
            guard let point, let file else { return nil }
            return Message(phase: .start, file: file, point: point)
        case .move:
            return point.map { Message(phase: .move, point: $0) }
        case .end:
            return Message(phase: .end, file: file, point: point ?? .zero, cancelled: point == nil || dict["cancelled"] as? Bool ?? false)
        }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = (value as? NSNumber)?.doubleValue, value.isFinite, abs(value) < 1e6 else { return nil }
        return value
    }

    // MARK: Where it lands

    /// A tile on screen, in window points.
    struct Region: Equatable {
        var id: UUID
        var frame: CGRect
        var kind: TileKind
        /// Higher is nearer the user.
        var z: Double = 0
    }

    static func takesFiles(_ kind: TileKind) -> Bool { kind == .web || kind.isTerminalSurface }

    /// The tile a drop at `point` goes to: the topmost one there, if it takes files and is not the one dragged from.
    /// A window lying over another keeps the drop from the one below.
    static func target(at point: CGPoint, in regions: [Region], source: UUID) -> Region? {
        guard let top = regions.filter({ $0.frame.contains(point) }).max(by: { $0.z < $1.z }),
              top.id != source, takesFiles(top.kind) else { return nil }
        return top
    }

    /// A window point in a page's viewport, in CSS pixels. `origin` is the page's top-left in the window.
    static func viewportPoint(_ point: CGPoint, origin: CGPoint, zoom: CGFloat) -> CGPoint {
        let zoom = max(0.25, zoom)
        return CGPoint(x: (point.x - origin.x) / zoom, y: (point.y - origin.y) / zoom)
    }

    /// The other way: a page's viewport point in the window.
    static func windowPoint(_ point: CGPoint, origin: CGPoint, zoom: CGFloat) -> CGPoint {
        let zoom = max(0.25, zoom)
        return CGPoint(x: origin.x + point.x * zoom, y: origin.y + point.y * zoom)
    }
}
