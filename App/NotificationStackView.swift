import SwiftUI

@MainActor final class NotificationCenterController: ObservableObject {
    @Published private(set) var state: NotificationStackState
    /// Each visible card's countdown (none for a card that waits until it is dismissed).
    @Published private(set) var countdowns: [UUID: NotificationCountdown] = [:]
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]
    private let defaults: UserDefaults
    /// The lifetime of the shell's own notices.
    let lifetime: TimeInterval
    /// Whether a window is fullscreen now (apps' notifications wait while one is).
    var isFullscreen: () -> Bool = { false }

    init(defaults: UserDefaults = .standard, lifetime: TimeInterval = NotificationStackState.defaultLifetime) {
        self.defaults = defaults
        self.lifetime = lifetime
        let dnd = defaults.bool(forKey: NotificationStackState.dndPreferenceKey)
        self.state = NotificationStackState(doNotDisturb: dnd)
    }

    deinit {
        for task in expiryTasks.values { task.cancel() }
    }

    var doNotDisturb: Bool { state.doNotDisturb }

    @discardableResult
    func post(
        title: String,
        body: String? = nil,
        kind: NotificationKind = .info,
        workspaceIndex: Int? = nil,
        replaceKey: String? = nil,
        glyph: String? = nil,
        action: String? = nil,
        persistent: Bool = false
    ) -> ToastNotification {
        deliver(ToastNotification(
            title: title,
            body: body,
            kind: kind,
            workspaceIndex: workspaceIndex,
            replaceKey: replaceKey,
            glyph: glyph,
            action: action,
            persistent: persistent,
            createdAt: Date()
        )).item
    }

    /// Posts a notification through Do Not Disturb, fullscreen, the dedupe and its deck. An app's notification gets
    /// its one-time code looked for. Returns the card as shown (a replaced card keeps its id) and what happened.
    @discardableResult
    func deliver(_ notification: ToastNotification) -> (item: ToastNotification, outcome: NotificationStackState.Outcome) {
        var item = notification
        if item.app != nil, item.code == nil { item.code = OneTimeCode.detect(title: item.title, body: item.body) }
        let outcome = state.deliver(item, fullscreen: isFullscreen())
        guard let id = outcome.shownID else { return (item, outcome) }
        pruneOrphanTimers()
        startCountdown(for: id)
        return (state.visible.first { $0.id == id } ?? item, outcome)
    }

    func dismiss(id: UUID) {
        expiryTasks.removeValue(forKey: id)?.cancel()
        countdowns[id] = nil
        state.dismiss(id: id)
        for item in state.visible where countdowns[item.id] == nil && expiryTasks[item.id] == nil {
            startCountdown(for: item.id)
        }
    }

    /// A page closed its notification (or a sender withdrew it).
    func close(replaceKey: String) {
        if let id = state.visibleID(replaceKey: replaceKey) { dismiss(id: id) }
    }

    /// Hover or a finger on a card holds its deck's countdowns; letting go picks them up where they stopped.
    func hold(_ ids: [UUID], _ held: Bool) {
        let now = Date()
        for id in ids {
            guard var countdown = countdowns[id] else { continue }
            if held {
                countdown.pause(at: now)
                expiryTasks.removeValue(forKey: id)?.cancel()
                countdowns[id] = countdown
            } else {
                countdown.resume(at: now)
                countdowns[id] = countdown
                schedule(id)
            }
        }
    }

    @discardableResult
    func toggleDND() -> Bool {
        let active = state.toggleDND()
        defaults.set(active, forKey: NotificationStackState.dndPreferenceKey)
        if active {
            cancelAllTimers()
        }
        return active
    }

    func replayLast() {
        cancelAllTimers()
        let shown = state.replayLast()
        if shown.isEmpty {
            deliver(ToastNotification(title: "No recent notifications", kind: .info))
            return
        }
        for item in shown {
            startCountdown(for: item.id)
        }
    }

    /// How long a card stays, or nil to wait until it is dismissed. The shell's own notices keep `lifetime`.
    func lifetime(of item: ToastNotification) -> TimeInterval? {
        if item.persistent { return nil }
        if item.app == nil && item.timeoutMs == nil { return lifetime }
        let ms = NotificationDelivery.lifetimeMs(urgency: item.urgency, sticky: false, requestedMs: item.timeoutMs)
        return ms > 0 ? TimeInterval(ms) / 1000 : nil
    }

    private func startCountdown(for id: UUID) {
        expiryTasks.removeValue(forKey: id)?.cancel()
        guard let item = state.visible.first(where: { $0.id == id }), let seconds = lifetime(of: item) else {
            countdowns[id] = nil
            return
        }
        countdowns[id] = NotificationCountdown(total: seconds, start: Date())
        schedule(id)
    }

    private func schedule(_ id: UUID) {
        expiryTasks[id]?.cancel()
        guard let countdown = countdowns[id], !countdown.isPaused else { expiryTasks[id] = nil; return }
        let seconds = countdown.left(at: Date())
        expiryTasks[id] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) } catch { return }
            self?.expireIfDue(id)
        }
    }

    private func expireIfDue(_ id: UUID) {
        guard let countdown = countdowns[id], !countdown.isPaused else { return }
        if countdown.left(at: Date()) > 0.02 { schedule(id); return }
        dismiss(id: id)
    }

    private func pruneOrphanTimers() {
        let visibleIDs = Set(state.visible.map(\.id))
        for id in Array(expiryTasks.keys) where !visibleIDs.contains(id) {
            expiryTasks.removeValue(forKey: id)?.cancel()
        }
        for id in Array(countdowns.keys) where !visibleIDs.contains(id) { countdowns[id] = nil }
    }

    private func cancelAllTimers() {
        for task in expiryTasks.values { task.cancel() }
        expiryTasks.removeAll()
        countdowns.removeAll()
    }
}

