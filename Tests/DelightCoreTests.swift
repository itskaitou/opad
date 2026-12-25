import UIKit
import Combine
import XCTest

final class DelightCoreTests: XCTestCase {
    // MARK: - S9 Chords Reconciliation
    func testS9ChordsRegisteredWithoutCollidingWithWorkspaceMoves() {
        let byAction = Dictionary(grouping: BindingKey.all, by: \.action)
        XCTAssertEqual(byAction["capture-annotate"]?.first?.code, .keyboardC)
        XCTAssertEqual(byAction["capture-annotate"]?.first?.flags, [.alternate, .shift])
        XCTAssertEqual(byAction["send4"]?.first?.code, .keyboard4)
        XCTAssertEqual(byAction["send4"]?.first?.flags, [.alternate, .shift])

        let backgroundKeys = byAction["Backgrounds"] ?? []
        XCTAssertEqual(backgroundKeys.count, 2)
        XCTAssertEqual(backgroundKeys[0].code, .keyboardW)
        XCTAssertEqual(backgroundKeys[0].flags, [.alternate, .control])
        XCTAssertEqual(backgroundKeys[1].code, .keyboardSpacebar)
        XCTAssertEqual(backgroundKeys[1].flags, [.alternate, .control])
        XCTAssertEqual(byAction["Clipboard"]?.first?.code, .keyboardV)
        XCTAssertEqual(byAction["Clipboard"]?.first?.flags, [.alternate, .control])
        XCTAssertEqual(byAction["toggle-dnd"]?.first?.code, .keyboardD)
        XCTAssertEqual(byAction["toggle-dnd"]?.first?.flags, [.alternate, .shift])
        XCTAssertEqual(byAction["replay-notifications"]?.first?.code, .keyboardN)
        XCTAssertEqual(byAction["replay-notifications"]?.first?.flags, [.alternate, .shift])
        XCTAssertEqual(byAction["voice-dictation"]?.first?.code, .keyboardX)
        XCTAssertEqual(byAction["voice-dictation"]?.first?.flags, [.alternate, .shift])

        XCTAssertEqual(backgroundKeys[0].hint(leader: .option), "⌥ ⌃ W")
        XCTAssertEqual(backgroundKeys[0].hint(leader: .cmdOption), "⌘⌥ ⌃ W")
        XCTAssertEqual(backgroundKeys[1].hint(leader: .option), "⌥ ⌃ Space")
        XCTAssertEqual(backgroundKeys[1].hint(leader: .cmdOption), "⌘⌥ ⌃ Space")
    }

    // MARK: - Clipboard History Ring Buffer
    func testClipboardHistoryRingBufferCapsAt50DeduplicatesAndEnforcesSizeLimit() throws {
        var history = ClipboardHistory()
        XCTAssertFalse(history.record("", source: .localCopy))
        XCTAssertFalse(history.record(String(repeating: "a", count: ClipboardHistory.maxBytes + 1), source: .osc52))

        for i in 1...55 {
            XCTAssertTrue(history.record("item-\(i)", source: i % 2 == 0 ? .osc52 : .localCopy))
        }
        XCTAssertEqual(history.items.count, 50)
        XCTAssertEqual(history.items.first?.text, "item-55")
        XCTAssertEqual(history.items.last?.text, "item-6")

        // Recording an existing item promotes it to newest without increasing count.
        XCTAssertTrue(history.record("item-10", source: .pasteboardRead))
        XCTAssertEqual(history.items.count, 50)
        XCTAssertEqual(history.items.first?.text, "item-10")
        XCTAssertEqual(history.items.first?.source, .pasteboardRead)

        // Filtering is case-insensitive substring match.
        let filtered = history.filtered(by: "ITEM-5")
        XCTAssertTrue(filtered.contains { $0.text == "item-55" })
        XCTAssertTrue(filtered.contains { $0.text == "item-50" })
        XCTAssertFalse(filtered.contains { $0.text == "item-49" })

        // Single removal + Codable round-trip + clear.
        let firstID = try XCTUnwrap(history.items.first?.id)
        history.remove(id: firstID)
        XCTAssertEqual(history.items.count, 49)

        let restored = ClipboardHistory.decode(try history.encode())
        XCTAssertEqual(restored.items.count, 49)
        XCTAssertEqual(restored.items.first?.text, "item-55")

        history.clear()
        XCTAssertTrue(history.items.isEmpty)
    }

