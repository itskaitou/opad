import Citadel
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Moves files into a web page or a terminal, whatever they come from: the configured web file picker, Folio, a copied
/// file (Cmd+V) or a drag between tiles. One engine runs one delivery at a time; make another for a second.
@MainActor final class FileDeliveryEngine: ObservableObject {
    struct Progress: Equatable {
        var name: String
        /// 0...1 over every file; nil while the amount left is unknown.
        var fraction: Double?
        var label: String { "Attaching \(name)" + (fraction.map { " · \(Int(($0 * 100).rounded(.down)))%" } ?? "…") }
    }

    enum Source {
        /// Named by the web file picker.
        case remote(WebFilePicker.RemoteFileDescriptor)
        /// In Folio: Camera Roll, this iPad, or a host over SFTP.
        case folio(FileItem, FilesBackend)
        /// Already on this iPad; the caller keeps it.
        case local(URL)

        var name: String {
            switch self {
            case .remote(let file): file.name
            case .folio(let item, _): item.name
            case .local(let url): url.lastPathComponent
            }
        }
    }

    enum Target {
        /// `frame` is the one that asked (a file input inside an iframe); nil is the main frame.
        case web(WKWebView, frame: WKFrameInfo?, WebFilePicker.WebDelivery)
        case terminal(TerminalTarget)
    }

    /// What the engine needs of a terminal tile (`WindowManager.terminalTarget(for:)`).
    struct TerminalTarget {
        /// On-Device Linux: it sees `documents` at `~/ipad`.
        var localLinux: Bool
        var documents: URL
        var hostID: String? = nil
        var ssh: SSHClient? = nil
        /// Types at the prompt.
        var type: (String) -> Void
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    enum Outcome: Equatable {
        case web(WebFilePicker.WebOutcome)
        case terminal(paths: [String])
    }

    /// Where On-Device Linux finds the iPad's Documents folder.
    static let localLinuxDocuments = "/root/ipad"

    @Published private(set) var progress: Progress?
    var busy: Bool { progress != nil }

    /// Reads every file, then hands them over together. Throws (and leaves nothing behind in the page) if any fails.
    func deliver(_ sources: [Source], to target: Target) async throws -> Outcome {
        guard !busy else { throw Failure("Another file is still being attached") }
        guard let first = sources.first else { throw Failure("No file to attach") }
        progress = Progress(name: first.name, fraction: nil)
        defer { progress = nil }
        switch target {
        case .web(let web, let frame, let delivery): return .web(try await deliver(sources, to: web, frame: frame, delivery))
        case .terminal(let terminal): return .terminal(paths: try await deliver(sources, to: terminal))
        }
    }

    // MARK: Web pages

    private func deliver(_ sources: [Source], to web: WKWebView, frame: WKFrameInfo?,
                         _ delivery: WebFilePicker.WebDelivery) async throws -> WebFilePicker.WebOutcome {
        let txId: String
        if case .capturedInput(let id) = delivery { txId = id } else { txId = "opad-" + UUID().uuidString }
        do {
            for (index, source) in sources.enumerated() {
                let part = Part(index: index, of: sources.count, name: source.name)
                let file = try await fetch(source, forWeb: true) { [weak self] in self?.report(part, $0 * 0.6) }
                defer { file.cleanUp() }
                try await push(file, index: index, txId: txId, to: web, frame: frame) { [weak self] in self?.report(part, 0.6 + $0 * 0.4) }
            }
            try Task.checkCancellation()
            if case .capturedInput = delivery {} else {
                // The attach sheet may hold the keyboard: the page's own field gets it back before the page looks for it.
                if web.window != nil, web.becomeFirstResponder() { _ = try? await web.evaluateJavaScript("0") }
            }
            let result = try await call("return window.__opadFileChunkCommit(tx, mode, x, y);",
                                        ["tx": txId, "mode": delivery.mode, "x": delivery.point.x, "y": delivery.point.y], web, frame)
            guard let outcome = WebFilePicker.WebOutcome.parse(result) else { throw Failure("This page has nowhere to attach a file") }
            return outcome
        } catch {
            _ = try? await call("return window.__opadFileChunkAbort(tx);", ["tx": txId], web, frame)
            throw error
        }
    }

