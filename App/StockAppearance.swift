import ImageIO
import SwiftUI

enum StockAppearance {
    static var launcher: Image { Image("OmarchyMark").renderingMode(.template) }

    /// Style → Font choice, set by ShellModel.applyFontPreferences().
    nonisolated(unsafe) static var family: FontFamily = .jetBrainsMono
    nonisolated(unsafe) static var sizeDelta = 0

    static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let face: String
        switch weight {
        case .bold, .heavy, .black: face = "Bold"
        case .medium, .semibold: face = "SemiBold"
        default: face = "Regular"
        }
        let size = max(8, size + CGFloat(sizeDelta))
        let nerd = "JetBrainsMonoNF-" + face
        let bold = face == "Bold" || face == "SemiBold"
        let name: String
        switch family {
        case .jetBrainsMono: return .custom(nerd, fixedSize: size)
        case .systemMono: return .system(size: size, weight: weight, design: .monospaced)
        case .menlo: name = bold ? "Menlo-Bold" : "Menlo-Regular"
        case .courierNew: name = bold ? "CourierNewPS-BoldMT" : "CourierNewPSMT"
        }
        // Nerd Font glyphs (menu icons) fall back to the bundled face.
        let cascade = UIFontDescriptor(name: nerd, size: size)
        let descriptor = UIFontDescriptor(name: name, size: size).addingAttributes([.cascadeList: [cascade]])
        return Font(UIFont(descriptor: descriptor, size: size))
    }
}

/// Omarchy 4.6 slanted diagonal curtain-cut clip shape (`Background.qml:595-612`).
struct SlantedCutShape: Shape {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let points = WallpaperTransition.polygon(in: rect.size, progress: progress)
        var path = Path()
        guard points.count == 4 else { return path }
        path.move(to: CGPoint(x: rect.minX + points[0].x, y: rect.minY + points[0].y))
        path.addLine(to: CGPoint(x: rect.minX + points[1].x, y: rect.minY + points[1].y))
        path.addLine(to: CGPoint(x: rect.minX + points[2].x, y: rect.minY + points[2].y))
        path.addLine(to: CGPoint(x: rect.minX + points[3].x, y: rect.minY + points[3].y))
        path.closeSubpath()
        return path
    }
}

struct StockWallpaper: View {
    private struct Snapshot {
        let identity: String
        let image: CGImage?
        let bg: UIColor
        let accent: UIColor
        var introURLs: [URL] = []
    }

    /// One wallpaper on screen. It keeps its `id` when it becomes the outgoing one, so its view (and a paused intro
    /// frame in it) stays exactly as it was while the next wallpaper covers it.
    private struct Layer: Identifiable {
        let id: Int
        var snapshot: Snapshot
        var opacity: Double = 1
        var intro: WallpaperIntroPlayer?
        var videoOpacity: Double = 1
    }

    let theme: Theme
    var documents: URL = .documentsDirectory
    var animated: Bool = false
    /// Plays a wallpaper's settling intro (`WallpaperIntro`) when it arrives. The desktop only.
    var playsIntros: Bool = false
    /// False under the boot cover and the lock: a launch intro waits on its first frame until this turns true.
    var introGateOpen: Bool = true
    @State private var reload = 0
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: Layer?
    @State private var outgoing: Layer?
    /// The outgoing wallpaper fades away above an intro, but lies under a slanted cut.
    @State private var outgoingOnTop = false
    @State private var revealProgress: CGFloat = 1
    @State private var transitionState = WallpaperTransition.State()
    @State private var introState = WallpaperIntro.State()
    @State private var gate = IntroGate()
    @State private var revealTask: Task<Void, Never>?

