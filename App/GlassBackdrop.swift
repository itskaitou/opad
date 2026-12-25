import CoreGraphics
import SwiftUI

/// Glassy windows: renders a pre-blurred (`0.35x`) wallpaper image from `WallpaperImageCache` clipped to the
/// translucent tile rects (upstream `decoration.blur`), so unblurred wallpaper shows in the gaps with zero
/// per-frame live `.blur()` GPU cost and zero duplicate full-screen wallpaper decoding.
struct GlassBackdrop: View {
    let theme: Theme
    let documents: URL
    let shellSize: CGSize
    let shellOrigin: CGPoint
    let radius: CGFloat
    let frames: [CGRect]

    @Environment(\.displayScale) private var scale
    @State private var reload = 0
    @State private var blurredImage: CGImage?

    var body: some View {
        let targetSize = WallpaperImageCache.quantizedTargetSize(for: shellSize, scale: scale)
        let pixels = WallpaperImageCache.quantizedPixels(for: shellSize, scale: scale)
        let radiusKey = Int((max(0, radius) * 2).rounded())
        GeometryReader { local in
            let origin = local.frame(in: .global).origin
            ZStack {
                Color(uiColor: theme.bg)
                if let blurredImage {
                    Image(decorative: blurredImage, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: shellSize.width, height: shellSize.height)
                        .clipped()
                }
            }
            .frame(width: shellSize.width, height: shellSize.height)
            .offset(x: shellOrigin.x - origin.x, y: shellOrigin.y - origin.y)
            .frame(width: local.size.width, height: local.size.height, alignment: .topLeading)
            .clipShape(GlassTileClipShape(frames: frames))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { _ in reload += 1 }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.hostThemeUpdated"))) { event in
            if let key = event.object as? String, theme.hostStorageID == key { reload += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: WallpaperCycler.changedNotification)) { event in
            if let id = event.object as? String, id == theme.id { reload += 1 }
        }
        .task(id: "\(theme.id)-\(Int(targetSize.width))x\(Int(targetSize.height))-\(radiusKey)-\(reload)") {
            let id = theme.id
            let storageID = theme.hostStorageID
            let hostDir = Theme.hostDirectory
            let root = documents
            let bundleURL = Bundle.main.bundleURL
            let selectedIndex = UserDefaults.standard.integer(forKey: WallpaperCatalog.preferenceKey(for: id))
            let blurRadius = radius
            let displayScale = scale
            let image: CGImage? = await Task.detached(priority: .userInitiated) {
                guard let decoded = WallpaperImageCache.shared.loadWallpaper(
                    themeID: id,
                    hostStorageID: storageID,
                    hostDirectory: hostDir,
                    documents: root,
                    bundleURL: bundleURL,
                    selectedIndex: selectedIndex,
                    maxPixels: pixels,
                    targetPixelSize: targetSize
                ) else {
                    return nil
                }
                return WallpaperImageCache.shared.preblurredImage(
                    for: decoded,
                    radius: blurRadius,
                    displayScale: displayScale
                )
            }.value
            guard !Task.isCancelled else { return }
            blurredImage = image
        }
    }
}

private struct GlassTileClipShape: Shape {
    let frames: [CGRect]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for frame in frames where frame.width > 0 && frame.height > 0 {
            path.addRect(frame)
        }
        return path
    }
}
