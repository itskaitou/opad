import CoreGraphics
import Foundation
import UIKit
import XCTest

final class FastControlTests: XCTestCase {

    func testDirtyGen304ZeroRenderUnder2ms() async throws {
        let tracker = ControlDirtyTracker()
        let fence = DisplayFrameFence(dirtyTracker: tracker)
        var config = ControlConfig()
        config.enabled = true
        config.token = "test-tok"
        let router = ControlRouter(config: config, host: "opad-test", dirtyTracker: tracker, frameFence: fence)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let liveCalls = Counter()
        let bgCalls = Counter()
        let stubPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])

        let authHeaders = ["authorization": "Bearer test-tok"]
        let firstLive = await router.handle(
            HTTPRequest(method: "GET", target: "/v1/screen?format=jpeg&max_dim=768&quality=0.80", headers: authHeaders, body: Data(), peer: "127.0.0.1"),
            screen: { _ in
                liveCalls.inc()
                return .image(data: stubPNG, mime: "image/jpeg", workspace: 1, mode: .monitor, width: 768, height: 576)
            },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(firstLive.status, 200)
        XCTAssertEqual(liveCalls.count, 1)
        let liveETag = try XCTUnwrap(firstLive.headers["ETag"])
        XCTAssertNotNil(firstLive.headers["X-Dirty-Gen"])
        XCTAssertNotNil(firstLive.headers["X-Frame-Epoch"])

        let firstBg = await router.handle(
            HTTPRequest(method: "GET", target: "/v1/bg/screen?session=worker&format=jpeg&max_dim=768", headers: authHeaders, body: Data(), peer: "127.0.0.1"),
            bgScreen: { _, _ in
                bgCalls.inc()
                return .image(data: stubPNG, mime: "image/jpeg", workspace: 0, mode: .monitor, width: 768, height: 576)
            },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(firstBg.status, 200)
        XCTAssertEqual(bgCalls.count, 1)
        let bgETag = try XCTUnwrap(firstBg.headers["ETag"])

        // Benchmark 100 live + 100 bg 304 hits -> MUST invoke snapshot 0 times and run in < 2 ms!
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(200)

        let liveReq304 = HTTPRequest(method: "GET", target: "/v1/screen?format=jpeg&max_dim=768&quality=0.80", headers: ["authorization": "Bearer test-tok", "if-none-match": liveETag], body: Data(), peer: "127.0.0.1"
        )
        for _ in 0..<100 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let r = await router.handle(liveReq304, screen: { _ in liveCalls.inc(); return .unavailable("should not render") }, execute: { _ in ["ok": true] })
            let dtMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            XCTAssertEqual(r.status, 304)
            XCTAssertEqual(r.headers["ETag"], liveETag)
            XCTAssertNotNil(r.headers["X-Dirty-Gen"])
            XCTAssertNotNil(r.headers["X-Frame-Epoch"])
            latenciesMs.append(dtMs)
        }

        let bgReq304 = HTTPRequest(method: "GET", target: "/v1/bg/screen?session=worker&format=jpeg&max_dim=768", headers: ["authorization": "Bearer test-tok", "if-none-match": bgETag], body: Data(), peer: "127.0.0.1"
        )
        for _ in 0..<100 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let r = await router.handle(bgReq304, bgScreen: { _, _ in bgCalls.inc(); return .unavailable("should not render") }, execute: { _ in ["ok": true] })
            let dtMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            XCTAssertEqual(r.status, 304)
            XCTAssertEqual(r.headers["ETag"], bgETag)
            latenciesMs.append(dtMs)
        }

        XCTAssertEqual(liveCalls.count, 1, "Zero-render 304 must NEVER invoke live snapshot")
        XCTAssertEqual(bgCalls.count, 1, "Zero-render 304 must NEVER invoke bg snapshot")

        let sorted = latenciesMs.sorted()
        let medianMs = sorted[sorted.count / 2]
        let p95Ms = sorted[Int(Double(sorted.count) * 0.95)]
        print(String(format: "BENCH_DIRTY_304: n=%d median=%.4fms p95=%.4fms", sorted.count, medianMs, p95Ms))
        XCTAssertLessThan(medianMs, 2.0, "Median dirty-gen 304 latency must be < 2 ms")
        XCTAssertLessThan(p95Ms, 2.0, "p95 dirty-gen 304 latency must be < 2 ms")

        // ?force=1 bypasses 304 fast path
        let forced = await router.handle(
            HTTPRequest(method: "GET", target: "/v1/screen?format=jpeg&max_dim=768&quality=0.80&force=1", headers: ["authorization": "Bearer test-tok", "if-none-match": liveETag], body: Data(), peer: "127.0.0.1"
            ),
            screen: { _ in liveCalls.inc(); return .image(data: stubPNG, mime: "image/jpeg", workspace: 1, mode: .monitor, width: 768, height: 576) },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(forced.status, 200)
        XCTAssertEqual(liveCalls.count, 2)

        // Marking dirty invalidates ETag immediately
        tracker.markDirty(scope: ControlScope.background("worker"), reason: "web_click")
        let afterDirty = await router.handle(
            bgReq304,
            bgScreen: { _, _ in bgCalls.inc(); return .image(data: stubPNG, mime: "image/jpeg", workspace: 0, mode: .monitor, width: 768, height: 576) },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(afterDirty.status, 200)
        XCTAssertEqual(bgCalls.count, 2)
        XCTAssertNotEqual(afterDirty.headers["ETag"], bgETag)
    }

    func testControlEventHubPushDeliveryAndReplay() {
        let tracker = ControlDirtyTracker()
        let fence = DisplayFrameFence(dirtyTracker: tracker)

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var events: [ControlEvent] = []
            func append(_ e: ControlEvent) { lock.lock(); events.append(e); lock.unlock() }
            var list: [ControlEvent] { lock.lock(); defer { lock.unlock() }; return events }
        }

        let allCol = Collector()
        let bgCol = Collector()
        let subAll = tracker.eventHub.subscribe(scopeFilter: "all") { allCol.append($0) }
        let subBg = tracker.eventHub.subscribe(scopeFilter: "bg:agent") { bgCol.append($0) }
        XCTAssertEqual(tracker.eventHub.subscriberCount, 2)

        tracker.markDirty(scope: ControlScope.background("agent"), reason: "bg_open")
        tracker.markDirty(scope: ControlScope.wing, reason: "wing_workspace", bumpFrameEpoch: true)
        fence.beginLiveRun(runId: "run-42", hudEnabled: true)
        fence.handlePhysicalInput(source: .keyboard)

        XCTAssertEqual(bgCol.list.count, 1)
        XCTAssertEqual(bgCol.list[0].scope, "bg:agent")
        XCTAssertEqual(bgCol.list[0].event, "dirty")

        let allTypes = allCol.list.map(\.event)
        XCTAssertTrue(allTypes.contains("dirty"))
        XCTAssertTrue(allTypes.contains("wing"))
        XCTAssertTrue(allTypes.contains("copilot"))
        XCTAssertTrue(allTypes.contains("input.nack"))

        let sseBytes = allCol.list.last!.sseFormatted()
        let sseText = String(data: sseBytes, encoding: .utf8) ?? ""
        XCTAssertTrue(sseText.contains("event: input.nack\n"))
        XCTAssertTrue(sseText.contains("\"runId\":\"run-42\""))
        XCTAssertTrue(sseText.contains("\"source\":\"keyboard\""))

        // Replay via Last-Event-ID
        let replayCol = Collector()
        let firstId = allCol.list[0].id
        let subReplay = tracker.eventHub.subscribe(scopeFilter: "all", lastEventId: firstId) { replayCol.append($0) }
        XCTAssertEqual(replayCol.list.count, allCol.list.count - 1)

        tracker.eventHub.unsubscribe(subAll)
        tracker.eventHub.unsubscribe(subBg)
        tracker.eventHub.unsubscribe(subReplay)
        XCTAssertEqual(tracker.eventHub.subscriberCount, 0)
    }

    func testJpeg768pQueryAndDownscale() throws {
        let parsed = try ControlScreenQuery.parse("format=jpeg&max_dim=768&quality=0.80").get()
        XCTAssertEqual(parsed.format, .jpeg)
        XCTAssertEqual(parsed.maxDim, 768)
        XCTAssertEqual(parsed.quality, 0.80, accuracy: 0.001)
        XCTAssertFalse(parsed.force)

        let landscape = parsed.fitted(width: 2732, height: 2048)
        XCTAssertEqual(landscape.width, 768)
        XCTAssertEqual(landscape.height, 576)

        let portrait = parsed.fitted(width: 1080, height: 2400)
        XCTAssertEqual(portrait.width, 346)
        XCTAssertEqual(portrait.height, 768)

        let small = parsed.fitted(width: 400, height: 300)
        XCTAssertEqual(small.width, 400)
        XCTAssertEqual(small.height, 300)

        // Encode a real CoreGraphics image at 768x576 JPEG
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let img = UIGraphicsImageRenderer(size: CGSize(width: landscape.width, height: landscape.height), format: fmt).image { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: landscape.width, height: landscape.height))
        }
        let jpeg = try XCTUnwrap(img.jpegData(compressionQuality: parsed.quality))
        XCTAssertGreaterThan(jpeg.count, 100)
        XCTAssertEqual(jpeg[0], 0xFF)
        XCTAssertEqual(jpeg[1], 0xD8)
    }

    func testDisplayFrameFenceStaleEpochAndLiveVsBgPreemption() async {
        let tracker = ControlDirtyTracker()
        let fence = DisplayFrameFence(dirtyTracker: tracker)
        var config = ControlConfig()
        config.enabled = true
        config.token = "tok"
        let router = ControlRouter(config: config, host: "opad-test", dirtyTracker: tracker, frameFence: fence)
        let headers = ["authorization": "Bearer tok"]

        let oldEpoch = tracker.frameEpoch
        tracker.bumpFrameEpoch(reason: "layout_change")

        // Stale frame epoch -> HTTP 409 stale_frame_epoch
        let staleBody = try! JSONSerialization.data(withJSONObject: ["action": "togglesplit", "expectedFrameEpoch": oldEpoch])
        let staleResp = await router.handle(
            HTTPRequest(method: "POST", target: "/v1/action", headers: headers, body: staleBody, peer: "127.0.0.1"),
            drive: { _ in .ok() },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(staleResp.status, 409)
        let staleJSON = (try? JSONSerialization.jsonObject(with: staleResp.body) as? [String: Any]) ?? [:]
        XCTAssertEqual(staleJSON["error"] as? String, "stale_frame_epoch")

        // Live co-pilot run preempted by physical touch -> HTTP 409 input.nack
        fence.beginLiveRun(runId: "live-1", hudEnabled: true)
        XCTAssertTrue(fence.activeLiveHudEnabled)
        let pre = fence.handlePhysicalInput(source: .touch)
        XCTAssertEqual(pre.preemptedRunId, "live-1")
        XCTAssertNil(fence.activeLiveRunId)

        let nackBody = try! JSONSerialization.data(withJSONObject: ["action": "togglesplit", "runId": "live-1"])
        let nackResp = await router.handle(
            HTTPRequest(method: "POST", target: "/v1/action", headers: headers, body: nackBody, peer: "127.0.0.1"),
            drive: { _ in .ok() },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(nackResp.status, 409)
        let nackJSON = (try? JSONSerialization.jsonObject(with: nackResp.body) as? [String: Any]) ?? [:]
        XCTAssertEqual(nackJSON["error"] as? String, "input.nack")
        XCTAssertEqual(nackJSON["source"] as? String, "touch")

        // Background `bg` route is NEVER preempted by foreground physical input!
        let bgBody = try! JSONSerialization.data(withJSONObject: ["session": "worker", "action": "scroll", "direction": "down", "runId": "live-1"])
        let bgResp = await router.handle(
            HTTPRequest(method: "POST", target: "/v1/bg/web", headers: headers, body: bgBody, peer: "127.0.0.1"),
            drive: { _ in .ok(["scrolled": true]) },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(bgResp.status, 200)
    }

    func testFastCommandRouterTier0AndVLMProtocol() throws {
        XCTAssertEqual(FastCommandRouter.parse("workspace 3"), .switchWorkspace(3))
        XCTAssertEqual(FastCommandRouter.parse("next workspace"), .nextWorkspace)
        XCTAssertEqual(FastCommandRouter.parse("prev workspace"), .prevWorkspace)
        XCTAssertEqual(FastCommandRouter.parse("focus left"), .focusDirection("left"))
        XCTAssertEqual(FastCommandRouter.parse("focus wing"), .focusMonitor("wing"))
        XCTAssertEqual(FastCommandRouter.parse("focus host"), .focusMonitor("host"))
        XCTAssertEqual(FastCommandRouter.parse("throw to wing"), .throwToWing)
        XCTAssertEqual(FastCommandRouter.parse("scroll down"), .scroll(direction: "down", pixels: 480))
        XCTAssertEqual(FastCommandRouter.parse("scroll top"), .scroll(direction: "top", pixels: nil))
        XCTAssertEqual(FastCommandRouter.parse("open terminal"), .openTerminal(host: nil))
        XCTAssertEqual(FastCommandRouter.parse("open browser example.com"), .openBrowser(url: "https://example.com"))
        XCTAssertEqual(FastCommandRouter.parse("close tile"), .closeTile)
        XCTAssertEqual(FastCommandRouter.parse("toggle split"), .toggleSplit)
        XCTAssertEqual(FastCommandRouter.parse("fullscreen"), .toggleFullscreen)
        XCTAssertEqual(FastCommandRouter.parse("click #4"), .clickTarget(ref: 4, label: nil))
        XCTAssertEqual(FastCommandRouter.parse("click Sign In"), .clickTarget(ref: nil, label: "Sign In"))
        XCTAssertEqual(FastCommandRouter.parse("type hello world"), .typeText("hello world"))

        // Tier-1 config defaults to disabled & empty (zero hardcoded endpoints)
        let defCfg = FastCommandVLMConfig()
        XCTAssertFalse(defCfg.isConfigured)
        XCTAssertEqual(FastCommandVLMProtocol.completionsURL(from: "http://127.0.0.1:8080")?.absoluteString, "http://127.0.0.1:8080/v1/chat/completions")

        let reqBody = try XCTUnwrap(FastCommandVLMProtocol.buildRequestBody(
            model: "local-vlm",
            command: "click login",
            sightSummary: "{}",
            frameEpoch: 7,
            jpegData: Data([0xFF, 0xD8, 0xFF])
        ))
        let reqText = (String(data: reqBody, encoding: .utf8) ?? "").replacingOccurrences(of: "\\/", with: "/")
        XCTAssertTrue(reqText.contains("data:image/jpeg;base64,"))
        XCTAssertTrue(reqText.contains("FrameEpoch: 7"))

        let vlmResp = Data(#"{"choices":[{"message":{"content":"{\"action\":\"click\",\"ref\":9,\"label\":\"Login\"}"}}]}"#.utf8)
        XCTAssertEqual(FastCommandVLMProtocol.parseAction(fromResponseJSON: vlmResp), .clickTarget(ref: 9, label: "Login"))
    }

    func testWingMonitorTargetingAndSightState() async throws {
        let tracker = ControlDirtyTracker()
        let fence = DisplayFrameFence(dirtyTracker: tracker)
        var config = ControlConfig()
        config.enabled = true
        config.token = "tok"
        let router = ControlRouter(config: config, host: "opad-test", dirtyTracker: tracker, frameFence: fence)
        let headers = ["authorization": "Bearer tok"]

        final class Box: @unchecked Sendable { var captured: ControlAction? }
        let box = Box()

        // Uniform `"monitor": "wing"` on /v1/workspace routes cleanly to .wingAction(op: "workspace", workspace: 4)
        let wsBody = try JSONSerialization.data(withJSONObject: ["workspace": 4, "monitor": "wing"])
        let wsResp = await router.handle(
            HTTPRequest(method: "POST", target: "/v1/workspace", headers: headers, body: wsBody, peer: "127.0.0.1"),
            drive: { action in box.captured = action; return .ok(["workspace": 4]) },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(wsResp.status, 200)
        XCTAssertEqual(box.captured, .wingAction(.init(op: "workspace", workspace: 4)))

        // Direct POST /v1/wing/action
        let actBody = try JSONSerialization.data(withJSONObject: ["op": "throw-to-wing", "workspace": 5])
        let actResp = await router.handle(
            HTTPRequest(method: "POST", target: "/v1/wing/action", headers: headers, body: actBody, peer: "127.0.0.1"),
            drive: { action in box.captured = action; return .ok(["thrown": true]) },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(actResp.status, 200)
        XCTAssertEqual(box.captured, .wingAction(.init(op: "throw-to-wing", workspace: 5)))

        // Unified ShellSight state includes frameEpoch, dirtyGen, bgSessions, and Monitor 2 Wing
        let sight = ControlSightState(
            host: "opad-test",
            locked: false,
            active: 1,
            monitors: [.init(name: "ipad", width: 2732, height: 2048, scale: 2, focused: false, workspace: 1)],
            spaces: [],
            frameEpoch: 11,
            dirtyGen: 5,
            wing: .init(
                connected: true,
                state: "active_on_wing",
                side: "right",
                activeMonitor: "wing",
                activeWingWorkspace: 4,
                peerName: "Secondary",
                transport: "usb-c",
                rttMs: 0.5,
                dirtyGen: 3,
                frameEpoch: 11
            ),
            bgSessions: ["worker"]
        )
        let json = sight.json
        XCTAssertEqual(json["frameEpoch"] as? UInt64, 11)
        XCTAssertEqual(json["dirtyGen"] as? UInt64, 5)
        XCTAssertEqual(json["bgSessions"] as? [String], ["worker"])
        let monitors = try XCTUnwrap(json["monitors"] as? [[String: Any]])
        XCTAssertEqual(monitors.count, 2)
        XCTAssertEqual(monitors[1]["role"] as? String, "wing")
        let wing = try XCTUnwrap(json["wing"] as? [String: Any])
        XCTAssertEqual(wing["activeMonitor"] as? String, "wing")
        XCTAssertEqual(wing["activeWingWorkspace"] as? Int, 4)
    }
}
