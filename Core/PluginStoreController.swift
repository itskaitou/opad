import Combine
import Foundation

extension PluginManifest: Identifiable {
    public var id: String { slug }
}

enum PluginStoreCategory: String, CaseIterable, Identifiable {
    case all
    case themes
    case widgets
    case webApps
    case builtIn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .themes: return "Themes"
        case .widgets: return "Widgets"
        case .webApps: return "Web Apps"
        case .builtIn: return "Built-in"
        }
    }

    func matches(_ kind: PluginKind) -> Bool {
        switch self {
        case .all: return true
        case .themes: return kind == .theme
        case .widgets: return kind == .widget
        case .webApps: return kind == .webApp
        case .builtIn: return false
        }
    }
}

/// Manages OPad's PR-backed Plugin Store: loads the bundled offline catalog immediately,
/// refreshes live from `catalog/plugins.json`, validates manifests and `colors.toml` via
/// Rust `opad-core` (UniFFI), and applies lossless 1-tap installs/removals to `omarchy-pad.json`
/// and `Documents/Themes/<slug>/colors.toml`.
@MainActor final class PluginStoreController: ObservableObject {
    nonisolated static let defaultCatalogURL = URL(string: "https://raw.githubusercontent.com/itskaitou/opad/main/catalog/plugins.json")!
    nonisolated static let submitPRFooter = "Submit your plugin via PR → github.com/itskaitou/opad"

    @Published private(set) var plugins: [PluginManifest] = []
    @Published private(set) var installedSlugs: Set<String> = []
    @Published private(set) var catalogSource: String = "bundled"
    @Published private(set) var isRefreshing = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    let catalogURL: URL
    private let session: URLSession
    private let bundledURL: URL?

