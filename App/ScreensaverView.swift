import CoreText
import SwiftUI
import UIKit

@MainActor final class ScreensaverController: ObservableObject {
    @Published private(set) var isActive = false
    /// When the saver came on: the reveal effect plays from here.
    @Published private(set) var activatedAt: Date?
    private(set) var activeSeed: UInt64 = 0
    private(set) var activeEffect: ScreensaverEffect = .beams
    private(set) var activeStartedAtMs: UInt64 = 0
    private var model: ScreensaverState
    var state: ScreensaverState { model }
    var isSuppressed: (() -> Bool)?
    var onWake: (() -> Void)?
    var onStateChange: ((_ active: Bool, _ effect: ScreensaverEffect, _ seed: UInt64, _ startedAtMs: UInt64) -> Void)?
    private var ticker: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let configured = Self.configuredIdleSeconds(defaults: defaults)
        self.model = ScreensaverState(idleSeconds: configured)
    }

    deinit {
        ticker?.cancel()
    }

    static func configuredIdleSeconds(defaults: UserDefaults = .standard) -> Int {
        if defaults.object(forKey: ScreensaverState.preferenceKey) == nil {
            return ScreensaverState.defaultIdleSeconds
        }
        return max(0, defaults.integer(forKey: ScreensaverState.preferenceKey))
    }

    func startMonitoring() {
        guard ticker == nil else { return }
        reloadPreference()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                let suppressed = self.isSuppressed?() ?? false
                self.model.evaluate(at: Date(), suppressed: suppressed)
                self.syncPublished()
            }
        }
    }

    func stopMonitoring() {
        ticker?.cancel()
        ticker = nil
    }

    func reloadPreference() {
        let value = Self.configuredIdleSeconds(defaults: defaults)
        if model.idleSeconds != value {
            model.idleSeconds = value
        }
        if value == 0 && model.isActive {
            model.wake()
            syncPublished()
        }
    }

    @discardableResult
    func recordActivity(at now: Date = Date()) -> Bool {
        let woke = model.recordActivity(at: now)
        if woke { syncPublished(); onWake?() }
        return woke
    }

    /// GCKeyboard key-down (R22b p-N3): wakes like `recordActivity` and marks the key so the shell swallows its press.
    func recordKeyActivity(at now: Date = Date()) -> Bool {
        let woke = model.recordKeyActivity(at: now)
        if woke { syncPublished(); onWake?() }
        return woke
    }

    func takeWakeKey(at now: Date = Date()) -> Bool { model.takeWakeKey(at: now) }

    /// R24g t-N1: a UIKit key press. Wakes, except inside the start grace of a saver started on purpose.
    func recordKeyPress(at now: Date = Date()) -> Bool {
        let woke = model.recordKeyPress(at: now)
        if woke { syncPublished(); onWake?() }
        return woke
    }

    func keyGraceHolds(at now: Date = Date()) -> Bool { model.keyGraceHolds(at: now) }

    func startNow(at now: Date = Date()) {
        if model.triggerNow(suppressed: isSuppressed?() ?? false, at: now) {
            syncPublished()
        }
    }

    func wake() {
        if model.wake() {
            syncPublished()
        }
    }

    private func syncPublished() {
        if isActive != model.isActive {
            isActive = model.isActive
            // Batch B r4 P1: a text-selection pill stays above the saver otherwise (Product Law 4).
            // Batch B r5 P2: so are a selection's grabber dots; they come back when the saver goes.
            if isActive { EditMenus.dismissAll(); EditMenus.hideSelections(for: .saver) } else { EditMenus.restoreSelections(for: .saver) }
            WaybarPower.shared.covered(.saver, isActive)
            let now = Date()
            let nowMs = UInt64(max(0.0, now.timeIntervalSince1970 * 1000.0))
            if model.isActive {
                activatedAt = now
                let seed = UInt64(bitPattern: Int64(now.timeIntervalSinceReferenceDate * 1000))
                let effect = ScreensaverTimeline.bag(0, seed: seed).first ?? .beams
                activeSeed = seed
                activeEffect = effect
                activeStartedAtMs = nowMs
                onStateChange?(true, effect, seed, nowMs)
            } else {
                activatedAt = nil
                onStateChange?(false, activeEffect, activeSeed, nowMs)
            }
        }
    }
}

/// Stock `omarchy-screensaver`: the branding text (`Documents/screensaver.txt`, else Omarchy's `logo.txt`) on the theme
/// background, looping through tte-style effects (Core/ScreensaverEffects.swift), no hint text. Block glyphs are drawn
/// as pixel-snapped rectangles, so no font metric can leave a seam; other glyphs are CoreText outlines cached once per
/// glyph. Both are batched into one path per colour, so a frame is a handful of fills however many cells move.
/// (Not `context.draw(Text)`: every drawn Text registers an accessibility label, which cost the main thread more than
/// the effects themselves once a few hundred glyphs were on screen.) Reduce Motion (or animations off) shows the
/// settled logo, still.
struct ScreensaverView: View {
    @ObservedObject var controller: ScreensaverController
    let theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var renderer = ScreensaverRenderer(lines: ScreensaverBranding.load())

