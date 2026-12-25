import CoreText
import ImageIO
import SwiftUI
import UIKit

/// Loads the bundled upstream app PNGs (`Resources/AppIcons/`), downsampled once per pixel size like upstream's
/// `sourceSize: iconSize * 2`, so a 512 px source is not decoded in full for every 56 pt cell.
enum AppIconImages {
    private static let cache = NSCache<NSString, UIImage>()

    /// The full bundled image (a resource name), or the user's PNG (an absolute path) as a thumbnail no larger than
    /// `userSourceCap` pixels on its long side; nil when it is missing or unreadable.
    static func original(_ name: String) -> UIImage? {
        name.hasPrefix("/") ? userThumbnail(name) : UIImage(named: name, in: .main, compatibleWith: nil)
    }

    /// R24k w-L4: a user PNG can be any size (a 6000 x 6000 one froze the main thread 2-3 s in the full decode and the
    /// per-pixel ink scan). Icons draw at most ~47 pt (94 px at 2x), so the file is read through ImageIO's thumbnail
    /// path, capped here, before anything scans it.
    static let userSourceCap = 256

    static func userThumbnail(_ path: String) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: userSourceCap]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// The cached fitted image for these arguments, without loading anything.
    static func cached(_ name: String, side: CGFloat, scale: CGFloat, revision: Int = 0) -> UIImage? {
        cache.object(forKey: key(name, side: side, scale: scale, revision: revision))
    }

    static func key(_ name: String, side: CGFloat, scale: CGFloat, revision: Int) -> NSString {
        "\(name)@\(Int((side * max(scale, 1)).rounded(.up)))#\(revision)" as NSString
    }

    /// Drops every cached image, so a user icon written again is read afresh.
    static func forgetAll() { cache.removeAllObjects() }

    /// The bundled image cropped to its ink (alpha > 8): upstream art ships with anything from no margin (Spotify, Zoom)
    /// to a wide transparent rim (Browser, Terminal, DeepSeek, Qwen), so fitting the raw canvas drew them 25–56 pt in
    /// one 56 pt box. Cropped, every icon's ink is fitted to the same target.
    static func inked(_ name: String, revision: Int = 0) -> UIImage? {
        let key = "\(name)#ink#\(revision)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = original(name), let cg = source.cgImage else { return original(name) }
        let w = cg.width, h = cg.height
        var alpha = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &alpha, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return source }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where alpha[y * w + x] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        // R24k w-P2a: a user PNG with no ink at all is no icon (the caller draws the monogram tile).
        if maxX < 0, name.hasPrefix("/") { return nil }
        var result = source
        if maxX >= 0, maxX - minX + 1 < w || maxY - minY + 1 < h,
           let cropped = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) {
            result = UIImage(cgImage: cropped, scale: source.scale, orientation: source.imageOrientation)
        }
        cache.setObject(result, forKey: key)
        return result
    }

    /// The image's ink fitted inside `side` × `side` points at `scale`, aspect kept.
    static func image(_ name: String, side: CGFloat, scale: CGFloat, revision: Int = 0) -> UIImage? {
        let px = Int((side * max(scale, 1)).rounded(.up))
        let key = key(name, side: side, scale: scale, revision: revision)
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = inked(name, revision: revision) else { return nil }
        let w = source.size.width * source.scale, h = source.size.height * source.scale
        let k = min(1, CGFloat(px) / max(w, h, 1))
        let fitted = source.preparingThumbnail(of: CGSize(width: (w * k).rounded(), height: (h * k).rounded())) ?? source
        cache.setObject(fitted, forKey: key)
        return fitted
    }
}

private struct OmarchyIconPaletteKey: EnvironmentKey {
    static let defaultValue: OmarchyIconPalette? = nil
}

private struct OmarchyIconSetKey: EnvironmentKey {
    static let defaultValue: OmarchyIconSet = .papercraft
}

