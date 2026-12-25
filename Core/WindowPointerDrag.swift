import CoreGraphics
import Foundation

/// Hyprland muscle memory (`SUPER + mouse:272` move/rearrange, `SUPER + mouse:273` corner resize):
/// works across Dwindle tiled tiles, Scrolling columns, Floating windows, and Pop-outs.
enum WindowDragAction: Equatable {
    case move
    case resize(FloatingLayout.Edge)
}

enum TileDropZone: Equatable {
    case swap
    case splitLeft
    case splitRight
    case splitTop
    case splitBottom
}

struct TileDropPreview: Equatable {
    let targetTileID: UUID
    let zone: TileDropZone
    let previewRect: CGRect
}

struct SmartSplitAxisTarget: Equatable {
    let splitID: UUID
    let startRatio: Double
    let span: CGFloat
}

struct SmartResizeTargets: Equatable {
    let splitX: SmartSplitAxisTarget?
    let splitY: SmartSplitAxisTarget?
}

enum WindowPointerDrag {
    /// `nil` when the modifier is not held, so ordinary drags and taps pass through to the window content.
    static func action(modifier: Bool, shift: Bool, secondaryButton: Bool, start: CGPoint, in frame: CGRect) -> WindowDragAction? {
        guard modifier else { return nil }
        return (shift || secondaryButton) ? .resize(nearestCorner(of: start, in: frame)) : .move
    }

    /// The corner of the quadrant containing `point` (centre ties go to the bottom-right, the stock grip).
    static func nearestCorner(of point: CGPoint, in frame: CGRect) -> FloatingLayout.Edge {
        let left = point.x < frame.midX, top = point.y < frame.midY
        switch (left, top) {
        case (true, true): return .topLeft
        case (false, true): return .topRight
        case (true, false): return .bottomLeft
        case (false, false): return .bottomRight
        }
    }

    /// Top-most window whose frame (titlebar included) contains `point`. `windows` is back to front.
    static func hit(_ point: CGPoint, windows: [(id: UUID, frame: CGRect)]) -> UUID? {
        windows.last { $0.frame.union(FloatingLayout.titlebar(of: $0.frame)).contains(point) }?.id
    }

    /// Top-most tiled or floating window hit test (without titlebar inflation for tiled windows).
    static func hitAny(_ point: CGPoint, tiled: [(id: UUID, frame: CGRect)], floating: [(id: UUID, frame: CGRect)]) -> (id: UUID, isFloating: Bool, frame: CGRect)? {
        if let f = floating.last(where: { $0.frame.union(FloatingLayout.titlebar(of: $0.frame)).contains(point) }) {
            return (f.id, true, f.frame)
        }
        if let t = tiled.last(where: { $0.frame.contains(point) }) {
            return (t.id, false, t.frame)
        }
        return nil
    }

    static func frame(_ action: WindowDragAction, from start: CGRect, translation: CGSize, in area: CGRect) -> CGRect {
        switch action {
        case .move: return FloatingLayout.moved(start, by: translation, in: area)
        case let .resize(edge): return FloatingLayout.resized(start, edge: edge, by: translation, in: area)
        }
    }

    /// 5-zone Hyprland drop classification: center 50% box -> `.swap`, outer quadrants -> nearest edge split.
    static func classifyDropZone(at point: CGPoint, in rect: CGRect) -> TileDropZone {
        let w = max(rect.width, 1), h = max(rect.height, 1)
        let u = min(1, max(0, (point.x - rect.minX) / w))
        let v = min(1, max(0, (point.y - rect.minY) / h))
        if u >= 0.25 && u <= 0.75 && v >= 0.25 && v <= 0.75 {
            return .swap
        }
        let dl = u, dr = 1 - u, dt = v, db = 1 - v
        let m = min(min(dl, dr), min(dt, db))
        if abs(m - dl) < 1e-6 { return .splitLeft }
        if abs(m - dr) < 1e-6 { return .splitRight }
        if abs(m - dt) < 1e-6 { return .splitTop }
        return .splitBottom
    }

    static func dropPreviewRect(for target: CGRect, zone: TileDropZone, gap: CGFloat = ShellGeometry.innerGap) -> CGRect {
        switch zone {
        case .swap:
            return target
        case .splitLeft:
            let parts = Node.parts(target, .columns, 0.5, gap)
            return parts.0
        case .splitRight:
            let parts = Node.parts(target, .columns, 0.5, gap)
            return parts.1
        case .splitTop:
            let parts = Node.parts(target, .rows, 0.5, gap)
            return parts.0
        case .splitBottom:
            let parts = Node.parts(target, .rows, 0.5, gap)
            return parts.1
        }
    }

    /// Computes live drop preview over tiled `frames` (excluding `draggedID`).
    /// Dry-runs reparenting and degrades edge splits to `.swap` if any leaf would drop below 160x100.
    static func dropPreview(
        draggedID: UUID,
        at point: CGPoint,
        in root: Node,
        bounds: CGRect,
        frames: [(Tile, CGRect)]
    ) -> TileDropPreview? {
        guard let (targetTile, targetRect) = frames.first(where: { $0.0.id != draggedID && $0.1.contains(point) }) else {
            return nil
        }
        var zone = classifyDropZone(at: point, in: targetRect)
        if zone != .swap {
            if let cand = root.reparenting(draggedID, onto: targetTile.id, zone: zone, in: bounds, allowSwapFallback: false) {
                let ok = cand.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy {
                    $0.1.width >= FloatingLayout.minSize.width && $0.1.height >= FloatingLayout.minSize.height
                }
                if !ok { zone = .swap }
            } else {
                zone = .swap
            }
        }
        return TileDropPreview(
            targetTileID: targetTile.id,
            zone: zone,
            previewRect: dropPreviewRect(for: targetRect, zone: zone)
        )
    }

    /// Hyprland `smart_resizing = true`: resolves up to 2 ancestor splits (Columns + Rows) for `corner`.
    static func smartResizeTargets(
        for tileID: UUID,
        corner: FloatingLayout.Edge,
        in root: Node,
        bounds: CGRect
    ) -> SmartResizeTargets {
        let preferXFirst = (corner == .topRight || corner == .bottomRight || corner == .right)
        let preferYFirst = (corner == .bottomLeft || corner == .bottomRight || corner == .bottom)
        let sx = root.resolveSmartSplit(containing: tileID, axis: .columns, preferInFirst: preferXFirst, in: bounds)
            .map { SmartSplitAxisTarget(splitID: $0.id, startRatio: $0.ratio, span: $0.span) }
        let sy = root.resolveSmartSplit(containing: tileID, axis: .rows, preferInFirst: preferYFirst, in: bounds)
            .map { SmartSplitAxisTarget(splitID: $0.id, startRatio: $0.ratio, span: $0.span) }
        return SmartResizeTargets(splitX: sx, splitY: sy)
    }
}
