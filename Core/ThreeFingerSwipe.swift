import Foundation

/// Tells a three-finger swipe on the trackpad from three fingers that only rest there, given how many fingers iPadOS counts
/// on each pointer event. There is no direction to read: iPadOS sends the count but leaves the movement at zero.
///
/// When three fingers land there is an event or two, then nothing until they move, and from then on one every frame (8 ms on
/// an iPad Pro). A few in a row at that pace is the swipe. All fingers have to lift before the next one counts.
struct ThreeFingerSwipe {
    /// Two frames at 60 Hz with some slack: events closer than this are one unbroken run.
    static let pace: TimeInterval = 0.036
    static let run = 3
    static let least: TimeInterval = 0.035

    private var landed: TimeInterval?
    private var last: TimeInterval = 0
    private var close = 0
    private var spent = false

    /// True once per swipe.
    mutating func feed(fingers: Int, at time: TimeInterval) -> Bool {
        guard fingers == 3 else {
            landed = nil; close = 0
            // Four or more are iPadOS's own; what is left of them as they lift is not a swipe.
            if fingers == 0 { spent = false } else if fingers > 3 { spent = true }
            return false
        }
        guard !spent else { return false }
        guard let start = landed else { landed = time; last = time; return false }
        close = time - last <= Self.pace ? close + 1 : 0
        last = time
        guard close >= Self.run, time - start >= Self.least else { return false }
        spent = true
        return true
    }
}