extension WindowManager {
    /// Where the active workspace's tiles sit in the shell (the toasts keep inside them).
    var activeTileFrames: [CGRect] {
        ShellSight.frames(of: desk.current, active: desk.active, index: desk.active, spaces: desk.spaces, area: area)
            .values.map(\.frame)
    }

    /// A tap on a toast dismisses it, then runs its action the way the command palette does (`run`), brings the tile
    /// that raised it into sight, or jumps to the workspace that raised it.
    func selectToast(_ item: ToastNotification) {
        notifications.dismiss(id: item.id)
        if let action = item.action {
            run(action)
        } else if let tile = item.sourceTile, desk.spaces.contains(where: { $0.root?.tiles.contains { $0.id == tile } == true })
                    || desk.scratchpad?.tile.id == tile {
            revealTile(tile)
        } else if let workspace = item.workspaceIndex, (0..<9).contains(workspace) {
            run("ws\(workspace + 1)")
        }
    }

    /// A card's one-time code onto the pasteboard (local only: it never goes to other devices), then the card goes.
    func copyToastCode(_ item: ToastNotification) {
        guard let code = item.code else { return }
        AppPasteboard.keepLocal(code)
        notifications.dismiss(id: item.id)
    }

    private func workspace(of tile: UUID) -> Int? {
        desk.spaces.firstIndex { $0.root?.tiles.contains(where: { $0.id == tile }) == true }
    }

    /// A terminal's OSC 9 / 777 / 99 notification.
    func deliverTerminalNotification(_ event: TerminalNotificationEvent, tile: UUID) {
        notifications.deliver(ToastNotification(
            title: event.title, body: event.body, kind: .osc, workspaceIndex: workspace(of: tile),
            replaceKey: event.id.map { "osc99:\(tile.uuidString):\($0)" },
            persistent: event.urgency == .critical,
            app: "terminal", urgency: event.urgency ?? .normal,
            source: tile.uuidString, sourceTile: tile))
    }

    /// A web page's `Notification`: its card names the page's host, and a Private tile's never reaches the history.
    func deliverWebNotification(_ message: WebNotificationMessage, host: String?, tile: Tile) {
        let replaceKey = message.tag.map { "web:\(tile.id.uuidString):\($0)" }
        switch message.op {
        case .close:
            if let replaceKey { notifications.close(replaceKey: replaceKey) }
        case .show:
            notifications.deliver(ToastNotification(
                title: message.title, body: message.body, kind: .info, workspaceIndex: workspace(of: tile.id),
                replaceKey: replaceKey, persistent: message.sticky,
                app: WebNotificationMessage.appName(host: host), urgency: .normal,
                source: tile.id.uuidString, sourceTile: tile.id, isPrivate: tile.isPrivate))
        case .permission, .request:
            break
        }
    }

