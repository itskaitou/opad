import XCTest

/// `opadFileDrag`: its messages, the tile a drop goes to, and page to window coordinates and back.
final class FileDragTests: XCTestCase {
    private let base = URL(string: "https://files.example.org/")!
    private let file: [String: Any] = ["url": "/raw/clip.mp4", "name": "clip.mp4", "mime": "video/mp4", "size": 19_000_000]

    func testStartMoveAndEnd() throws {
        let start = try XCTUnwrap(FileDragModel.parse(["phase": "start", "file": file, "x": 12.5, "y": 40], base: base))
        XCTAssertEqual(start.phase, .start)
        XCTAssertEqual(start.file?.url, "https://files.example.org/raw/clip.mp4")
        XCTAssertEqual(start.file?.size, 19_000_000)
        XCTAssertEqual(start.point, CGPoint(x: 12.5, y: 40))
        XCTAssertEqual(FileDragModel.parse(["phase": "move", "x": -30, "y": 900]), .init(phase: .move, point: CGPoint(x: -30, y: 900)))
        XCTAssertEqual(FileDragModel.parse(["phase": "end", "x": 1, "y": 2]), .init(phase: .end, point: CGPoint(x: 1, y: 2)))
        XCTAssertEqual(FileDragModel.parse(["phase": "end", "x": 1, "y": 2, "cancelled": false])?.cancelled, false)
        XCTAssertEqual(FileDragModel.parse(["phase": "end", "x": 1, "y": 2, "cancelled": true])?.cancelled, true)
        XCTAssertEqual(FileDragModel.parse(["phase": "end", "x": 1, "y": 2, "file": file], base: base)?.file?.name, "clip.mp4")
    }

    func testUnusableMessages() {
        XCTAssertNil(FileDragModel.parse("start"))
        XCTAssertNil(FileDragModel.parse(["phase": "hover", "x": 1, "y": 2]))
        XCTAssertNil(FileDragModel.parse(["phase": "start", "x": 1, "y": 2]), "a start names its file")
        XCTAssertNil(FileDragModel.parse(["phase": "start", "x": 1, "y": 2, "file": ["url": "http://files.example.org/x"]]), "plain HTTP elsewhere")
        XCTAssertNil(FileDragModel.parse(["phase": "start", "file": file, "x": 1], base: base))
        XCTAssertNil(FileDragModel.parse(["phase": "move", "x": Double.nan, "y": 2]))
        XCTAssertNil(FileDragModel.parse(["phase": "move", "x": "1", "y": 2]))
        // A broken end must not leave the file hanging under the pointer.
        XCTAssertEqual(FileDragModel.parse(["phase": "end"])?.cancelled, true)
    }

    // MARK: The tile

    private let source = UUID(), page = UUID(), terminal = UUID()
    private var tiles: [FileDragModel.Region] {
        [.init(id: source, frame: CGRect(x: 0, y: 30, width: 500, height: 700), kind: .web),
         .init(id: page, frame: CGRect(x: 510, y: 30, width: 500, height: 340), kind: .web),
         .init(id: terminal, frame: CGRect(x: 510, y: 380, width: 500, height: 350), kind: .terminal)]
    }
    private func hit(_ x: Double, _ y: Double, _ regions: [FileDragModel.Region]) -> UUID? {
        FileDragModel.target(at: CGPoint(x: x, y: y), in: regions, source: source)?.id
    }

    func testTheTileUnderThePointerTakesTheDropNeverTheSource() {
        XCTAssertNil(hit(250, 300, tiles))
        XCTAssertEqual(hit(600, 100, tiles), page)
        XCTAssertEqual(hit(600, 500, tiles), terminal)
        XCTAssertNil(hit(505, 100, tiles), "the gap")
        XCTAssertNil(hit(600, 10, tiles), "the bar")
        XCTAssertEqual(hit(600, 500, [.init(id: terminal, frame: tiles[2].frame, kind: .codex)]), terminal)
    }

    func testAWindowOnTopKeepsTheDropFromTheOneBelow() {
        let notes = FileDragModel.Region(id: UUID(), frame: CGRect(x: 550, y: 50, width: 200, height: 200), kind: .notes, z: 2)
        XCTAssertNil(hit(600, 100, [notes] + tiles), "notes take no files")
        XCTAssertEqual(hit(900, 100, [notes] + tiles), page)
        var floating = tiles
        floating[0] = .init(id: source, frame: CGRect(x: 400, y: 50, width: 300, height: 300), kind: .web, z: 3)
        XCTAssertNil(hit(600, 100, floating), "back on the source, above the page")
    }

    // MARK: Coordinates

    func testViewportPointsFollowTheZoom() {
        let origin = CGPoint(x: 512, y: 64)
        XCTAssertEqual(FileDragModel.viewportPoint(CGPoint(x: 612, y: 264), origin: origin, zoom: 1), CGPoint(x: 100, y: 200))
        XCTAssertEqual(FileDragModel.viewportPoint(CGPoint(x: 612, y: 264), origin: origin, zoom: 2), CGPoint(x: 50, y: 100))
        XCTAssertEqual(FileDragModel.viewportPoint(CGPoint(x: 612, y: 264), origin: origin, zoom: 0), CGPoint(x: 400, y: 800), "never divides by zero")
        for zoom in [0.5, 1, 1.25, 3] as [CGFloat] {
            let there = FileDragModel.windowPoint(CGPoint(x: 80, y: 40), origin: origin, zoom: zoom)
            let back = FileDragModel.viewportPoint(there, origin: origin, zoom: zoom)
            XCTAssertEqual(back.x, 80, accuracy: 0.001)
            XCTAssertEqual(back.y, 40, accuracy: 0.001)
        }
    }
}