extension EnvironmentValues {
    var omarchyIconPalette: OmarchyIconPalette? {
        get { self[OmarchyIconPaletteKey.self] }
        set { self[OmarchyIconPaletteKey.self] = newValue }
    }

    var omarchyIconSet: OmarchyIconSet {
        get { self[OmarchyIconSetKey.self] }
        set { self[OmarchyIconSetKey.self] = newValue }
    }
}

/// Draws an `AppIcon` in a `size` box: Omarchy 4.6 theme-colored Papercraft/Arcade SVG when enabled,
/// else the classic upstream PNG in full colour, a Nerd Font glyph in the current foreground, or a
/// square initial-letter tile.
struct AppIconView: View {
    let icon: AppIcon
    let size: CGFloat
    var ink: UIColor = .black
    /// Draws a monogram in the theme's own colours (a quiet accent tile) instead of a solid foreground block,
    /// and supplies the theme's `OmarchyIconPalette` when rendered outside `ShellView` (e.g. tests).
    var themed: Theme? = nil
    /// Optional app display name for matching custom web/GUI apps against all 182 Omarchy 4.6 icons.
    var appName: String? = nil
    /// False for non-app shell chrome (menu categories, notifications) so only app icons use Papercraft/Arcade.
    var isAppIcon: Bool = true
    @Environment(\.displayScale) private var scale
    @Environment(\.omarchyIconPalette) private var envIconPalette
    @Environment(\.omarchyIconSet) private var envIconSet
    /// Each side's share of the box an image icon leaves clear: its ink's long side is 84% of the box, beside glyphs'
    /// and monograms' 80% (a filled colour tile reads a touch smaller than an outline of the same size).
    static let imageInset: CGFloat = 0.08
    /// The long side of an image icon's ink in a `size` box.
    static func imageInk(_ size: CGFloat) -> CGFloat { size * (1 - imageInset * 2) }

    private var activeIconPalette: OmarchyIconPalette? { themed?.iconPalette ?? envIconPalette }

    private var themedImage: UIImage? {
        guard isAppIcon, envIconSet != .original, let pal = activeIconPalette,
              let tpl = OmarchyIconCatalog.templateName(for: icon, appName: appName, isAppIcon: isAppIcon, set: envIconSet) else {
            return nil
        }
        return OmarchyThemedIcons.image(name: tpl, set: envIconSet, palette: pal, side: AppIconView.imageInk(size), scale: scale)
    }

