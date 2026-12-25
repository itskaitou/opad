import Foundation
import JavaScriptCore
import XCTest

final class WebEscapeDispatchTests: XCTestCase {
    // MARK: - JS Dispatch Payload & Runtime Execution

    func testDispatchScriptContainsCancelableEscapeKeydownAndKeyup() {
        let script = WebEscapeDispatch.dispatchScript()
        XCTAssertTrue(script.contains("KeyboardEvent"))
        XCTAssertTrue(script.contains("'keydown'"))
        XCTAssertTrue(script.contains("'keyup'"))
        XCTAssertTrue(script.contains("'Escape'"))
        XCTAssertTrue(script.contains("keyCode: 27"))
        XCTAssertTrue(script.contains("which: 27"))
        XCTAssertTrue(script.contains("bubbles: true"))
        XCTAssertTrue(script.contains("cancelable: true"))
        XCTAssertTrue(script.contains("defaultPrevented"))
        XCTAssertTrue(script.contains("document.activeElement"))
        XCTAssertTrue(script.contains("document.querySelector('canvas')"))
    }

    func testDispatchScriptExecutesAgainstMockDOMForActiveElementAndCanvasFallback() throws {
        func runDOM(activeIsBody: Bool, hasCanvas: Bool, preventDefaultOnDown: Bool) throws -> (handled: Bool, events: [[String: Any]]) {
            let ctx = try XCTUnwrap(JSContext())
            var jsError: String?
            ctx.exceptionHandler = { _, exception in
                jsError = exception?.toString()
            }
            let harness = """
            var recorded = [];
            function makeTarget(name) {
              return {
                name: name,
                dispatchEvent: function(ev) {
                  recorded.push({
                    target: name,
                    type: ev.type,
                    key: ev.key,
                    code: ev.code,
                    keyCode: ev.keyCode,
                    which: ev.which,
                    bubbles: ev.bubbles,
                    cancelable: ev.cancelable
                  });
                  if (ev.type === 'keydown' && \(preventDefaultOnDown ? "true" : "false")) {
                    ev.preventDefault();
                  }
                  return !ev.defaultPrevented;
                }
              };
            }
            function KeyboardEvent(type, init) {
              this.type = type;
              this.key = init.key;
              this.code = init.code;
              this.keyCode = init.keyCode;
              this.which = init.which;
              this.bubbles = Boolean(init.bubbles);
              this.cancelable = Boolean(init.cancelable);
              this.defaultPrevented = false;
              this.preventDefault = function() {
                if (this.cancelable) { this.defaultPrevented = true; }
              };
            }
            var body = makeTarget('body');
            var activeInput = makeTarget('input');
            var canvas = makeTarget('canvas');
            var document = {
              body: body,
              activeElement: \(activeIsBody ? "body" : "activeInput"),
              querySelector: function(sel) {
                return (sel === 'canvas' && \(hasCanvas ? "true" : "false")) ? canvas : null;
              },
              dispatchEvent: makeTarget('document').dispatchEvent
            };
            """
            ctx.evaluateScript(harness)
            let result = ctx.evaluateScript(WebEscapeDispatch.dispatchScript())
            XCTAssertNil(jsError, "JS error: \(jsError ?? "")")
            let handled = result?.toBool() ?? false
            let events = (ctx.objectForKeyedSubscript("recorded")?.toArray() as? [[String: Any]]) ?? []
            return (handled, events)
        }

        // Focused element with preventDefault() -> returns true, targets activeElement.
        let modalRun = try runDOM(activeIsBody: false, hasCanvas: true, preventDefaultOnDown: true)
        XCTAssertTrue(modalRun.handled)
        XCTAssertEqual(modalRun.events.count, 2)
        XCTAssertEqual(modalRun.events[0]["target"] as? String, "input")
        XCTAssertEqual(modalRun.events[0]["type"] as? String, "keydown")
        XCTAssertEqual(modalRun.events[0]["key"] as? String, "Escape")
        XCTAssertEqual(modalRun.events[0]["code"] as? String, "Escape")
        XCTAssertEqual(modalRun.events[0]["keyCode"] as? Int, 27)
        XCTAssertEqual(modalRun.events[0]["which"] as? Int, 27)
        XCTAssertEqual(modalRun.events[0]["bubbles"] as? Bool, true)
        XCTAssertEqual(modalRun.events[0]["cancelable"] as? Bool, true)
        XCTAssertEqual(modalRun.events[1]["type"] as? String, "keyup")

        // Body active with canvas present and no preventDefault() -> targets canvas, returns false.
        let canvasRun = try runDOM(activeIsBody: true, hasCanvas: true, preventDefaultOnDown: false)
        XCTAssertFalse(canvasRun.handled)
        XCTAssertEqual(canvasRun.events.count, 2)
        XCTAssertEqual(canvasRun.events[0]["target"] as? String, "canvas")
        XCTAssertEqual(canvasRun.events[1]["target"] as? String, "canvas")

        // Body active without canvas -> falls back to body.
        let bodyRun = try runDOM(activeIsBody: true, hasCanvas: false, preventDefaultOnDown: false)
        XCTAssertFalse(bodyRun.handled)
        XCTAssertEqual(bodyRun.events.first?["target"] as? String, "body")
    }