    // MARK: - Mako Notification Stack, DND, Replay & OSC Scanner
    func testNotificationStackLimitsToThreeVisibleAndSupportsDNDAndReplay() {
        var stack = NotificationStackState()
        for i in 1...12 {
            let shown = stack.post(ToastNotification(title: "Note \(i)", workspaceIndex: i % 9))
            XCTAssertTrue(shown)
        }
        XCTAssertEqual(stack.visible.count, 3)
        XCTAssertEqual(stack.visible.map(\.title), ["Note 12", "Note 11", "Note 10"])
        XCTAssertEqual(stack.history.count, 10)
        XCTAssertEqual(stack.history.first?.title, "Note 12")
        XCTAssertEqual(stack.history.last?.title, "Note 3")

        // DND clears visible toasts and suppresses new visible toasts while preserving history.
        XCTAssertTrue(stack.toggleDND())
        XCTAssertTrue(stack.visible.isEmpty)
        XCTAssertFalse(stack.post(ToastNotification(title: "Quiet Note")))
        XCTAssertTrue(stack.visible.isEmpty)
        XCTAssertEqual(stack.history.first?.title, "Quiet Note")

        // Replay shows top 3 and queues the remaining 7 of the last 10.
        let replayed = stack.replayLast()
        XCTAssertEqual(replayed.count, 3)
        XCTAssertEqual(stack.visible.map(\.title), ["Quiet Note", "Note 12", "Note 11"])
        XCTAssertEqual(stack.replayQueue.count, 7)

        // Dismissing drains next item from replay queue.
        stack.dismiss(id: stack.visible[0].id)
        XCTAssertEqual(stack.visible.count, 3)
        XCTAssertEqual(stack.visible.last?.title, "Note 10")
        XCTAssertEqual(stack.replayQueue.count, 6)
    }

    func testTerminalNotificationScannerParsesChunkedOSC9AndOSC777AndIgnoresProgress() {
        var scanner = TerminalNotificationScanner()
        // Chunked OSC 9 terminated with BEL
        let part1 = Array("\u{1b}]9;Build ".utf8)
        let part2 = Array("finished\u{07}".utf8)
        XCTAssertTrue(scanner.feed(part1).isEmpty)
        let r1 = scanner.feed(part2)
        XCTAssertEqual(r1.count, 1)
        XCTAssertEqual(r1[0].title, "Build finished")
        XCTAssertNil(r1[0].body)

        // OSC 9;4 progress report must be ignored
        let progress = Array("\u{1b}]9;4;1;50\u{07}".utf8)
        XCTAssertTrue(scanner.feed(progress).isEmpty)

        // OSC 777 terminated with ST (ESC \)
        let osc777 = Array("\u{1b}]777;notify;Tests;All 42 passed\u{1b}\\".utf8)
        let r2 = scanner.feed(osc777)
        XCTAssertEqual(r2.count, 1)
        XCTAssertEqual(r2[0].title, "Tests")
        XCTAssertEqual(r2[0].body, "All 42 passed")
    }

    // MARK: - Wallpaper Discovery & Cycling
    func testWallpaperDiscoverySortingCyclingAndPerThemePersistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("opad-wp-\(UUID().uuidString)")
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        let bundle = root.appendingPathComponent("Bundle", isDirectory: true)
        let suiteName = "opad.test.wp.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let bundleTokyo = bundle.appendingPathComponent("Wallpapers/tokyo-night", isDirectory: true)
        let userBg = docs.appendingPathComponent("Themes/tokyo-night/backgrounds", isDirectory: true)
        let bundleNord = bundle.appendingPathComponent("Wallpapers/nord", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleTokyo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userBg, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleNord, withIntermediateDirectories: true)

        try Data([1]).write(to: bundleTokyo.appendingPathComponent("0-liftoff.webp"))
        try Data([2]).write(to: bundleTokyo.appendingPathComponent("1-night.jpg"))
        try Data([3]).write(to: userBg.appendingPathComponent("2-custom.png"))
        try Data([4]).write(to: bundleNord.appendingPathComponent("0-black-moon.jpg"))

