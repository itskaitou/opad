import SwiftUI
import UIKit

/// Draws one tile slot where Liftoff says. It only scales and moves the slot that is already there: a terminal or a page
/// keeps its view, its size and its session.
struct LiftoffSlotModifier: ViewModifier {
    @ObservedObject var liftoff: LiftoffController
    let id: UUID
    let frame: CGRect
    let active: Bool
    /// Its opacity and order on the desktop.
    let opacity: Double
    let z: Double
    /// On screen on the desktop, for the frame before the overview has laid anything out.
    let visible: Bool

    func body(content: Content) -> some View {
        let item = active ? liftoff.item(id) : nil
        let k = item?.k ?? 1, o = liftoff.stageOrigin
        content
            .scaleEffect(k, anchor: .topLeading)
            .offset(x: item.map { $0.x - o.x - frame.minX * $0.k } ?? 0, y: item.map { $0.y - o.y - frame.minY * $0.k } ?? 0)
            .opacity(active ? item.map { Double($0.o) } ?? (visible ? 1 : 0) : opacity)
            .zIndex(active && liftoff.heldWindow == id ? 100 : z)
    }
}

/// The bar and the Dock fade as the desktop pulls away.
struct LiftoffChromeModifier: ViewModifier {
    @ObservedObject var liftoff: LiftoffController
    func body(content: Content) -> some View {
        content.opacity(Double(liftoff.chrome)).allowsHitTesting(!liftoff.shown).accessibilityHidden(liftoff.shown)
    }
}

/// The tiles' stage cuts off at its edge, except while the overview draws tiles outside it.
struct LiftoffStageClip: Shape {
    let open: Bool
    func path(in rect: CGRect) -> Path { Path(open ? rect.insetBy(dx: -8000, dy: -8000) : rect) }
}

/// The still the desktop's wallpaper shows, so each workspace in the overview can have it too.
@MainActor final class LiftoffWallpaper {
    static let shared = LiftoffWallpaper()
    private(set) var image: CGImage?
    private(set) var theme = ""
    func set(_ image: CGImage?, theme: String) { self.image = image; self.theme = theme }
}

/// Under the tiles: each workspace as a sheet of wallpaper.
struct LiftoffPlates: View {
    @ObservedObject var liftoff: LiftoffController
    let theme: Theme
    /// The stage's own size: the sheets are larger, and must not push it off its place.
    let size: CGSize

