import QuartzCore
import UIKit
import XCTest
@testable import OPad

@MainActor
final class OmarchyThemedIconsTests: XCTestCase {
    private func sampleAverageRGB(_ image: UIImage) -> (r: Double, g: Double, b: Double, alphaFraction: Double) {
        guard let cg = image.cgImage else { return (0, 0, 0, 0) }
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0, 0) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rs = 0.0, gs = 0.0, bs = 0.0, count = 0.0
        for i in stride(from: 0, to: buf.count, by: 4) {
            let a = Double(buf[i + 3]) / 255.0
            if a > 0.2 {
                rs += Double(buf[i]) / a
                gs += Double(buf[i + 1]) / a
                bs += Double(buf[i + 2]) / a
                count += 1
            }
        }
        guard count > 0 else { return (0, 0, 0, 0) }
        return (rs / count, gs / count, bs / count, count / Double(w * h))
    }

    /// A name with no template must not search the bundle again on every redraw (each letter typed in the launcher).
    func testIconLookupsAreRememberedIncludingMisses() {
        let names = (0..<100).map { "No Such App \(UUID().uuidString) \($0)" }
        func pass() -> Double {
            let start = CACurrentMediaTime()
            for n in names { XCTAssertNil(OmarchyIconCatalog.templateForAppName(n)) }
            return (CACurrentMediaTime() - start) * 1000
        }
        let cold = pass(), warm = pass()
        print("ICON-LOOKUP 100 misses: first \(cold) ms, again \(warm) ms")
        XCTAssertLessThan(warm, cold)
        XCTAssertNotNil(OmarchyIconCatalog.templateURL(name: "firefox", set: .arcade))
        XCTAssertNotNil(OmarchyIconCatalog.templateURL(name: "firefox", set: .arcade))
    }

    /// `/v1/what` pollers must not reach LocalAuthentication or the Keychain each time.
    func testLockStatusFactsAreServedFromMemory() {
        LockController.forgetStatusFacts()
        func ms(_ body: () -> Void) -> Double { let s = CACurrentMediaTime(); body(); return (CACurrentMediaTime() - s) * 1000 }
        let cold = ms { _ = LockController.statusFactsForSnapshot() }
        let warm = ms { for _ in 0..<100 { _ = LockController.statusFactsForSnapshot() } } / 100
        print("LOCK-FACTS first \(cold) ms, again \(warm) ms")
        XCTAssertLessThan(warm, 1)
        XCTAssertEqual(LockController.statusFactsForSnapshot().biometry, LockController.biometryDiagnostic)
    }

    func testPapercraftAndArcadeIconsRenderWithNonEmptyInkAndRecolorPerTheme() throws {
        let pistachioLight = try OmarchyPalette("""
        mode = "light"
        accent = "#2A7A55"
        selection = "#CBE4CE"
        muted = "#5E6D66"
        background = "#F6FAF6"
        dark_background = "#ECF3EC"
        darker_background = "#DFEADF"
        lighter_background = "#DDEBDE"
        foreground = "#1E2230"
        dark_foreground = "#5E6D66"
        light_foreground = "#3A4250"
        bright_foreground = "#10131C"
        red = "#C8323A"
        yellow = "#8F6400"
        orange = "#B4521A"
        green = "#247A46"
        cyan = "#0F746E"
        blue = "#2F5AA8"
        magenta = "#96457F"
        """)
        let tokyoNight = try OmarchyPalette("""
        mode = "dark"
        accent = "#7aa2f7"
        selection = "#292e42"
        muted = "#414868"
        background = "#1a1b26"
        dark_background = "#16161e"
        darker_background = "#0e0e14"
        lighter_background = "#292e42"
        foreground = "#a9b1d6"
        dark_foreground = "#565f89"
        light_foreground = "#c0caf5"
        bright_foreground = "#c0caf5"
        red = "#f7768e"
        yellow = "#e0af68"
        orange = "#eb927b"
        green = "#9ece6a"
        cyan = "#449dab"
        blue = "#7aa2f7"
        magenta = "#ad8ee6"
        """)
        let pistIcons = OmarchyIconPalette(palette: pistachioLight)
        let tokyoIcons = OmarchyIconPalette(palette: tokyoNight)

        let templates = ["omarchy-browser", "omarchy-terminal", "btop", "nvim", "folio", "omacalc",
                         "omarchy-agent-codex", "omarchy-discord", "omarchy-spotify", "x", "youtube", "chatgpt"]
        for set in [OmarchyIconSet.papercraft, OmarchyIconSet.arcade] {
            for name in templates {
                let imgP = OmarchyThemedIcons.image(name: name, set: set, palette: pistIcons, side: 56, scale: 2)
                let imgT = OmarchyThemedIcons.image(name: name, set: set, palette: tokyoIcons, side: 56, scale: 2)
                XCTAssertNotNil(imgP, "Failed to render \(set.rawValue)/\(name) for Pistachio Light")
                XCTAssertNotNil(imgT, "Failed to render \(set.rawValue)/\(name) for Tokyo Night")
                let statsP = sampleAverageRGB(imgP!)
                let statsT = sampleAverageRGB(imgT!)
                XCTAssertGreaterThan(statsP.alphaFraction, 0.15, "\(set.rawValue)/\(name) rendered nearly empty")
                // Pistachio Light icon must differ noticeably in RGB from Tokyo Night icon (proving live theme recoloring)
                let colorDiff = abs(statsP.r - statsT.r) + abs(statsP.g - statsT.g) + abs(statsP.b - statsT.b)
                XCTAssertGreaterThan(colorDiff, 20.0, "\(set.rawValue)/\(name) did not recolor between themes")
            }
        }

        // Write a visual proof sheet to /tmp/opad-icons-proof.png for manual inspection
        let cols = 6, tile: CGFloat = 96, pad: CGFloat = 16
        let sheetW = CGFloat(cols) * tile + pad * 2
        let sheetH = CGFloat(4) * tile + pad * 3
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2
        fmt.opaque = true
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: sheetW, height: sheetH), format: fmt).image { ctx in
            // Top 2 rows: Pistachio Light background (#F6FAF6) — Papercraft + Arcade
            UIColor(red: 246/255, green: 250/255, blue: 246/255, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: tile * 2 + pad * 1.5))
            // Bottom 2 rows: Tokyo Night background (#1a1b26) — Papercraft + Arcade
            UIColor(red: 26/255, green: 27/255, blue: 38/255, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: tile * 2 + pad * 1.5, width: sheetW, height: tile * 2 + pad * 1.5))

            let showcase = ["omarchy-browser", "omarchy-terminal", "folio", "btop", "nvim", "omarchy-discord",
                            "omarchy-spotify", "omarchy-agent-codex", "omacalc", "x", "youtube", "chatgpt"]
            for (i, name) in showcase.enumerated() {
                let c = i % cols, r = i / cols
                let x = pad + CGFloat(c) * tile + 16
                let yLight = pad + CGFloat(r) * tile + 16
                if let im = OmarchyThemedIcons.image(name: name, set: .papercraft, palette: pistIcons, side: 64, scale: 2) {
                    im.draw(in: CGRect(x: x, y: yLight, width: 64, height: 64))
                }
                let yDark = pad * 2 + CGFloat(r + 2) * tile + 16
                let setDark: OmarchyIconSet = (r == 0) ? .papercraft : .arcade
                if let im = OmarchyThemedIcons.image(name: name, set: setDark, palette: tokyoIcons, side: 64, scale: 2) {
                    im.draw(in: CGRect(x: x, y: yDark, width: 64, height: 64))
                }
            }
        }
        try? sheet.pngData()?.write(to: URL(fileURLWithPath: "/tmp/opad-icons-proof.png"))
    }
}