    // MARK: - Case A: graveAsEscape Routing on .web Tiles

    func testGraveAsEscapeOnNonFullscreenWebForwardsToPageWithoutSwallowing() {
        let route = WebEscapeDispatch.routeGraveEscapeOnWeb(
            panelAction: nil,
            chromeOrOverlayWantsEscape: false,
            webChromeWantsEscape: false,
            workspaceFullscreen: false,
            pageEscape: .none
        )
        XCTAssertEqual(route, .dispatchToWeb(exitFullscreenIfUnhandled: false))
    }

    func testGraveAsEscapeOnFullscreenWebExitsOnlyWhenUnhandled() {
        let route = WebEscapeDispatch.routeGraveEscapeOnWeb(
            panelAction: nil,
            chromeOrOverlayWantsEscape: false,
            webChromeWantsEscape: false,
            workspaceFullscreen: true,
            pageEscape: .none
        )
        XCTAssertEqual(route, .dispatchToWeb(exitFullscreenIfUnhandled: true))
        XCTAssertFalse(WebEscapeDispatch.shouldExitFullscreen(after: .handled, wasFullscreen: true))
        XCTAssertTrue(WebEscapeDispatch.shouldExitFullscreen(after: .unhandled, wasFullscreen: true))
        XCTAssertTrue(WebEscapeDispatch.shouldExitFullscreen(after: .failedOrTimedOut, wasFullscreen: true))
    }

    func testGraveAsEscapeOnFullscreenWebRespectsPageModalWithoutForceExitingFullscreen() {
        let modalRoute = WebEscapeDispatch.routeGraveEscapeOnWeb(
            panelAction: nil,
            chromeOrOverlayWantsEscape: false,
            webChromeWantsEscape: false,
            workspaceFullscreen: true,
            pageEscape: .modal
        )
        XCTAssertEqual(modalRoute, .dispatchToWeb(exitFullscreenIfUnhandled: false))

        let selectRoute = WebEscapeDispatch.routeGraveEscapeOnWeb(
            panelAction: nil,
            chromeOrOverlayWantsEscape: false,
            webChromeWantsEscape: false,
            workspaceFullscreen: true,
            pageEscape: .select
        )
        XCTAssertEqual(selectRoute, .dispatchToWeb(exitFullscreenIfUnhandled: false))
    }

    func testGraveAsEscapePrioritizesShellPanelsOverlaysAndWebChrome() {
        XCTAssertEqual(
            WebEscapeDispatch.routeGraveEscapeOnWeb(
                panelAction: "modal-escape",
                chromeOrOverlayWantsEscape: true,
                webChromeWantsEscape: true,
                workspaceFullscreen: true,
                pageEscape: .none
            ),
            .chromeAction("modal-escape")
        )
        XCTAssertEqual(
            WebEscapeDispatch.routeGraveEscapeOnWeb(
                panelAction: nil,
                chromeOrOverlayWantsEscape: true,
                webChromeWantsEscape: true,
                workspaceFullscreen: true,
                pageEscape: .none
            ),
            .chromeAction("escape")
        )
        XCTAssertEqual(
            WebEscapeDispatch.routeGraveEscapeOnWeb(
                panelAction: nil,
                chromeOrOverlayWantsEscape: false,
                webChromeWantsEscape: true,
                workspaceFullscreen: true,
                pageEscape: .none
            ),
            .chromeAction("web-escape")
        )
    }

