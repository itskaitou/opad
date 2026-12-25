import Foundation
import XCTest

final class WingSessionTests: XCTestCase {

    func testPairingPayloadAndURIRoundTripWithRankedInterfaces() throws {
        let session = WingSession(arrangement: .wingOnRight)
        let interfaces = [
            WingInterfaceCandidate(ifaceName: "utun3", ip: "100.100.2.10", kind: .other, priority: 0),
            WingInterfaceCandidate(ifaceName: "en0", ip: "192.168.1.22", kind: .other, priority: 0),
            WingInterfaceCandidate(ifaceName: "lo0", ip: "127.0.0.1", kind: .other, priority: 0),
            WingInterfaceCandidate(ifaceName: "bridge100", ip: "172.20.10.1", kind: .other, priority: 0),
            WingInterfaceCandidate(ifaceName: "en5", ip: "192.168.42.2", kind: .other, priority: 0),
        ]

        let ranked = WingSession.rankInterfaces(interfaces)
        XCTAssertEqual(ranked.count, 4)
        XCTAssertEqual(ranked[0].kind, .usbTether)
        XCTAssertEqual(ranked[1].kind, .localHotspot)
        XCTAssertEqual(ranked[2].kind, .sharedLan)
        XCTAssertEqual(ranked[3].kind, .tailscale)

        let (payload, uri) = try session.makePairingPayload(
            deviceName: "iPad Pro",
            hostInterfaces: interfaces,
            secret: "swift-wing-slice1-secret"
        )
        XCTAssertTrue(uri.hasPrefix("opad-wing://v1?d="))
        XCTAssertEqual(payload.hostIps.first, "192.168.42.2")
        XCTAssertEqual(payload.confirmCode.count, 6)

        let decoded = try WingSession.decodePairingURI(uri)
        XCTAssertEqual(decoded, payload)
    }

    func testZeroFrictionEdgeCrossingAndReciprocalSlideBack() {
        let session = WingSession(
            arrangement: .wingOnRight,
            verticalOffset: 0.0,
            hostDisplay: WingDisplayRect(name: "iPad Pro", width: 1366, height: 1024, scale: 2.0),
            wingDisplay: WingDisplayRect(name: "Fold", width: 1224, height: 924, scale: 2.0)
        )

        XCTAssertNil(session.checkHostEdgeCrossing(hostX: 600, hostY: 500, dx: 8, dy: 0))

        let enter = session.checkHostEdgeCrossing(hostX: 1364.5, hostY: 511.5, dx: 2.0, dy: 0)
        XCTAssertNotNil(enter)
        XCTAssertEqual(enter?.fromMonitor, .host)
        XCTAssertEqual(enter?.toMonitor, .wing)
        XCTAssertEqual(enter?.exitEdge, .right)
        XCTAssertEqual(enter?.entryEdge, .left)

        let start = session.cursorTracker.enterWing(normalizedPos: enter?.normalizedPos ?? 0.5)
        XCTAssertEqual(start.x, 12.0, accuracy: 0.05)

        let back = session.cursorTracker.stepRemoteCursor(dx: -30.0, dy: 0.0)
        XCTAssertEqual(back.crossing?.toMonitor, .host)
        XCTAssertEqual(back.crossing?.entryEdge, .right)
    }

    func testAeadUdpPacketsReplayGuardAndWatchdogEscape() throws {
        let session = WingSession()
        _ = try session.configureSecret("ipad-fold-aead-secret")

        var ping = WingSession.emptyEvent(msgType: .ping, seq: 7, tsMs: 1234)
        ping.nonceVal = 0x12345678
        let wire = try session.encodeUDP(event: ping, epoch: 1, encrypted: true)

        let decoded = try session.decodeUDP(raw: wire, requireEncrypted: true)
        XCTAssertTrue(decoded.wasEncrypted)
        XCTAssertEqual(decoded.event.nonceVal, 0x12345678)

        // Replay must be rejected
        XCTAssertThrowsError(try session.decodeUDP(raw: wire, requireEncrypted: true))

        // Watchdog default 2000 ms auto-release invariant (survives 800ms Tailscale gap; expires past 2000ms)
        XCTAssertFalse(session.shouldAutoRelease(nowMs: 1800, lastPongMs: 1000))
        XCTAssertTrue(session.shouldAutoRelease(nowMs: 3001, lastPongMs: 1000))

        _ = session.fsm.onConnected(nowMs: 1000)
        let entered = session.fsm.onEnterWing(nowMs: 1800)
        XCTAssertEqual(entered.activeMonitor, .wing)

        // Still on Wing at 800 ms gap
        let okTick = session.fsm.onWatchdogTick(nowMs: 2600)
        XCTAssertEqual(okTick.activeMonitor, .wing)

        // Past 2000 ms default watchdog -> auto-releases cleanly
        let escaped = session.fsm.onWatchdogTick(nowMs: 3050)
        XCTAssertEqual(escaped.activeMonitor, .host)
        XCTAssertTrue(escaped.emitReleaseAll)
        XCTAssertEqual(escaped.reason, .watchdogTimeout)
    }

    func testControlEnvelopeThemeSyncAndClipboardSha256() throws {
        let toml = """
        background = "#1a1b26"
        foreground = "#c0caf5"
        accent = "#7aa2f7"
        lighter_background = "#24283b"
        muted = "#414868"
        dark_foreground = "#a9b1d6"
        red = "#f7768e"
        green = "#9ece6a"
        yellow = "#e0af68"
        blue = "#7aa2f7"
        magenta = "#bb9af7"
        cyan = "#7dcfff"
        """
        let palette = try OmarchyPalette(toml)
        let env = WingSession.themeSyncEnvelope(slug: "tokyo-night", name: "Tokyo Night", palette: palette)
        let json = try WingSession.encodeControl(env)
        let parsed = try WingSession.decodeControl(json)
        XCTAssertEqual(parsed, env)

        let clip = WingSession.clipboardTextEnvelope("offline wing clipboard", timestampMs: 9999)
        let clipJson = try WingSession.encodeControl(clip)
        let clipParsed = try WingSession.decodeControl(clipJson)
        XCTAssertEqual(clipParsed, clip)
    }

