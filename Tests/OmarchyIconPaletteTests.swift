import XCTest

final class OmarchyIconPaletteTests: XCTestCase {
    func testPistachioLightMatchesUpstreamOmarchyIconPalette() throws {
        let toml = """
        mode = "light"
        accent = "#2A7A55"
        selection = "#CBE4CE"
        muted = "#5E6D66"
        background = "#F6FAF6"
        dark_background = "#ECF3EC"
        darker_background = "#DFEADF"
        lighter_background = "#DDEBDE"
        foreground = "#1E2230"
        dark_foreground = "#5E6D66"
        light_foreground = "#3A4250"
        bright_foreground = "#10131C"
        red = "#C8323A"
        yellow = "#8F6400"
        orange = "#B4521A"
        green = "#247A46"
        cyan = "#0F746E"
        blue = "#2F5AA8"
        magenta = "#96457F"
        brown = "#7A5230"
        bright_red = "#A8242C"
        bright_yellow = "#755200"
        bright_green = "#1B6238"
        bright_cyan = "#0A5D58"
        bright_blue = "#23478A"
        bright_magenta = "#7A3567"
        """
        let pal = try OmarchyPalette(toml)
        let icons = OmarchyIconPalette(palette: pal)
        XCTAssertEqual(icons.tokens["icon_main"], "#2a7a55")
        XCTAssertEqual(icons.tokens["icon_main_end"], "#67a085")
        XCTAssertEqual(icons.tokens["icon_mark"], "#8f6400")
        XCTAssertEqual(icons.tokens["icon_paper"], "#f6faf6")
        XCTAssertEqual(icons.tokens["icon_body"], "#ddebde")
        XCTAssertEqual(icons.tokens["icon_edge"], "#5e6d66")
        XCTAssertEqual(icons.tokens["icon_ink"], "#5e6d66")
        XCTAssertEqual(icons.tokens["icon_shadow"], "#a4aaaa")
        XCTAssertEqual(icons.tokens["icon_contrast"], "#1e2230")
        XCTAssertEqual(icons.tokens["icon_red"], "#c8323a")
        XCTAssertEqual(icons.tokens["icon_orange"], "#b4521a")
    }

    func testPistachioDarkMatchesUpstreamOmarchyIconPalette() throws {
        let toml = """
        mode = "dark"
        accent = "#B8E6C1"
        selection = "#2A4536"
        muted = "#82968A"
        background = "#111815"
        dark_background = "#0D1310"
        darker_background = "#090E0C"
        lighter_background = "#1C2822"
        foreground = "#EFECE3"
        dark_foreground = "#82968A"
        light_foreground = "#C6CCBE"
        bright_foreground = "#FBF8EF"
        red = "#EC8A7C"
        yellow = "#E8CB85"
        orange = "#EBA56E"
        green = "#A3D9A5"
        cyan = "#8AD4BE"
        blue = "#93BEDA"
        magenta = "#D9A8CB"
        brown = "#9A7654"
        bright_red = "#F5AEA3"
        bright_yellow = "#F3E0AE"
        bright_green = "#CBE4CE"
        bright_cyan = "#B5E6D6"
        bright_blue = "#BAD7EA"
        bright_magenta = "#E8C8DF"
        """
        let pal = try OmarchyPalette(toml)
        let icons = OmarchyIconPalette(palette: pal)
        XCTAssertEqual(icons.tokens["icon_main"], "#b8e6c1")
        XCTAssertEqual(icons.tokens["icon_main_end"], "#ccebcf")
        XCTAssertEqual(icons.tokens["icon_mark"], "#e8cb85")
        XCTAssertEqual(icons.tokens["icon_paper"], "#fbf8ef")
        XCTAssertEqual(icons.tokens["icon_body"], "#111815")
        XCTAssertEqual(icons.tokens["icon_edge"], "#82968a")
        XCTAssertEqual(icons.tokens["icon_ink"], "#82968a")
        XCTAssertEqual(icons.tokens["icon_shadow"], "#090e0c")
        XCTAssertEqual(icons.tokens["icon_contrast"], "#090e0c")
        XCTAssertEqual(icons.tokens["icon_red"], "#ec8a7c")
        XCTAssertEqual(icons.tokens["icon_orange"], "#eba56e")
    }

