import Foundation
import CryptoKit
import Citadel
import NIOCore
import UIKit
import ImageIO

enum RemoteFiles {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
    static let imageLimit = 25 * 1024 * 1024
    static func encode(_ image: UIImage) throws -> Data {
        var candidate = image
        var width = image.size.width * image.scale
        var height = image.size.height * image.scale
        guard width > 0, height > 0 else { throw Failure("Empty image") }
        for _ in 0..<12 {
            if max(width, height) <= 8192, let png = candidate.pngData(), png.count <= imageLimit { return png }
            let factor = min(0.75, 8192 / max(width, height))
            width = max(1, floor(width * factor)); height = max(1, floor(height * factor))
            let size = CGSize(width: width, height: height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            candidate = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        throw Failure("Image exceeds 25 MB")
    }
    static func upload(_ png: Data, via ssh: SSHClient, progress: @escaping @Sendable (Double) async -> Void) async throws -> String {
        guard !png.isEmpty, png.count <= imageLimit else { throw Failure("Image exceeds 25 MB or is empty") }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let path = "/tmp/opad-" + stamp.string(from: Date()) + ".png"
        return try await ssh.withSFTP { client in
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o600
            // Exclusive creation also refuses an existing symlink at this path.
            let file = try await client.openFile(filePath: path, flags: [.write, .create, .forceCreate], attributes: attrs)
            do {
                let actual = try await file.readAttributes()
                guard let mode = actual.permissions, mode & 0o777 == 0o600 else { throw Failure("Host refused private file mode 0600") }
                var offset = 0
                while offset < png.count {
                    try Task.checkCancellation()
                    let end = min(offset + 32 * 1024, png.count)
                    try await file.write(ByteBuffer(bytes: png[offset..<end]), at: UInt64(offset))
                    offset = end
                    await progress(Double(offset) / Double(png.count))
                }
                try await file.close()
                return path
            } catch {
                try? await file.close()
                try? await client.remove(at: path)
                throw error
            }
        }
    }

    /// Whether the host has this file (and it is the size it should be, when that is known).
    static func has(_ path: String, size: Int64?, via ssh: SSHClient) async -> Bool {
        let attributes = try? await ssh.withSFTP { try await $0.getAttributes(at: path) }
        guard let attributes, (attributes.permissions ?? 0) & 0o170000 != 0o040000 else { return false }
        guard let size, let actual = attributes.size else { return true }
        return actual == UInt64(size)
    }

    static let attachFolder = "/tmp/opad-attach"
    /// Streams a file to `/tmp/opad-attach/<name>`, readable by this login only; a taken name gets " (2)".
    static func uploadAttachment(_ url: URL, name: String, size: Int64, via ssh: SSHClient,
                                 progress: @escaping @Sendable (Double) async -> Void) async throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        return try await ssh.withSFTP { client in
            var folder = SFTPFileAttributes()
            folder.permissions = 0o700
            if (try? await client.getAttributes(at: attachFolder)) == nil {
                try await client.createDirectory(atPath: attachFolder, attributes: folder)
            }
            var taken = Set<String>()
            for entry in try await client.listDirectory(atPath: attachFolder) { taken.formUnion(entry.components.map(\.filename)) }
            let path = attachFolder + "/" + FileNaming.unique(WebFilePicker.safeName(name), taken: taken)
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o600
            // Exclusive creation also refuses an existing symlink at this path.
            let file = try await client.openFile(filePath: path, flags: [.write, .create, .forceCreate], attributes: attrs)
            do {
                let actual = try await file.readAttributes()
                guard let mode = actual.permissions, mode & 0o777 == 0o600 else { throw Failure("Host refused private file mode 0600") }
                var offset: UInt64 = 0
                while let data = try input.read(upToCount: 32 * 1024), !data.isEmpty {
                    try Task.checkCancellation()
                    try await file.write(ByteBuffer(bytes: data), at: offset)
                    offset += UInt64(data.count)
                    await progress(size > 0 ? Double(offset) / Double(size) : 1)
                }
                try await file.close()
                return path
            } catch {
                try? await file.close()
                try? await client.remove(at: path)
                throw error
            }
        }
    }

    static func uploadMarkdown(_ content: String, filename: String, via ssh: SSHClient) async throws -> String {
        let data = Data(content.utf8)
        guard data.count <= 2 * 1024 * 1024 else { throw Failure("Note exceeds 2 MB") }
        let stem = NotesStore.sanitizedID(filename)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let path = "/tmp/opad-\(stem)-\(stamp.string(from: Date())).md"
        return try await ssh.withSFTP { client in
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o600
            let file = try await client.openFile(filePath: path, flags: [.write, .create, .forceCreate], attributes: attrs)
            do {
                let actual = try await file.readAttributes()
                guard let mode = actual.permissions, mode & 0o777 == 0o600 else { throw Failure("Host refused private file mode 0600") }
                if !data.isEmpty {
                    var offset = 0
                    while offset < data.count {
                        try Task.checkCancellation()
                        let end = min(offset + 32 * 1024, data.count)
                        try await file.write(ByteBuffer(bytes: data[offset..<end]), at: UInt64(offset))
                        offset = end
                    }
                }
                try await file.close()
                return path
            } catch {
                try? await file.close()
                try? await client.remove(at: path)
                throw error
            }
        }
    }

    struct Stamp: Codable, Equatable { let path: String; let size: UInt64; let modified: Date? }
    struct Snapshot { var colors: Data?; var image: Data?; let stamps: [Stamp] }
    static func theme(via ssh: SSHClient, host: Host, previous: [Stamp]) async throws -> Snapshot {
        try await ssh.withSFTP { client in
            // Omarchy 4.6 first (~/.local/state), then a 3.x host's ~/.config; a custom path is tried alone.
            let candidates = [OmarchyHostPaths.colorsCandidates(custom: host.colorsPath),
                              OmarchyHostPaths.backgroundCandidates(custom: host.backgroundPath)]
            var blobs: [Data?] = []
            var stamps: [Stamp] = []
            for (index, paths) in candidates.enumerated() {
                let (resolved, attrs) = try await firstExisting(paths, in: client)
                let limit = index == 0 ? 256 * 1024 : 20 * 1024 * 1024
                guard let size = attrs.size, size > 0, size <= limit else { throw Failure("Host theme file is empty or too large") }
                let stamp = Stamp(path: resolved, size: size, modified: attrs.accessModificationTime?.modificationTime)
                stamps.append(stamp)
                if previous.indices.contains(index), previous[index] == stamp, stamp.modified != nil {
                    blobs.append(nil); continue
                }
                let data = try await client.withFile(filePath: resolved, flags: .read) { file in
                    var result = Data()
                    while result.count < Int(size) {
                        try Task.checkCancellation()
                        let chunk = try await file.read(from: UInt64(result.count), length: UInt32(min(32 * 1024, Int(size) - result.count)))
                        guard chunk.readableBytes > 0, chunk.readableBytes <= Int(size) - result.count else { throw Failure("Host theme file changed during transfer") }
                        result.append(contentsOf: chunk.readableBytesView)
                    }
                    return result
                }
                if index == 0 {
                    guard let text = String(data: data, encoding: .utf8) else { throw Failure("Host colors.toml is not UTF-8") }
                    _ = try OmarchyPalette(text)
                } else {
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                          CGImageSourceGetCount(source) > 0, CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { throw Failure("Host wallpaper is unreadable") }
                }
                blobs.append(data)
            }
            return Snapshot(colors: blobs[0], image: blobs[1], stamps: stamps)
        }
    }
    /// The first of `paths` that exists on the host (resolved through symlinks), else the last one's error.
    static func firstExisting(_ paths: [String], in client: SFTPClient) async throws -> (String, SFTPFileAttributes) {
        var lastError: Error = Failure("No host path to read")
        for raw in paths {
            do {
                // SFTP paths relative to the subsystem startup directory are relative to the user's home.
                let resolved = try await client.getRealPath(atPath: OmarchyHostPaths.sftp(raw))
                return (resolved, try await client.getAttributes(at: resolved))
            } catch { lastError = error }
        }
        throw lastError
    }
    // Only remove paths this client actually created for this account.
    @MainActor static func rememberUpload(_ path: String, host: String) {
        let key = "terminal.uploads." + storageID(host)
        var receipts = UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:]
        receipts[path] = Date()
        UserDefaults.standard.set(receipts, forKey: key)
    }
    @MainActor static func cleanup(via ssh: SSHClient, host: String) async {
        let key = "terminal.uploads." + storageID(host)
        let receipts = UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:]
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        let expired = receipts.compactMap { path, date in
            date < cutoff && path.range(of: #"^/tmp/opad-[0-9]{8}-[0-9]{6}-[0-9]{3}\.png$"#, options: .regularExpression) != nil ? path : nil
        }
        guard !expired.isEmpty else { return }
        let removed = try? await ssh.withSFTP { client in
            var removed: [String] = []
            for path in expired {
                if (try? await client.remove(at: path)) != nil { removed.append(path) }
            }
            return removed
        }
        var current = UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:]
        for path in removed ?? [] { current.removeValue(forKey: path) }
        UserDefaults.standard.set(current, forKey: key)
    }
    static func storageID(_ id: String) -> String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Reads a UTF-8 config file over SFTP with a strict byte cap (for Waybar config.jsonc and omarchy-menu.jsonc).
    static func readText(via ssh: SSHClient, path raw: String, maxBytes: Int = 256 * 1024) async throws -> String {
        try await ssh.withSFTP { client in
            let relative = raw.hasPrefix("~/") ? String(raw.dropFirst(2)) : raw
            let resolved = try await client.getRealPath(atPath: relative)
            let attrs = try await client.getAttributes(at: resolved)
            guard let size = attrs.size, size > 0, size <= UInt64(maxBytes) else {
                throw Failure("Remote file is empty or exceeds size limit")
            }
            let data = try await client.withFile(filePath: resolved, flags: .read) { file in
                var result = Data()
                while result.count < Int(size) {
                    try Task.checkCancellation()
                    let chunk = try await file.read(from: UInt64(result.count), length: UInt32(min(32 * 1024, Int(size) - result.count)))
                    guard chunk.readableBytes > 0, chunk.readableBytes <= Int(size) - result.count else {
                        throw Failure("Remote file changed during read")
                    }
                    result.append(contentsOf: chunk.readableBytesView)
                }
                return result
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw Failure("Remote file is not valid UTF-8")
            }
            return text
        }
    }
}
