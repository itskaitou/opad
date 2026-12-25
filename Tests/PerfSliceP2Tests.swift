import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
#if canImport(UIKit)
import UIKit
#endif

final class PerfSliceP2Tests: XCTestCase {
    private func makeTestPNG(width: Int, height: Int, in directory: URL, name: String = "wall.png") throws -> URL {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "PerfSliceP2Tests", code: 1)
        }
        ctx.setFillColor(red: 0.15, green: 0.25, blue: 0.55, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.90, green: 0.40, blue: 0.20, alpha: 1)
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let cgImage = ctx.makeImage() else {
            throw NSError(domain: "PerfSliceP2Tests", code: 2)
        }
        let url = directory.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "PerfSliceP2Tests", code: 3)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func testOmarchyPalettePrecomputedContrastMatchesThemeContrast() throws {
        let bundle = Bundle(for: Self.self)
        for name in StockThemeCatalogTests.all {
            let url = try XCTUnwrap(bundle.url(forResource: "colors", withExtension: "toml", subdirectory: "Themes/" + name), name)
            let palette = try OmarchyPalette(String(contentsOf: url, encoding: .utf8))
            let v = palette.values.mapValues { Int($0) }
            let expectedMuted = ThemeContrast.legible(
                v["dark_foreground"]!,
                anchor: v["foreground"]!,
                on: [v["background"]!, v["lighter_background"]!],
                minimum: 4.5
            )
            let expectedAccent = ThemeContrast.legible(
                v["accent"]!,
                anchor: v["foreground"]!,
                on: [v["background"]!],
                minimum: 3
            )
            XCTAssertEqual(palette.legibleFgMutedRGB, expectedMuted, "\(name) fgMuted mismatch")
            XCTAssertEqual(palette.legibleAccentRGB, expectedAccent, "\(name) accent mismatch")
        }
    }

    func testThemeDirectoryFingerprintSkipsUnchangedAndDetectsChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("opad-theme-fp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let missing1 = ThemeDirectoryFingerprint.compute(in: root)
        let missing2 = ThemeDirectoryFingerprint.compute(in: root)
        XCTAssertFalse(missing1.exists)
        XCTAssertEqual(missing1, missing2)

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let empty = ThemeDirectoryFingerprint.compute(in: root)
        XCTAssertTrue(empty.exists)
        XCTAssertNotEqual(missing1, empty)

        let themeDir = root.appendingPathComponent("custom-one", isDirectory: true)
        try FileManager.default.createDirectory(at: themeDir, withIntermediateDirectories: true)
        let colorsFile = themeDir.appendingPathComponent("colors.toml")
        try Data("background = '#111111'\n".utf8).write(to: colorsFile)

        let fp1 = ThemeDirectoryFingerprint.compute(in: root)
        let fp2 = ThemeDirectoryFingerprint.compute(in: root)
        XCTAssertEqual(fp1, fp2, "Unchanged theme folder must yield identical fingerprint")
        XCTAssertEqual(fp1.entries.count, 1)

        // Modifying colors.toml changes file size/mtime and invalidates fingerprint.
        try Data("background = '#222222'\nforeground = '#eeeeee'\n".utf8).write(to: colorsFile)
        let fp3 = ThemeDirectoryFingerprint.compute(in: root)
        XCTAssertNotEqual(fp1, fp3, "Modified colors.toml must invalidate fingerprint")

        // Removing the theme folder invalidates fingerprint again.
        try FileManager.default.removeItem(at: themeDir)
        let fp4 = ThemeDirectoryFingerprint.compute(in: root)
        XCTAssertNotEqual(fp3, fp4)
        XCTAssertTrue(fp4.entries.isEmpty)
    }

    func testWallpaperImageCacheDecodesOnceAndPreblursAt035x() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-wall-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try makeTestPNG(width: 1200, height: 800, in: dir)
        let center = NotificationCenter()
        let cache = WallpaperImageCache(notificationCenter: center)

        // First load decodes & downsamples to maxPixels = 600.
        let first = try XCTUnwrap(cache.loadImage(at: file, maxPixels: 600))
        XCTAssertEqual(first.image.width, 600)
        XCTAssertEqual(first.image.height, 400)
        XCTAssertEqual(cache.stats.decodedMisses, 1)
        XCTAssertEqual(cache.stats.decodedHits, 0)

        // Second load with identical path/stamp/maxPixels hits cache with zero re-decode.
        let second = try XCTUnwrap(cache.loadImage(at: file, maxPixels: 600))
        XCTAssertEqual(second.image.width, 600)
        XCTAssertEqual(cache.stats.decodedMisses, 1)
        XCTAssertEqual(cache.stats.decodedHits, 1)

        // Pre-blur runs once at 0.35x scale (210x140) and hits cache on subsequent calls.
        let blurred1 = try XCTUnwrap(cache.preblurredImage(for: first, radius: 18, displayScale: 2))
        XCTAssertEqual(blurred1.width, Int((600 * WallpaperImageCache.blurScale).rounded()))
        XCTAssertEqual(blurred1.height, Int((400 * WallpaperImageCache.blurScale).rounded()))
        XCTAssertEqual(cache.stats.blurredMisses, 1)
        XCTAssertEqual(cache.stats.blurredHits, 0)

        let blurred2 = try XCTUnwrap(cache.preblurredImage(for: second, radius: 18, displayScale: 2))
        XCTAssertEqual(blurred2.width, blurred1.width)
        XCTAssertEqual(blurred2.height, blurred1.height)
        XCTAssertEqual(cache.stats.blurredMisses, 1)
        XCTAssertEqual(cache.stats.blurredHits, 1)
    }

    #if canImport(UIKit)
    func testWallpaperImageCacheEvictsOnMemoryWarning() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-wall-mem-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try makeTestPNG(width: 400, height: 300, in: dir)
        let center = NotificationCenter()
        let cache = WallpaperImageCache(notificationCenter: center)

        let decoded = try XCTUnwrap(cache.loadImage(at: file, maxPixels: 400))
        _ = try XCTUnwrap(cache.preblurredImage(for: decoded, radius: 12, displayScale: 2))
        XCTAssertEqual(cache.stats.decodedMisses, 1)
        XCTAssertEqual(cache.stats.blurredMisses, 1)

        // Simulate iPadOS Jetsam memory warning.
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(cache.stats.memoryEvictions, 1)

        // Next access must miss both caches because they were evicted.
        let reloaded = try XCTUnwrap(cache.loadImage(at: file, maxPixels: 400))
        _ = try XCTUnwrap(cache.preblurredImage(for: reloaded, radius: 12, displayScale: 2))
        XCTAssertEqual(cache.stats.decodedMisses, 2)
        XCTAssertEqual(cache.stats.blurredMisses, 2)
    }
    #endif

    func testQuantizedPixelsBuckets() {
        XCTAssertEqual(WallpaperImageCache.quantizedPixels(for: CGSize(width: 1194, height: 834), scale: 2), 2560)
        XCTAssertEqual(WallpaperImageCache.quantizedPixels(for: CGSize(width: 100, height: 100), scale: 1), 256)
        XCTAssertEqual(WallpaperImageCache.quantizedPixels(for: CGSize(width: 4000, height: 3000), scale: 2), 5120)
        XCTAssertEqual(
            WallpaperImageCache.quantizedTargetSize(for: CGSize(width: 1389, height: 970), scale: 2),
            CGSize(width: 2816, height: 2048)
        )
        XCTAssertEqual(
            WallpaperImageCache.quantizedTargetSize(for: CGSize(width: 1194, height: 834), scale: 2),
            CGSize(width: 2560, height: 1792)
        )
        XCTAssertEqual(
            WallpaperImageCache.quantizedTargetSize(for: CGSize(width: 970, height: 1389), scale: 2),
            CGSize(width: 2048, height: 2816)
        )
    }

    func testFillAwareDecodingPreservesRetinaSharpnessOnUltrawideAnd3By2Wallpapers() throws {
        // Pure math checks for iPad Pro 11" landscape More Space (2778x1940), default (2388x1668), and portrait (1940x2778).
        XCTAssertEqual(
            WallpaperImageCache.fillMaxPixelSize(
                sourceSize: CGSize(width: 5120, height: 2199),
                targetPixelSize: CGSize(width: 2816, height: 2048)
            ),
            4769
        )
        XCTAssertEqual(
            WallpaperImageCache.fillMaxPixelSize(
                sourceSize: CGSize(width: 5120, height: 2199),
                targetPixelSize: CGSize(width: 2560, height: 1792)
            ),
            4173
        )
        XCTAssertEqual(
            WallpaperImageCache.fillMaxPixelSize(
                sourceSize: CGSize(width: 5120, height: 2199),
                targetPixelSize: CGSize(width: 2048, height: 2816)
            ),
            5120,
            "portrait caps cleanly at source's native 5120 px width"
        )
        XCTAssertEqual(
            WallpaperImageCache.fillMaxPixelSize(
                sourceSize: CGSize(width: 5120, height: 3415),
                targetPixelSize: CGSize(width: 2816, height: 2048)
            ),
            3071
        )

        let cache = WallpaperImageCache(notificationCenter: NotificationCenter())

        // 1. Real 5120x2199 bundled Midnight Pistachio wallpaper decoded for iPad Pro 11" landscape & portrait.
        let bundle = Bundle(for: Self.self)
        let webp = try XCTUnwrap(
            bundle.url(forResource: "6-almond-line", withExtension: "webp", subdirectory: "Wallpapers/midnight-pistachio")
        )
        let moreSpaceTarget = WallpaperImageCache.quantizedTargetSize(for: CGSize(width: 1389, height: 970), scale: 2)
        let decodedLandscape = try XCTUnwrap(cache.loadImage(at: webp, maxPixels: 2560, targetPixelSize: moreSpaceTarget))
        XCTAssertGreaterThanOrEqual(decodedLandscape.image.height, 1940, "5120x2199 landscape must NOT downscale to 1099px")
        XCTAssertGreaterThanOrEqual(decodedLandscape.image.width, 2778)
        XCTAssertLessThanOrEqual(decodedLandscape.image.width, 5120)

        let defaultTarget = WallpaperImageCache.quantizedTargetSize(for: CGSize(width: 1194, height: 834), scale: 2)
        let decodedDefault = try XCTUnwrap(cache.loadImage(at: webp, maxPixels: 2560, targetPixelSize: defaultTarget))
        XCTAssertGreaterThanOrEqual(decodedDefault.image.height, 1668)
        XCTAssertGreaterThanOrEqual(decodedDefault.image.width, 2388)

        let portraitTarget = WallpaperImageCache.quantizedTargetSize(for: CGSize(width: 970, height: 1389), scale: 2)
        let decodedPortrait = try XCTUnwrap(cache.loadImage(at: webp, maxPixels: 2560, targetPixelSize: portraitTarget))
        XCTAssertEqual(decodedPortrait.image.width, 5120)
        XCTAssertEqual(decodedPortrait.image.height, 2199)

        // Second lookup at same target hits cache cleanly (zero re-decode).
        let hitsBefore = cache.stats.decodedHits
        _ = try XCTUnwrap(cache.loadImage(at: webp, maxPixels: 2560, targetPixelSize: portraitTarget))
        XCTAssertEqual(cache.stats.decodedHits, hitsBefore + 1)

        // 2. Small picker thumbnails (targetPixelSize == nil) stay small & fast.
        let thumb = try XCTUnwrap(cache.loadImage(at: webp, maxPixels: 512))
        XCTAssertEqual(thumb.image.width, 512)
        XCTAssertLessThan(thumb.image.height, 300)

        // 3. Synthetic 5120x3415 (3:2) wallpaper decodes with width >= 2778 AND height >= 1940 (zero stretch).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-wall-3x2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let threeByTwo = try makeTestPNG(width: 5120, height: 3415, in: dir)
        let decoded3x2 = try XCTUnwrap(cache.loadImage(at: threeByTwo, maxPixels: 2560, targetPixelSize: moreSpaceTarget))
        XCTAssertGreaterThanOrEqual(decoded3x2.image.width, 2778)
        XCTAssertGreaterThanOrEqual(decoded3x2.image.height, 1940)
        XCTAssertLessThan(decoded3x2.image.width, 3400, "3:2 shouldn't waste RAM decoding at full 5120 when ~3071 fills 2048px height")
    }
}