    /// Read by the running intro task, which outlives the view value that started it.
    @MainActor private final class IntroGate { var open = true }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let targetSize = WallpaperImageCache.quantizedTargetSize(for: size, scale: scale)
            let pixels = WallpaperImageCache.quantizedPixels(for: size, scale: scale)
            ZStack {
                if current == nil { fallbackLayer(bg: theme.bg, accent: theme.accent, in: size) }
                ForEach([outgoing, current].compactMap { $0 }) { layer in
                    let incoming = layer.id == current?.id
                    wallpaperLayer(layer, in: size)
                        .clipShape(SlantedCutShape(progress: incoming && outgoing != nil && !outgoingOnTop ? revealProgress : 1))
                        .opacity(layer.opacity)
                        .zIndex(incoming ? 1 : (outgoingOnTop ? 2 : 0))
                }
            }
            .frame(width: size.width, height: size.height).clipped()
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { _ in reload += 1 }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in finishNow() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.hostThemeUpdated"))) { event in
                if let key = event.object as? String, theme.hostStorageID == key { reload += 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: WallpaperCycler.changedNotification)) { event in
                if let id = event.object as? String, id == theme.id { reload += 1 }
            }
            .onChange(of: introGateOpen, initial: true) { _, open in gate.open = open }
            .onChange(of: reduceMotion) { _, reduced in if reduced { finishNow() } }
            .onDisappear { finishNow() }
            .task(id: "\(theme.id)-\(Int(targetSize.width))x\(Int(targetSize.height))-\(reload)") {
                let id = theme.id
                let bg = theme.bg
                let accent = theme.accent
                let root = documents
                let storageID = theme.hostStorageID
                let hostDir = Theme.hostDirectory
                let bundleURL = Bundle.main.bundleURL
                let wantsIntro = playsIntros
                let selectedIndex = UserDefaults.standard.integer(forKey: WallpaperCatalog.preferenceKey(for: id))
                let (result, introURLs) = await Task.detached(priority: .userInitiated) {
                    let decoded = WallpaperImageCache.shared.loadWallpaper(
                        themeID: id,
                        hostStorageID: storageID,
                        hostDirectory: hostDir,
                        documents: root,
                        bundleURL: bundleURL,
                        selectedIndex: selectedIndex,
                        maxPixels: pixels,
                        targetPixelSize: targetSize
                    )
                    let intro = wantsIntro ? decoded.map {
                        WallpaperIntro.urls(for: URL(fileURLWithPath: $0.path), themeID: id, bundleURL: bundleURL)
                    } : nil
                    return (decoded, intro ?? [])
                }.value
                guard !Task.isCancelled else { return }
                let identity = WallpaperTransition.identity(themeID: id, path: result?.path, stamp: result?.stamp)
                applyLoaded(Snapshot(identity: identity, image: result?.image, bg: bg, accent: accent, introURLs: introURLs))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder
    private func wallpaperLayer(_ layer: Layer, in size: CGSize) -> some View {
        let snapshot = layer.snapshot
        ZStack {
            Color(uiColor: snapshot.bg)
            if let image = snapshot.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                StockAppearance.launcher.resizable().scaledToFit()
                    .frame(width: 432 * max(size.width / 3840, size.height / 2160))
                    .foregroundStyle(Color(uiColor: snapshot.accent))
            }
            // Same box and same aspect-fill as the still above, and only a clip of the still's shape gets here.
            if let intro = layer.intro {
                WallpaperIntroSurface(player: intro)
                    .frame(width: size.width, height: size.height)
                    .opacity(layer.videoOpacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @ViewBuilder
    private func fallbackLayer(bg: UIColor, accent: UIColor, in size: CGSize) -> some View {
        ZStack {
            Color(uiColor: bg)
            StockAppearance.launcher.resizable().scaledToFit()
                .frame(width: 432 * max(size.width / 3840, size.height / 2160))
                .foregroundStyle(Color(uiColor: accent))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func withoutAnimation(_ change: () -> Void) {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset, change)
    }

    @MainActor
    private func applyLoaded(_ next: Snapshot) {
        if playsIntros { LiftoffWallpaper.shared.set(next.image, theme: theme.id) }
        let previous = current
        if previous?.snapshot.identity == next.identity {
            current?.snapshot = next
            return
        }
        let decision = WallpaperTransition.apply(
            next.identity,
            to: &transitionState,
            animated: animated,
            motionEnabled: StockMotion.enabled
        )
        let token = decision.generation
        let playIntros = WallpaperIntro.shouldPlay(
            hasIntro: !next.introURLs.isEmpty,
            allowed: playsIntros && animated && (previous == nil || decision.animate),
            motionEnabled: StockMotion.enabled
        )

        revealTask?.cancel()
        revealTask = nil
        introState.cancel()
        previous?.intro?.pause()
        outgoing?.intro?.tearDown()
        withoutAnimation {
            outgoing = decision.animate ? previous : nil
            outgoing?.opacity = 1
            current = Layer(id: token, snapshot: next)
            outgoingOnTop = playIntros
            revealProgress = decision.animate && !playIntros ? 0 : 1
        }
        if !decision.animate { previous?.intro?.tearDown() }

        if playIntros {
            let introToken = introState.begin()
            revealTask = Task { @MainActor in
                if await !playIntro(next.introURLs, token: introToken, launch: previous == nil), !Task.isCancelled {
                    dropIntro()
                    if outgoing != nil { await cut(token) }
                }
            }
        } else if decision.animate {
            revealTask = Task { @MainActor in await cut(token) }
        }
    }

    /// Omarchy's slanted cut from `outgoing` to `current`.
    @MainActor
    private func cut(_ token: Int) async {
        withoutAnimation {
            outgoingOnTop = false
            revealProgress = 0
        }
        try? await Task.sleep(for: .milliseconds(WallpaperTransition.startDelayMilliseconds))
        guard !Task.isCancelled, transitionState.generation == token else { return }
        withAnimation(StockMotion.wallpaperCut) {
            revealProgress = 1
        }
        try? await Task.sleep(for: .milliseconds(WallpaperTransition.settleMilliseconds))
        guard !Task.isCancelled, WallpaperTransition.settle(generation: token, in: &transitionState) else { return }
        dropOutgoing()
    }

    /// Plays the clip once over its still, then hands over: the clip fades out on the still, which has the same scale
    /// and crop and never moves. False when it could not start, or no clip has the still's shape.
    @MainActor
    private func playIntro(_ urls: [URL], token: Int, launch: Bool) async -> Bool {
        guard let image = current?.snapshot.image else { return false }
        let still = CGSize(width: image.width, height: image.height)
        var match: WallpaperIntroPlayer?
        for url in urls where match == nil {
            match = await WallpaperIntroPlayer.load(url, matching: still)
        }
        guard let player = match else { return false }
        guard !Task.isCancelled, introState.generation == token, current?.snapshot.image != nil else {
            player.tearDown()
            return false
        }
        withoutAnimation {
            current?.intro = player
        }
        guard await player.waitUntilReady() else { return false }
        if launch {
            let deadline = ContinuousClock.now + .milliseconds(WallpaperIntro.launchHoldMilliseconds)
            while !gate.open {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        guard !Task.isCancelled, introState.advance(to: .playing, generation: token) else { return false }
        player.play()
        withAnimation(StockMotion.coverOut) { outgoing?.opacity = 0 }
        try? await Task.sleep(for: .milliseconds(WallpaperIntro.fadeMilliseconds))
        guard !Task.isCancelled else { return true }
        dropOutgoing()
        await player.waitUntilFinished()

        guard !Task.isCancelled, introState.advance(to: .fading, generation: token) else { return true }
        withAnimation(StockMotion.coverOut) { current?.videoOpacity = 0 }
        try? await Task.sleep(for: .milliseconds(WallpaperIntro.fadeMilliseconds))
        guard !Task.isCancelled, introState.advance(to: .idle, generation: token) else { return true }
        player.tearDown()
        current?.intro = nil
        return true
    }

    @MainActor
    private func dropOutgoing() {
        outgoing?.intro?.tearDown()
        outgoing = nil
        outgoingOnTop = false
    }

    /// Releases the player and shows the still at once.
    @MainActor
    private func dropIntro() {
        introState.cancel()
        current?.intro?.tearDown()
        withoutAnimation {
            current?.intro = nil
        }
    }

    /// Straight to the settled still: app in the background, Reduce Motion turned on, or the view gone.
    @MainActor
    private func finishNow() {
        guard revealTask != nil else { return }
        revealTask?.cancel()
        revealTask = nil
        dropIntro()
        withoutAnimation {
            dropOutgoing()
            revealProgress = 1
        }
        WallpaperTransition.settle(generation: transitionState.generation, in: &transitionState)
    }
}

extension View {
    /// Grows the touch area by `dx`/`dy` on each side without changing the layout size, so a small glyph or text
    /// button reaches the 44 pt touch target while the chrome around it looks the same (R24 P2).
    func expandedHitArea(_ dx: CGFloat, _ dy: CGFloat) -> some View {
        padding(.horizontal, dx).padding(.vertical, dy).contentShape(Rectangle())
            .padding(.horizontal, -dx).padding(.vertical, -dy)
    }
}

/// A Nerd Font Material glyph in place of an SF Symbol: same icon family as the bar, colour inherited from the
/// surrounding `foregroundStyle`.
/// Drawn as the glyph's own outline (`GlyphInkShape`), never as Text: a Material glyph's ink is wider than the font's
/// one-cell advance, so a bare `Text(glyph)` sliced its right side off. The ink keeps its natural size for `size` pt,
/// sits dead centre, and its box is the ink plus `NerdIcon.margin` on every side, so nothing is ever cut.
struct NerdIcon: View {
    let glyph: String
    var size: CGFloat = 13
    init(_ glyph: String, size: CGFloat = 13) { self.glyph = glyph; self.size = size }

    static let margin: CGFloat = 1

    /// The glyph's ink at `size` pt and the box it is drawn in; nil for a glyph the font does not have.
    static func layout(_ glyph: String, size: CGFloat) -> (ink: CGSize, box: CGSize)? {
        guard let shape = NerdIconOutlines.shape(glyph) else { return nil }
        let b = shape.outline.boundingBoxOfPath
        let k = size / NerdIconOutlines.unit
        let ink = CGSize(width: b.width * k, height: b.height * k)
        let box = CGSize(width: (ink.width + margin * 2).rounded(.up), height: max(size, (ink.height + margin * 2).rounded(.up)))
        return (ink, box)
    }

    var body: some View {
        if let shape = NerdIconOutlines.shape(glyph), let l = Self.layout(glyph, size: size) {
            CentredOutline(outline: shape.outline, scale: size / NerdIconOutlines.unit)
                .frame(width: l.box.width, height: l.box.height)
                .accessibilityHidden(true)
        } else {
            Text(glyph + " ").font(.custom(BarGlyph.fontName, fixedSize: size)).lineLimit(1).fixedSize().accessibilityHidden(true)  // nerd-icons: fallback (the font lacks this glyph, so there is no ink to clip)
        }
    }
}

/// A glyph outline at a fixed scale, its ink centred in the rect (never stretched to fit it).
struct CentredOutline: Shape {
    let outline: CGPath
    let scale: CGFloat
    func path(in rect: CGRect) -> Path {
        let b = outline.boundingBoxOfPath
        // Font units are y-up: flip, scale, then centre the ink.
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: -scale).translatedBy(x: -b.midX, y: -b.midY)
        return Path(outline.copy(using: &t) ?? outline)
    }
}

/// Glyph outlines read once per glyph (CoreText at `unit` pt).
enum NerdIconOutlines {
    static let unit: CGFloat = 100
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: GlyphInkShape?] = [:]

    static func shape(_ glyph: String) -> GlyphInkShape? {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[glyph] { return hit }
        let shape = GlyphInkShape(glyph, fontName: BarGlyph.fontName)
        cache[glyph] = shape
        return shape
    }
}

// MARK: - Omarchy 4.6 sharp settings controls (0px corners, monochrome + accent, Nerd glyphs)

extension UIColor {
    /// Qt `Qt.darker(c, f)`: HSV value divided by `f`.
    func qtDarker(_ factor: CGFloat) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard factor > 0, getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return self }
        return UIColor(hue: h, saturation: s, brightness: b / factor, alpha: a)
    }
}

/// Upstream `Ui/ToggleSwitch.qml` at the stock 28 pt control height: a 42x22 track, 16 pt knob inset 3, square on
/// Omarchy's sharp (rounding 0) theme. Off: fg @ 0.04 fill, fg @ 0.4 border, knob fg darkened 1.25. On: accent fill.
/// `trackHeight` gives the compact switch upstream rows use (power panel: round(11 * 1.2) = 13), with the same
/// derived width (x1.9), knob inset and knob size as the QML.
struct StockToggleSwitch: View {
    static let trackWidth: CGFloat = 42, trackHeight: CGFloat = 22, knobSize: CGFloat = 16, knobInset: CGFloat = 3
    let isOn: Bool
    let theme: Theme
    var trackHeight: CGFloat = StockToggleSwitch.trackHeight
    /// Upstream `trackWidth`, `knobInset`, `knobSize` for a given track height (1 pt border).
    static func geometry(trackHeight h: CGFloat) -> (width: CGFloat, inset: CGFloat, knob: CGFloat) {
        let inset = max(2, ((h - (h * 0.72).rounded()) / 2).rounded())
        return ((h * 1.9).rounded(), inset, max(4, h - inset * 2))
    }
    var body: some View {
        let g = Self.geometry(trackHeight: trackHeight)
        ZStack(alignment: isOn ? .trailing : .leading) {
            Rectangle().fill(isOn ? Color(theme.accent) : Color(theme.fg).opacity(0.04))
            Rectangle().strokeBorder(isOn ? Color(theme.accent) : Color(theme.fg).opacity(0.4), lineWidth: 1)
            Rectangle().fill(isOn ? Color(theme.bg) : Color(theme.fg.qtDarker(1.25)))
                .frame(width: g.knob, height: g.knob)
                .padding(g.inset)
        }
        .frame(width: g.width, height: trackHeight)
        .accessibilityHidden(true)
    }
}

/// Upstream `Ui/Toggle.qml` row: bordered, at least 54 pt tall, 12 pt horizontal padding, bold title, switch trailing.
struct SharpToggleStyle: ToggleStyle {
    let theme: Theme
    func makeBody(configuration: Configuration) -> some View {
        SharpToggleBody(theme: theme, configuration: configuration)
    }
}

private struct SharpToggleBody: View {
    let theme: Theme
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label
                    .font(StockAppearance.font(size: 13, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                StockToggleSwitch(isOn: on, theme: theme)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 54)
            .background(Color(theme.fg).opacity(0.04))
            .overlay { Rectangle().strokeBorder(Color(theme.fg).opacity(0.4), lineWidth: 1) }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Upstream `Ui/PanelSectionHeader.qml`: caption 10 pt bold, foreground darkened 1.4, no glyph, 2 pt overshoot pad.
struct PanelSectionHeader: View {
    let text: String
    let theme: Theme
    init(_ text: String, theme: Theme) { self.text = text; self.theme = theme }
    var body: some View {
        Text(text)
            .font(StockAppearance.font(size: 10, weight: .bold))
            .foregroundStyle(Color(theme.fg.qtDarker(1.4)))
            .padding(.top, 2)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Upstream `Ui/PanelSeparator.qml`: a 1 pt rule, foreground at 0.12.
struct PanelSeparator: View {
    let theme: Theme
    var body: some View { Rectangle().fill(Color(theme.fg).opacity(0.12)).frame(height: 1).accessibilityHidden(true) }
}

/// Upstream `Ui/PanelSlider.qml`: 4 pt track (radius 2, fg @ 0.18) inset by half the knob, fg fill, 14 pt round fg knob
/// with a 2 pt bg ring. Drag or tap sets the value; the caller applies it.
struct PanelSlider: View {
    static let trackHeight: CGFloat = 4, knobSize: CGFloat = 14
    let value: Double
    let theme: Theme
    var enabled = true
    let onChange: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            let inset = Self.knobSize / 2
            let track = max(1, g.size.width - Self.knobSize)
            let progress = CGFloat(max(0, min(1, value)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(theme.fg).opacity(0.18)).frame(width: track, height: Self.trackHeight).offset(x: inset)
                Capsule().fill(Color(theme.fg)).frame(width: track * progress, height: Self.trackHeight).offset(x: inset)
                Circle().fill(Color(theme.fg)).frame(width: Self.knobSize, height: Self.knobSize)
                    .overlay { Circle().strokeBorder(Color(theme.bg), lineWidth: 2) }
                    .offset(x: track * progress)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                onChange(Double(max(0, min(1, (drag.location.x - inset) / track))))
            })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            onChange(AudioPanelModel.stepped(value, by: direction == .increment ? 1 : -1))
        }
    }
}

/// A 0px outlined button: 1px fg border on bg, surface while pressed.
struct SharpButtonStyle: ButtonStyle {
    let theme: Theme
    func makeBody(configuration: Configuration) -> some View {
        SharpButtonBody(theme: theme, configuration: configuration)
    }
}

private struct SharpButtonBody: View {
    let theme: Theme
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        configuration.label
            .font(StockAppearance.font(size: 13, weight: .medium))
            // R24c n-N8: no one-line limit; "Reset site mic/camera permissions" wraps at 292 pt instead of truncating.
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(Color(isEnabled ? theme.fg : theme.fgMuted))
            .background(Color(configuration.isPressed ? theme.surface : theme.bg))
            .overlay { Rectangle().strokeBorder(Color(isEnabled ? theme.fg : theme.borderInactive), lineWidth: 1) }
            .contentShape(Rectangle())
    }
}

/// A 0px text field: 1px border, accent-free so the focus ring is the caret alone.
struct SharpFieldStyle: TextFieldStyle {
    let theme: Theme
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(StockAppearance.font(size: 13))
            .foregroundStyle(Color(theme.fg))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(theme.bg))
            .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
    }
}

