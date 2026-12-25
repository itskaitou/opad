import Foundation
import XCTest

final class PowerAndTailscaleRecoveryTests: XCTestCase {
    // MARK: - OnDeviceLinuxBackgroundIdlePolicy

    func testBackgroundIdlePolicyPausesOnlyWhenAllConditionsHold() {
        XCTAssertFalse(OnDeviceLinuxBackgroundIdlePolicy.shouldPauseForIdle(
            keepAliveInBackground: false, isBackgrounded: true, isRunning: true, idleSeconds: 600
        ))
        XCTAssertFalse(OnDeviceLinuxBackgroundIdlePolicy.shouldPauseForIdle(
            keepAliveInBackground: true, isBackgrounded: false, isRunning: true, idleSeconds: 600
        ))
        XCTAssertFalse(OnDeviceLinuxBackgroundIdlePolicy.shouldPauseForIdle(
            keepAliveInBackground: true, isBackgrounded: true, isRunning: false, idleSeconds: 600
        ))
        XCTAssertFalse(OnDeviceLinuxBackgroundIdlePolicy.shouldPauseForIdle(
            keepAliveInBackground: true, isBackgrounded: true, isRunning: true, idleSeconds: 299.9
        ))
        XCTAssertTrue(OnDeviceLinuxBackgroundIdlePolicy.shouldPauseForIdle(
            keepAliveInBackground: true, isBackgrounded: true, isRunning: true, idleSeconds: 300.0
        ))
        XCTAssertTrue(OnDeviceLinuxBackgroundIdlePolicy.shouldPauseForIdle(
            keepAliveInBackground: true, isBackgrounded: true, isRunning: true, idleSeconds: 900.0
        ))
    }

    // MARK: - SystemTailscaleDetector IPv4 & Tunnel Detection

    func testTailscaleCGNATRangeBoundaries() {
        XCTAssertFalse(SystemTailscaleDetector.isTailscaleIPv4("100.63.255.255"))
        XCTAssertTrue(SystemTailscaleDetector.isTailscaleIPv4("100.64.0.0"))
        XCTAssertTrue(SystemTailscaleDetector.isTailscaleIPv4("100.64.0.11"))
        XCTAssertTrue(SystemTailscaleDetector.isTailscaleIPv4("100.127.255.255"))
        XCTAssertFalse(SystemTailscaleDetector.isTailscaleIPv4("100.128.0.0"))
        XCTAssertFalse(SystemTailscaleDetector.isTailscaleIPv4("192.168.68.53"))
        XCTAssertFalse(SystemTailscaleDetector.isTailscaleIPv4("10.0.2.15"))
        XCTAssertFalse(SystemTailscaleDetector.isTailscaleIPv4("not-an-ip"))
    }

    func testDetectTunnelIPRequiresUpUtunOrTailscaleInterface() {
        let interfaces = [
            NetworkInterfaceSnapshot(name: "en0", ipv4: "192.168.68.53", isUp: true),
            NetworkInterfaceSnapshot(name: "en0", ipv4: "100.64.0.11", isUp: true),
            NetworkInterfaceSnapshot(name: "utun2", ipv4: "100.64.0.11", isUp: false),
            NetworkInterfaceSnapshot(name: "utun3", ipv4: "10.0.0.2", isUp: true),
            NetworkInterfaceSnapshot(name: "utun4", ipv4: "100.64.0.11", isUp: true),
        ]
        XCTAssertEqual(SystemTailscaleDetector.detectTunnelIP(interfaces: interfaces), "100.64.0.11")

        let noTunnel = [
            NetworkInterfaceSnapshot(name: "en0", ipv4: "192.168.68.53", isUp: true),
            NetworkInterfaceSnapshot(name: "utun2", ipv4: "100.64.0.11", isUp: false),
        ]
        XCTAssertNil(SystemTailscaleDetector.detectTunnelIP(interfaces: noTunnel))
    }

    func testConfigUsesTailscaleDetection() {
        let empty = Config()
        XCTAssertFalse(SystemTailscaleDetector.configUsesTailscale(empty))

        var withClip = Config()
        withClip.clipboardSync = ClipboardSyncConfig(enabled: true, endpointURL: "http://100.64.0.10:8480")
        XCTAssertTrue(SystemTailscaleDetector.configUsesTailscale(withClip))

        var withMagicDNS = Config()
        withMagicDNS.webApps = [WebPreset(name: "Desk", url: "https://desk.tail1234.ts.net")]
        XCTAssertTrue(SystemTailscaleDetector.configUsesTailscale(withMagicDNS))

        var lanOnly = Config()
        lanOnly.clipboardSync = ClipboardSyncConfig(enabled: true, endpointURL: "http://192.168.68.56:8480")
        XCTAssertFalse(SystemTailscaleDetector.configUsesTailscale(lanOnly))
    }

    func testAutoReloadWebErrorClassification() {
        XCTAssertTrue(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorNotConnectedToInternet))
        XCTAssertTrue(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorCannotConnectToHost))
        XCTAssertTrue(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorCannotFindHost))
        XCTAssertTrue(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorNetworkConnectionLost))
        XCTAssertTrue(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorDNSLookupFailed))
        XCTAssertTrue(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorTimedOut))
        XCTAssertFalse(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorCancelled))
        XCTAssertFalse(SystemTailscaleDetector.shouldAutoReloadWebError(code: NSURLErrorSecureConnectionFailed))
    }

    func testOfflinePillVisibilityRules() {
        // Hidden during boot grace
        XCTAssertFalse(SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: true, isOnline: true, isSystemTailscaleUp: false, isEmbeddedTailscaleConnected: false, withinBootGrace: true
        ))
        // Shown when config needs TS, Wi-Fi is online, and neither system nor embedded TS is up
        XCTAssertTrue(SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: true, isOnline: true, isSystemTailscaleUp: false, isEmbeddedTailscaleConnected: false, withinBootGrace: false
        ))
        // Hidden once system Tailscale comes up
        XCTAssertFalse(SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: true, isOnline: true, isSystemTailscaleUp: true, isEmbeddedTailscaleConnected: false, withinBootGrace: false
        ))
        // Hidden when embedded tsnet is connected
        XCTAssertFalse(SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: true, isOnline: true, isSystemTailscaleUp: false, isEmbeddedTailscaleConnected: true, withinBootGrace: false
        ))
        // Hidden when Wi-Fi itself is offline or config does not use Tailscale
        XCTAssertFalse(SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: true, isOnline: false, isSystemTailscaleUp: false, isEmbeddedTailscaleConnected: false, withinBootGrace: false
        ))
        XCTAssertFalse(SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: false, isOnline: true, isSystemTailscaleUp: false, isEmbeddedTailscaleConnected: false, withinBootGrace: false
        ))
    }
}