    init(
        catalogURL: URL = PluginStoreController.defaultCatalogURL,
        session: URLSession? = nil,
        bundledURL: URL? = nil
    ) {
        self.catalogURL = catalogURL
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 6
            cfg.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: cfg)
        }
        self.bundledURL = bundledURL ?? Self.resolveBundledCatalogURL()
        loadBundledCatalog()
    }

    nonisolated static func resolveBundledCatalogURL() -> URL? {
        let bundles: [Bundle] = [Bundle.main, Bundle(for: PluginStoreController.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: "plugins", withExtension: "json", subdirectory: "Catalog") {
                return url
            }
            if let url = bundle.url(forResource: "plugins", withExtension: "json") {
                return url
            }
            let direct = bundle.bundleURL.appendingPathComponent("Catalog/plugins.json")
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
        }
        return nil
    }

    @discardableResult
    func loadBundledCatalog() -> Bool {
        guard let url = bundledURL,
              let text = try? String(contentsOf: url, encoding: .utf8),
              let parsed = try? parsePluginCatalog(rawJson: text) else {
            return false
        }
        plugins = parsed.plugins
        catalogSource = "bundled"
        return true
    }

    func refreshRemoteCatalog() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let (data, response) = try await session.data(from: catalogURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            let parsed = try parsePluginCatalog(rawJson: text)
            let customInstalled = plugins.filter { plugin in
                installedSlugs.contains(plugin.slug) && !parsed.plugins.contains(where: { $0.slug == plugin.slug })
            }
            plugins = parsed.plugins + customInstalled
            catalogSource = "live"
        } catch {
            // Silent offline fallback: bundled catalog stays ready.
        }
    }

    func syncInstalled(from documentsURL: URL) {
        let configURL = documentsURL.appendingPathComponent(Config.fileName)
        let raw = (try? String(contentsOf: configURL, encoding: .utf8)) ?? "{}"
        if let slugs = try? installedPluginSlugsFromConfig(configJson: raw) {
            installedSlugs = Set(slugs)
        } else {
            installedSlugs = []
        }
    }

    func isInstalled(_ slug: String) -> Bool {
        installedSlugs.contains(slug)
    }

    func filteredPlugins(category: PluginStoreCategory, query: String) -> [PluginManifest] {
        guard category != .builtIn else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plugins.filter { plugin in
            guard category.matches(plugin.kind) else { return false }
            if q.isEmpty { return true }
            if plugin.name.lowercased().contains(q) { return true }
            if plugin.slug.lowercased().contains(q) { return true }
            if plugin.summary.lowercased().contains(q) { return true }
            if plugin.author.lowercased().contains(q) { return true }
            if plugin.tags.contains(where: { $0.lowercased().contains(q) }) { return true }
            return false
        }
    }

    @discardableResult
    func install(_ manifest: PluginManifest, in documentsURL: URL) throws -> PluginInstallResult {
        errorMessage = nil
        let configURL = documentsURL.appendingPathComponent(Config.fileName)
        let currentJSON = (try? String(contentsOf: configURL, encoding: .utf8)) ?? "{}"
        let result = try installPluginManifestIntoConfig(configJson: currentJSON, manifest: manifest)

        if let themeSlug = result.themeSlug, let colorsToml = result.themeColorsToml {
            let safeSlug = try validatePluginSlug(slug: themeSlug)
            let themeDir = documentsURL
                .appendingPathComponent("Themes", isDirectory: true)
                .appendingPathComponent(safeSlug, isDirectory: true)
            try FileManager.default.createDirectory(at: themeDir, withIntermediateDirectories: true)
            let colorsURL = themeDir.appendingPathComponent("colors.toml")
            try Data(colorsToml.utf8).write(to: colorsURL, options: .atomic)
        }

        try FileManager.default.createDirectory(at: documentsURL, withIntermediateDirectories: true)
        try Data(result.updatedConfigJson.utf8).write(to: configURL, options: .atomic)
        installedSlugs = Set(result.installedSlugs)
        if !plugins.contains(where: { $0.slug == manifest.slug }) {
            plugins.append(manifest)
        }
        statusMessage = "Installed \(manifest.name)"
        return result
    }

    @discardableResult
    func remove(_ manifest: PluginManifest, in documentsURL: URL) throws -> PluginRemoveResult {
        errorMessage = nil
        let configURL = documentsURL.appendingPathComponent(Config.fileName)
        let currentJSON = (try? String(contentsOf: configURL, encoding: .utf8)) ?? "{}"
        let result = try removePluginFromConfig(
            configJson: currentJSON,
            slug: manifest.slug,
            kind: manifest.kind,
            widgetName: manifest.widget?.name,
            webAppName: manifest.webApp?.name
        )

        if let removeSlug = result.removeThemeSlug {
            let safeSlug = try validatePluginSlug(slug: removeSlug)
            let themeDir = documentsURL
                .appendingPathComponent("Themes", isDirectory: true)
                .appendingPathComponent(safeSlug, isDirectory: true)
            if FileManager.default.fileExists(atPath: themeDir.path) {
                try? FileManager.default.removeItem(at: themeDir)
            }
        }

        try FileManager.default.createDirectory(at: documentsURL, withIntermediateDirectories: true)
        try Data(result.updatedConfigJson.utf8).write(to: configURL, options: .atomic)
        installedSlugs = Set(result.installedSlugs)
        statusMessage = "Removed \(manifest.name)"
        return result
    }

    enum URLInstallError: LocalizedError {
        case invalidURL
        case badStatus(Int)
        case invalidUTF8

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "Enter an http:// or https:// manifest JSON URL."
            case .badStatus(let code): return "Manifest server returned HTTP \(code)."
            case .invalidUTF8: return "Manifest payload is not valid UTF-8."
            }
        }
    }

    func installFromURL(_ rawURL: String, in documentsURL: URL) async throws -> (PluginManifest, PluginInstallResult) {
        errorMessage = nil
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host != nil else {
            throw URLInstallError.invalidURL
        }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLInstallError.badStatus(http.statusCode)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw URLInstallError.invalidUTF8
        }
        let manifest = try parsePluginManifest(rawJson: text)
        let result = try install(manifest, in: documentsURL)
        return (manifest, result)
    }

    /// Extracts key preview hex colors from a theme plugin's `colorsToml` for store swatch rendering.
    nonisolated static func previewSwatches(colorsToml: String?) -> [UInt32] {
        guard let colorsToml, let palette = try? OmarchyPalette(colorsToml) else { return [] }
        let keys = ["background", "accent", "green", "yellow", "red", "cyan"]
        return keys.compactMap { palette.values[$0] }
    }
}