    /// Delivers a shell toast from an embedded agent (e.g., Codex) when the user is not currently focused on
    /// that tile on the active workspace. Marks the tile's workspace `urgent` in the Waybar when on another
    /// workspace so tapping either the toast or the Waybar pill jumps straight back to the agent tile.
    @discardableResult
    func deliverAgentNotification(
        agent: String,
        title: String,
        body: String?,
        kind: NotificationKind,
        tile: UUID,
        glyph: String? = BarGlyph.g(0xF06A9)
    ) -> (item: ToastNotification, outcome: NotificationStackState.Outcome)? {
        let ws = workspace(of: tile)
        guard AgentNotificationPolicy.shouldNotify(
            tileWorkspace: ws,
            activeWorkspace: desk.active,
            focusedTileID: currentTile?.id,
            tileID: tile,
            hasActivePanel: panel != nil
        ) else {
            return nil
        }
        if let ws, AgentNotificationPolicy.shouldMarkUrgent(tileWorkspace: ws, activeWorkspace: desk.active) {
            urgent.insert(ws)
        }
        let cleanBody = AgentNotificationPolicy.condenseBody(body)
        let key = "agent:\(agent.lowercased()):\(tile.uuidString)"
        return notifications.deliver(ToastNotification(
            title: title,
            body: cleanBody,
            kind: kind,
            workspaceIndex: ws,
            replaceKey: key,
            glyph: glyph,
            app: agent,
            urgency: .normal,
            source: key,
            sourceTile: tile
        ))
    }

    /// Evaluates an `AgentNotificationEvent` via `AgentNotificationPolicy` and delivers it if warranted.
    @discardableResult
    func deliverAgentNotification(
        agent: String,
        event: AgentNotificationEvent,
        tile: UUID,
        glyph: String? = BarGlyph.g(0xF06A9)
    ) -> (item: ToastNotification, outcome: NotificationStackState.Outcome)? {
        let ws = workspace(of: tile)
        let decision = AgentNotificationPolicy.evaluate(
            agent: agent,
            event: event,
            tileWorkspace: ws,
            activeWorkspace: desk.active,
            focusedTileID: currentTile?.id,
            tileID: tile,
            hasActivePanel: panel != nil
        )
        guard decision.shouldNotify else { return nil }
        return deliverAgentNotification(
            agent: agent,
            title: decision.title,
            body: decision.body,
            kind: decision.kind,
            tile: tile,
            glyph: glyph
        )
    }

    /// `POST /v1/notify` (`notify-send`, `omarchy-notification-send`).
    func deliverNotify(_ request: NotifyRequest) -> (item: ToastNotification, outcome: NotificationStackState.Outcome) {
        let resolvedWS = request.workspaceIndex ?? request.tile.flatMap { workspace(of: $0) }
        if let ws = resolvedWS, AgentNotificationPolicy.shouldMarkUrgent(tileWorkspace: ws, activeWorkspace: desk.active) {
            urgent.insert(ws)
        }
        return notifications.deliver(ToastNotification(
            title: request.summary, body: request.body, kind: request.urgency == .critical ? .warning : .info,
            workspaceIndex: resolvedWS,
            replaceKey: request.replacesId.map { "api:\($0)" }, glyph: request.glyph,
            persistent: request.sticky || request.urgency == .critical,
            app: request.app ?? NotificationDelivery.notifySend, urgency: request.urgency, timeoutMs: request.timeoutMs,
            transient: request.transient, groupKey: request.groupKey, source: "api:\(request.app ?? NotificationDelivery.notifySend)",
            sourceTile: request.tile))
    }
}