    private func push(_ file: LocalFile, index: Int, txId: String, to web: WKWebView, frame: WKFrameInfo?,
                      progress: (Double) -> Void) async throws {
        let moved = Failure("The page changed before “\(file.name)” was attached")
        let started = try await call("return window.__opadFileChunkInit(tx, idx, name, mime);",
                                     ["tx": txId, "idx": index, "name": file.name, "mime": file.mime], web, frame)
        guard started as? Bool == true else { throw moved }
        let input = try FileHandle(forReadingFrom: file.url)
        defer { try? input.close() }
        let count = max(1, WebFilePicker.chunkCount(bytes: file.size))
        var sent = 0
        while let data = try input.read(upToCount: WebFilePicker.chunkBytes), !data.isEmpty {
            try Task.checkCancellation()
            let pushed = try await call("return window.__opadFileChunkPush(tx, idx, b64);",
                                        ["tx": txId, "idx": index, "b64": data.base64EncodedString()], web, frame)
            guard pushed as? Bool == true else { throw moved }
            sent += 1
            progress(min(1, Double(sent) / Double(count)))
        }
    }

    private func call(_ script: String, _ arguments: [String: Any], _ web: WKWebView, _ frame: WKFrameInfo?) async throws -> Any? {
        do { return try await web.callAsyncJavaScript(script, arguments: arguments, in: frame, contentWorld: .page) }
        catch { throw Failure("The page stopped taking the file") }
    }

    // MARK: Terminals

    private func deliver(_ sources: [Source], to terminal: TerminalTarget) async throws -> [String] {
        var paths: [String] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            let part = Part(index: index, of: sources.count, name: source.name)
            paths.append(try await path(of: source, in: terminal) { [weak self] in self?.report(part, $0) })
        }
        guard let text = WebFilePicker.terminalText(paths: paths) else { throw Failure("That file’s path can’t be typed in a terminal") }
        try Task.checkCancellation()
        terminal.type(text)
        return paths
    }

    private func path(of source: Source, in terminal: TerminalTarget, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        if terminal.localLinux {
            if let path = Self.sharedPath(source, documents: terminal.documents) { return path }
            let file = try await fetch(source, forWeb: false, progress: progress)
            defer { file.cleanUp() }
            return try Self.placeInInbox(file.url, name: file.name, documents: terminal.documents)
        }
        guard let ssh = terminal.ssh else { throw Failure("Connect this terminal first") }
        switch source {
        case .remote(let descriptor):
            for route in WebFilePicker.terminalRoutes(descriptor, localLinux: false) {
                switch route {
                case .hostPath(let path):
                    if await RemoteFiles.has(path, size: descriptor.size, via: ssh) { return path }
                case .resolve(let url):
                    // The picker's server may be another machine than this terminal's host; only a file that is there counts.
                    if let path = try? await Self.resolve(descriptor, at: url),
                       await RemoteFiles.has(path, size: descriptor.size, via: ssh) { return path }
                case .upload, .inbox: break
                }
                try Task.checkCancellation()
            }
        case .folio(let item, let backend):
            if let sftp = backend as? SFTPFilesBackend, sftp.host.id == terminal.hostID { return item.path }
        case .local: break
        }
        let file = try await fetch(source, forWeb: false) { progress($0 * 0.5) }
        defer { file.cleanUp() }
        return try await RemoteFiles.uploadAttachment(file.url, name: file.name, size: file.size, via: ssh) { fraction in
            await MainActor.run { progress(0.5 + fraction * 0.5) }
        }
    }

    /// A file already under Documents needs no copy: Linux sees it where it is.
    static func sharedPath(_ source: Source, documents: URL) -> String? {
        let url: URL
        switch source {
        case .local(let file): url = file
        case .folio(let item, let backend) where !(backend is SFTPFilesBackend) && !(backend is PhotosFilesBackend):
            url = URL(fileURLWithPath: item.path)
        default: return nil
        }
        let root = documents.resolvingSymlinksInPath().path + "/", path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(root) else { return nil }
        return localLinuxDocuments + "/" + path.dropFirst(root.count)
    }

    /// Copies a file into `Documents/Inbox` under a free name and answers where Linux sees it. iPadOS can keep that
    /// folder to itself (it is where "Open in" puts files), so `Documents/Attachments` stands in when it refuses.
    static func placeInInbox(_ url: URL, name: String, documents: URL) throws -> String {
        let files = FileManager.default
        var refusal: Error?
        for folder in ["Inbox", "Attachments"] {
            let dir = documents.appendingPathComponent(folder, isDirectory: true)
            do {
                try files.createDirectory(at: dir, withIntermediateDirectories: true)
                let taken = Set(try files.contentsOfDirectory(atPath: dir.path))
                let free = FileNaming.unique(WebFilePicker.safeName(name), taken: taken)
                try files.copyItem(at: url, to: dir.appendingPathComponent(free))
                return [localLinuxDocuments, folder, free].joined(separator: "/")
            } catch { refusal = refusal ?? error }
        }
        throw refusal ?? Failure("Could not save “\(name)”")
    }