    var body: some View {
        ZStack {
            Color(theme.bg).ignoresSafeArea()
            let still = ScreensaverRenderer.debugStill
            let animated = !reduceMotion && StockMotion.enabled && still == nil
            let start = controller.activatedAt ?? Date()
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !animated)) { timeline in
                let elapsed = timeline.date.timeIntervalSince(start)
                Canvas { context, size in
                    renderer.draw(in: &context, size: size, scale: scale, theme: theme, start: start,
                                  elapsed: animated ? elapsed : nil, still: still)
                }
            }
            .accessibilityHidden(true)
            .ignoresSafeArea()
        }
        .contentShape(Rectangle())
        .onTapGesture { controller.wake() }
        .gesture(DragGesture(minimumDistance: 1).onChanged { _ in controller.wake() })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("OPad screensaver")
        .accessibilityIdentifier("opad-screensaver")
        .ignoresSafeArea()
    }
}

/// Owns the effect player, the theme's colour table and the glyph-outline cache across frames.
final class ScreensaverRenderer {
    private let lines: [String]
    private var player: ScreensaverPlayer?
    private var layout = (columns: 0, rows: 0, unit: CGFloat(0), originX: CGFloat(0), originY: CGFloat(0))
    private var start: Date?
    private var theme: Theme?
    /// Colour per ink and level: index `ink * 9 + level`.
    private var colors: [Color] = []
    /// Outline per glyph index (nil until first used, or for glyphs that are blocks), relative to the cell's top-left.
    private var outlines: [CGPath?] = []
    private var outlineMissing: [Bool] = []
    private var fontSize: CGFloat = 0
    private var buckets: [Path]
    private var bucketUsed: [Bool]
    private var perf = FramePerf()

    init(lines: [String]) {
        self.lines = lines
        let count = ScreensaverInk.allCases.count * 9
        buckets = Array(repeating: Path(), count: count)
        bucketUsed = Array(repeating: false, count: count)
    }

    func draw(in context: inout GraphicsContext, size: CGSize, scale: CGFloat, theme: Theme, start: Date,
              elapsed: TimeInterval?, still: (effect: ScreensaverEffect, time: Double)?) {
        let began = CACurrentMediaTime()
        prepare(size: size, scale: scale, theme: theme, start: start)
        // Mutate the stored player in place: a local copy would copy its buffers on write every frame.
        guard player != nil else { return }
        if let still {
            player!.still(effect: still.effect, at: still.time, seed: Self.debugSeed)
        } else if let elapsed {
            player!.advance(to: elapsed)
        } else {
            player!.settled()
        }
        paint(in: &context, scale: scale)
        perf.record(draw: CACurrentMediaTime() - began, sprites: player!.frame.count)
    }