        let tokyoFiles = WallpaperCatalog.discover(
            themeID: "builtin:tokyo-night",
            hostStorageID: nil,
            documents: docs,
            bundleURL: bundle
        )
        XCTAssertEqual(tokyoFiles.map(\.lastPathComponent), ["0-liftoff.webp", "1-night.jpg", "2-custom.png"])

        let c1 = WallpaperCatalog.cycle(themeID: "builtin:tokyo-night", wallpapers: tokyoFiles, defaults: defaults)
        XCTAssertTrue(c1.didChange)
        XCTAssertEqual(c1.index, 1)
        XCTAssertEqual(c1.url?.lastPathComponent, "1-night.jpg")

        let c2 = WallpaperCatalog.cycle(themeID: "builtin:tokyo-night", wallpapers: tokyoFiles, defaults: defaults)
        XCTAssertEqual(c2.index, 2)
        XCTAssertEqual(c2.url?.lastPathComponent, "2-custom.png")

        // Wraps back to index 0
        let c3 = WallpaperCatalog.cycle(themeID: "builtin:tokyo-night", wallpapers: tokyoFiles, defaults: defaults)
        XCTAssertEqual(c3.index, 0)
        XCTAssertEqual(WallpaperCatalog.selectedWallpaper(themeID: "builtin:tokyo-night", wallpapers: tokyoFiles, defaults: defaults)?.lastPathComponent, "0-liftoff.webp")