/// A sharp segmented choice: accent fill marks the selection. VoiceOver/UI tests see a segmented picker.
struct SharpChoice<Value: Hashable>: View {
    let title: String
    let theme: Theme
    let options: [(label: String, value: Value)]
    @Binding var selection: Value
    var body: some View {
        // One row while every label fits at full size; a narrow window stacks the choices instead of truncating
        // them ("Command + Opt…", R24 P2).
        // R24b n-N7: only the one-row layout reports as a segmented picker; the stacked layout exposes its own rows,
        // so VoiceOver focus rings land on the stacked choices instead of a hidden side-by-side row.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { segments(vertical: false) }
                .accessibilityRepresentation {
                    Picker(title, selection: $selection) {
                        ForEach(options.indices, id: \.self) { index in Text(options[index].label).tag(options[index].value) }
                    }
                    .pickerStyle(.segmented)
                }
            VStack(spacing: 0) { segments(vertical: true) }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay { Rectangle().strokeBorder(Color(theme.fg), lineWidth: 1) }
    }

    @ViewBuilder private func segments(vertical: Bool) -> some View {
        ForEach(options.indices, id: \.self) { index in
            let option = options[index]
            let on = option.value == selection
            Button { selection = option.value } label: {
                Text(option.label)
                    .font(StockAppearance.font(size: 12, weight: on ? .semibold : .regular))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(Color(on ? theme.bg : theme.fg))
                    .background(Color(on ? theme.accent : theme.bg))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            if index < options.count - 1 {
                if vertical { Rectangle().fill(Color(theme.borderInactive)).frame(height: 1) }
                else { Rectangle().fill(Color(theme.borderInactive)).frame(width: 1) }
            }
        }
    }
}

/// A settings group after upstream panel sections: a 1 px PanelSeparator above a PanelSectionHeader (no glyph,
/// fg darkened 1.4, 10 pt bold), rows below. Replaces iOS rounded Form cards.
struct SettingsGroup<Content: View>: View {
    let title: String
    let theme: Theme
    @ViewBuilder var content: Content
    init(_ title: String, theme: Theme, @ViewBuilder content: () -> Content) {
        self.title = title; self.theme = theme; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelSeparator(theme: theme)
            PanelSectionHeader(title.uppercased(), theme: theme)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Theme colour chips with a crisp 1px outline so a dark chip never melts into a dark background.
struct ThemeSwatchChips: View {
    let colors: [UIColor]
    let outline: UIColor
    var size: CGFloat = 12
    var body: some View {
        HStack(spacing: 2) {
            ForEach(colors.indices, id: \.self) { index in
                Rectangle().fill(Color(colors[index]))
                    .frame(width: size, height: size)
                    .overlay { Rectangle().strokeBorder(Color(outline), lineWidth: 1) }
            }
        }
        .accessibilityHidden(true)
    }
}
