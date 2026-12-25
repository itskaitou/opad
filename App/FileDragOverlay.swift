import SwiftUI
import WebKit

/// A file on its way from the web file picker's tile to another tile.
///
/// Observed only by the chip and the tiles' drop borders, never through `WindowManager`: a drag reports at the display's
/// rate, and a change there would lay out every tile again.
@MainActor final class FileDragController: ObservableObject {
    struct Drag: Equatable {
        var file: WebFilePicker.RemoteFileDescriptor
        var sourceTileID: UUID
        /// The tile that would take the drop.
        var hoveredTileID: UUID?
    }

    /// The pointer in window points. On its own, so a move redraws the chip's position and nothing else.
    @MainActor final class Pointer: ObservableObject {
        @Published fileprivate(set) var globalPoint = CGPoint.zero
    }

    @Published private(set) var activeDrag: Drag?
    let pointer = Pointer()
    private var pageWatch: [NSKeyValueObservation] = []

    func start(_ file: WebFilePicker.RemoteFileDescriptor, from tile: UUID, page: WKWebView, at point: CGPoint) {
        pointer.globalPoint = point
        activeDrag = Drag(file: file, sourceTileID: tile)
        // A page that reloads, navigates or crashes mid-drag never sends its `end`.
        pageWatch = [
            page.observe(\.isLoading, options: [.new]) { [weak self] _, change in
                if change.newValue == true { MainActor.assumeIsolated { self?.clear() } }
            },
            page.observe(\.url, options: [.new]) { [weak self] page, _ in
                MainActor.assumeIsolated { if page.url == nil { self?.clear() } }
            },
        ]
    }

    func move(to point: CGPoint, hovering tile: UUID?) {
        guard activeDrag != nil else { return }
        if pointer.globalPoint != point { pointer.globalPoint = point }
        if activeDrag?.hoveredTileID != tile { activeDrag?.hoveredTileID = tile }
    }

    func clear() {
        pageWatch = []
        if activeDrag != nil { activeDrag = nil }
    }

    func clear(source tile: UUID) {
        if activeDrag?.sourceTileID == tile { clear() }
    }
}

extension TileWebView {
    /// Window points per CSS pixel, and the viewport's top-left in the window.
    var viewportInWindow: (origin: CGPoint, zoom: CGFloat) { (convert(bounds.origin, to: nil), appliedZoom) }
}

extension WindowManager {
    /// `opadFileDrag`: the web file picker, open in `tile`, drags one of its files.
    func receiveFileDrag(_ body: Any, scheme: String, host: String, port: Int, from tile: UUID, page: TileWebView) {
        guard WebFilePicker.isPickerOrigin(scheme: scheme, host: host, port: port, config: config.webFilePicker),
              let message = FileDragModel.parse(body, base: WebFilePicker.baseURL(config.webFilePicker)) else { return }
        guard !lock.isLocked, let window = page.window else { fileDrag.clear(source: tile); return }
        let view = page.viewportInWindow
        let point = FileDragModel.windowPoint(message.point, origin: view.origin, zoom: view.zoom)
        let regions = TileRegions.visible(in: window)
        let target = FileDragModel.target(at: point, in: regions, source: tile)
        switch message.phase {
        case .start:
            // A page in a hidden workspace has no pointer over it.
            guard let file = message.file, regions.contains(where: { $0.id == tile }) else { return }
            fileDrag.start(file, from: tile, page: page, at: point)
            fileDrag.move(to: point, hovering: target?.id)
        case .move:
            guard fileDrag.activeDrag?.sourceTileID == tile else { return }
            fileDrag.move(to: point, hovering: target?.id)
        case .end:
            guard let drag = fileDrag.activeDrag, drag.sourceTileID == tile else { return }
            fileDrag.clear()
            guard !message.cancelled, let target else { return }
            dropFile(message.file ?? drag.file, on: target.id, at: point)
        }
    }

    private func dropFile(_ file: WebFilePicker.RemoteFileDescriptor, on id: UUID, at point: CGPoint) {
        guard let tile = tile(id) else { return }
        let target: FileDeliveryEngine.Target
        if tile.kind == .web {
            guard let web = webView(for: id), web.url != nil else {
                notifications.post(title: "Open a page here first", kind: .info)
                return
            }
            let view = web.viewportInWindow
            let spot = FileDragModel.viewportPoint(point, origin: view.origin, zoom: view.zoom)
            target = .web(web, frame: nil, .drop(x: spot.x, y: spot.y))
        } else {
            guard let terminal = terminalTarget(for: tile) else {
                notifications.post(title: "Connect this terminal first", kind: .info)
                return
            }
            target = .terminal(terminal)
        }
        // What you type next belongs with the file.
        focusTile(id)
        deliverFiles([.remote(file)], to: target)
    }
}

// MARK: - Views

/// The file under the pointer: glyph, name and size.
struct FileDragOverlay: View {
    @ObservedObject var controller: FileDragController
    let theme: Theme

    static func glyph(_ file: WebFilePicker.RemoteFileDescriptor) -> String {
        if file.mime.hasPrefix("image/") { return FilesRow.glyph(named: "a.png") }
        if file.mime.hasPrefix("video/") { return FilesRow.glyph(named: "a.mp4") }
        return FilesRow.glyph(named: file.name)
    }

    var body: some View {
        if let drag = controller.activeDrag {
            FileDragChipPlacement(pointer: controller.pointer) {
                HStack(spacing: 8) {
                    NerdIcon(Self.glyph(drag.file), size: 14)
                        .foregroundStyle(Color(theme.accent))
                    Text(drag.file.name).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color(theme.fg))
                    if let size = drag.file.size, size > 0 {
                        Text("· " + WebFilePicker.sizeLabel(size)).lineLimit(1).fixedSize()
                            .foregroundStyle(Color(theme.fgMuted))
                    }
                }
                .font(StockAppearance.font(size: 12))
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color(theme.bg))
                .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 2) }
                .frame(maxWidth: 320, alignment: .leading)
                .fixedSize(horizontal: true, vertical: true)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Up and to the right of the pointer, where neither a finger nor the arrow covers it; kept on the screen.
private struct FileDragChipPlacement<Chip: View>: View {
    @ObservedObject var pointer: FileDragController.Pointer
    @ViewBuilder let chip: Chip
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { screen in
            let origin = screen.frame(in: .global).origin
            let x = pointer.globalPoint.x - origin.x + 14, y = pointer.globalPoint.y - origin.y - 14 - size.height
            chip
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
                .offset(x: min(max(4, x), max(4, screen.size.width - size.width - 4)),
                        y: min(max(4, y), max(4, screen.size.height - size.height - 4)))
                .transaction { $0.animation = nil }
        }
    }
}

/// The border and label of the tile that would take the drop.
struct FileDropHighlight: View {
    @ObservedObject var controller: FileDragController
    let tile: Tile
    let theme: Theme
    let radius: CGFloat

    var body: some View {
        if controller.activeDrag?.hoveredTileID == tile.id {
            RoundedRectangle(cornerRadius: radius)
                .fill(Color(theme.accent).opacity(0.10))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color(theme.accent), lineWidth: 3) }
                .overlay(alignment: .topTrailing) {
                    Text(tile.kind == .web ? "DROP TO ATTACH" : "DROP PATH")
                        .font(StockAppearance.font(size: 11, weight: .bold))
                        .foregroundStyle(Color(theme.bg))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color(theme.accent))
                        .padding(8)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