    /// `POST {device, path}` → `{hostPath}`.
    static func resolve(_ file: WebFilePicker.RemoteFileDescriptor, at url: URL) async throws -> String {
        // The server may first have to fetch the file from another device.
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["device": file.device ?? "", "path": file.path ?? ""])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = answer["hostPath"] as? String, WebFilePicker.isHostPath(path) else {
            throw Failure("The file’s server could not place it on the host")
        }
        return path
    }

    // MARK: Reading the source

    struct LocalFile {
        var url: URL
        var name: String
        var mime: String
        var size: Int64
        /// Removed once delivered; nil when the file is the user's own.
        var temporary: URL?
        func cleanUp() { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
    }

    private func fetch(_ source: Source, forWeb: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> LocalFile {
        try Task.checkCancellation()
        switch source {
        case .remote(let file):
            guard let url = URL(string: file.url) else { throw Failure("“\(file.name)” has no address") }
            if let size = file.size, size > Int64(WebFilePicker.maxFileBytes) { throw Self.tooLarge(file.name) }
            let saved = try await FileDownload.run(url, limit: Int64(WebFilePicker.maxFileBytes), name: file.name,
                                                   expected: file.size, progress: progress)
            return try Self.checked(LocalFile(url: saved, name: file.name, mime: file.mime, size: 0, temporary: saved))
        case .folio(let item, let backend):
            if let size = item.size, size > Int64(WebFilePicker.maxFileBytes) { throw Self.tooLarge(item.name) }
            let exported: (url: URL, temporary: Bool)
            if let photos = backend as? PhotosFilesBackend {
                exported = try await photos.exportItem(item.path, convertHEICToJPEG: forWeb)
            } else {
                exported = try await backend.exportItem(item.path)
            }
            let name = exported.url.lastPathComponent
            // Backends export into a folder of the file's own.
            let folder = exported.url.deletingLastPathComponent()
            let own = folder.standardizedFileURL.path != FileManager.default.temporaryDirectory.standardizedFileURL.path
            return try Self.checked(LocalFile(url: exported.url, name: name, mime: PhotosVirtualPath.mimeType(for: name), size: 0,
                                              temporary: exported.temporary ? (own ? folder : exported.url) : nil))
        case .local(let url):
            let name = url.lastPathComponent
            return try Self.checked(LocalFile(url: url, name: name, mime: PhotosVirtualPath.mimeType(for: name), size: 0, temporary: nil))
        }
    }

    private static func checked(_ file: LocalFile) throws -> LocalFile {
        var file = file
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
            guard attributes[.type] as? FileAttributeType != .typeDirectory else { throw Failure("“\(file.name)” is a folder") }
            file.size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard file.size <= Int64(WebFilePicker.maxFileBytes) else { throw tooLarge(file.name) }
            return file
        } catch {
            file.cleanUp()
            throw error
        }
    }

    static func tooLarge(_ name: String) -> Failure {
        Failure("“\(name)” is over \(WebFilePicker.maxFileBytes / 1024 / 1024) MB")
    }

    // MARK: Progress

    private struct Part { let index: Int; let of: Int; let name: String }
    private func report(_ part: Part, _ fraction: Double) {
        guard busy else { return }
        let next = Progress(name: part.name, fraction: (Double(part.index) + min(1, max(0, fraction))) / Double(part.of))
        // A percent at a time: a fast download reports far more often than the bar can show.
        guard next.name != progress?.name || Int((next.fraction ?? 0) * 100) != Int((progress?.fraction ?? -1) * 100) else { return }
        progress = next
    }
}