/// Omarchy 4.6 card motion (`notifications/Service.qml:469-474`): a card drops 24 pt into place while fading in (250 ms)
/// and rises 24 pt away while fading out (200 ms). Reduce Motion: no travel and no animation, a plain cut.
enum NotificationArrival {
    struct Lift: ViewModifier {
        let y: CGFloat, opacity: Double
        func body(content: Content) -> some View { content.offset(y: y).opacity(opacity) }
    }
    static var transition: AnyTransition {
        let travel = NotificationDeckLayout.travel(motion: StockMotion.enabled)
        let lifted = AnyTransition.modifier(active: Lift(y: -travel, opacity: 0), identity: Lift(y: 0, opacity: 1))
        return .asymmetric(insertion: lifted.animation(StockMotion.notificationIn),
                           removal: lifted.animation(StockMotion.notificationOut))
    }
}

/// The toast column (Omarchy 4.6 notification decks): one deck per source, newest on top, the cards behind it peeking
/// out below until the deck is opened. A card's countdown bar holds while it is hovered or touched.
struct NotificationStackView: View {
    @ObservedObject var controller: NotificationCenterController
    let theme: Theme
    var topInset: CGFloat = NotificationStackLayout.topInset
    var trailingInset: CGFloat = NotificationStackLayout.trailingInset
    let onSelect: (ToastNotification) -> Void
    var onCopyCode: (ToastNotification) -> Void = { _ in }

    @State private var expanded: Set<String> = []

    /// The toast glyph's box: its ink 12 pt (80%), the size a 14 pt Nerd Font glyph is drawn at.
    static let glyphBox: CGFloat = 15