    func testSlice2SuperArrowsPanicChordAndHIDMapping() {
        let session = WingSession(arrangement: .wingOnRight)
        XCTAssertEqual(session.targetMonitorForSuperArrow(direction: .right, currentMonitor: .host), .wing)
        XCTAssertEqual(session.targetMonitorForSuperArrow(direction: .left, currentMonitor: .wing), .host)
        XCTAssertNil(session.targetMonitorForSuperArrow(direction: .left, currentMonitor: .host))

        session.updateArrangement(.wingOnLeft)
        XCTAssertEqual(session.targetMonitorForSuperArrow(direction: .left, currentMonitor: .host), .wing)
        XCTAssertEqual(session.targetMonitorForSuperArrow(direction: .right, currentMonitor: .wing), .host)

        // HID -> evdev mapping + panic chord (Ctrl+Option+Shift+Esc)
        let ctrl = WingSession.evdevCode(fromHIDUsage: 0xE0)
        let alt = WingSession.evdevCode(fromHIDUsage: 0xE2)
        let shift = WingSession.evdevCode(fromHIDUsage: 0xE1)
        let esc = WingSession.evdevCode(fromHIDUsage: 0x29)
        XCTAssertEqual(ctrl, 29)
        XCTAssertEqual(alt, 56)
        XCTAssertEqual(shift, 42)
        XCTAssertEqual(esc, 1)
        XCTAssertTrue(WingSession.isPanicChordPressed([29, 56, 42, 1]))
        XCTAssertFalse(WingSession.isPanicChordPressed([29, 1]))
    }