    var body: some View {
        Group {
            if let svgImage = themedImage {
                Image(uiImage: svgImage)
                    .resizable()
                    .interpolation(envIconSet == .arcade ? .none : .high)
                    .antialiased(envIconSet != .arcade)
                    .scaledToFit()
                    .frame(width: AppIconView.imageInk(size), height: AppIconView.imageInk(size))
            } else {
                switch icon {
                case .image(let name):
                    picture(name, revision: 0)
                case .file(let path, let revision):
                    UserIconPicture(path: path, revision: revision, side: AppIconView.imageInk(size), scale: scale, size: size, ink: ink)
                case .glyph(let glyph):
                    if let shape = GlyphInkShape(glyph) {
                        // Nerd Font icons ink past their advance width and sit off-centre in the line box, so the outline
                        // itself is drawn: measured ink fitted and centred, never clipped.
                        shape.fill(.foreground).frame(width: size * 0.8, height: size * 0.8)
                    } else {
                        NerdIcon(glyph, size: size)
                    }
                case .monogram(let letter):
                    MonogramTile(letter: letter, size: size, ink: ink, themed: themed)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// A bundled or user PNG: its ink cropped and fitted to one target inside a safe rim, so a row highlight or
    /// container edge never shaves the antialiased edge; a missing or unreadable file falls back to a monogram.
    @ViewBuilder private func picture(_ name: String, revision: Int) -> some View {
        if let image = AppIconImages.image(name, side: AppIconView.imageInk(size), scale: scale, revision: revision) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFit()
                .frame(width: AppIconView.imageInk(size), height: AppIconView.imageInk(size))
        } else {
            MonogramTile(letter: AppIconResolver.monogram((name as NSString).lastPathComponent), size: size, ink: ink)
        }
    }
}

/// The square initial-letter tile drawn for an app with no picture (also a user PNG that is missing, unreadable or
/// fully transparent, R24k w-P2a/b).
struct MonogramTile: View {
    static let themedTint: Double = 0.16
    let letter: String
    let size: CGFloat
    let ink: UIColor
    var themed: Theme? = nil

    var body: some View {
        ZStack {
            if let theme = themed {
                // The theme's surface tinted with its accent, an accent rim and an accent letter: it sits with the
                // full-colour icons beside it instead of shouting as a bright block.
                Rectangle().fill(Color(theme.surface))
                Rectangle().fill(Color(theme.accent).opacity(MonogramTile.themedTint))
                Rectangle().strokeBorder(Color(theme.accent).opacity(0.6), lineWidth: 1.5)
            } else {
                Rectangle().fill(.foreground)
            }
            Text(letter)
                .font(StockAppearance.font(size: size * 0.5, weight: .bold))
                .foregroundStyle(Color(themed?.accent ?? ink))
        }
        .frame(width: size * 0.8, height: size * 0.8)
    }
}

/// R24k w-L4: a user PNG is read, cropped and fitted off the main thread; the cell stays empty for that moment (a
/// cached image draws at once). Nothing in a view body decodes a user file.
struct UserIconPicture: View {
    let path: String
    let revision: Int
    let side: CGFloat
    let scale: CGFloat
    let size: CGFloat
    let ink: UIColor
    @State private var loaded: (key: String, image: UIImage?)?
    /// Loads in the view body instead (a one-pass renderer such as ImageRenderer never runs `.task`). Tests only.
    nonisolated(unsafe) static var loadsInline = false

    var body: some View {
        let key = AppIconImages.key(path, side: side, scale: scale, revision: revision) as String
        let hit = AppIconImages.cached(path, side: side, scale: scale, revision: revision)
        let loaded = Self.loadsInline && hit == nil
            ? (key: key, image: AppIconImages.image(path, side: side, scale: scale, revision: revision)) : self.loaded
        Group {
            if let image = hit ?? (loaded?.key == key ? loaded?.image : nil) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFit()
                    .frame(width: side, height: side)
            } else if loaded?.key == key {
                MonogramTile(letter: AppIconResolver.monogram((path as NSString).lastPathComponent), size: size, ink: ink)
            } else {
                Color.clear.frame(width: side, height: side)
            }
        }
        .task(id: key) {
            guard hit == nil, !Self.loadsInline else { return }
            let path = path, side = side, scale = scale, revision = revision
            let image = await Task.detached(priority: .userInitiated) {
                AppIconImages.image(path, side: side, scale: scale, revision: revision)
            }.value
            self.loaded = (key, image)
        }
    }
}

/// A Nerd Font glyph's outline from the bundled JetBrainsMono Nerd Font, scaled to fit its frame and centred on its ink.
struct GlyphInkShape: Shape {
    let outline: CGPath

    init?(_ glyph: String, fontName: String = "JetBrainsMonoNF-Regular") {
        let font = CTFontCreateWithName(fontName as CFString, 100, nil)
        let utf16 = Array(glyph.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        guard !utf16.isEmpty, CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), glyphs[0] != 0,
              let path = CTFontCreatePathForGlyph(font, glyphs[0], nil), !path.boundingBoxOfPath.isEmpty else { return nil }
        outline = path
    }

    func path(in rect: CGRect) -> Path {
        let box = outline.boundingBoxOfPath
        let k = min(rect.width / box.width, rect.height / box.height)
        // Font units are y-up: flip, scale, then centre the ink in the rect.
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: k, y: -k)
            .translatedBy(x: -box.midX, y: -box.midY)
        return Path(outline.copy(using: &t) ?? outline)
    }
}