    // MARK: - Case B: Physical Esc in Fullscreen .web Tiles

    func testPhysicalFullscreenWebEscapeChecksPageBeforeExiting() {
        XCTAssertEqual(
            WebEscapeDispatch.routePhysicalFullscreenEscapeOnWeb(
                workspaceFullscreen: true,
                chromeWantsEscape: false,
                pageEscape: .none
            ),
            .dispatchAndMaybeExitFullscreen
        )
        // Page modal consumed Escape -> stay fullscreen.
        XCTAssertFalse(WebEscapeDispatch.shouldExitFullscreen(after: .handled, wasFullscreen: true))
        // Page ignored Escape -> exit fullscreen.
        XCTAssertTrue(WebEscapeDispatch.shouldExitFullscreen(after: .unhandled, wasFullscreen: true))
        // Hung page / JS error / timeout -> safely exit fullscreen so user is never trapped.
        XCTAssertTrue(WebEscapeDispatch.shouldExitFullscreen(after: .failedOrTimedOut, wasFullscreen: true))
        // Non-fullscreen never toggles fullscreen.
        XCTAssertFalse(WebEscapeDispatch.shouldExitFullscreen(after: .unhandled, wasFullscreen: false))
        XCTAssertFalse(WebEscapeDispatch.shouldExitFullscreen(after: .failedOrTimedOut, wasFullscreen: false))
    }

    func testPhysicalFullscreenWebEscapeStaysWithPageWhenPageEscapeModalOrSelectIsActive() {
        XCTAssertEqual(
            WebEscapeDispatch.routePhysicalFullscreenEscapeOnWeb(
                workspaceFullscreen: true,
                chromeWantsEscape: false,
                pageEscape: .modal
            ),
            .passToPageDirectly
        )
        XCTAssertEqual(
            WebEscapeDispatch.routePhysicalFullscreenEscapeOnWeb(
                workspaceFullscreen: true,
                chromeWantsEscape: false,
                pageEscape: .select
            ),
            .passToPageDirectly
        )
        XCTAssertEqual(
            WebEscapeDispatch.routePhysicalFullscreenEscapeOnWeb(
                workspaceFullscreen: true,
                chromeWantsEscape: true,
                pageEscape: .none
            ),
            .passToPageDirectly
        )
        XCTAssertEqual(
            WebEscapeDispatch.routePhysicalFullscreenEscapeOnWeb(
                workspaceFullscreen: false,
                chromeWantsEscape: false,
                pageEscape: .none
            ),
            .passToPageDirectly
        )
    }

    func testInterpretEvalResultHandlesBoolNSNumberNilAndError() {
        struct DummyError: Error {}
        XCTAssertEqual(WebEscapeDispatch.interpretEvalResult(value: true, error: nil), .handled)
        XCTAssertEqual(WebEscapeDispatch.interpretEvalResult(value: false, error: nil), .unhandled)
        XCTAssertEqual(WebEscapeDispatch.interpretEvalResult(value: NSNumber(value: 1), error: nil), .handled)
        XCTAssertEqual(WebEscapeDispatch.interpretEvalResult(value: NSNumber(value: 0), error: nil), .unhandled)
        XCTAssertEqual(WebEscapeDispatch.interpretEvalResult(value: nil, error: nil), .unhandled)
        XCTAssertEqual(WebEscapeDispatch.interpretEvalResult(value: true, error: DummyError()), .failedOrTimedOut)
        XCTAssertEqual(WebEscapeDispatch.fullscreenFallbackTimeoutNanoseconds, 150_000_000)
    }
}
