import UIKit
import XCTest
@testable import OPad

/// The gesture recorder: off until the Control API turns it on, read back over it, and never a key.
@MainActor final class GestureDebugLogTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gestures-" + UUID().uuidString, isDirectory: true)
        GestureDebugLog.setEnabled(false)
    }
    override func tearDown() { GestureDebugLog.setEnabled(false); try? FileManager.default.removeItem(at: dir) }

    func testTheControlAPITurnsItOnReadsItBackAndTurnsItOff() async throws {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(ControlController.settingsSnapshot(wm: wm)["gestureLog"] as? Bool, false)
        GestureDebugLog.note("nothing while it is off")
        let get = try ControlAction.parse(.gestures, method: "GET", query: "", body: Data()).get()
        var reply = await wm.control.drive(get)
        XCTAssertEqual(reply.body["enabled"] as? Bool, false)
        XCTAssertFalse((reply.body["lines"] as? [String] ?? []).contains { $0.contains("nothing while") })

        let on = try ControlSettingsPatch.parse(["gestureLog": true]).get()
        XCTAssertEqual(ControlController.patchSettings(wm: wm, patch: on).status, 200)
        XCTAssertEqual(ControlController.settingsSnapshot(wm: wm)["gestureLog"] as? Bool, true)
        GestureDebugLog.note("pan phase=began touches=0 dx=1 dy=2")
        reply = await wm.control.drive(get)
        XCTAssertEqual(reply.body["enabled"] as? Bool, true)
        XCTAssertTrue(try XCTUnwrap((reply.body["lines"] as? [String])?.last).hasSuffix("pan phase=began touches=0 dx=1 dy=2"))

        let off = try ControlSettingsPatch.parse(["gestureLog": false]).get()
        XCTAssertEqual(ControlController.patchSettings(wm: wm, patch: off).status, 200)
        let count = GestureDebugLog.lines.count
        GestureDebugLog.note("nothing"); XCTAssertEqual(GestureDebugLog.lines.count, count)
        XCTAssertEqual(ControlRoute.gestures.access(for: "GET"), .read)
    }

    func testItRecordsTouchScrollHoverAndTransformAndNeverPresses() {
        XCTAssertEqual([UIEvent.EventType.touches, .scroll, .hover, .transform].map { GestureDebugLog.kind(of: $0) }, ["touches", "scroll", "hover", "transform"])
        XCTAssertEqual(UIEvent.EventType.hover.rawValue, 11); XCTAssertEqual(UIEvent.EventType.transform.rawValue, 14)
        for type in [UIEvent.EventType.presses, .motion, .remoteControl] { XCTAssertNil(GestureDebugLog.kind(of: type)) }
    }
}