/// One download, streamed to disk with progress and a size limit. (`URLSession`'s async `download` reports neither.)
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let limit: Int64
    private let name: String
    private let expected: Int64?
    private let progress: @MainActor (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var cancelled = false

    private init(limit: Int64, name: String, expected: Int64?, progress: @escaping @MainActor (Double) -> Void) {
        self.limit = limit; self.name = name; self.expected = expected; self.progress = progress
    }

    /// The caller removes the file.
    static func run(_ url: URL, limit: Int64, name: String, expected: Int64? = nil,
                    progress: @escaping @MainActor (Double) -> Void = { _ in }) async throws -> URL {
        let download = FileDownload(limit: limit, name: name, expected: expected, progress: progress)
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { download.start(session.downloadTask(with: url), $0) }
        } onCancel: { download.cancel() }
    }

    private func start(_ task: URLSessionDownloadTask, _ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        self.task = task
        self.continuation = continuation
        let stopped = cancelled
        lock.unlock()
        task.resume()
        if stopped { task.cancel() }
    }

    private func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock()
        task?.cancel()
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock(); let waiting = continuation; continuation = nil; lock.unlock()
        if let waiting { waiting.resume(with: result) }
        else if case .success(let url) = result { try? FileManager.default.removeItem(at: url) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            finish(.failure(FileDeliveryEngine.Failure("“\(name)” is over \(limit / 1024 / 1024) MB")))
            downloadTask.cancel()
            return
        }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (expected ?? 0)
        guard total > 0 else { return }
        let fraction = min(1, Double(totalBytesWritten) / Double(total)), progress = progress
        Task { @MainActor in progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(FileDeliveryEngine.Failure("Could not download “\(name)” (HTTP \(http.statusCode))")))
            return
        }
        // The system deletes `location` when this returns.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("opad-file-" + UUID().uuidString)
        do { try FileManager.default.moveItem(at: location, to: kept); finish(.success(kept)) } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
    }
}

// MARK: - Shell

/// A file copied in the web file picker's tile, for the next Cmd+V.
struct FileClipboard: Equatable {
    var descriptor: WebFilePicker.RemoteFileDescriptor
    /// The pasteboard's change count when it was copied. Any later copy, in any app, makes this one old.
    var pasteboardCountAtCopy: Int
}

extension WindowManager {
    /// The copied file Cmd+V would attach, unless something newer was copied since.
    var currentFileClipboard: FileClipboard? {
        guard let clip = fileClipboard, AppPasteboard.board.changeCount == clip.pasteboardCountAtCopy else { return nil }
        return clip
    }

    func tile(_ id: UUID) -> Tile? {
        if let pad = desk.scratchpad?.tile, pad.id == id { return pad }
        for space in desk.spaces { if let tile = space.root?.tiles.first(where: { $0.id == id }) { return tile } }
        return desk.agentSpace(containing: id)?.tile
    }

    func webView(for tileID: UUID) -> TileWebView? {
        let surfaces = webSurfaces.object(forKey: tileID as NSUUID)
        return surfaces?.browserContainer?.activeWebView ?? surfaces?.web
    }

    /// The page in the focused tile is the web file picker's own site, which pastes its own files.
    private func isPickerPage(_ web: WKWebView?) -> Bool {
        guard let url = web?.url, let scheme = url.scheme, let host = url.host else { return false }
        return WebFilePicker.isPickerOrigin(scheme: scheme, host: host, port: url.port ?? 0, config: config.webFilePicker)
    }

    func terminalTarget(for tile: Tile) -> FileDeliveryEngine.TerminalTarget? {
        guard tile.kind.isTerminalSurface else { return nil }
        let session = remote.sessions[tile.id]
        let local = session?.isLocalLinux == true
            || (session?.sshClient == nil && (tile.kind == .codex || OnDeviceLinux.isLocalLinuxAddress(tile.address)))
        guard local || (session?.connected == true && session?.sshClient != nil) else { return nil }
        let id = tile.id
        return .init(localLinux: local, documents: documents, hostID: session?.host?.id, ssh: session?.sshClient) { text in
            NotificationCenter.default.post(name: Notification.Name("opad.quickTerminalInput"), object: id,
                                            userInfo: ["data": Data(text.utf8)])
        }
    }

    /// `attach-file`: the attach sheet for the focused page or terminal.
    func attachFile() {
        guard webFilePicker.session == nil else { return }
        dismiss()
        guard let tile = currentTile else { notifications.post(title: "Focus a web page or terminal to attach a file", kind: .info); return }
        let request = WebFilePicker.Request(accept: "", multiple: true)
        if tile.kind == .web, let web = webView(for: tile.id), web.url != nil {
            webFilePicker.present(request, to: .web(web, frame: nil, .composer))
        } else if tile.kind.isTerminalSurface {
            guard terminalTarget(for: tile) != nil else { notifications.post(title: "Connect this terminal first", kind: .info); return }
            webFilePicker.present(request, to: .terminal(tileID: tile.id))
        } else {
            notifications.post(title: "Focus a web page or terminal to attach a file", kind: .info)
        }
    }