        // Single-wallpaper theme reports didChange == false
        let nordFiles = WallpaperCatalog.discover(themeID: "builtin:nord", hostStorageID: nil, documents: docs, bundleURL: bundle)
        XCTAssertEqual(nordFiles.count, 1)
        let nordCycle = WallpaperCatalog.cycle(themeID: "builtin:nord", wallpapers: nordFiles, defaults: defaults)
        XCTAssertFalse(nordCycle.didChange)
        XCTAssertEqual(nordCycle.count, 1)
    }

    // MARK: - Screensaver Idle State Machine
    func testScreensaverTimeoutSuppressionAndWake() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var saver = ScreensaverState(idleSeconds: 300, now: start)

        // Not active before timeout
        XCTAssertFalse(saver.evaluate(at: start.addingTimeInterval(299), suppressed: false))
        XCTAssertFalse(saver.isActive)

        // Suppressed while modal open
        XCTAssertFalse(saver.evaluate(at: start.addingTimeInterval(310), suppressed: true))
        XCTAssertFalse(saver.isActive)

        // Activates once unsuppressed past timeout
        XCTAssertTrue(saver.evaluate(at: start.addingTimeInterval(310), suppressed: false))
        XCTAssertTrue(saver.isActive)
        // Static once active: no drift (stock omarchy-screensaver keeps the logo centred).
        XCTAssertTrue(saver.evaluate(at: start.addingTimeInterval(315), suppressed: false))

        // Any input wakes cleanly and resets timer
        XCTAssertTrue(saver.recordActivity(at: start.addingTimeInterval(320)))
        XCTAssertFalse(saver.isActive)
        XCTAssertFalse(saver.recordActivity(at: start.addingTimeInterval(321)))
        XCTAssertFalse(saver.evaluate(at: start.addingTimeInterval(620), suppressed: false))
        XCTAssertTrue(saver.evaluate(at: start.addingTimeInterval(621), suppressed: false))

        // idleSeconds = 0 disables automatic activation
        var disabled = ScreensaverState(idleSeconds: 0, now: start)
        XCTAssertFalse(disabled.evaluate(at: start.addingTimeInterval(10_000), suppressed: false))
        XCTAssertTrue(disabled.triggerNow(suppressed: false, at: start))
        XCTAssertTrue(disabled.isActive)
    }

    // MARK: - Voice Dictation Preflight (onscreen mic regression)
    func testDictationPreflightReportsEachFailureSpecifically() {
        typealias P = DictationPreflight
        XCTAssertNil(P.evaluate(speech: .authorized, microphoneGranted: true, recognizerExists: true, supportsOnDevice: true))
        XCTAssertEqual(P.evaluate(speech: .denied, microphoneGranted: true, recognizerExists: true, supportsOnDevice: true), .speechDenied)
        XCTAssertEqual(P.evaluate(speech: .restricted, microphoneGranted: true, recognizerExists: true, supportsOnDevice: true), .speechRestricted)
        XCTAssertEqual(P.evaluate(speech: .authorized, microphoneGranted: false, recognizerExists: true, supportsOnDevice: true), .microphoneDenied)
        XCTAssertEqual(P.evaluate(speech: .authorized, microphoneGranted: true, recognizerExists: false, supportsOnDevice: false), .recognizerMissing)
        // Permissions are evaluated before on-device support, so the prompt is never skipped.
        XCTAssertEqual(P.evaluate(speech: .denied, microphoneGranted: false, recognizerExists: true, supportsOnDevice: false), .speechDenied)
        XCTAssertEqual(P.evaluate(speech: .authorized, microphoneGranted: true, recognizerExists: true, supportsOnDevice: false), .onDeviceModelMissing)
        for reason in [P.speechDenied, .speechRestricted, .microphoneDenied, .recognizerMissing, .onDeviceModelMissing] {
            XCTAssertFalse(reason.message.isEmpty)
        }
    }

    func testDictationFailureDoesNotDeadlockFutureTaps() {
        var dictation = VoiceDictationState()
        dictation.markRequestingPermission()
        XCTAssertTrue(dictation.isActive)
        XCTAssertFalse(dictation.isListening)
        let message = dictation.fail(.onDeviceModelMissing)
        XCTAssertEqual(message, DictationPreflight.onDeviceModelMissing.message)
        XCTAssertFalse(dictation.isActive)
        // A second tap can start again from the error phase.
        dictation.markRequestingPermission()
        XCTAssertNil(dictation.begin(onDeviceAvailable: true, authorized: true))
        XCTAssertTrue(dictation.isListening)
        XCTAssertTrue(dictation.isActive)
    }

    // MARK: - Dictation diagnostics + observation
    func testDiagnosticsRingIsBoundedAndTranscriptFree() {
        var ring = DictationDiagnosticsRing(capacity: 3)
        for index in 0..<5 { ring.append("event \(index)") }
        XCTAssertEqual(ring.lines.count, 3)
        XCTAssertTrue(ring.lines.first!.hasSuffix("event 2"))
        XCTAssertTrue(ring.text.hasSuffix("event 4\n"))
        XCTAssertFalse(ring.text.contains("\n\n"))
    }

    func testDiagnosticsWritesAndReloadsLogFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = DictationDiagnostics(url: url, capacity: 4)
        first.log("toggle source=waybar-tap")
        first.flush()
        let reopened = DictationDiagnostics(url: url, capacity: 4)
        XCTAssertTrue(reopened.snapshot.contains("toggle source=waybar-tap"))
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(onDisk.contains("toggle source=waybar-tap"))
    }

    // MARK: - Voice Dictation State Machine
    func testVoiceDictationRefusesServerFallbackAndStripsTrailingNewlines() {
        var dictation = VoiceDictationState()

        // Must refuse when on-device speech is unavailable
        let unavailable = dictation.begin(onDeviceAvailable: false, authorized: true)
        XCTAssertEqual(unavailable, VoiceDictationState.unavailableMessage)
        XCTAssertFalse(dictation.isListening)
        XCTAssertEqual(dictation.phase, .unavailable(VoiceDictationState.unavailableMessage))

        // Must refuse when permissions denied
        let denied = dictation.begin(onDeviceAvailable: true, authorized: false)
        XCTAssertEqual(denied, VoiceDictationState.permissionDeniedMessage)
        XCTAssertFalse(dictation.isListening)

        // Listening -> partial -> final without trailing newline
        XCTAssertNil(dictation.begin(onDeviceAvailable: true, authorized: true))
        XCTAssertTrue(dictation.isListening)
        dictation.receivePartial("git status\n")
        XCTAssertEqual(dictation.partialTranscript, "git status")

        let committed = dictation.finish(finalText: "git status --short\n\n")
        XCTAssertEqual(committed, "git status --short")
        XCTAssertEqual(dictation.phase, .idle)
        XCTAssertEqual(dictation.lastCommittedTranscript, "git status --short")

        // Cancel discards partial text
        XCTAssertNil(dictation.begin(onDeviceAvailable: true, authorized: true))
        dictation.receivePartial("draft text")
        dictation.cancel()
        XCTAssertEqual(dictation.phase, .idle)
        XCTAssertEqual(dictation.partialTranscript, "")
    }
}
