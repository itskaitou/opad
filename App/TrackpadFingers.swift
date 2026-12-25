import UIKit

/// Three fingers on the trackpad open and close Liftoff.
///
/// iPadOS keeps the swipe itself, but every pointer event carries how many fingers are down, in a counter private to UIKit
/// (`-[UIEvent _trackpadFingerDownCount]`, an integer; read on iPadOS 26.3). If an update takes it away, `count` is nil and
/// nothing else changes: Option + D still works. An App Store build could not ship this.
@MainActor enum TrackpadFingers {
    private typealias Getter = @convention(c) (AnyObject, Selector) -> Int
    private static let selector = NSSelectorFromString("_trackpadFingerDownCount")
    private static let getter: Getter? = {
        guard let method = class_getInstanceMethod(UIEvent.self, selector) else { return nil }
        // Anything but a 64 bit integer is not the counter this was written for.
        var type = [CChar](repeating: 0, count: 8)
        method_getReturnType(method, &type, type.count)
        guard let kind = type.first, kind == 0x71 || kind == 0x51 else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)
    }()
    private static var swipe = ThreeFingerSwipe()

    static func count(_ event: UIEvent) -> Int? { getter.map { $0(event, selector) } }

    static func watch(_ event: UIEvent, manager: WindowManager?) {
        guard event.type == .hover || event.type == .scroll, let fingers = count(event) else { return }
        feed(fingers, at: event.timestamp, manager: manager, guided: UIAccessibility.isGuidedAccessEnabled)
    }
    /// Only in Guided Access: outside it iPadOS answers the same swipe by leaving the app.
    static func feed(_ fingers: Int, at time: TimeInterval, manager: WindowManager?, guided: Bool) {
        guard swipe.feed(fingers: fingers, at: time), guided, let manager else { return }
        GestureDebugLog.note("three fingers: Liftoff \(manager.liftoff.isOpen ? "closes" : "opens")")
        manager.liftoff.toggle(manager)
    }
}