    /// `opadFileCopy`: the web file picker, open in a tile, copied a file.
    func receiveFileCopy(_ body: Any, scheme: String, host: String, port: Int) {
        guard WebFilePicker.isPickerOrigin(scheme: scheme, host: host, port: port, config: config.webFilePicker),
              let file = WebFilePicker.parseDescriptor(body, base: WebFilePicker.baseURL(config.webFilePicker)) else { return }
        let copied = FileClipboard(descriptor: file, pasteboardCountAtCopy: AppPasteboard.board.changeCount)
        fileClipboard = copied
        let size = file.size.map { " (" + WebFilePicker.sizeLabel($0) + ")" } ?? ""
        notifications.post(title: "Copied \(file.name)\(size) · ⌘V to attach", kind: .confirmation, replaceKey: "file-copy")
        guard file.mime.hasPrefix("image/"), let bytes = file.size, bytes <= Int64(WebFilePicker.mirrorImageBytes),
              let type = UTType(mimeType: file.mime), let url = URL(string: file.url) else { return }
        // The picture itself too, so other apps can paste it.
        Task { @MainActor [weak self] in
            guard let saved = try? await FileDownload.run(url, limit: Int64(WebFilePicker.mirrorImageBytes), name: file.name) else { return }
            defer { try? FileManager.default.removeItem(at: saved) }
            guard let data = try? Data(contentsOf: saved), let self, self.fileClipboard == copied, self.currentFileClipboard != nil else { return }
            AppPasteboard.board.setData(data, forPasteboardType: type.identifier)
            self.fileClipboard?.pasteboardCountAtCopy = AppPasteboard.board.changeCount
        }
    }

    /// Whether Cmd+V in the focused tile attaches the copied file rather than pasting the pasteboard.
    var pastesFile: Bool {
        guard currentFileClipboard != nil, let tile = currentTile else { return false }
        if tile.kind == .web { return webView(for: tile.id).map { $0.url != nil && !isPickerPage($0) } ?? false }
        return terminalTarget(for: tile) != nil
    }

    /// Cmd+V. False when the pasteboard is newer than the copied file, or this tile takes no files: paste as usual.
    @discardableResult func pasteFileClipboard() -> Bool {
        guard pastesFile, let clip = currentFileClipboard, let tile = currentTile else { return false }
        let target: FileDeliveryEngine.Target
        if tile.kind == .web, let web = webView(for: tile.id) { target = .web(web, frame: nil, .composer) }
        else if let terminal = terminalTarget(for: tile) { target = .terminal(terminal) }
        else { return false }
        deliverFiles([.remote(clip.descriptor)], to: target)
        return true
    }

    /// Attaches without the sheet (Cmd+V, a drop), reporting in toasts.
    func deliverFiles(_ sources: [FileDeliveryEngine.Source], to target: FileDeliveryEngine.Target) {
        guard !fileDelivery.busy, let name = sources.first?.name else {
            notifications.post(title: "Still attaching the last file", kind: .info, replaceKey: "file-delivery")
            return
        }
        notifications.post(title: "Attaching \(name)…", kind: .info, replaceKey: "file-delivery")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do { self.reportDelivery(try await self.fileDelivery.deliver(sources, to: target), name: name, count: sources.count) }
            catch { self.notifications.post(title: "Could not attach \(name)", body: error.localizedDescription, kind: .warning, replaceKey: "file-delivery") }
        }
    }

    func reportDelivery(_ outcome: FileDeliveryEngine.Outcome, name: String, count: Int) {
        let what = count == 1 ? name : "\(count) files"
        switch outcome {
        case .web(let web) where !web.handled:
            notifications.post(title: "Pasted \(what)", body: "This page may not take files here", kind: .warning, replaceKey: "file-delivery")
        case .web(let web) where web.count < count:
            notifications.post(title: "Attached \(web.count) of \(count) files", body: "This page takes one at a time", kind: .warning, replaceKey: "file-delivery")
        case .web, .terminal:
            notifications.post(title: "Attached \(what)", kind: .confirmation, replaceKey: "file-delivery")
        }
    }
}
