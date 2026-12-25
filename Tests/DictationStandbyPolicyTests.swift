import XCTest

final class DictationStandbyPolicyTests: XCTestCase {
    func testInstantDictationIsOnByDefault() {
        XCTAssertTrue(DictationStandbyPolicy.instantDefault)
    }

    func testWithInstantOffOnlyARealDictationMayWarmTheMicrophone() {
        XCTAssertFalse(DictationStandbyPolicy.mayWarm(instant: false, armedByUse: false))
        XCTAssertTrue(DictationStandbyPolicy.mayWarm(instant: false, armedByUse: true))
        XCTAssertTrue(DictationStandbyPolicy.mayWarm(instant: true, armedByUse: false))
    }

    func testTypingKeepsTheMicrophoneWarmOnlyWithInstantOn() {
        XCTAssertFalse(DictationStandbyPolicy.keystrokeKeepsWarm(instant: false))
        XCTAssertTrue(DictationStandbyPolicy.keystrokeKeepsWarm(instant: true))
    }

    func testAKeyDownOpensAClosedMicrophoneOnlyWithInstantOn() {
        XCTAssertFalse(DictationStandbyPolicy.primeMayOpenMic(instant: false), "Ctrl+C must not flash the orange dot")
        XCTAssertTrue(DictationStandbyPolicy.primeMayOpenMic(instant: true))
    }

    func testTheAfterUseWindowIsShortAndTheInstantWindowIsMinutes() {
        XCTAssertEqual(DictationStandbyPolicy.idleTimeout(instant: false), 18)
        XCTAssertEqual(DictationStandbyPolicy.idleTimeout(instant: true), 180)
        XCTAssertLessThan(DictationStandbyPolicy.afterUseIdle, DictationStandbyPolicy.instantIdle)
    }

    func testMusicInAnotherAppKeepsTheInstantMicOpenPastTheIdleTimeout() {
        XCTAssertTrue(DictationStandbyPolicy.staysWarmWhenIdle(instant: true, otherAudioPlaying: true))
        XCTAssertFalse(DictationStandbyPolicy.staysWarmWhenIdle(instant: true, otherAudioPlaying: false))
        XCTAssertFalse(DictationStandbyPolicy.staysWarmWhenIdle(instant: false, otherAudioPlaying: true), "Instant off still closes the mic")
    }
}
