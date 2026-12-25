import XCTest

final class ThreeFingerSwipeTests: XCTestCase {
    /// Feeds one touch: three fingers at these milliseconds, then lifting. Returns when it counted.
    private func swipe(_ s: inout ThreeFingerSwipe, _ ms: [Double], from start: Double = 0, lift: [Int] = [2, 1, 0]) -> [Double] {
        var hits: [Double] = []
        for n in [1, 2] where s.feed(fingers: n, at: start - 0.01) { XCTFail("counted before three") }
        for t in ms where s.feed(fingers: 3, at: start + t / 1000) { hits.append(t) }
        for n in lift where s.feed(fingers: n, at: start + (ms.last ?? 0) / 1000 + 0.008) { XCTFail("counted while lifting") }
        return hits
    }

    /// Timed on an iPad Pro, iPadOS 26.3, in Guided Access: quick ones, slow ones, and one already moving as it landed.
    func testRecordedSwipesCountOnceEach() {
        let recorded: [([Double], Double)] = [
            ([0, 63, 67, 75, 84, 92, 100, 109, 117, 125, 134, 142, 150], 84),
            ([0, 85, 92, 110, 117, 125, 133, 142, 150, 158, 168], 117),
            ([0, 151, 202, 209, 217, 225, 234, 242, 250, 259, 267, 275, 284, 292], 225),
            ([0, 6, 15, 23, 33, 40, 49, 56, 65, 73, 81, 98, 106, 115], 40),
            ([0, 209, 217, 225, 233, 242, 250, 258, 267, 275, 283, 292, 300, 308], 233),
            ([0, 42, 51, 93, 100, 108, 117, 125, 133, 142, 150, 158, 167, 175], 117)
        ]
        var s = ThreeFingerSwipe()
        for (i, (ms, at)) in recorded.enumerated() { XCTAssertEqual(swipe(&s, ms, from: Double(i * 2 + 1)), [at], "swipe \(i)") }
    }
    func testRestingFingersDoNotCount() {
        var s = ThreeFingerSwipe()
        XCTAssertEqual(swipe(&s, [0]), [])
        XCTAssertEqual(swipe(&s, [0, 60], from: 1), [])
        XCTAssertEqual(swipe(&s, [0, 8, 400, 900, 908, 1500], from: 2), [])
    }
    func testAtSixtyFramesASecond() {
        var s = ThreeFingerSwipe()
        XCTAssertEqual(swipe(&s, [0, 90, 107, 123, 140, 157]), [140])
    }
    func testAFingerThatComesBackDoesNotCountTwice() {
        var s = ThreeFingerSwipe()
        let ms: [Double] = [0, 8, 16, 24, 32, 40, 48]
        XCTAssertEqual(swipe(&s, ms, lift: [2]), [40])
        XCTAssertEqual(swipe(&s, ms, from: 0.2), [])
        XCTAssertEqual(swipe(&s, ms, from: 1), [40])
    }
    func testFourFingersAreNotASwipe() {
        var s = ThreeFingerSwipe()
        XCTAssertFalse(s.feed(fingers: 4, at: 0))
        XCTAssertEqual(swipe(&s, [10, 18, 26, 34, 42, 50, 58, 66]), [])
        XCTAssertEqual(swipe(&s, [0, 8, 16, 24, 32, 40, 48], from: 1), [40])
    }
}