    func testTokyoNightMatchesUpstreamOmarchyIconPalette() throws {
        let toml = """
        mode = "dark"
        accent = "#7aa2f7"
        selection = "#292e42"
        muted = "#414868"
        background = "#1a1b26"
        dark_background = "#16161e"
        darker_background = "#0e0e14"
        lighter_background = "#292e42"
        foreground = "#a9b1d6"
        dark_foreground = "#565f89"
        light_foreground = "#c0caf5"
        bright_foreground = "#c0caf5"
        red = "#f7768e"
        yellow = "#e0af68"
        orange = "#eb927b"
        green = "#9ece6a"
        cyan = "#449dab"
        blue = "#7aa2f7"
        magenta = "#ad8ee6"
        bright_red = "#ff7a93"
        bright_yellow = "#ff9e64"
        bright_green = "#b9f27c"
        bright_cyan = "#0db9d7"
        bright_blue = "#7da6ff"
        bright_magenta = "#bb9af7"
        """
        let pal = try OmarchyPalette(toml)
        let icons = OmarchyIconPalette(palette: pal)
        XCTAssertEqual(icons.tokens["icon_main"], "#7aa2f7")
        XCTAssertEqual(icons.tokens["icon_main_end"], "#8faef6")
        XCTAssertEqual(icons.tokens["icon_mark"], "#bb9af7")
        XCTAssertEqual(icons.tokens["icon_paper"], "#c0caf5")
        XCTAssertEqual(icons.tokens["icon_body"], "#1a1b26")
        XCTAssertEqual(icons.tokens["icon_edge"], "#414868")
        XCTAssertEqual(icons.tokens["icon_ink"], "#565f89")
        XCTAssertEqual(icons.tokens["icon_shadow"], "#0e0e14")
    }

    func testAllMappedIconsShipInBothPapercraftAndArcadeBundles() {
        let bundle = Bundle(for: Self.self)
        for set in [OmarchyIconSet.papercraft, OmarchyIconSet.arcade] {
            for (_, tpl) in OmarchyIconCatalog.imageTemplates {
                XCTAssertNotNil(OmarchyIconCatalog.templateURL(name: tpl, set: set, in: bundle), "Missing \(set.rawValue)/\(tpl).svg.tpl")
            }
            for (_, tpl) in OmarchyIconCatalog.glyphTemplates {
                XCTAssertNotNil(OmarchyIconCatalog.templateURL(name: tpl, set: set, in: bundle), "Missing \(set.rawValue)/\(tpl).svg.tpl")
            }
        }
        // Non-app icons & custom user PNG files are never overridden by Papercraft/Arcade
        XCTAssertNil(OmarchyIconCatalog.templateName(for: .glyph("\u{F06A9}"), isAppIcon: false, set: .papercraft, in: bundle))
        XCTAssertNil(OmarchyIconCatalog.templateName(for: .file("/tmp/custom.png", 1), isAppIcon: true, set: .papercraft, in: bundle))
        XCTAssertNil(OmarchyIconCatalog.templateName(for: .image("appicon-omarchy-browser"), isAppIcon: true, set: .original, in: bundle))
    }

    func testStyleMenuIncludesIconsSubmenuWithAllThreeSets() {
        let bundle = Bundle(for: Self.self)
        let context = OmarchyMenuContext(
            webApps: [], tuiApps: [], themes: [], activeThemeID: "", showsHeaders: false,
            animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
            scratchpadVisible: false, monocleActive: false, followFocus: false, iconSet: .papercraft,
            leader: .option, activeHostName: nil, customWidgets: [], extensions: nil
        )
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        let appearance = root.children?.first { $0.id == "root.appearance" }
        let style = appearance?.children?.first { $0.id == "appearance.style" }
        let icons = style?.children?.first { $0.id == "appearance.style.icons" }
        XCTAssertNotNil(icons)
        XCTAssertEqual(icons?.children?.map(\.label), ["Papercraft", "Arcade", "Original"])
        XCTAssertEqual(icons?.children?.first?.checked, true)
        _ = bundle
    }
}
