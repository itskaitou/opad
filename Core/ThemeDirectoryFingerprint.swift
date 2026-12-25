import Foundation

/// Lightweight stat-only fingerprint for a theme directory (`Documents/Themes` or `HostThemes`).
/// Lets `Theme.refresh()` skip reading and TOML-parsing every `colors.toml` on `@MainActor`
/// when neither the directory nor any theme folder metadata has changed.
struct ThemeDirectoryFingerprint: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let name: String
        let colorsMtimeNs: Int64
        let colorsSize: Int
        let aliasMtimeNs: Int64
        let aliasSize: Int
        let backgroundsCount: Int
        let backgroundsMtimeNs: Int64
    }

    let exists: Bool
    let directoryMtimeNs: Int64
    let entries: [Entry]

    static func compute(in directory: URL, fileManager: FileManager = .default) -> ThemeDirectoryFingerprint {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return ThemeDirectoryFingerprint(exists: false, directoryMtimeNs: 0, entries: [])
        }
        let dirMtime = mtimeNanoseconds(for: directory)
        let folders = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var entries: [Entry] = []
        entries.reserveCapacity(folders.count)
        for folder in folders {
            let colorsURL = folder.appendingPathComponent("colors.toml")
            let aliasURL = folder.appendingPathComponent("alias")
            let bgDir = folder.appendingPathComponent("backgrounds", isDirectory: true)
            let (cm, cs) = fileMeta(for: colorsURL)
            let (am, asz) = fileMeta(for: aliasURL)
            let bgFiles = (try? fileManager.contentsOfDirectory(at: bgDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            let bgMaxMtime = bgFiles.reduce(mtimeNanoseconds(for: bgDir)) { max($0, mtimeNanoseconds(for: $1)) }
            entries.append(Entry(
                name: folder.lastPathComponent,
                colorsMtimeNs: cm,
                colorsSize: cs,
                aliasMtimeNs: am,
                aliasSize: asz,
                backgroundsCount: bgFiles.count,
                backgroundsMtimeNs: bgMaxMtime
            ))
        }
        entries.sort { $0.name < $1.name }
        return ThemeDirectoryFingerprint(exists: true, directoryMtimeNs: dirMtime, entries: entries)
    }

    private static func mtimeNanoseconds(for url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        guard let date = values?.contentModificationDate else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded())
    }

    private static func fileMeta(for url: URL) -> (Int64, Int) {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let values else { return (0, -1) }
        let mtime = values.contentModificationDate.map { Int64(($0.timeIntervalSince1970 * 1_000_000_000).rounded()) } ?? 0
        let size = values.fileSize ?? -1
        return (mtime, size)
    }
}
