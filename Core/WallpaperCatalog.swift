import Foundation

struct WallpaperCycleResult: Equatable {
    let url: URL?
    let index: Int
    let count: Int
    let didChange: Bool
}

enum WallpaperCatalog {
    static let supportedExtensions: Set<String> = ["webp", "jpg", "jpeg", "png", "heic"]
    static let indexKeyPrefix = "wallpaperIndex."

    static func preferenceKey(for themeID: String) -> String {
        indexKeyPrefix + themeID
    }

    static func discover(
        themeID: String,
        hostStorageID: String?,
        hostDirectory: URL? = nil,
        documents: URL,
        bundleURL: URL
    ) -> [URL] {
        let parts = themeID.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        let source = parts[0]
        let slug = parts[1]

        let fm = FileManager.default
        let userThemeDir = documents.appendingPathComponent("Themes", isDirectory: true).appendingPathComponent(slug, isDirectory: true)
        let userThemeBg = userThemeDir.appendingPathComponent("backgrounds", isDirectory: true)
        let userWallpapersSlug = documents.appendingPathComponent("Wallpapers", isDirectory: true).appendingPathComponent(slug, isDirectory: true)
        let userWallpapersFallback = documents.appendingPathComponent("Wallpapers", isDirectory: true)
        let hasUserThemeOverride = fm.fileExists(atPath: userThemeDir.appendingPathComponent("colors.toml").path)

        func collect(from folder: URL, filterOmarchyPlaceholder: Bool) -> [URL] {
            let entries = (try? fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: .skipsHiddenFiles
            )) ?? []
            let sorted = entries.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            var hits: [URL] = []
            for file in sorted {
                let values = try? file.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true { continue }
                let ext = file.pathExtension.lowercased()
                let valid = supportedExtensions.contains(ext) || (source == "host" && file.lastPathComponent == "background")
                guard valid else { continue }
                hits.append(file)
            }
            if filterOmarchyPlaceholder {
                let nonPlaceholder = hits.filter { $0.lastPathComponent.lowercased() != "omarchy.webp" }
                if !nonPlaceholder.isEmpty { return nonPlaceholder }
            }
            return hits
        }

        if let hostStorageID, let hostDirectory {
            return collect(from: hostDirectory.appendingPathComponent(hostStorageID, isDirectory: true), filterOmarchyPlaceholder: false)
        }

        // Full user theme override in Documents/Themes/<slug>/ (has its own colors.toml + backgrounds/) replaces stale bundled copies.
        if source == "builtin", hasUserThemeOverride {
            let overrideHits = collect(from: userThemeBg, filterOmarchyPlaceholder: true)
            if !overrideHits.isEmpty { return overrideHits }
        }

        var folders: [(URL, Bool)] = []
        if source == "builtin" {
            folders = [
                (bundleURL.appendingPathComponent("Wallpapers", isDirectory: true).appendingPathComponent(slug, isDirectory: true), false),
                (bundleURL.appendingPathComponent("Themes", isDirectory: true).appendingPathComponent(slug, isDirectory: true).appendingPathComponent("backgrounds", isDirectory: true), false),
                (userThemeBg, true),
                (userWallpapersSlug, true)
            ]
        } else {
            folders = [
                (userThemeBg, true),
                (userWallpapersSlug, true)
            ]
        }

        var seen = Set<String>()
        var results: [URL] = []
        for (folder, filterPlaceholder) in folders {
            for file in collect(from: folder, filterOmarchyPlaceholder: filterPlaceholder) {
                let canonical = file.standardizedFileURL.path
                if seen.insert(canonical).inserted {
                    results.append(file)
                }
            }
        }
        if results.isEmpty {
            results = collect(from: userWallpapersFallback, filterOmarchyPlaceholder: true)
        }
        return results.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// Optional `preview.png` inside `Documents/Themes/<slug>/` (checked first) or `Bundle/Themes/<slug>/`.
    static func previewImageURL(themeID: String, documents: URL, bundleURL: URL) -> URL? {
        let parts = themeID.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let source = parts[0], slug = parts[1]
        guard source == "builtin" || source == "user" else { return nil }
        let fm = FileManager.default
        let userPreview = documents.appendingPathComponent("Themes", isDirectory: true)
            .appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent("preview.png")
        if fm.fileExists(atPath: userPreview.path) { return userPreview }
        let bundledPreview = bundleURL.appendingPathComponent("Themes", isDirectory: true)
            .appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent("preview.png")
        if fm.fileExists(atPath: bundledPreview.path) { return bundledPreview }
        return nil
    }

    static func currentIndex(for themeID: String, count: Int, defaults: UserDefaults = .standard) -> Int {
        guard count > 0 else { return 0 }
        let saved = defaults.integer(forKey: preferenceKey(for: themeID))
        guard saved >= 0 else { return 0 }
        return saved % count
    }

    static func selectedWallpaper(themeID: String, wallpapers: [URL], defaults: UserDefaults = .standard) -> URL? {
        guard !wallpapers.isEmpty else { return nil }
        let idx = currentIndex(for: themeID, count: wallpapers.count, defaults: defaults)
        return wallpapers[idx]
    }

    @discardableResult
    static func cycle(themeID: String, wallpapers: [URL], defaults: UserDefaults = .standard) -> WallpaperCycleResult {
        guard !wallpapers.isEmpty else {
            return WallpaperCycleResult(url: nil, index: 0, count: 0, didChange: false)
        }
        if wallpapers.count == 1 {
            defaults.set(0, forKey: preferenceKey(for: themeID))
            return WallpaperCycleResult(url: wallpapers[0], index: 0, count: 1, didChange: false)
        }
        let current = currentIndex(for: themeID, count: wallpapers.count, defaults: defaults)
        let next = (current + 1) % wallpapers.count
        defaults.set(next, forKey: preferenceKey(for: themeID))
        return WallpaperCycleResult(url: wallpapers[next], index: next, count: wallpapers.count, didChange: true)
    }
}