    var body: some View {
        let visible = controller.state.visible
        let decks = NotificationDeckLayout.decks(visible)
        let index = Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($1.id, $0) })
        VStack(alignment: .trailing, spacing: NotificationDeckLayout.deckGap) {
            ForEach(decks) { deck in
                deckView(deck, index: index)
            }
        }
        // The remaining decks close up on the same curve the cards arrive on; each card's own drop-in and rise-out
        // carries its timing in `NotificationArrival`, so a post from anywhere animates.
        .animation(StockMotion.notificationIn, value: visible.map(\.id))
        .padding(.top, topInset)
        .padding(.trailing, trailingInset)
        .padding(.leading, 20)
        .allowsHitTesting(!visible.isEmpty)
    }

    @ViewBuilder
    private func deckView(_ deck: NotificationDeckLayout.Deck, index: [UUID: Int]) -> some View {
        let open = expanded.contains(deck.key) && deck.cards.count > 1
        let ids = deck.cards.map(\.id)
        Group {
            if open {
                VStack(alignment: .trailing, spacing: NotificationDeckLayout.gap) {
                    ForEach(deck.cards) { item in
                        card(item, deck: deck, top: item.id == deck.cards.first?.id, index: index[item.id] ?? 0)
                            .transition(NotificationArrival.transition)
                    }
                }
            } else {
                ZStack(alignment: .top) {
                    ForEach(Array(deck.cards.enumerated().reversed()), id: \.element.id) { position, item in
                        let place = NotificationDeckLayout.collapsed(position)
                        card(item, deck: deck, top: position == 0, index: index[item.id] ?? 0)
                            .scaleEffect(place.scale, anchor: .top)
                            .offset(y: place.offset)
                            .opacity(place.opacity)
                            .allowsHitTesting(position == 0)
                            .accessibilityHidden(position > 0)
                            .transition(NotificationArrival.transition)
                    }
                }
                .padding(.bottom, NotificationDeckLayout.collapsedTail(deck.cards.count))
            }
        }
        .frame(maxWidth: NotificationDeckLayout.maxWidth, alignment: .trailing)
        .onHover { inside in controller.hold(ids, inside) }
        .onDisappear { expanded.remove(deck.key) }
        .transition(NotificationArrival.transition)
    }

    private func card(_ item: ToastNotification, deck: NotificationDeckLayout.Deck, top: Bool, index: Int) -> some View {
        let hasBody = !(item.body?.isEmpty ?? true)
        let hasAppHeader = item.app != nil && item.app != NotificationDelivery.omarchyAction
        // Upstream Toast.qml: single-line toasts without body/actions hug their text within [160, 560];
        // cards with body, code action or stacked deck use the standard 380 pt column.
        let dynamicWidth = !hasBody && !hasAppHeader && item.code == nil && deck.cards.count == 1
        return Button {
            onSelect(item)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                if let app = item.app, item.app != NotificationDelivery.omarchyAction {
                    Text(app)
                        .font(StockAppearance.font(size: 12, weight: .regular))
                        .foregroundStyle(Color(theme.fgMuted))
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    if let glyph = item.glyph {
                        // The glyph's own outline, ink fitted and centred (a 14 pt Text line box clipped its ink).
                        AppIconView(icon: .glyph(glyph), size: Self.glyphBox, ink: theme.bg, isAppIcon: false).foregroundStyle(Color(theme.fg))
                    }
                    // Upstream Toast.qml: headline and body use sans-serif ("Liberation Sans" 14 px bold / regular),
                    // not the shell's monospace font.
                    Text(item.title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(theme.fg))
                        .lineLimit(3)
                    if !dynamicWidth { Spacer(minLength: 4) }
                    if top, deck.cards.count > 1 {
                        Button {
                            if expanded.contains(deck.key) { expanded.remove(deck.key) } else { expanded.insert(deck.key) }
                        } label: {
                            Text(expanded.contains(deck.key) ? "less" : "+\(deck.cards.count - 1)")
                                .font(StockAppearance.font(size: 12, weight: .regular))
                                .foregroundStyle(Color(theme.accent))
                        }
                        .buttonStyle(.plain)
                        .hoverEffectDisabled(true)
                        .accessibilityIdentifier("opad-toast-deck-\(index)")
                    } else if let ws = item.workspaceIndex {
                        Text("ws \(ws + 1)")
                            .font(StockAppearance.font(size: 12, weight: .regular))
                            .foregroundStyle(Color(theme.accent))
                    }
                }
                if let body = item.body, !body.isEmpty {
                    Text(body)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color(theme.fgMuted))
                        .lineLimit(3)
                }
                if let code = item.code {
                    Button {
                        onCopyCode(item)
                    } label: {
                        Text("Copy \(code)")
                            .font(StockAppearance.font(size: 12, weight: .regular))
                            .foregroundStyle(Color(theme.accent))
                            .padding(.top, 4)
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                    .accessibilityIdentifier("opad-toast-copy-\(index)")
                }
            }
            .padding(.vertical, hasBody ? 10 : 7)
            .padding(.horizontal, 12)
            .frame(minWidth: dynamicWidth ? NotificationDeckLayout.minWidth : NotificationDeckLayout.baseWidth,
                   maxWidth: dynamicWidth ? nil : NotificationDeckLayout.baseWidth,
                   alignment: .leading)
            // Hug the content: an unsized Rectangle in the row used to expand to the
            // full proposed height. The accent bar is now an overlay sized by the card.
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(theme.surface))
            .overlay(alignment: .bottomLeading) {
                if let countdown = controller.countdowns[item.id] {
                    CountdownBar(countdown: countdown, color: Color(theme.accent))
                }
            }
            .overlay {
                Rectangle()
                    .strokeBorder(
                        Color(item.urgency == .critical || item.kind == .error ? theme.err : theme.borderActive),
                        lineWidth: ShellGeometry.borderWidth
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .transition(StockLayerTransition())
        // A finger on the card holds the deck's countdown like a hover does.
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if controller.countdowns[item.id]?.isPaused == false { controller.hold(deck.cards.map(\.id), true) } }
            .onEnded { _ in controller.hold(deck.cards.map(\.id), false) })
        // Informational toasts (layout changes, notices) never block the window chrome under them.
        .allowsHitTesting(item.isActionable || deck.cards.count > 1)
        .accessibilityIdentifier("opad-toast-\(index)")
        .accessibilityLabel(item.summary)
    }
}

/// The card's countdown: a thin bar along its bottom edge that empties as the card's time runs out and stops while held.
private struct CountdownBar: View {
    let countdown: NotificationCountdown
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: countdown.isPaused ? 3600 : 0.1)) { context in
            GeometryReader { proxy in
                Rectangle()
                    .fill(color)
                    .frame(width: proxy.size.width * countdown.fraction(at: context.date), height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
