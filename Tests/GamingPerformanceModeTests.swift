import XCTest

final class GamingPerformanceModeTests: XCTestCase {
    func testDetectsGamingTiles() {
        XCTAssertTrue(GamingPerformanceMode.isGamingTile(kind: .gameStream, address: nil))
        XCTAssertTrue(GamingPerformanceMode.isGamingTile(kind: .web, address: "https://play.geforcenow.com/mall/"))
        XCTAssertTrue(GamingPerformanceMode.isGamingTile(kind: .web, address: "https://play.xbox.com/"))
        XCTAssertTrue(GamingPerformanceMode.isGamingTile(kind: .web, address: "https://www.xbox.com/en-US/play/games/halo"))
        XCTAssertTrue(GamingPerformanceMode.isGamingTile(kind: .web, address: nil, liveURL: URL(string: "https://play.xbox.com/launch")))
        XCTAssertTrue(GamingPerformanceMode.isGamingTile(kind: .web, address: "file:///var/mobile/Documents/Games/vibes/neon/index.html"))

        XCTAssertFalse(GamingPerformanceMode.isGamingTile(kind: .terminal, address: nil))
        XCTAssertFalse(GamingPerformanceMode.isGamingTile(kind: .notes, address: nil))
        XCTAssertFalse(GamingPerformanceMode.isGamingTile(kind: .web, address: "https://github.com/itskaitou/opad"))
    }

    func testShouldQuietBackground() {
        XCTAssertFalse(GamingPerformanceMode.shouldQuietBackground(enabled: false, pointerLocked: true, focusedIsGaming: true))
        XCTAssertFalse(GamingPerformanceMode.shouldQuietBackground(enabled: true, pointerLocked: false, focusedIsGaming: false))
        XCTAssertTrue(GamingPerformanceMode.shouldQuietBackground(enabled: true, pointerLocked: true, focusedIsGaming: false))
        XCTAssertTrue(GamingPerformanceMode.shouldQuietBackground(enabled: true, pointerLocked: false, focusedIsGaming: true))
    }

    func testThermalStateLabels() {
        XCTAssertEqual(GamingPerformanceMode.thermalStateLabel(.nominal), "nominal")
        XCTAssertEqual(GamingPerformanceMode.thermalStateLabel(.fair), "fair")
        XCTAssertEqual(GamingPerformanceMode.thermalStateLabel(.serious), "serious")
        XCTAssertEqual(GamingPerformanceMode.thermalStateLabel(.critical), "critical")
    }

    func testDefaultsPersistence() {
        let suite = "opad.test.gamingQuiet.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(GamingPerformanceMode.isEnabled(defaults: defaults))
        GamingPerformanceMode.setEnabled(false, defaults: defaults)
        XCTAssertFalse(GamingPerformanceMode.isEnabled(defaults: defaults))
    }
}