    var body: some View {
        let o = liftoff.stageOrigin
        ZStack(alignment: .topLeading) {
            ForEach(liftoff.snapshot?.ids ?? [], id: \.self) { n in
                if let i = liftoff.page(n) {
                    plate.frame(width: i.w, height: i.h).clipped()
                        .background { Rectangle().fill(Color.black).shadow(color: .black.opacity(0.45), radius: 18 / max(0.2, i.k), y: 8 / max(0.2, i.k)) }
                        .scaleEffect(i.k, anchor: .topLeading)
                        .offset(x: i.x - o.x, y: i.y - o.y)
                        .opacity(Double(liftoff.plates * i.o))
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private var plate: some View {
        if let image = LiftoffWallpaper.shared.image, LiftoffWallpaper.shared.theme == theme.id {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            Color(theme.bg)
        }
    }
}

/// Over the tiles: numbers, names, the + slot, the row of numbers on top and the search line, and everything that takes
/// the pointer while the overview is up.
struct LiftoffOverlay: View {
    @ObservedObject var liftoff: LiftoffController
    let theme: Theme

    var body: some View {
        let s = liftoff.snapshot
        let held = liftoff.heldWindow
        let heldBox = held.flatMap { liftoff.item($0)?.box }
        let ring = liftoff.picked ?? liftoff.best
        ZStack(alignment: .topLeading) {
            LiftoffInput(liftoff: liftoff)
            Group {
                if let s {
                    ForEach(s.ids, id: \.self) { n in
                        if let i = liftoff.page(n) { workspace(n, i, current: n == s.current) }
                    }
                    if let i = liftoff.plus { slot(i) }
                    // A held window is drawn over the others, so its cover and name are too.
                    ForEach(s.windows.filter { $0.shown }.sorted { ($0.id == held ? 1 : 0, $0.z) < ($1.id == held ? 1 : 0, $1.z) }, id: \.id) { w in
                        if let i = liftoff.item(w.id), let label = liftoff.labels[w.id] {
                            window(w.id, i, label, ringed: ring == w.id, hot: liftoff.hover == .window(w.id),
                                   under: held != nil && held != w.id && heldBox?.intersects(nameRow(i.box)) == true)
                        }
                    }
                    rail(s)
                    search(s)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("liftoff")
    }

    private func put(_ box: CGRect) -> some ViewModifier { LiftoffBox(box: box) }

    /// The strip a window's name sits in. A held window passing over it hides the name, which is drawn above every tile.
    private func nameRow(_ box: CGRect) -> CGRect { CGRect(x: box.minX, y: box.maxY - 32, width: box.width, height: 32) }

    @ViewBuilder private func workspace(_ n: Int, _ i: LiftoffController.Item, current: Bool) -> some View {
        let box = i.box
        let target = liftoff.drop == .workspace(n)
        let hot = liftoff.hover == .place(.workspace(n))
        Rectangle()
            .fill(Color(theme.accent).opacity(target ? 0.16 : 0))
            .overlay {
                Rectangle().strokeBorder(target ? Color(theme.accent) : current ? Color(theme.borderActive) : Color(theme.fg).opacity(hot ? 0.6 : 0.22),
                                         lineWidth: target || current ? 2 : 1)
            }
            .modifier(put(box.insetBy(dx: -2, dy: -2)))
            .opacity(Double(liftoff.furniture * i.o))
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Workspace \(n)" + (current ? ", current" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { liftoff.go(n) }
            .accessibilityIdentifier("liftoff-ws-\(n)")
        Text("\(n)")
            .font(StockAppearance.font(size: 11, weight: current ? .bold : .regular))
            .foregroundStyle(Color(current ? theme.bg : theme.fg))
            .frame(minWidth: 18, minHeight: 18)
            .background(Color(current ? theme.borderActive : theme.bg), ignoresSafeAreaEdges: [])
            .offset(x: box.minX - 2, y: box.minY - 23)
            .opacity(Double(liftoff.furniture))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func slot(_ i: LiftoffController.Item) -> some View {
        let target = liftoff.drop == .new, hot = liftoff.hover == .place(.new)
        Rectangle()
            .fill(target ? Color(theme.accent).opacity(0.3) : Color(theme.bg).opacity(hot ? 0.62 : 0.45))
            .overlay { Rectangle().strokeBorder(Color(target ? theme.accent : theme.fg).opacity(target ? 1 : hot ? 0.6 : 0.3), lineWidth: target ? 2 : 1) }
            .overlay { Text("+").font(StockAppearance.font(size: 22)).foregroundStyle(Color(theme.fg)) }
            .modifier(put(i.box))
            .opacity(Double(liftoff.furniture))
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("New workspace")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { liftoff.goNew() }
            .accessibilityIdentifier("liftoff-new")
    }

    @ViewBuilder private func window(_ id: UUID, _ i: LiftoffController.Item, _ label: LiftoffController.Label, ringed: Bool, hot: Bool, under: Bool) -> some View {
        let box = i.box
        if label.covered {
            Rectangle().fill(Color(theme.bg))
                .overlay { NerdIcon(label.glyph, size: 34).foregroundStyle(Color(theme.fgMuted)) }
                .overlay { Rectangle().strokeBorder(Color(theme.windowBorderInactive), lineWidth: 1) }
                .modifier(put(box))
                .opacity(Double(liftoff.plates * i.o))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        Rectangle()
            .strokeBorder(Color(theme.accent), lineWidth: ringed ? 3 : 2)
            .modifier(put(box))
            .opacity(ringed ? Double(liftoff.furniture) : hot ? 0.75 * Double(liftoff.furniture) : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
        Text(label.name)
            .font(StockAppearance.font(size: 12))
            .lineLimit(1).truncationMode(.tail)
            .foregroundStyle(Color(theme.fg))
            .padding(.horizontal, 8).frame(height: 24)
            .background(Color(theme.bg).opacity(0.94), ignoresSafeAreaEdges: [])
            .overlay { Rectangle().strokeBorder(Color(ringed ? theme.accent : theme.borderInactive), lineWidth: 1) }
            .frame(width: max(24, box.width - 12), height: max(24, box.height - 12), alignment: .bottom)
            .offset(x: box.minX + 6, y: box.minY + 6)
            .opacity(under ? 0 : Double(liftoff.furniture * i.o))
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(label.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { liftoff.go(window: id) }
            .accessibilityIdentifier("liftoff-window-\(id.uuidString.lowercased())")
    }

    @ViewBuilder private func rail(_ s: LiftoffController.Snapshot) -> some View {
        let box = liftoff.rail
        HStack(spacing: 0) {
            ForEach(s.among, id: \.self) { n in
                let current = n == s.current, target = liftoff.drop == .workspace(n), hot = liftoff.hover == .number(n)
                Text(n == 10 ? "0" : "\(n)")
                    .font(StockAppearance.font(size: 12, weight: current ? .bold : .regular))
                    .foregroundStyle(Color(target || current ? theme.bg : theme.fg).opacity(target || current || hot || s.ids.contains(n) ? 1 : 0.4))
                    .frame(width: box.width / CGFloat(max(1, s.among.count)), height: box.height)
                    .background(target ? Color(theme.accent) : current ? Color(theme.borderActive) : Color(theme.fg).opacity(hot ? 0.14 : 0), ignoresSafeAreaEdges: [])
            }
        }
        .background(Color(theme.bg).opacity(0.94), ignoresSafeAreaEdges: [])
        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1).padding(-1) }
        .modifier(put(box))
        .opacity(Double(liftoff.furniture))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func search(_ s: LiftoffController.Snapshot) -> some View {
        let best = liftoff.best.flatMap { liftoff.labels[$0]?.name }
        HStack(spacing: 10) {
            if liftoff.query.isEmpty {
                Text("Type to find a window").foregroundStyle(Color(theme.fg).opacity(0.75))
            } else {
                HStack(spacing: 1) {
                    Text(liftoff.query).foregroundStyle(Color(theme.fg))
                    Rectangle().fill(Color(theme.accent)).frame(width: 2, height: 14)
                }
                Text(best.map { "enter to go to \($0)" } ?? "no matching window").foregroundStyle(Color(theme.fg).opacity(0.6)).lineLimit(1)
            }
        }
        .font(StockAppearance.font(size: 12))
        .padding(.horizontal, 12).frame(height: 28)
        .background(Color(theme.bg).opacity(0.94), ignoresSafeAreaEdges: [])
        .overlay { Rectangle().strokeBorder(Color(liftoff.query.isEmpty ? theme.borderInactive : theme.accent), lineWidth: 1) }
        .frame(maxWidth: s.area.width - 40)
        .position(x: s.area.midX, y: s.area.maxY - 34)
        .opacity(Double(liftoff.furniture))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("liftoff-search")
    }
}

private struct LiftoffBox: ViewModifier {
    let box: CGRect
    func body(content: Content) -> some View {
        content.frame(width: max(0, box.width), height: max(0, box.height)).offset(x: box.minX, y: box.minY)
    }
}

/// The pointer and the fingers, while the overview is up: click, drag a window, scroll a row wider than the screen.
private struct LiftoffInput: UIViewRepresentable {
    let liftoff: LiftoffController
    func makeUIView(context: Context) -> LiftoffInputView { LiftoffInputView(liftoff) }
    func updateUIView(_ view: LiftoffInputView, context: Context) {}
    static func dismantleUIView(_ view: LiftoffInputView, coordinator: ()) { view.end() }
}

final class LiftoffInputView: UIView {
    private let liftoff: LiftoffController
    private enum Press { case none, down(CGPoint), window, scroll }
    private var press = Press.none
    private weak var finger: UITouch?
    private var lastMove: (x: CGFloat, t: TimeInterval) = (0, 0)
    private var speed: CGFloat = 0
    /// A drag starts here; anything shorter is a click.
    private static let slop: CGFloat = 7

    init(_ liftoff: LiftoffController) {
        self.liftoff = liftoff
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = false
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        addGestureRecognizer(wheel)
    }
    required init?(coder: NSCoder) { nil }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard finger == nil, let t = touches.first else { return }
        finger = t
        press = .down(t.location(in: self))
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = finger, touches.contains(t) else { return }
        let pt = t.location(in: self)
        switch press {
        case .down(let start):
            guard hypot(pt.x - start.x, pt.y - start.y) > Self.slop else { return }
            if liftoff.lift(from: start, to: pt) { press = .window }
            else { press = .scroll; lastMove = (pt.x, t.timestamp); speed = 0; liftoff.scrollBegan() }
        case .window: liftoff.drag(to: pt)
        case .scroll:
            let dt = t.timestamp - lastMove.t
            liftoff.scroll(by: pt.x - lastMove.x)
            if dt > 0 { speed = speed * 0.4 + (pt.x - lastMove.x) / dt * 0.6 }
            lastMove = (pt.x, t.timestamp)
        case .none: break
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = finger, touches.contains(t) else { return }
        let pt = t.location(in: self), was = press
        finger = nil; press = .none
        switch was {
        case .down(let start): liftoff.click(start)
        case .window: liftoff.drag(to: pt); liftoff.dropHeld()
        case .scroll: liftoff.scrollEnded(speed: t.timestamp - lastMove.t > 0.1 ? 0 : speed)
        case .none: break
        }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = finger, touches.contains(t) else { return }
        end()
    }
    func end() {
        let was = press
        finger = nil; press = .none
        if case .window = was { liftoff.cancelDrag() }
        if case .scroll = was { liftoff.scrollEnded(speed: 0) }
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        liftoff.pointer(at: g.state == .began || g.state == .changed ? g.location(in: self) : nil)
    }
    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began: liftoff.scrollBegan(); fallthrough
        case .changed:
            let d = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            liftoff.scroll(by: abs(d.x) >= abs(d.y) ? d.x : d.y)
        case .ended, .cancelled, .failed: liftoff.scrollEnded(speed: g.velocity(in: self).x)
        default: break
        }
    }
}
