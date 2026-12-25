import CoreGraphics
import CoreImage
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Shared off-MainActor decoded & pre-blurred wallpaper cache.
/// - Decodes and downsamples each wallpaper once to screen-quantized pixels (eliminating duplicate 4K decodes).
/// - Pre-blurs a `0.35x` `CGImage` via CoreImage `CIGaussianBlur` clamped to extent so `GlassBackdrop`
///   renders with zero per-frame live `.blur()` GPU cost.
/// - Backed by bounded `NSCache`s and automatically clears on `UIApplication.didReceiveMemoryWarningNotification`.
final class WallpaperImageCache: @unchecked Sendable {
    static let shared = WallpaperImageCache()

    /// Linear downscale factor used when pre-blurring wallpaper images for `GlassBackdrop`.
    static let blurScale: CGFloat = 0.35

    struct DecodedWallpaper: Sendable {
        let path: String
        let stamp: String
        let image: CGImage
    }

    struct Stats: Equatable, Sendable {
        var decodedHits: Int = 0
        var decodedMisses: Int = 0
        var blurredHits: Int = 0
        var blurredMisses: Int = 0
        var memoryEvictions: Int = 0
    }

    private final class DecodedEntry: NSObject {
        let wallpaper: DecodedWallpaper
        init(_ wallpaper: DecodedWallpaper) { self.wallpaper = wallpaper }
    }

    private final class BlurredEntry: NSObject {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let decodedCache = NSCache<NSString, DecodedEntry>()
    private let blurredCache = NSCache<NSString, BlurredEntry>()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let statsLock = NSLock()
    private var _stats = Stats()
    private var memoryWarningObserver: NSObjectProtocol?
    private let notificationCenter: NotificationCenter

    init(
        decodedCountLimit: Int = 3,
        decodedCostLimit: Int = 96 * 1024 * 1024,
        blurredCountLimit: Int = 4,
        blurredCostLimit: Int = 12 * 1024 * 1024,
        notificationCenter: NotificationCenter = .default
    ) {
        self.notificationCenter = notificationCenter
        decodedCache.countLimit = decodedCountLimit
        decodedCache.totalCostLimit = decodedCostLimit
        blurredCache.countLimit = blurredCountLimit
        blurredCache.totalCostLimit = blurredCostLimit

        #if canImport(UIKit)
        memoryWarningObserver = notificationCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMemoryWarning()
        }
        #endif
    }

    deinit {
        if let observer = memoryWarningObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    var stats: Stats {
        statsLock.lock()
        defer { statsLock.unlock() }
        return _stats
    }

    /// Quantizes screen size + display scale into a 256 px bucket so `StockWallpaper` and `GlassBackdrop`
    /// share the exact same decoded cache entry.
    static func quantizedPixels(for size: CGSize, scale: CGFloat) -> Int {
        min(5120, max(256, Int(ceil(max(size.width, size.height) * max(1, scale) / 256)) * 256))
    }

    /// Quantizes BOTH width and height in physical pixels into 256 px buckets so `scaledToFill()` decodes
    /// preserve Retina sharpness on wide/ultrawide wallpapers (e.g. 5120×2199 on iPad Pro) and re-evaluate on rotation.
    static func quantizedTargetSize(for size: CGSize, scale: CGFloat) -> CGSize {
        let s = max(1, scale)
        func bucket(_ value: CGFloat) -> CGFloat {
            CGFloat(min(5120, max(256, Int(ceil(max(0, value) * s / 256)) * 256)))
        }
        return CGSize(width: bucket(size.width), height: bucket(size.height))
    }

    /// Computes `kCGImageSourceThumbnailMaxPixelSize` (which caps the decoded longest side) so an image displayed
    /// with `scaledToFill()` covers `targetPixelSize` without stretching the short side, capped at both the source's
    /// native longest dimension and `ceiling` (default 5120 px).
    static func fillMaxPixelSize(
        sourceSize: CGSize,
        targetPixelSize: CGSize,
        ceiling: Int = 5120
    ) -> Int {
        let maxCeiling = max(64, ceiling)
        guard sourceSize.width > 0, sourceSize.height > 0,
              targetPixelSize.width > 0, targetPixelSize.height > 0 else {
            return min(maxCeiling, max(64, Int(ceil(max(targetPixelSize.width, targetPixelSize.height)))))
        }
        let srcLongest = max(sourceSize.width, sourceSize.height)
        let fillScale = max(targetPixelSize.width / sourceSize.width, targetPixelSize.height / sourceSize.height)
        let requiredLongest = ceil(srcLongest * fillScale)
        let capped = min(CGFloat(maxCeiling), ceil(srcLongest), requiredLongest)
        return max(64, Int(capped))
    }

    /// Fast header-only pixel size lookup via `CGImageSourceCopyPropertiesAtIndex` (respecting EXIF orientation 5...8).
    static func sourcePixelSize(from source: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) {
            return CGSize(width: h, height: w)
        }
        return CGSize(width: w, height: h)
    }

    func evictAll() {
        decodedCache.removeAllObjects()
        blurredCache.removeAllObjects()
    }

    private func handleMemoryWarning() {
        evictAll()
        statsLock.lock()
        _stats.memoryEvictions += 1
        statsLock.unlock()
    }

