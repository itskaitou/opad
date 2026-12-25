import Foundation

/// Bar and dock settings changed from menus, the dock, the AppGrid or a chord: applied live and saved at once, so they
/// survive a relaunch.
extension WindowManager {
    func setDock(_ dock: DockConfig) {
        guard dock != config.dock else { return }
        config.dock = dock
        try? saveConfig()
    }

    func setBar(_ bar: BarPreferences) {
        guard bar != config.bar else { return }
        config.bar = bar
        try? saveConfig()
    }

    func toggleDockPin(_ id: String) { setDock(DockModel.togglingPin(id, in: config.dock)) }
    func isDockPinned(_ id: String) -> Bool { DockModel.normalizedPins(config.dock).contains(id) }

    func setBarHidden(_ hide: Bool) {
        barHidden = hide
        setBar(BarSettings.setting(hidden: hide, in: config.bar))
    }
    func setBarPosition(_ p: BarPosition) { setBar(BarSettings.setting(position: p, in: config.bar)) }
    func setBarBackground(_ b: BarBackground) {
        setBar(BarSettings.setting(background: b, in: config.bar))
        syncWingAppearance()
    }
    /// Double-clicking the bar's empty space steps its background: none, glassy, opaque, none.
    func cycleBarBackground() { setBarBackground(barBackground.next) }

    var barPosition: BarPosition { BarSettings.position(config.bar) }
    var barBackground: BarBackground { BarSettings.background(config.bar) }
}