    func testSlice3PaneThrowPtyFrameAndImageClipboardEnvelopes() throws {
        let session = WingSession(arrangement: .wingOnRight)
        XCTAssertEqual(session.targetMonitorForSuperShiftThrow(direction: .right, currentMonitor: .host), .wing)
        XCTAssertEqual(session.targetMonitorForSuperShiftThrow(direction: .left, currentMonitor: .wing), .host)

        let webThrow = WingSession.webPaneThrowEnvelope(
            paneId: "w1",
            targetMonitor: .wing,
            targetWorkspace: 4,
            url: "https://omarchy.org/manual",
            scrollX: 0,
            scrollY: 312.5,
            title: "Omarchy Manual",
            desktopMode: true,
            shieldsEnabled: true
        )
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(webThrow)), webThrow)

        let ptyThrow = WingSession.terminalPaneThrowEnvelope(
            paneId: "t1",
            targetMonitor: .wing,
            targetWorkspace: 4,
            mode: .ptyProxy,
            cwd: "/home/user",
            ptyStreamId: "mux-0",
            title: "Local Linux"
        )
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(ptyThrow)), ptyThrow)

        let stdout = Data("\u{1B}[32mready\u{1B}[0m\r\n".utf8)
        let frame = WingSession.ptyFrameEnvelope(streamId: "mux-0", kind: .stdout, data: stdout)
        let decodedFrame = try WingSession.decodeControl(try WingSession.encodeControl(frame))
        XCTAssertEqual(decodedFrame, frame)

        let imgBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let imgClip = WingSession.clipboardImageEnvelope(mimeType: "image/png", data: imgBytes, timestampMs: 42000)
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(imgClip)), imgClip)
    }

    func testAutoPairTrustPolicyAndEnvelopes() throws {
        XCTAssertTrue(WingSession.shouldAutoPair(transport: .usbTether, peerIP: "172.20.10.2", alreadyPaired: false))
        XCTAssertTrue(WingSession.shouldAutoPair(transport: .tailscale, peerIP: "100.64.0.12", alreadyPaired: false))
        XCTAssertTrue(WingSession.shouldAutoPair(transport: .other, peerIP: "100.127.255.1", alreadyPaired: false))
        XCTAssertFalse(WingSession.shouldAutoPair(transport: .tailscale, peerIP: "100.63.255.1", alreadyPaired: false))
        XCTAssertFalse(WingSession.shouldAutoPair(transport: .tailscale, peerIP: "100.128.0.1", alreadyPaired: false))
        XCTAssertFalse(WingSession.shouldAutoPair(transport: .sharedLan, peerIP: "192.168.1.50", alreadyPaired: false))
        XCTAssertFalse(WingSession.shouldAutoPair(transport: .tailscale, peerIP: "192.168.1.50", alreadyPaired: false))
        XCTAssertTrue(WingSession.shouldAutoPair(transport: .sharedLan, peerIP: "192.168.1.50", alreadyPaired: true))

        let req = WingSession.autoPairRequestEnvelope(
            deviceName: "Fold Wing",
            os: "android",
            width: 1224,
            height: 924,
            scale: 2.0,
            transport: .tailscale
        )
        let reqJson = try WingSession.encodeControl(req)
        XCTAssertEqual(try WingSession.decodeControl(reqJson), req)

        let secret = WingSession.generateEphemeralSecret()
        let grant = WingSession.autoPairGrantEnvelope(
            secretB64: secret,
            udpPort: 8492,
            hostName: "iPad Pro",
            side: .wingOnLeft,
            verticalAlign: -0.25,
            themeSlug: "tokyo-night",
            themeName: "Tokyo Night"
        )
        let grantJson = try WingSession.encodeControl(grant)
        XCTAssertEqual(try WingSession.decodeControl(grantJson), grant)
    }

    func testMultiAddressRankingAndPendingApprovalAllowDecline() throws {
        // USB-C > Hotspot > LAN > Tailscale 100.64.0.0/10, skipping loopback
        let ranked = WingSession.rankConnectAddresses([
            "127.0.0.1",
            "192.168.1.50",
            "192.168.43.1",
            "100.64.0.88",
            "192.168.42.129"
        ])
        XCTAssertEqual(ranked, ["192.168.42.129", "192.168.43.1", "192.168.1.50", "100.64.0.88"])

        // Multi-address UDP beacon round-trip preserves ranked hosts
        let beaconData = try WingSession.encodeDiscoveryBeacon(
            nodeId: "ipad-1",
            deviceName: "iPad Pro",
            tcpPort: 8493,
            udpPort: 8492,
            arrangement: .wingOnRight,
            hosts: ["192.168.1.50", "100.64.0.88"]
        )
        let decoded = try wingDecodeDiscoveryBeacon(raw: beaconData)
        XCTAssertEqual(decoded.hosts, ["192.168.1.50", "100.64.0.88"])

        // Pending LAN approval banner allow() / decline() / timeout state machine
        let store = WingPendingApprovalStore()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let req = WingPendingPairRequest(
            deviceName: "Fold Wing",
            peerIP: "192.168.1.77",
            width: 1224,
            height: 924,
            scale: 2.0,
            transport: .sharedLan,
            createdAt: t0,
            timeoutSeconds: 30
        )
        store.enqueue(req)
        XCTAssertEqual(store.current?.deviceName, "Fold Wing")
        XCTAssertEqual(store.allow(at: t0.addingTimeInterval(5)), .approved(req))
        XCTAssertNil(store.current)

        store.enqueue(req)
        XCTAssertEqual(store.decline(), .declined(reason: "Declined on iPad"))
        XCTAssertNil(store.current)

        store.enqueue(req)
        XCTAssertEqual(store.expireIfNeeded(at: t0.addingTimeInterval(31)), .declined(reason: "Approval timed out on iPad"))
        XCTAssertNil(store.current)
    }

    func testSanitizePeerIPHitTestRoutingAndBoundaryHandoff() {
        XCTAssertEqual(WingSession.sanitizePeerIP("::ffff:100.64.0.10"), "100.64.0.10")
        XCTAssertEqual(WingSession.sanitizePeerIP("192.168.68.42%en0"), "192.168.68.42")
        XCTAssertEqual(WingSession.sanitizePeerIP("[::ffff:192.168.1.5]"), "192.168.1.5")
        XCTAssertEqual(WingSession.sanitizePeerIP(" 100.64.0.12%utun4 "), "100.64.0.12")

        // Pass-through container routing: never eats iPad touches when unlocked outside 10 pt edge strip
        XCTAssertEqual(WingSession.hitTestRouting(lockedPointer: true, edgeSensorVisible: false, pointInEdgeSensor: false), .captureLayer)
        XCTAssertEqual(WingSession.hitTestRouting(lockedPointer: false, edgeSensorVisible: true, pointInEdgeSensor: true), .edgeSensor)
        XCTAssertEqual(WingSession.hitTestRouting(lockedPointer: false, edgeSensorVisible: true, pointInEdgeSensor: false), .passThrough)
        XCTAssertEqual(WingSession.hitTestRouting(lockedPointer: false, edgeSensorVisible: false, pointInEdgeSensor: true), .passThrough)

        // Root hover 0 ms edge detection
        XCTAssertTrue(WingSession.shouldTriggerRootEdgeCrossing(x: 1362, width: 1366, arrangement: .wingOnRight, threshold: 6))
        XCTAssertFalse(WingSession.shouldTriggerRootEdgeCrossing(x: 1200, width: 1366, arrangement: .wingOnRight, threshold: 6))
        XCTAssertTrue(WingSession.shouldTriggerRootEdgeCrossing(x: 4, width: 1366, arrangement: .wingOnLeft, threshold: 6))
        XCTAssertFalse(WingSession.shouldTriggerRootEdgeCrossing(x: 40, width: 1366, arrangement: .wingOnLeft, threshold: 6))

        // Boundary Super+Right / Super+Left handoff
        XCTAssertTrue(WingSession.shouldHandoffBoundaryFocus(direction: .right, arrangement: .wingOnRight, focusChangedOnHost: false))
        XCTAssertFalse(WingSession.shouldHandoffBoundaryFocus(direction: .right, arrangement: .wingOnRight, focusChangedOnHost: true))
        XCTAssertFalse(WingSession.shouldHandoffBoundaryFocus(direction: .left, arrangement: .wingOnRight, focusChangedOnHost: false))
        XCTAssertTrue(WingSession.shouldHandoffBoundaryFocus(direction: .left, arrangement: .wingOnLeft, focusChangedOnHost: false))
    }

    func testSinglePaneAndBoundaryThrowAcrossBorder() {
        // Single pane on iPad (layoutChangedOnHost == false) throws to Fold on Super+Shift+Right when Fold is on right
        XCTAssertTrue(
            WingSession.shouldThrowSingleOrBoundaryPaneToWing(
                direction: .right,
                arrangement: .wingOnRight,
                hasFocusedTile: true,
                layoutChangedOnHost: false
            )
        )
        // Multi-tile internal swap (layoutChangedOnHost == true) does NOT throw
        XCTAssertFalse(
            WingSession.shouldThrowSingleOrBoundaryPaneToWing(
                direction: .right,
                arrangement: .wingOnRight,
                hasFocusedTile: true,
                layoutChangedOnHost: true
            )
        )
        // Empty workspace does NOT throw
        XCTAssertFalse(
            WingSession.shouldThrowSingleOrBoundaryPaneToWing(
                direction: .right,
                arrangement: .wingOnRight,
                hasFocusedTile: false,
                layoutChangedOnHost: false
            )
        )
        // Fold border throw back to iPad
        XCTAssertTrue(WingSession.shouldThrowWingBorderToHost(direction: .left, arrangement: .wingOnRight))
        XCTAssertFalse(WingSession.shouldThrowWingBorderToHost(direction: .right, arrangement: .wingOnRight))
        XCTAssertTrue(WingSession.shouldThrowWingBorderToHost(direction: .right, arrangement: .wingOnLeft))
    }

    func testPerMonitorWorkspacesNeverHijackHostOrWingDigits() throws {
        // Connected & focused on Host (iPad): ALL 10 workspaces (including 4 & 5!) stay 100% local.
        for ws in 1...10 {
            XCTAssertEqual(
                WingSession.resolveWorkspaceShortcut(number: ws, shift: false, isConnected: true, activeMonitor: .host),
                .passthroughLocal,
                "Host Super+\(ws) must stay local on iPad even while Wing is connected"
            )
            XCTAssertEqual(
                WingSession.resolveWorkspaceShortcut(number: ws, shift: true, isConnected: true, activeMonitor: .host),
                .passthroughLocal,
                "Host Super+Shift+\(ws) must stay local on iPad even while Wing is connected"
            )
        }
        // Connected & focused on Wing: workspace shortcuts never hijack/recall to Host either.
        for ws in 1...10 {
            XCTAssertEqual(
                WingSession.resolveWorkspaceShortcut(number: ws, shift: false, isConnected: true, activeMonitor: .wing),
                .passthroughLocal
            )
            XCTAssertEqual(
                WingSession.resolveWorkspaceShortcut(number: ws, shift: true, isConnected: true, activeMonitor: .wing),
                .passthroughLocal
            )
        }
        // Disconnected: Super+1..0 and Super+Shift+1..0 stay 100% local passthrough.
        XCTAssertEqual(
            WingSession.resolveWorkspaceShortcut(number: 4, shift: false, isConnected: false, activeMonitor: .host),
            .passthroughLocal
        )
        XCTAssertEqual(
            WingSession.resolveWorkspaceShortcut(number: 5, shift: true, isConnected: false, activeMonitor: .host),
            .passthroughLocal
        )

        // PaneThrow with targetWorkspace: nil round-trips cleanly so destination uses its active workspace.
        let activeWsThrow = WingSession.webPaneThrowEnvelope(
            paneId: "pane-active-ws",
            targetMonitor: .wing,
            targetWorkspace: nil,
            url: "https://example.com",
            scrollX: 0,
            scrollY: 120,
            title: "Example",
            desktopMode: true,
            shieldsEnabled: true
        )
        let encoded = try WingSession.encodeControl(activeWsThrow)
        let decoded = try WingSession.decodeControl(encoded)
        XCTAssertEqual(decoded, activeWsThrow)
        if case let .paneThrow(_, targetMonitor, targetWorkspace, _, _, _) = decoded {
            XCTAssertEqual(targetMonitor, .wing)
            XCTAssertNil(targetWorkspace)
        } else {
            XCTFail("Expected paneThrow envelope")
        }
    }

    func testWaybarWingStatusIconStateAndSummary() {
        XCTAssertEqual(WingSession.statusIconState(isHosting: false, isConnected: false, activeMonitor: .host), .hidden)
        XCTAssertEqual(WingSession.statusIconState(isHosting: true, isConnected: false, activeMonitor: .host), .idleHosting)
        XCTAssertEqual(WingSession.statusIconState(isHosting: true, isConnected: true, activeMonitor: .host), .connectedHostActive)
        XCTAssertEqual(WingSession.statusIconState(isHosting: true, isConnected: true, activeMonitor: .wing), .connectedWingActive)
        XCTAssertEqual(
            WingSession.statusSummary(transport: .tailscale, rttMs: 1.24, isConnected: true, isHosting: true),
            "Tailscale · 1.2ms"
        )
        XCTAssertEqual(
            WingSession.statusSummary(transport: nil, rttMs: nil, isConnected: false, isHosting: true),
            "Waiting for Fold…"
        )
        XCTAssertEqual(BarPanelKind.wing.rawValue, "Bar Wing")
    }

    func testWorkspaceSwitchAndThrowFocusedEnvelopesRoundTrip() throws {
        let wsEnv = WingSession.workspaceSwitchEnvelope(targetMonitor: .wing, workspace: 5)
        let wsJson = try WingSession.encodeControl(wsEnv)
        XCTAssertEqual(try WingSession.decodeControl(wsJson), wsEnv)

        let throwEnv = WingSession.throwFocusedRequestEnvelope(targetMonitor: .host, targetWorkspace: 3)
        let throwJson = try WingSession.encodeControl(throwEnv)
        XCTAssertEqual(try WingSession.decodeControl(throwJson), throwEnv)
    }

    func testReconnectResetsReplayWindowAfter1500Packets() throws {
        let session = WingSession()
        _ = try session.configureSecret("reconnect-replay-reset-secret")
        for seq in UInt32(1)...UInt32(1500) {
            XCTAssertTrue(session.replayWindow.checkAndRecord(seq: seq))
        }
        XCTAssertFalse(session.replayWindow.checkAndRecord(seq: 1))
        session.replayWindow.reset()
        for seq in UInt32(1)...UInt32(10) {
            XCTAssertTrue(session.replayWindow.checkAndRecord(seq: seq))
        }
    }

    func testEntryInsetMicroJitterSuppressionAndCleanReturnToastPolicy() {
        let session = WingSession(arrangement: .wingOnRight)
        let entry = session.cursorTracker.enterWing(normalizedPos: 0.5)
        XCTAssertGreaterThanOrEqual(entry.x, 12.0)

        // -5.0 micro-jitter immediately on entry must NOT bounce back
        let jitter = session.cursorTracker.stepRemoteCursor(dx: -5.0, dy: 0.0)
        XCTAssertNil(jitter.crossing)

        // Even a larger bounce within the first 180 ms entry grace is suppressed
        let back = session.cursorTracker.stepRemoteCursor(dx: -30.0, dy: 0.0)
        XCTAssertNotNil(back.crossing)
        XCTAssertTrue(WingSession.shouldSuppressEntryBounce(elapsedSinceEnterMs: 40.0, stepCrossing: back.crossing))
        XCTAssertFalse(WingSession.shouldSuppressEntryBounce(elapsedSinceEnterMs: 220.0, stepCrossing: back.crossing))

        // Toast policy: never scary toast on normal slide-back; always on abnormal escapes
        XCTAssertFalse(WingSession.shouldShowRecallToast(reason: .remoteLeave))
        XCTAssertFalse(WingSession.shouldShowRecallToast(reason: .superMonitorSwitch))
        XCTAssertTrue(WingSession.shouldShowRecallToast(reason: .watchdogTimeout))
        XCTAssertTrue(WingSession.shouldShowRecallToast(reason: .panicChord))
        XCTAssertTrue(WingSession.shouldShowRecallToast(reason: .appBackgroundOrLock))
    }

    func testWingActiveSuppressesLocalKeyCommandsAndForwardsShortcutsAndTypingToFold() {
        // Local UIKeyCommands suppressed while activeMonitor == .wing
        XCTAssertTrue(WingSession.shouldSuppressLocalKeyCommands(activeMonitor: .wing))
        XCTAssertFalse(WingSession.shouldSuppressLocalKeyCommands(activeMonitor: .host))

        // Super+Space (Search), Super+Enter (Terminal), Super+B (Browser), Super+W (Close) MUST forward to Fold
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x2C, shift: false, control: false, alternate: true, command: false,
                pressedEvdev: [56, 57], arrangement: .wingOnRight, isConnected: true
            ),
            .forwardToWing(evdev: 57, modifiers: 0x08)
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x28, shift: false, control: false, alternate: true, command: false,
                pressedEvdev: [56, 28], arrangement: .wingOnRight, isConnected: true
            ),
            .forwardToWing(evdev: 28, modifiers: 0x08)
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x05, shift: true, control: false, alternate: true, command: false,
                pressedEvdev: [56, 42, 48], arrangement: .wingOnRight, isConnected: true
            ),
            .forwardToWing(evdev: 48, modifiers: 0x09)
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x1A, shift: false, control: false, alternate: true, command: false,
                pressedEvdev: [56, 17], arrangement: .wingOnRight, isConnected: true
            ),
            .forwardToWing(evdev: 17, modifiers: 0x08)
        )

        // Plain typing ("h") forwards cleanly with 0 modifiers
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x0B, shift: false, control: false, alternate: false, command: false,
                pressedEvdev: [35], arrangement: .wingOnRight, isConnected: true
            ),
            .forwardToWing(evdev: 35, modifiers: 0)
        )

        // Explicit escape/return/throw chords remain local on iPad
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x50, shift: false, control: false, alternate: true, command: false,
                pressedEvdev: [56, 105], arrangement: .wingOnRight, isConnected: true
            ),
            .recallToHostByArrow
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x50, shift: true, control: false, alternate: true, command: false,
                pressedEvdev: [56, 42, 105], arrangement: .wingOnRight, isConnected: true
            ),
            .throwWingPaneToHost(nil)
        )
        // Wing on Left: Super+Right recalls, Super+Shift+Right throws back to Host active workspace (nil)
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x4F, shift: false, control: false, alternate: true, command: false,
                pressedEvdev: [56, 106], arrangement: .wingOnLeft, isConnected: true
            ),
            .recallToHostByArrow
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x4F, shift: true, control: false, alternate: true, command: false,
                pressedEvdev: [56, 42, 106], arrangement: .wingOnLeft, isConnected: true
            ),
            .throwWingPaneToHost(nil)
        )

        // True Per-Monitor Workspaces while activeMonitor == .wing:
        // Super+1..0, Super+Shift+1..0, and Super+Ctrl+Shift+1..0 ALL forward directly to Wing
        // (NEVER recalling to iPad on 1..3!).
        let digitCases: [(hid: Int, evdev: UInt16)] = [
            (0x1E, 2), (0x1F, 3), (0x20, 4), (0x21, 5), (0x22, 6),
            (0x23, 7), (0x24, 8), (0x25, 9), (0x26, 10), (0x27, 11)
        ]
        for (hid, evdev) in digitCases {
            XCTAssertEqual(
                WingSession.routeKeyWhileOnWing(
                    hidUsage: hid, shift: false, control: false, alternate: true, command: false,
                    pressedEvdev: [56, evdev], arrangement: .wingOnRight, isConnected: true
                ),
                .forwardToWing(evdev: evdev, modifiers: 0x08)
            )
            XCTAssertEqual(
                WingSession.routeKeyWhileOnWing(
                    hidUsage: hid, shift: true, control: false, alternate: true, command: false,
                    pressedEvdev: [56, 42, evdev], arrangement: .wingOnRight, isConnected: true
                ),
                .forwardToWing(evdev: evdev, modifiers: 0x09)
            )
            XCTAssertEqual(
                WingSession.routeKeyWhileOnWing(
                    hidUsage: hid, shift: true, control: true, alternate: true, command: false,
                    pressedEvdev: [29, 56, 42, evdev], arrangement: .wingOnRight, isConnected: true
                ),
                .forwardToWing(evdev: evdev, modifiers: 0x0D)
            )
        }

        // Ctrl+Opt+Shift+Tab cycles monitor focus back to iPad; Ctrl+Opt+Tab forwards ws-former to Wing.
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x2B, shift: true, control: true, alternate: true, command: false,
                pressedEvdev: [29, 56, 42, 15], arrangement: .wingOnRight, isConnected: true
            ),
            .recallToHostByArrow
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x2B, shift: false, control: true, alternate: true, command: false,
                pressedEvdev: [29, 56, 15], arrangement: .wingOnRight, isConnected: true
            ),
            .forwardToWing(evdev: 15, modifiers: 0x0C)
        )

        // Ctrl+Opt+Shift+Esc panic recall stays local on iPad
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x29, shift: true, control: true, alternate: true, command: false,
                pressedEvdev: [29, 56, 42, 1], arrangement: .wingOnRight, isConnected: true
            ),
            .panicRecall
        )
    }

    func testHostListenerHealthRecoveryAndMulticastBeaconInterfaces() {
        // Both TCP and UDP listeners live and non-failed -> healthy, no restart needed
        XCTAssertTrue(WingSession.isHostHealthy(
            tcpListenerAlive: true, tcpListenerFailed: false,
            udpListenerAlive: true, udpListenerFailed: false
        ))
        XCTAssertFalse(WingSession.shouldRestartHostingListeners(
            wantsHosting: true,
            tcpListenerAlive: true, tcpListenerFailed: false,
            udpListenerAlive: true, udpListenerFailed: false
        ))

        // After iPadOS background/lock DefunctConnection (-65569), TCP fails -> unhealthy & must restart
        XCTAssertFalse(WingSession.isHostHealthy(
            tcpListenerAlive: true, tcpListenerFailed: true,
            udpListenerAlive: true, udpListenerFailed: false
        ))
        XCTAssertTrue(WingSession.shouldRestartHostingListeners(
            wantsHosting: true,
            tcpListenerAlive: false, tcpListenerFailed: true,
            udpListenerAlive: true, udpListenerFailed: false
        ))

        // UDP failure alone also triggers listener recovery
        XCTAssertFalse(WingSession.isHostHealthy(
            tcpListenerAlive: true, tcpListenerFailed: false,
            udpListenerAlive: true, udpListenerFailed: true
        ))
        XCTAssertTrue(WingSession.shouldRestartHostingListeners(
            wantsHosting: true,
            tcpListenerAlive: true, tcpListenerFailed: false,
            udpListenerAlive: false, udpListenerFailed: true
        ))

        // Manual stopHosting (wantsHosting == false) must NOT auto-restart
        XCTAssertFalse(WingSession.shouldRestartHostingListeners(
            wantsHosting: false,
            tcpListenerAlive: false, tcpListenerFailed: true,
            udpListenerAlive: false, udpListenerFailed: true
        ))

        // Multicast beacon interface selection excludes Tailscale utun/100.x and loopback, keeps LAN + USB-C
        let candidates = [
            WingInterfaceCandidate(ifaceName: "utun4", ip: "100.64.0.74", kind: .tailscale, priority: 40),
            WingInterfaceCandidate(ifaceName: "en0", ip: "192.168.68.55", kind: .sharedLan, priority: 30),
            WingInterfaceCandidate(ifaceName: "en2", ip: "192.168.42.10", kind: .usbTether, priority: 10),
            WingInterfaceCandidate(ifaceName: "lo0", ip: "127.0.0.1", kind: .other, priority: 50),
            WingInterfaceCandidate(ifaceName: "en0", ip: "192.168.68.55", kind: .sharedLan, priority: 30)
        ]
        XCTAssertEqual(WingSession.beaconInterfaceIPs(from: candidates), ["192.168.68.55", "192.168.42.10"])
    }

    func testWingPointerPhysicsScaleDeltaAndTrackpadScrollCalibration() {
        // Precision motion delegates to Rust wingScalePointerDelta (0.60x..2.75x acceleration * wingScale/hostScale)
        let slow = WingPointerPhysics.scaleDelta(dx: 2.0, dy: 0.0, hostScale: 2.0, wingScale: 2.625, dtMs: 8.333)
        XCTAssertGreaterThan(slow.dx, 2.0 * (2.625 / 2.0) * 0.59)
        XCTAssertLessThan(slow.dx, 2.0 * (2.625 / 2.0) * 1.15)
        XCTAssertEqual(slow.dy, 0.0, accuracy: 0.001)

        // Fast flick: applies smooth acceleration curve (> densityRatio * dx, capped <= 2.75x gain)
        let fast = WingPointerPhysics.scaleDelta(dx: 40.0, dy: 0.0, hostScale: 2.0, wingScale: 2.0, dtMs: 8.0)
        XCTAssertGreaterThan(fast.dx, 60.0)
        XCTAssertLessThanOrEqual(fast.dx, 40.0 * 2.76)

        // Non-finite and zero inputs stay safe
        let bad = WingPointerPhysics.scaleDelta(dx: .nan, dy: .infinity, hostScale: 0, wingScale: -1, dtMs: 0)
        XCTAssertEqual(bad, WingScaledDelta(dx: 0, dy: 0))

        // Calibrated trackpad scroll parity (continuous vs discrete, natural vs inverted, clamped)
        let cont = WingPointerPhysics.calibrateTrackpadScroll(dx: 0, dy: 10, isDiscrete: false, naturalScroll: true)
        XCTAssertEqual(cont.dy, 2.2, accuracy: 0.01)
        let rev = WingPointerPhysics.calibrateTrackpadScroll(dx: 0, dy: 10, isDiscrete: false, naturalScroll: false)
        XCTAssertEqual(rev.dy, -2.2, accuracy: 0.01)
        let clamped = WingPointerPhysics.calibrateTrackpadScroll(dx: 500, dy: -500, isDiscrete: true, naturalScroll: true)
        XCTAssertEqual(clamped.dx, 24.0, accuracy: 0.001)
        XCTAssertEqual(clamped.dy, -24.0, accuracy: 0.001)
    }

    func testHyprlandEdgeIntentAntiScrollbarBrushAndShortAntiJitterGuards() {
        // Ultra-short 40 ms anti-jitter guards replace sticky 180 ms / 350 ms walls
        XCTAssertEqual(WingSession.entryAntiJitterGraceMs, 40.0, accuracy: 0.001)
        XCTAssertEqual(WingSession.recallAntiJitterCooldownSeconds, 0.04, accuracy: 0.001)
        XCTAssertEqual(WingSession.edgeOutwardPushThresholdPt, 16.0, accuracy: 0.001)

        var tracker = WingEdgeIntentTracker()
        // Brushing vertically along a right-edge scrollbar must NOT trigger crossing
        XCTAssertFalse(tracker.recordHover(x: 1363, y: 300, width: 1366, arrangement: .wingOnRight))
        XCTAssertFalse(tracker.recordHover(x: 1364, y: 315, width: 1366, arrangement: .wingOnRight))
        XCTAssertFalse(tracker.recordHover(x: 1364, y: 335, width: 1366, arrangement: .wingOnRight))
        XCTAssertFalse(tracker.recordHover(x: 1365, y: 360, width: 1366, arrangement: .wingOnRight))

        // Tiny 4 pt horizontal nudge into scrollbar must NOT cross
        tracker.reset()
        XCTAssertFalse(tracker.recordHover(x: 1360, y: 500, width: 1366, arrangement: .wingOnRight))
        XCTAssertFalse(tracker.recordHover(x: 1364, y: 500, width: 1366, arrangement: .wingOnRight))

        // Deliberate >= 16 pt outward push crosses crisply on right edge
        tracker.reset()
        XCTAssertFalse(tracker.recordHover(x: 1344, y: 500, width: 1366, arrangement: .wingOnRight))
        XCTAssertFalse(tracker.recordHover(x: 1354, y: 501, width: 1366, arrangement: .wingOnRight))
        XCTAssertTrue(tracker.recordHover(x: 1365, y: 501, width: 1366, arrangement: .wingOnRight))

        // Left-side Wing crossing works symmetrically
        tracker.reset()
        XCTAssertFalse(tracker.recordHover(x: 22, y: 400, width: 1366, arrangement: .wingOnLeft))
        XCTAssertTrue(tracker.recordHover(x: 1, y: 401, width: 1366, arrangement: .wingOnLeft))
    }

    func testSuperWClosePolicyDismissesActivePanelOrModalFirst() {
        // Active modal/panel (Settings, Omarchy Menu, Launcher, Clipboard) dismisses FIRST
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: "Settings", hasFocusedTile: true),
            .dismissPanel
        )
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: "Omarchy Menu", hasFocusedTile: true),
            .dismissPanel
        )
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: nil, barPanelOpen: true, hasFocusedTile: true),
            .dismissPanel
        )
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: nil, contextBarOpen: true, hasFocusedTile: true),
            .dismissPanel
        )
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: nil, titlebarMenuOpen: true, hasFocusedTile: true),
            .dismissPanel
        )
        // With no panel/modal open, closes focused tile; with no tile, noop
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: nil, hasFocusedTile: true),
            .closeFocusedTile
        )
        XCTAssertEqual(
            WingSession.resolveCloseAction(activePanel: nil, hasFocusedTile: false),
            .noop
        )
    }

    func testCommandToControlMappingAndRepeatableWingKeys() {
        // Cmd+C / Cmd+V / Cmd+X / Cmd+A / Cmd+Z / Cmd+F / Cmd+T remap Cmd (0x40) -> Ctrl (0x04) for non-Apple peer
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x06, shift: false, control: false, alternate: false, command: true,
                pressedEvdev: [125, 46], arrangement: .wingOnRight, isConnected: true,
                mapCommandToControl: true, peerIsApple: false
            ),
            .forwardToWing(evdev: 46, modifiers: 0x04)
        )
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x19, shift: false, control: false, alternate: false, command: true,
                pressedEvdev: [125, 47], arrangement: .wingOnRight, isConnected: true,
                mapCommandToControl: true, peerIsApple: false
            ),
            .forwardToWing(evdev: 47, modifiers: 0x04)
        )
        // Shift is preserved (Cmd+Shift+Z -> Ctrl+Shift+Z = 0x05)
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x1D, shift: true, control: false, alternate: false, command: true,
                pressedEvdev: [125, 42, 44], arrangement: .wingOnRight, isConnected: true,
                mapCommandToControl: true, peerIsApple: false
            ),
            .forwardToWing(evdev: 44, modifiers: 0x05)
        )
        // Cmd+W stays Super (0x40), never remapped to Ctrl
        XCTAssertEqual(
            WingSession.routeKeyWhileOnWing(
                hidUsage: 0x1A, shift: false, control: false, alternate: false, command: true,
                pressedEvdev: [125, 17], arrangement: .wingOnRight, isConnected: true,
                mapCommandToControl: true, peerIsApple: false
            ),
            .forwardToWing(evdev: 17, modifiers: 0x40)
        )
        // Toggle OFF or Apple peer keeps Cmd (0x40) untouched
        XCTAssertEqual(
            WingSession.remapCommandToControlIfNeeded(
                hidUsage: 0x06, shift: false, control: false, alternate: false, command: true,
                enabled: false, peerIsApple: false
            ),
            0x40
        )
        XCTAssertEqual(
            WingSession.remapCommandToControlIfNeeded(
                hidUsage: 0x06, shift: false, control: false, alternate: false, command: true,
                enabled: true, peerIsApple: true
            ),
            0x40
        )

        // Smooth repeat allows Backspace, Arrows, Letters, Shift+Letter; blocks Super/Ctrl chords & modifiers
        XCTAssertTrue(WingSession.isRepeatableWingKey(hidUsage: 0x2A, modifiers: 0)) // Backspace
        XCTAssertTrue(WingSession.isRepeatableWingKey(hidUsage: 0x50, modifiers: 0)) // Left Arrow
        XCTAssertTrue(WingSession.isRepeatableWingKey(hidUsage: 0x04, modifiers: 0x01)) // Shift+A
        XCTAssertFalse(WingSession.isRepeatableWingKey(hidUsage: 0x1A, modifiers: 0x08)) // Super+W
        XCTAssertFalse(WingSession.isRepeatableWingKey(hidUsage: 0xE2, modifiers: 0x08)) // Alt modifier itself
    }

    func testClipboardSha256LoopGuard() {
        let guardObj = WingClipboardGuard()
        let first = Data("hello wing clipboard".utf8)

        // First local copy sends
        let send1 = guardObj.shouldSend(data: first)
        XCTAssertTrue(send1.send)
        XCTAssertEqual(send1.sha256.count, 64)

        // Identical duplicate is suppressed
        let send2 = guardObj.shouldSend(data: first)
        XCTAssertFalse(send2.send)

        // Incoming peer clipboard arms guard so local UIPasteboard.changedNotification does NOT echo
        let incoming = Data("from secondary display".utf8)
        let incomingHash = guardObj.recordReceived(data: incoming)
        XCTAssertEqual(guardObj.lastSyncedSha256, incomingHash)
        XCTAssertFalse(guardObj.shouldSend(data: incoming).send)

        // Subsequent distinct local copy sends cleanly
        let next = Data("fresh local copy".utf8)
        XCTAssertTrue(guardObj.shouldSend(data: next).send)
    }

    func testLockstepSyncEnvelopesJsonRoundTrip() throws {
        // layout_sync
        let layoutMsg = WingLayoutSyncMessage(arrangement: .wingOnLeft, verticalAlign: -0.5)
        let layoutJson = try WingSession.encodeExtensionControl(.layoutSync(layoutMsg))
        XCTAssertTrue(layoutJson.contains("\"type\":\"layout_sync\""))
        XCTAssertTrue(layoutJson.contains("\"arrangement\":\"wing_on_left\""))
        XCTAssertTrue(layoutJson.contains("\"vertical_align\":-0.5"))
        XCTAssertEqual(WingSession.decodeExtensionControl(layoutJson), .layoutSync(layoutMsg))

        // screensaver_sync
        let ssMsg = WingScreensaverSyncMessage(
            active: true,
            effect: "matrix",
            seed: 987654321,
            startedAtMs: 1797649814676
        )
        let ssJson = try WingSession.encodeExtensionControl(.screensaverSync(ssMsg))
        XCTAssertTrue(ssJson.contains("\"type\":\"screensaver_sync\""))
        XCTAssertTrue(ssJson.contains("\"started_at_ms\":1797649814676"))
        XCTAssertEqual(WingSession.decodeExtensionControl(ssJson), .screensaverSync(ssMsg))

        // appearance_sync
        let appMsg = WingAppearanceSyncMessage(
            themeSlug: "tokyo-night",
            themeName: "Tokyo Night",
            isDark: true,
            paletteHex: ["background": "#1a1b26", "accent": "#7aa2f7"],
            wallpaperId: "1-tokyo-night.jpg",
            barStyle: "glassy",
            animationsEnabled: true,
            locked: false
        )
        let appJson = try WingSession.encodeExtensionControl(.appearanceSync(appMsg))
        XCTAssertTrue(appJson.contains("\"type\":\"appearance_sync\""))
        XCTAssertTrue(appJson.contains("\"theme_slug\":\"tokyo-night\""))
        XCTAssertTrue(appJson.contains("\"wallpaper_id\":\"1-tokyo-night.jpg\""))
        XCTAssertTrue(appJson.contains("\"bar_style\":\"glassy\""))
        XCTAssertTrue(appJson.contains("\"animations_enabled\":true"))
        XCTAssertEqual(WingSession.decodeExtensionControl(appJson), .appearanceSync(appMsg))
    }

    func testNativeUniFFIContinuityEnvelopesAndNormalizedCursorStep() throws {
        let layoutEnv = WingControlEnvelope.layoutSync(arrangement: .wingOnLeft, verticalAlign: -0.25)
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(layoutEnv)), layoutEnv)

        let saverEnv = WingControlEnvelope.screensaverSync(active: true, effect: "matrix", seed: 4242, startedAtMs: 999_001)
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(saverEnv)), saverEnv)

        let appEnv = WingControlEnvelope.appearanceSync(
            themeSlug: "tokyo-night",
            themeName: "Tokyo Night",
            isDark: true,
            paletteHex: ["accent": "#7aa2f7"],
            wallpaperId: "1-night.jpg",
            barStyle: "glassy",
            animationsEnabled: true,
            locked: false
        )
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(appEnv)), appEnv)

        let shapeEnv = WingControlEnvelope.cursorShape(shape: "ibeam")
        XCTAssertEqual(try WingSession.decodeControl(try WingSession.encodeControl(shapeEnv)), shapeEnv)

        let session = WingSession(
            arrangement: .wingOnRight,
            hostDisplay: WingDisplayRect(name: "Host", width: 1366, height: 1024, scale: 2.0),
            wingDisplay: WingDisplayRect(name: "Wing", width: 1200, height: 900, scale: 3.0)
        )
        _ = session.cursorTracker.enterWing(normalizedPos: 0.5)
        let step = session.cursorTracker.stepRemoteCursorNormalized(dx: 20, dy: 10, hostScale: 2.0, wingScale: 3.0, dtMs: 8.333)
        XCTAssertNil(step.crossing)
        XCTAssertGreaterThan(step.nx, 0.0)
        XCTAssertLessThan(step.nx, 1.0)
        XCTAssertGreaterThan(step.ny, 0.0)
        XCTAssertLessThan(step.ny, 1.0)
    }
}