    /// Resolves and decodes the active wallpaper for a theme off-MainActor, reusing the shared decoded `CGImage`
    /// whenever the file path, modification stamp, and quantized size match.
    /// Pass `targetPixelSize` for full-screen `scaledToFill()` wallpaper renders so wide/ultrawide images keep their
    /// decoded short side >= viewport fill height/width instead of downscaling to a blurry short edge.
    func loadWallpaper(
        themeID: String,
        hostStorageID: String?,
        hostDirectory: URL,
        documents: URL,
        bundleURL: URL,
        selectedIndex: Int,
        maxPixels: Int,
        targetPixelSize: CGSize? = nil
    ) -> DecodedWallpaper? {
        let wallpapers = WallpaperCatalog.discover(
            themeID: themeID,
            hostStorageID: hostStorageID,
            hostDirectory: hostDirectory,
            documents: documents,
            bundleURL: bundleURL
        )
        guard !wallpapers.isEmpty else { return nil }
        let start = selectedIndex >= 0 ? selectedIndex % wallpapers.count : 0
        let ordered = Array(wallpapers[start...]) + Array(wallpapers[..<start])
        for file in ordered {
            if let decoded = loadImage(at: file, maxPixels: maxPixels, targetPixelSize: targetPixelSize) {
                return decoded
            }
        }
        return nil
    }

    /// Decodes/downsamples a specific image URL once and caches it by `(path, stamp, size)`.
    /// - When `targetPixelSize` is provided (full-screen `scaledToFill()`), reads header-only dimensions and chooses
    ///   `kCGImageSourceThumbnailMaxPixelSize` so the decoded short side stays >= viewport fill dimension (capped at 5120 px).
    /// - When `targetPixelSize` is `nil` (thumbnails / explicit cap), caps the longest side directly at `maxPixels`.
    func loadImage(at file: URL, maxPixels: Int, targetPixelSize: CGSize? = nil) -> DecodedWallpaper? {
        let clampedPixels = max(64, min(5120, maxPixels))
        let stamp = Self.fileStamp(for: file)
        let sizeKey: String
        if let target = targetPixelSize, target.width > 0, target.height > 0 {
            sizeKey = "fill:\(Int(ceil(target.width)))x\(Int(ceil(target.height)))"
        } else {
            sizeKey = "\(clampedPixels)"
        }
        let key = "\(file.path)|\(stamp)|\(sizeKey)" as NSString

        if let hit = decodedCache.object(forKey: key) {
            statsLock.lock()
            _stats.decodedHits += 1
            statsLock.unlock()
            return hit.wallpaper
        }

        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
            return nil
        }

        let effectiveMaxPixels: Int
        if let target = targetPixelSize, target.width > 0, target.height > 0,
           let srcSize = Self.sourcePixelSize(from: source) {
            effectiveMaxPixels = Self.fillMaxPixelSize(sourceSize: srcSize, targetPixelSize: target, ceiling: 5120)
        } else {
            effectiveMaxPixels = clampedPixels
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: effectiveMaxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let decoded = DecodedWallpaper(path: file.path, stamp: stamp, image: image)
        let cost = max(1, image.bytesPerRow * image.height)
        decodedCache.setObject(DecodedEntry(decoded), forKey: key, cost: cost)
        statsLock.lock()
        _stats.decodedMisses += 1
        statsLock.unlock()
        return decoded
    }

    /// Returns a cached `0.35x` CoreImage `CIGaussianBlur` image clamped to extent for `GlassBackdrop`.
    func preblurredImage(
        for decoded: DecodedWallpaper,
        radius: CGFloat,
        displayScale: CGFloat
    ) -> CGImage? {
        let clampedRadius = max(0, radius)
        let radiusKey = Int((clampedRadius * 2).rounded())
        let scaleKey = Int((max(1, displayScale) * 2).rounded())
        let key = "\(decoded.path)|\(decoded.stamp)|\(decoded.image.width)x\(decoded.image.height)|r\(radiusKey)|s\(scaleKey)" as NSString

        if let hit = blurredCache.object(forKey: key) {
            statsLock.lock()
            _stats.blurredHits += 1
            statsLock.unlock()
            return hit.image
        }

        guard let blurred = Self.renderPreblurred(
            from: decoded.image,
            radius: clampedRadius,
            displayScale: displayScale,
            context: ciContext
        ) else {
            return nil
        }

        let cost = max(1, blurred.bytesPerRow * blurred.height)
        blurredCache.setObject(BlurredEntry(blurred), forKey: key, cost: cost)
        statsLock.lock()
        _stats.blurredMisses += 1
        statsLock.unlock()
        return blurred
    }

    /// Downscales `source` to `blurScale` (`0.35x`) and applies `CIGaussianBlur` clamped to extent.
    static func renderPreblurred(
        from source: CGImage,
        radius: CGFloat,
        displayScale: CGFloat,
        context: CIContext = CIContext(options: [.cacheIntermediates: false])
    ) -> CGImage? {
        let srcWidth = CGFloat(source.width)
        let srcHeight = CGFloat(source.height)
        guard srcWidth > 0, srcHeight > 0 else { return nil }

        let targetWidth = max(16, (srcWidth * blurScale).rounded())
        let targetHeight = max(16, (srcHeight * blurScale).rounded())
        let scaleX = targetWidth / srcWidth
        let scaleY = targetHeight / srcHeight

        let input = CIImage(cgImage: source)
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let targetRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)

        let output: CIImage
        let pixelSigma = max(0, radius) * max(1, displayScale) * blurScale
        if pixelSigma > 0.25 {
            output = scaled
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: pixelSigma])
                .cropped(to: targetRect)
        } else {
            output = scaled.cropped(to: targetRect)
        }
        return context.createCGImage(output, from: targetRect)
    }

    private static func fileStamp(for file: URL) -> String {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = Int64((values?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let size = values?.fileSize ?? 0
        return "\(mtime):\(size)"
    }
}
