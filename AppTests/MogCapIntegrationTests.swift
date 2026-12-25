import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import OPad

@MainActor
final class MogCapIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mogcap-int-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AppPasteboard.board.items = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
        AppPasteboard.board.items = []
    }

    private func sampleImage(width: Int = 640, height: Int = 360, fill: UIColor = .darkGray) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            fill.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testExportScreenshotProducesSingleSelfContainedPNGWithNotesStripAndITXtAndPNGOnlyClipboard() async throws {
        let base = sampleImage(width: 640, height: 360, fill: UIColor(red: 0.1, green: 0.1, blue: 0.15, alpha: 1))
        let basePNG = try XCTUnwrap(base.pngData())
        let media = CapturedMedia(kind: .image, data: basePNG, width: 640, height: 360, name: "capture-demo.png")

        var session = MogCapReviewSession(mediaWidth: 640, mediaHeight: 360, isVideo: false)
        _ = session.beginNewPin(at: MogCapPoint(x: 0.5, y: 0.5))
        session.saveEditingPin(text: "Check alignment here and make sure this longer comment wraps cleanly inside the bottom notes strip.")
        _ = session.addStroke(
            points: [MogCapPoint(x: 0.15, y: 0.2), MogCapPoint(x: 0.45, y: 0.2)],
            colorIndex: 0
        )

        let receipt = try await MogCapExporter.export(
            media: media,
            baseImage: base,
            session: session,
            documents: dir,
            theme: Theme.current("builtin:tokyo-night"),
            copyToClipboard: true
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.originalMediaURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.annotatedImageURL.path))
        XCTAssertEqual(receipt.annotatedImageURL.lastPathComponent, "capture-demo-ai-note.png")
        XCTAssertEqual(receipt.pinCount, 1)
        XCTAssertEqual(receipt.strokeCount, 1)

        // NO separate .md file written into Documents/Captures!
        let capturesFiles = try FileManager.default.contentsOfDirectory(atPath: receipt.annotatedImageURL.deletingLastPathComponent().path)
        XCTAssertFalse(capturesFiles.contains(where: { $0.hasSuffix(".md") }), "Done must NOT create a separate .md file: \(capturesFiles)")

        // Baked image has exact width 640 and height strictly > 360 because the bottom Notes strip is baked in!
        let bakedUI = try XCTUnwrap(UIImage(data: receipt.annotatedPNG))
        XCTAssertEqual(bakedUI.cgImage?.width, 640)
        XCTAssertGreaterThan(bakedUI.cgImage?.height ?? 0, 360, "Bottom word-wrapped Notes strip must expand PNG height")

        // Lossless PNG iTXt chunk (`mogcap_note`) decodes cleanly from both receipt & saved file on disk.
        let diskPNG = try Data(contentsOf: receipt.annotatedImageURL)
        let extracted = try XCTUnwrap(MogCapPNGMetadata.extractNote(from: diskPNG))
        XCTAssertEqual(extracted.v, 1)
        XCTAssertEqual(extracted.kind, "image")
        XCTAssertEqual(extracted.source, "capture-demo.png")
        XCTAssertEqual(extracted.width, 640)
        XCTAssertEqual(extracted.height, 360)
        XCTAssertEqual(extracted.strokes, 1)
        XCTAssertEqual(extracted.pins.count, 1)
        XCTAssertEqual(extracted.pins[0].n, 1)
        XCTAssertEqual(extracted.pins[0].x, 320)
        XCTAssertEqual(extracted.pins[0].y, 180)
        XCTAssertNil(extracted.pins[0].t)
        XCTAssertTrue(extracted.pins[0].text.hasPrefix("Check alignment here"))

        // Clipboard received ONLY the single self-contained PNG (no plain-text attachment alongside it).
        let pbPNG = try XCTUnwrap(AppPasteboard.board.data(forPasteboardType: UTType.png.identifier))
        XCTAssertEqual(MogCapPNGMetadata.extractNote(from: pbPNG), extracted)
        XCTAssertNil(AppPasteboard.board.string, "Clipboard must hold ONLY the single self-contained PNG")
    }

    func testExportVideoStoryboardBakesPerFrameNotesAndITXtAndPNGOnlyClipboard() async throws {
        let poster = sampleImage(width: 1280, height: 720, fill: UIColor(red: 0.12, green: 0.16, blue: 0.22, alpha: 1))
        let fakeMP4 = Data("fake-mp4-bytes".utf8)
        let media = CapturedMedia(kind: .video, data: fakeMP4, width: 1280, height: 720, name: "recording-test.mp4")

        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: true, durationSec: 12.0)
        session.seek(to: 1.25)
        _ = session.beginNewPin(at: MogCapPoint(x: 0.2, y: 0.3))
        session.saveEditingPin(text: "Frame A note with enough detail to wrap neatly beneath panel 1")

        session.seek(to: 5.5)
        _ = session.addStroke(
            points: [MogCapPoint(x: 0.3, y: 0.4), MogCapPoint(x: 0.7, y: 0.4)],
            colorIndex: 2
        )

        session.seek(to: 9.75)
        _ = session.beginNewPin(at: MogCapPoint(x: 0.8, y: 0.6))
        session.saveEditingPin(text: "Frame C note")

        let receipt = try await MogCapExporter.export(
            media: media,
            baseImage: poster,
            session: session,
            documents: dir,
            theme: Theme.current("builtin:catppuccin"),
            copyToClipboard: true
        )

        XCTAssertEqual(receipt.annotatedImageURL.lastPathComponent, "recording-test-storyboard.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.annotatedImageURL.path))

        // NO separate .md file written!
        let capturesFiles = try FileManager.default.contentsOfDirectory(atPath: receipt.annotatedImageURL.deletingLastPathComponent().path)
        XCTAssertFalse(capturesFiles.contains(where: { $0.hasSuffix(".md") }))

        // 3 moments -> 2 columns × 2 rows of 640 wide; height strictly exceeds bare 2*(360+44) because per-frame notes are baked beneath each panel!
        let sheetImage = try XCTUnwrap(UIImage(data: receipt.annotatedPNG))
        XCTAssertEqual(sheetImage.cgImage?.width, 2 * MogCapContactSheetLayout.frameWidth)
        XCTAssertGreaterThan(
            sheetImage.cgImage?.height ?? 0,
            2 * (MogCapContactSheetLayout.frameHeight + MogCapContactSheetLayout.captionHeight),
            "Per-frame notes strip must be baked directly beneath each storyboard panel"
        )

        // Lossless PNG iTXt metadata round-trips all timestamped video pins.
        let extracted = try XCTUnwrap(MogCapPNGMetadata.extractNote(from: receipt.annotatedPNG))
        XCTAssertEqual(extracted.v, 1)
        XCTAssertEqual(extracted.kind, "video")
        XCTAssertEqual(extracted.source, "recording-test.mp4")
        XCTAssertEqual(extracted.strokes, 1)
        XCTAssertEqual(extracted.pins.count, 2)
        XCTAssertEqual(extracted.pins[0].t, 1.25)
        XCTAssertEqual(extracted.pins[1].t, 9.75)

        // Clipboard has ONLY the single self-contained storyboard PNG.
        XCTAssertNotNil(AppPasteboard.board.data(forPasteboardType: UTType.png.identifier))
        XCTAssertNil(AppPasteboard.board.string)
    }

    func testWindowManagerReviewOpenCopyPathRegionEscapeAndDragProvider() throws {
        let wm = WindowManager(storage: dir)
        let img = sampleImage(width: 200, height: 120)
        let png = try XCTUnwrap(img.pngData())
        let media = CapturedMedia(kind: .image, data: png, width: 200, height: 120, name: "wm-shot.png")

        // Copy Path persists into Documents/Captures and puts path on clipboard.
        let copiedPath = wm.copyCapturePath(for: media)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedPath))
        XCTAssertEqual(AppPasteboard.board.string, copiedPath)

        // Drag provider exposes PNG / image for drag-and-drop into tiles/Folio.
        let provider = wm.dragItemProvider(for: media)
        XCTAssertTrue(provider.canLoadObject(ofClass: UIImage.self))
        XCTAssertEqual(provider.suggestedName, "wm-shot.png")

        // Open AI Note dismisses card and mounts MogCapReviewPresentation.
        wm.showCapture(media)
        XCTAssertNotNil(wm.capturePreview.current)
        wm.openMogCapReview()
        XCTAssertNil(wm.capturePreview.current)
        XCTAssertEqual(wm.mogCap.activeReview?.media.name, "wm-shot.png")

        // Escape closes AI Note cleanly.
        wm.run("escape")
        XCTAssertNil(wm.mogCap.activeReview)

        // Capture region starts region selection, remembers target, and Escape cancels.
        wm.run("capture-region")
        XCTAssertTrue(wm.mogCap.regionSelectionActive)
        XCTAssertEqual(wm.mogCap.memory.target, .region)
        wm.run("escape")
        XCTAssertFalse(wm.mogCap.regionSelectionActive)
    }

    func testMogCapReviewViewRendersAcrossStockOmarchyThemesAndMogNetMode() throws {
        let wm = WindowManager(storage: dir)
        defer { wm.mogCap.setStyle(.omarchy) }
        let img = sampleImage(width: 320, height: 180)
        let png = try XCTUnwrap(img.pngData())
        let media = CapturedMedia(kind: .image, data: png, width: 320, height: 180, name: "theme-test.png")
        let pres = MogCapReviewPresentation(
            media: media,
            initialImage: img,
            videoURL: nil,
            durationSec: 0,
            mediaWidth: 320,
            mediaHeight: 180
        )

        let builtIns = Theme.all.filter { $0.id.hasPrefix("builtin:") }
        XCTAssertEqual(builtIns.count, 26)
        for theme in builtIns {
            // Verify WCAG legibility across all 26 stock themes in default .omarchy mode.
            let resolved = theme.mogCapPalette(style: .omarchy)
            XCTAssertGreaterThanOrEqual(resolved.hi.contrastRatio(against: resolved.bg), 5.2, "Theme \(theme.id) hi contrast")
            XCTAssertGreaterThanOrEqual(resolved.soft.contrastRatio(against: resolved.bg), 5.6, "Theme \(theme.id) soft contrast")

            wm.mogCap.setStyle(.omarchy)
            let host = UIHostingController(rootView: MogCapReviewView(wm: wm, presentation: pres, theme: theme))
            let size = host.sizeThatFits(in: CGSize(width: 1194, height: 834))
            XCTAssertGreaterThan(size.width, 0, "Theme \(theme.id) failed to size in Omarchy mode")
            XCTAssertGreaterThan(size.height, 0, "Theme \(theme.id) failed to size in Omarchy mode")
        }

        // Verify optional MogNet mode sizes cleanly too.
        wm.mogCap.setStyle(.mognet)
        let mogHost = UIHostingController(rootView: MogCapReviewView(wm: wm, presentation: pres, theme: Theme.current("builtin:tokyo-night")))
        let mogSize = mogHost.sizeThatFits(in: CGSize(width: 1194, height: 834))
        XCTAssertGreaterThan(mogSize.width, 0)
        XCTAssertGreaterThan(mogSize.height, 0)
    }

    func testAgentSwitchableMogCapStyleViaControlSettingsAndShellActions() throws {
        let wm = WindowManager(storage: dir)
        defer {
            wm.mogCap.setStyle(.omarchy)
            wm.mogCap.setMogNetPalette(.pistachio)
            wm.mogCap.setHotkey(.defaultHotkey)
        }
        wm.mogCap.setStyle(.omarchy)
        wm.mogCap.setMogNetPalette(.pistachio)

        // Default snapshot exposes mogCapStyle = "omarchy" and mogCapPalette = "pistachio"
        XCTAssertEqual(ControlController.settingsSnapshot(wm: wm)[ControlSettingKey.mogCapStyle.rawValue] as? String, "omarchy")
        XCTAssertEqual(ControlController.settingsSnapshot(wm: wm)[ControlSettingKey.mogCapPalette.rawValue] as? String, "pistachio")

        // Agent flips to MogNet + Post palette via Control API settings patch (`opad-ctl settings mogCapStyle=mognet mogCapPalette=post`)
        guard case let .success(toMogNet) = ControlSettingsPatch.parse(["mogCapStyle": "mognet", "mogCapPalette": "post"]) else {
            return XCTFail("Expected valid mogCapStyle=mognet mogCapPalette=post patch")
        }
        let r1 = ControlController.patchSettings(wm: wm, patch: toMogNet)
        XCTAssertEqual(r1.status, 200)
        XCTAssertEqual(wm.mogCap.style, .mognet)
        XCTAssertEqual(wm.mogCap.mogNetPalette, .post)
        XCTAssertEqual(ControlController.settingsSnapshot(wm: wm)[ControlSettingKey.mogCapStyle.rawValue] as? String, "mognet")
        XCTAssertEqual(ControlController.settingsSnapshot(wm: wm)[ControlSettingKey.mogCapPalette.rawValue] as? String, "post")

        // Agent switches to Ivalice via short alias `iv`
        guard case let .success(toIv) = ControlSettingsPatch.parse(["mogCapPalette": "iv"]) else {
            return XCTFail("Expected alias iv to parse as ivalice")
        }
        XCTAssertEqual(ControlController.patchSettings(wm: wm, patch: toIv).status, 200)
        XCTAssertEqual(wm.mogCap.mogNetPalette, .ivalice)

        // Agent flips back to Omarchy via `opad-ctl action mogcap-style-omarchy`
        let r2 = ControlController.performShellAction(wm: wm, action: .mogCapStyleOmarchy)
        XCTAssertEqual(r2.status, 200)
        XCTAssertEqual(wm.mogCap.style, .omarchy)

        // Agent opens unified Hold Menu via `opad-ctl action capture-quick` and drives keyboard nav
        XCTAssertEqual(ControlController.performShellAction(wm: wm, action: .captureQuick).status, 200)
        XCTAssertTrue(wm.mogCap.quickBarVisible)
        wm.handleMogCapHoldMenuKey(.tab)
        XCTAssertEqual(wm.mogCap.memory.kind, .record)
        wm.handleMogCapHoldMenuKey(.letter("M"))
        XCTAssertTrue(wm.mogCap.memory.recordMic)
        wm.handleMogCapHoldMenuKey(.letter("H"))
        XCTAssertFalse(wm.mogCap.quickBarVisible)
        XCTAssertTrue(wm.mogCap.hotkeyPickerVisible)
        XCTAssertEqual(MogCapHotkey.defaultHotkey.conflicts(in: wm.mogCapBindingSignatures()), [], "Default Opt+Shift+C must not collide with Opt+Shift+Space")
        wm.mogCap.closeHotkeyPicker()

        // Agent toggles via `opad-ctl action mogcap-style-toggle`
        let r3 = ControlController.performShellAction(wm: wm, action: .mogCapStyleToggle)
        XCTAssertEqual(r3.status, 200)
        XCTAssertEqual(wm.mogCap.style, .mognet)

        // Open on a captured screenshot opens directly in OPad's native ViewerTile!
        let shotPNG = try XCTUnwrap(sampleImage(width: 240, height: 140).pngData())
        let shotMedia = CapturedMedia(kind: .image, data: shotPNG, width: 240, height: 140, name: "viewer-open.png")
        wm.showCapture(shotMedia)
        // Hover pauses countdown
        wm.capturePreview.setHovering(true)
        XCTAssertNil(wm.capturePreview.shownAt, "Hovering pauses dismiss countdown")
        wm.capturePreview.setHovering(false)
        XCTAssertNotNil(wm.capturePreview.shownAt, "Leaving hover resumes countdown")
        wm.openCaptureInViewer(shotMedia)
        XCTAssertNil(wm.capturePreview.current)
        XCTAssertEqual(wm.currentTile?.kind, .viewer, "Open on screenshot must open directly in native ViewerTile")

        // Omarchy Menu -> Appearance -> Style -> MogCap Style exposes styles, all 3 MogNet palettes, and Set Capture Hotkey.
        let root = wm.buildOmarchyMenuRoot()
        let appearance = root.children?.first { $0.id == "root.appearance" }
        let styleMenu = appearance?.children?.first { $0.id == "appearance.style" }
        let mogCapMenu = styleMenu?.children?.first { $0.id == "appearance.style.mogcap" }
        XCTAssertEqual(mogCapMenu?.children?.count, 6)
        XCTAssertEqual(mogCapMenu?.children?.first { $0.id == "appearance.style.mogcap.mognet" }?.checked, true)
        XCTAssertEqual(mogCapMenu?.children?.first { $0.id == "appearance.style.mogcap.palette.ivalice" }?.checked, true)
        XCTAssertNotNil(mogCapMenu?.children?.first { $0.id == "appearance.style.mogcap.hotkey" })
    }

    func testBakedNotesStripAdaptsToOmarchyLightDarkAndMogNetStyles() throws {
        let base = sampleImage(width: 640, height: 360, fill: UIColor(red: 0.15, green: 0.2, blue: 0.28, alpha: 1))
        var session = MogCapReviewSession(mediaWidth: 640, mediaHeight: 360, isVideo: false)
        _ = session.beginNewPin(at: MogCapPoint(x: 0.5, y: 0.5))
        session.saveEditingPin(text: "Verify theme-aware notes strip background.")

        func bottomRightRGB(_ image: UIImage) throws -> (Int, Int, Int) {
            let cg = try XCTUnwrap(image.cgImage)
            var px = [UInt8](repeating: 0, count: 4)
            let ctx = try XCTUnwrap(CGContext(
                data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: -(cg.width - 6), y: -6, width: cg.width, height: cg.height))
            return (Int(px[0]), Int(px[1]), Int(px[2]))
        }

        // Light Omarchy theme (`catppuccin-latte`, #eff1f5) -> light Notes strip background!
        let lightBaked = MogCapRenderer.bakeAnnotatedImage(
            baseImage: base,
            session: session,
            sourceName: "light.png",
            theme: Theme.current("builtin:catppuccin-latte"),
            style: .omarchy
        )
        let lightPx = try bottomRightRGB(lightBaked)
        XCTAssertGreaterThan(lightPx.0, 220, "Light Omarchy theme should bake light Notes strip bg, got \(lightPx)")

        // Dark Omarchy theme (`tokyo-night`, #1a1b26) -> dark Notes strip background!
        let darkBaked = MogCapRenderer.bakeAnnotatedImage(
            baseImage: base,
            session: session,
            sourceName: "dark.png",
            theme: Theme.current("builtin:tokyo-night"),
            style: .omarchy
        )
        let darkPx = try bottomRightRGB(darkBaked)
        XCTAssertLessThan(darkPx.0, 50, "Dark Omarchy theme should bake dark Notes strip bg, got \(darkPx)")

        // MogNet style -> warm parchment `#fbf7ef` Notes strip background regardless of dark theme!
        let mogNetBaked = MogCapRenderer.bakeAnnotatedImage(
            baseImage: base,
            session: session,
            sourceName: "mognet.png",
            theme: Theme.current("builtin:tokyo-night"),
            style: .mognet
        )
        let mogNetPx = try bottomRightRGB(mogNetBaked)
        XCTAssertGreaterThan(mogNetPx.0, 240, "MogNet style should bake warm paper Notes strip bg, got \(mogNetPx)")
        XCTAssertGreaterThan(mogNetPx.1, 235)
        XCTAssertGreaterThan(mogNetPx.2, 225)
    }

    func testVisualRenderSnapshotsForOmarchyAndMogNet() throws {
        guard let proofDir = ProcessInfo.processInfo.environment["OPAD_SAVE_MOGCAP_PROOFS"], !proofDir.isEmpty else {
            return
        }
        let folder = URL(fileURLWithPath: proofDir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        func render<V: View>(_ view: V, size: CGSize) throws -> Data {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height))
            host.view.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            host.view.layoutIfNeeded()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = true
            let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
                window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }
            return try XCTUnwrap(img.pngData())
        }

        let wm = WindowManager(storage: dir)
        defer {
            wm.mogCap.setStyle(.omarchy)
            wm.mogCap.setMogNetPalette(.pistachio)
        }
        let base = sampleImage(width: 960, height: 540, fill: UIColor(red: 0.16, green: 0.22, blue: 0.34, alpha: 1))
        let basePNG = try XCTUnwrap(base.pngData())
        let media = CapturedMedia(kind: .image, data: basePNG, width: 960, height: 540, name: "Windward.png")
        let pres = MogCapReviewPresentation(media: media, initialImage: base, videoURL: nil, durationSec: 0, mediaWidth: 960, mediaHeight: 540)

        let cases: [(String, Theme, MogCapStyle, MogCapMogNetPalette)] = [
            ("review-omarchy-ethereal", Theme.current("builtin:ethereal"), .omarchy, .pistachio),
            ("review-mognet-pistachio", Theme.current("builtin:tokyo-night"), .mognet, .pistachio),
            ("review-mognet-post", Theme.current("builtin:tokyo-night"), .mognet, .post),
            ("review-mognet-ivalice", Theme.current("builtin:tokyo-night"), .mognet, .ivalice)
        ]
        for (name, th, style, pal) in cases {
            wm.mogCap.setStyle(style)
            wm.mogCap.setMogNetPalette(pal)
            let data = try render(MogCapReviewView(wm: wm, presentation: pres, theme: th), size: CGSize(width: 1100, height: 760))
            try data.write(to: folder.appendingPathComponent("\(name).png"))
        }

        // Capture Unified Hold Menu (Record tab w/ Audio toggles + Hotkey chip) + Preview Card + Hotkey Picker
        wm.capturePreview.show(media)
        wm.mogCap.openHoldMenu(kind: .record, isRecording: false)
        wm.mogCap.memory.recordMic = true
        let cardCases: [(String, Theme, MogCapStyle, MogCapMogNetPalette)] = [
            ("cards-omarchy-ethereal", Theme.current("builtin:ethereal"), .omarchy, .pistachio),
            ("cards-mognet-post", Theme.current("builtin:tokyo-night"), .mognet, .post),
            ("cards-mognet-ivalice", Theme.current("builtin:tokyo-night"), .mognet, .ivalice)
        ]
        for (name, th, style, pal) in cardCases {
            wm.mogCap.setStyle(style)
            wm.mogCap.setMogNetPalette(pal)
            let composite = HStack(alignment: .top, spacing: 24) {
                MogCapQuickCaptureBar(wm: wm, mogCap: wm.mogCap, recorder: wm.screenRecorder, theme: th)
                CapturePreviewCard(wm: wm, preview: wm.capturePreview, theme: th)
                MogCapHotkeyPickerView(wm: wm, mogCap: wm.mogCap, theme: th)
            }
            .padding(28)
            .background(Color(th.bg))
            let data = try render(composite, size: CGSize(width: 980, height: 420))
            try data.write(to: folder.appendingPathComponent("\(name).png"))
        }
    }
}