    private func prepare(size: CGSize, scale: CGFloat, theme: Theme, start: Date) {
        let logoColumns = max(lines.map(\.count).max() ?? 1, 1), logoRows = max(lines.count, 1)
        // A terminal cell is one unit wide and two tall, so a half block is a square pixel. Same sizing as before.
        let fit = min(size.width * 0.82 / CGFloat(logoColumns), size.height * 0.82 / CGFloat(logoRows * 2), 14)
        let unit = max(1 / scale, floor(fit * scale) / scale)
        let columns = max(Int(size.width / unit), logoColumns), rows = max(Int(size.height / (2 * unit)), logoRows)
        if player == nil || columns != layout.columns || rows != layout.rows || unit != layout.unit || start != self.start {
            let seed = UInt64(bitPattern: Int64(start.timeIntervalSinceReferenceDate * 1000))
            player = ScreensaverPlayer(lines: lines, canvasColumns: columns, canvasRows: rows, seed: seed)
            self.start = start
            func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale }
            layout = (columns, rows, unit, snap((size.width - CGFloat(columns) * unit) / 2), snap((size.height - CGFloat(rows) * 2 * unit) / 2))
            fontSize = unit / 0.6
            let glyphCount = player?.scene.glyphs.count ?? 0
            outlines = Array(repeating: nil, count: glyphCount)
            outlineMissing = Array(repeating: false, count: glyphCount)
        }
        if theme != self.theme {
            self.theme = theme
            colors = Self.colorTable(theme)
        }
    }

    private static func colorTable(_ theme: Theme) -> [Color] {
        func rgb(_ c: UIColor) -> (CGFloat, CGFloat, CGFloat) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b)
        }
        let bg = rgb(theme.bg)
        var table: [Color] = []
        for ink in ScreensaverInk.allCases {
            let base: UIColor
            switch ink {
            case .accent: base = theme.accent
            case .foreground: base = theme.fg
            case .muted: base = theme.fgMuted
            default: base = theme.ansi(ink.ansiIndex ?? 7)
            }
            let c = rgb(base)
            for level in 0...8 {
                let f = CGFloat(level) / 8
                table.append(Color(red: bg.0 + (c.0 - bg.0) * f, green: bg.1 + (c.1 - bg.1) * f, blue: bg.2 + (c.2 - bg.2) * f))
            }
        }
        return table
    }

    private func paint(in context: inout GraphicsContext, scale: CGFloat) {
        guard let player else { return }
        let unit = layout.unit, ox = layout.originX, oy = layout.originY
        let scene = player.scene
        @inline(__always) func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        for i in bucketUsed.indices where bucketUsed[i] { buckets[i] = Path(); bucketUsed[i] = false }
        for sprite in player.frame.live {
            let x = CGFloat(sprite.x), y = CGFloat(sprite.y)
            switch scene.shapes[Int(sprite.glyph)] {
            case .blocks(let rects, let shade):
                let level = max(1, Int((Float(sprite.level) * shade).rounded()))
                let bucket = Int(sprite.ink.rawValue) * 9 + level
                for r in rects {
                    let x0 = snap(ox + (x + CGFloat(r.x)) * unit), x1 = snap(ox + (x + CGFloat(r.z)) * unit)
                    let y0 = snap(oy + (y + CGFloat(r.y)) * 2 * unit), y1 = snap(oy + (y + CGFloat(r.w)) * 2 * unit)
                    guard x1 > x0, y1 > y0 else { continue }
                    buckets[bucket].addRect(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                }
                bucketUsed[bucket] = true
            case .text:
                guard let outline = outline(Int(sprite.glyph), scene: scene) else { continue }
                let bucket = Int(sprite.ink.rawValue) * 9 + Int(sprite.level)
                buckets[bucket].addPath(Path(outline), transform: CGAffineTransform(translationX: ox + x * unit, y: oy + y * 2 * unit))
                bucketUsed[bucket] = true
            }
        }
        for i in bucketUsed.indices where bucketUsed[i] {
            context.fill(buckets[i], with: .color(colors[i]))
        }
    }

    /// The glyph's outline in JetBrains Mono (CoreText substitutes a fallback font for katakana and the like),
    /// centred in a cell one unit wide and two tall, origin at the cell's top-left. Built once per glyph.
    private func outline(_ glyph: Int, scene: ScreensaverScene) -> CGPath? {
        guard glyph < outlines.count, !outlineMissing[glyph] else { return nil }
        if let cached = outlines[glyph] { return cached }
        let font = CTFontCreateWithName("JetBrainsMonoNF-Regular" as CFString, fontSize, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(scene.glyphs[glyph]), attributes: [.font: font]))
        let shape = CGMutablePath()
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for k in 0..<count {
                if let path = CTFontCreatePathForGlyph(runFont, glyphs[k], nil) {
                    shape.addPath(path, transform: CGAffineTransform(translationX: positions[k].x, y: positions[k].y))
                }
            }
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        guard !shape.isEmpty else { outlineMissing[glyph] = true; return nil }
        // CoreText is y-up from the baseline: flip, centre horizontally, and sit the line box in the middle of the cell.
        let unit = layout.unit
        let baseline = unit + (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2
        var place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: (unit - width) / 2, ty: baseline)
        let placed = shape.copy(using: &place)
        outlines[glyph] = placed
        return placed
    }

    // MARK: DEBUG hooks

    /// `-OPadScreensaverStill <effect>:<seconds>` freezes one frame of one effect (DEBUG builds only), for proofs.
    static let debugStill: (effect: ScreensaverEffect, time: Double)? = {
        #if DEBUG
        guard let raw = UserDefaults.standard.string(forKey: "OPadScreensaverStill") else { return nil }
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let effect = ScreensaverEffect(rawValue: String(parts[0])), let time = Double(parts[1]) else { return nil }
        return (effect, time)
        #else
        return nil
        #endif
    }()
    static let debugSeed: UInt64 = UInt64(max(0, UserDefaults.standard.integer(forKey: "OPadScreensaverSeed"))) &+ 42

    /// `-OPadScreensaverPerfLog YES` logs draw time and frame pacing every two seconds (DEBUG builds only).
    struct FramePerf {
        #if DEBUG
        static let enabled = UserDefaults.standard.bool(forKey: "OPadScreensaverPerfLog")
        #else
        static let enabled = false
        #endif
        var frames = 0
        var drawTotal: Double = 0
        var drawMax: Double = 0
        var sprites = 0
        var windowStart: CFTimeInterval = 0

        mutating func record(draw: Double, sprites count: Int) {
            guard Self.enabled else { return }
            let now = CACurrentMediaTime()
            if windowStart == 0 { windowStart = now }
            frames += 1; drawTotal += draw; drawMax = max(drawMax, draw); sprites = max(sprites, count)
            if now - windowStart >= 2 {
                let fps = Double(frames) / (now - windowStart)
                NSLog("OPadSaverPerf fps=%.1f drawAvgMs=%.2f drawMaxMs=%.2f maxSprites=%d", fps, drawTotal / Double(frames) * 1000, drawMax * 1000, sprites)
                frames = 0; drawTotal = 0; drawMax = 0; sprites = 0; windowStart = now
            }
        }
    }
}
