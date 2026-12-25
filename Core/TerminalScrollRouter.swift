import CoreGraphics
import Foundation

/// Input channel producing a vertical scroll gesture over a terminal tile.
enum TerminalScrollChannel: Equatable, Sendable {
    /// Trackpad two-finger smooth scroll (`UIScrollTypeMask.continuous`).
    case continuousPointer
    /// Stepped external mouse wheel (`UIScrollTypeMask.discrete`).
    case discretePointer
    /// Direct touchscreen drag (1 or 2 fingers).
    case directTouch(fingers: Int)
}

/// Destination for a scroll gesture over a terminal tile.
enum TerminalScrollRoute: Equatable, Sendable {
    /// Encode and report mouse wheel events (e.g. SGR `\x1b[<64;col;rowM` / `\x1b[<65;col;rowM`).
    case mouseWheel
    /// Translate scroll into Up/Down cursor keys (DEC private mode 1007 Alternate Scroll Mode).
    case alternateCursorKeys
    /// Hand off to native `UIScrollView` scrollback.
    case localScrollback
}

/// Snapshot of terminal modes needed to route scroll gestures without touching UIKit.
struct TerminalScrollState: Equatable, Sendable {
    var allowMouseReporting: Bool
    var mouseTracking: Bool
    var mouseShiftCapture: Bool
    var isAlternateBuffer: Bool
    var alternateScrollMode: Bool
    var cols: Int
    var rows: Int
}

/// Zero-based screen cell coordinate clamped safely to the live terminal grid.
struct TerminalGridCell: Equatable, Sendable {
    var col: Int
    var row: Int
}

/// Pure scroll routing, grid clamping, and SGR wheel encoding for terminal surfaces.
enum TerminalScrollRouter {
    /// Maximum whole wheel reports emitted from a single gesture callback so fast flings stay smooth.
    static let maxLinesPerEvent: Int = 6

    /// Determines where a scroll gesture should be routed given live terminal modes.
    static func route(
        channel: TerminalScrollChannel,
        state: TerminalScrollState,
        shiftHeld: Bool,
        translation: CGPoint = .zero
    ) -> TerminalScrollRoute {
        guard state.allowMouseReporting else { return .localScrollback }
        if shiftHeld && !state.mouseShiftCapture { return .localScrollback }

        switch channel {
        case .directTouch(let fingers):
            if fingers >= 2 {
                // In normal scrollback, 2-finger touch always scrolls local history.
                // In alternate screen (0 rows of local scrollback), vertical 2-finger drag scrolls the TUI,
                // while horizontal 2-finger swipe stays free for workspace switching.
                guard state.isAlternateBuffer, abs(translation.y) >= abs(translation.x) else {
                    return .localScrollback
                }
            }
            if state.mouseTracking { return .mouseWheel }
            if state.isAlternateBuffer && state.alternateScrollMode { return .alternateCursorKeys }
            return .localScrollback

        case .continuousPointer, .discretePointer:
            if state.mouseTracking { return .mouseWheel }
            if state.isAlternateBuffer && state.alternateScrollMode { return .alternateCursorKeys }
            return .localScrollback
        }
    }

    /// True when the program scroll recognizer should claim the gesture instead of letting `UIScrollView` pan.
    /// Captures alternate-screen pointer and touch gestures even when Alternate Scroll Mode (1007) is disabled,
    /// because an alternate buffer has zero lines of local scrollback.
    static func shouldCapture(
        channel: TerminalScrollChannel,
        state: TerminalScrollState,
        shiftHeld: Bool,
        translation: CGPoint = .zero
    ) -> Bool {
        if route(channel: channel, state: state, shiftHeld: shiftHeld, translation: translation) != .localScrollback {
            return true
        }
        guard state.allowMouseReporting, !(shiftHeld && !state.mouseShiftCapture), state.isAlternateBuffer else {
            return false
        }
        switch channel {
        case .continuousPointer, .discretePointer:
            return true
        case .directTouch(let fingers):
            if fingers >= 2 {
                return abs(translation.y) >= abs(translation.x)
            }
            return true
        }
    }

    /// Suppresses accidental vertical wheel ticks during strongly horizontal trackpad swipes
    /// (such as scrolling-strip column panning or Option+two-finger workspace switching).
    static func isStronglyHorizontal(_ translation: CGPoint) -> Bool {
        abs(translation.x) > 4 && abs(translation.x) > abs(translation.y) * 2.0
    }

    /// Maps a point in scroll-view bounds coordinates into a valid zero-based `(col, row)` screen cell.
    /// Subtracts `bounds.origin` so a stale non-zero `contentOffset.y` can never push rows out of bounds,
    /// and clamps points in padding margins or the bottom epsilon strip onto the nearest live cell.
    static func clampedCell(
        point: CGPoint,
        inBounds bounds: CGRect,
        cellSize: CGSize,
        cols: Int,
        rows: Int
    ) -> TerminalGridCell {
        let safeCols = max(1, cols)
        let safeRows = max(1, rows)
        let cellW = max(1, cellSize.width)
        let cellH = max(1, cellSize.height)
        let localX = point.x - bounds.minX
        let localY = point.y - bounds.minY
        let rawCol = Int(floor(localX / cellW))
        let rawRow = Int(floor(localY / cellH))
        return TerminalGridCell(
            col: min(max(0, rawCol), safeCols - 1),
            row: min(max(0, rawRow), safeRows - 1)
        )
    }

    /// Encodes a standard xterm SGR (1006) mouse wheel report (`\x1b[<64;col;rowM` up, `\x1b[<65;col;rowM` down).
    static func sgrWheelBytes(
        up: Bool,
        cell: TerminalGridCell,
        shift: Bool = false,
        meta: Bool = false,
        control: Bool = false
    ) -> [UInt8] {
        var flags = up ? 64 : 65
        if shift { flags |= 4 }
        if meta { flags |= 8 }
        if control { flags |= 16 }
        return Array("\u{1b}[<\(flags);\(cell.col + 1);\(cell.row + 1)M".utf8)
    }
}

/// Accumulates sub-cell vertical travel across continuous trackpad/touch callbacks and emits whole wheel steps.
/// Positive `distance` (fingers moving down under natural scrolling) emits positive lines (wheel up / older content);
/// negative `distance` (fingers moving up) emits negative lines (wheel down / newer content).
struct TerminalScrollAccumulator: Sendable {
    private(set) var remainder: CGFloat = 0
    private var lastRoute: TerminalScrollRoute?

    mutating func reset() {
        remainder = 0
        lastRoute = nil
    }

    mutating func takeLines(
        distance: CGFloat,
        cellHeight: CGFloat,
        isDiscrete: Bool,
        route: TerminalScrollRoute
    ) -> Int {
        guard cellHeight > 0, distance != 0, route != .localScrollback else { return 0 }
        if isDiscrete {
            reset()
            return distance > 0 ? 1 : -1
        }
        if lastRoute != route {
            remainder = 0
            lastRoute = route
        }
        remainder += distance
        let rawLines = Int(remainder / cellHeight)
        guard rawLines != 0 else { return 0 }
        remainder -= CGFloat(rawLines) * cellHeight
        let capped = min(abs(rawLines), TerminalScrollRouter.maxLinesPerEvent)
        return rawLines > 0 ? capped : -capped
    }
}
