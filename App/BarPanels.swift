import AVFoundation
import AVKit
import Combine
import MediaPlayer
import Network
import SwiftUI

/// Top-bar dropdown panels (Audio / Network / Power), after upstream `plugins/panels`: sharp 0 px, opaque bg, 2 px accent
/// border, anchored under the icon, dismissed by clicking outside or Esc. They ride the shell's `panel` slot, so toggling and
/// Esc come free. Keyboard: Up/Down rows, Left/Right volume, m mute, Return activates, Tab/Shift-Tab cycle panels.
struct BarDropdown: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var wifi: Wireless
    @ObservedObject private var power = WaybarPower.shared
    @ObservedObject private var mute = AudioMute.shared
    @StateObject private var sampler = NetworkSampler()
    let kind: BarPanelKind
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var route = AVAudioSession.sharedInstance().currentRoute
    @State private var inputs = AVAudioSession.sharedInstance().availableInputs ?? []
    @State private var cursor = BarPanelCursor()
    @State private var phrase = 0
    @State private var picker = RoutePickerHolder()
    #if OPAD_MANAGED_WIFI
    @State private var joinName = ""
    @State private var joinPassword = ""
    @State private var joinRemember = true
    #endif
    private var t: Theme { wm.theme }
    static let width = BarPanelLayout.width
    private let phraseTimer = Timer.publish(every: NetworkPanelModel.phraseInterval, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch kind {
            case .audio: audio
            case .network: network
            case .power: powerBody
            case .calendar, .agents, .wing: EmptyView()
            }
        }
        .font(StockAppearance.font(size: 12)).foregroundStyle(Color(t.fg))
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        .background(Color(t.bg))
        .clipped()
        .overlay { Rectangle().strokeBorder(Color(t.accent), lineWidth: 2) }
        .accessibilityIdentifier("bar-panel-\(kind.title.lowercased())")
        .onChange(of: wm.keyEvent?.0) { if let key = wm.keyEvent?.1, wm.panel == kind.rawValue { handle(key) } }
        .onChange(of: kind) { cursor.reset() }
    }

    // MARK: Keyboard

    private var rowIDs: [String] {
        switch kind {
        case .audio: ["mute"] + route.outputs.map { "out-" + $0.uid } + ["choose-output"] + inputs.map { "in-" + $0.uid }
        case .network: NetworkPanelModel.rowIDs(managed: Wireless.managed, saved: savedSSIDs, hasIP: sampler.sample.ip != nil)
        case .power: PowerPanelModel.rowIDs
        case .calendar, .agents, .wing: []
        }
    }
    private var savedSSIDs: [String] {
        #if OPAD_MANAGED_WIFI
        wifi.saved
        #else
        []
        #endif
    }
    private func highlightedID() -> String? { cursor.index.flatMap { rowIDs.indices.contains($0) ? rowIDs[$0] : nil } }
    private func highlighted(_ id: String) -> Bool { cursor.index.map { rowIDs.indices.contains($0) && rowIDs[$0] == id } ?? false }

    private func handle(_ key: String) {
        switch BarPanelKeyAction(rawValue: key) {
        case .up: cursor.move(-1, count: rowIDs.count)
        case .down: cursor.move(1, count: rowIDs.count)
        case .left where kind == .audio: setVolume(AudioPanelModel.stepped(level, by: -1))
        case .right where kind == .audio: setVolume(AudioPanelModel.stepped(level, by: 1))
        case .mute where kind == .audio: mute.toggle(current: level)
        case .activate: if let i = cursor.index, rowIDs.indices.contains(i) { activate(rowIDs[i]) }
        case .nextPanel: cursor.reset(); wm.panel = kind.cycled(1).rawValue
        case .previousPanel: cursor.reset(); wm.panel = kind.cycled(-1).rawValue
        default: break
        }
    }

    private func activate(_ id: String) {
        switch id {
        case "mute": mute.toggle(current: level)
        case "choose-output": picker.present()
        case "wifi": wifiToggle()
        case "qr": wm.notice = "Wi-Fi QR needs the network password, which iPadOS keeps private"
        case "speed": sampler.probe(burst: 3)
        case "copy-ip": copy(sampler.sample.ip)
        case "awake": power.toggle()
        case "settings": openSettings()
        default:
            #if OPAD_MANAGED_WIFI
            if id.hasPrefix("saved-") { wifi.switchTo(String(id.dropFirst("saved-".count))); return }
            #endif
            if id.hasPrefix("in-"), let port = inputs.first(where: { "in-" + $0.uid == id }) { select(input: port) }
            else if id.hasPrefix("out-") { picker.present() }
        }
    }

    // MARK: Shared pieces

    /// Upstream `PanelHero`: fg icon, bold 14 title, uppercase bold 10 caption (letter-spaced, fg darkened 1.4), trailing slot.
    private func hero<Trailing: View>(_ glyph: String, _ title: String, _ caption: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 0) {
            NerdIcon(glyph, size: 24).frame(minWidth: 34, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(StockAppearance.font(size: 14, weight: .bold)).lineLimit(1)
                Text(caption).font(StockAppearance.font(size: 10, weight: .bold)).tracking(1.2)
                    .foregroundStyle(Color(t.fg.qtDarker(1.4))).lineLimit(1)
                    .accessibilityIdentifier("bar-panel-caption")
            }
            .padding(.leading, 14)
            Spacer(minLength: 8)
            trailing()
        }
    }

    /// A 28 pt option row: glyph, label, optional check; highlighted by keyboard cursor with a selected fill + fg border.
    private func optionRow(_ id: String, glyph: String, _ title: String, checked: Bool = false, action: @escaping () -> Void) -> some View {
        PanelOptionRow(id: id, glyph: glyph, title: title, checked: checked, highlighted: highlighted(id), theme: t, action: action)
    }

    private func copy(_ value: String?) {
        guard let value, value != NetworkPanelModel.unavailable else { return }
        AppPasteboard.board.string = value
        wm.notice = "Copied \(value)"
    }

    // MARK: Audio

    private var headphones: Bool {
        route.outputs.contains { [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType) }
    }
    private func setVolume(_ value: Double) {
        level = value
        if value > 0 { mute.clear() }
        SystemVolume.shared.set(Float(value))
    }
    private func select(input: AVAudioSessionPortDescription) {
        try? AVAudioSession.sharedInstance().setPreferredInput(input)
        route = AVAudioSession.sharedInstance().currentRoute
    }

    @ViewBuilder private var audio: some View {
        let muted = mute.muted
        hero(AudioPanelModel.heroGlyph(volume: level, muted: muted, headphones: headphones), "Audio",
             AudioPanelModel.caption(volume: level, muted: muted)) {
            // On = sound plays, like the Wi-Fi and Stay awake switches; the word says what the switch is.
            Button { mute.toggle(current: level) } label: {
                HStack(spacing: 6) {
                    Text("Sound").font(StockAppearance.font(size: 11, weight: .regular)).foregroundStyle(Color(t.fgMuted))
                    StockToggleSwitch(isOn: !muted, theme: t)
                }
            }
                .buttonStyle(.plain)
                .overlay { if highlighted("mute") { Rectangle().strokeBorder(Color(t.fg), lineWidth: 1).padding(-3) } }
                .accessibilityLabel("Sound").accessibilityValue(muted ? "Off" : "On")
                .accessibilityIdentifier("bar-audio-mute")
        }
        PanelSeparator(theme: t)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                PanelSectionHeader("OUTPUT", theme: t)
                Spacer()
                Text(AudioPanelModel.percent(muted ? 0 : level)).font(StockAppearance.font(size: 10, weight: .bold))
                    .foregroundStyle(Color(t.fg.qtDarker(1.4)))
            }
            PanelSlider(value: muted ? 0 : level, theme: t) { setVolume($0) }
                .accessibilityLabel("Output volume").accessibilityIdentifier("bar-audio-slider")
            ForEach(route.outputs, id: \.uid) { port in
                optionRow("out-" + port.uid, glyph: AudioPanelModel.outputGlyph(name: port.portName, headphones: headphones),
                          port.portName, checked: true) { picker.present() }
            }
            optionRow("choose-output", glyph: "\u{F0142}", "Choose output…") { picker.present() }
                .overlay { RoutePickerOverlay(holder: picker).opacity(0.02) }
        }
        PanelSeparator(theme: t)
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader("INPUT", theme: t)
            if inputs.isEmpty {
                let current = route.inputs.first?.portName
                optionRow("in-none", glyph: AudioPanelModel.inputGlyph(name: current ?? ""), current ?? "No input available", checked: current != nil) {}
                    .disabled(true)
            } else {
                ForEach(inputs, id: \.uid) { port in
                    optionRow("in-" + port.uid, glyph: AudioPanelModel.inputGlyph(name: port.portName), port.portName,
                              checked: route.inputs.contains { $0.uid == port.uid }) { select(input: port) }
                }
            }
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { value in
            level = Double(value)
            if value > 0 { mute.clear() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            route = AVAudioSession.sharedInstance().currentRoute
            inputs = AVAudioSession.sharedInstance().availableInputs ?? []
        }
    }

    // MARK: Network

    private func wifiToggle() { wm.notice = "Wi-Fi is switched in iPadOS Settings" }
    private func openSettings() { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }

    @ViewBuilder private var network: some View {
        let connected = wifi.linkState != .offline
        hero(wifi.linkState == .offline ? BarGlyph.wifiOff : wifi.linkState == .limited ? BarGlyph.wifiLimited : BarGlyph.wifi,
             NetworkPanelModel.title(ssid: wifi.ssid), NetworkPanelModel.caption(connected: connected, phraseIndex: phrase)) {
            HStack(spacing: 6) {
                actionGlyph("qr", NetworkPanelModel.qrGlyph, label: "Wi-Fi QR code")
                actionGlyph("speed", NetworkPanelModel.speedGlyph, label: "Speed test")
                Button { wifiToggle() } label: { StockToggleSwitch(isOn: connected, theme: t) }
                    .buttonStyle(.plain)
                    .overlay { if highlighted("wifi") { Rectangle().strokeBorder(Color(t.fg), lineWidth: 1).padding(-3) } }
                    .accessibilityLabel("Wi-Fi").accessibilityValue(connected ? "On" : "Off")
                    .accessibilityIdentifier("bar-network-toggle")
            }
        }
        PanelSeparator(theme: t)
        InfoPairGrid(pairs: NetworkPanelModel.grid(sampler.sample), theme: t, idPrefix: "bar-network") { pair, value in
            value
                .overlay { if highlighted("copy-ip") && pair.label == "IP Address" { Rectangle().strokeBorder(Color(t.fg), lineWidth: 1).padding(-2) } }
                .contentShape(Rectangle())
                .onTapGesture { if pair.copyable { copy(pair.value) } }
        }
        #if OPAD_MANAGED_WIFI
        if let note = wifi.nameAccess.note(ssid: wifi.ssid, connected: connected) {
            HStack(spacing: 8) {
                Text(note).font(StockAppearance.font(size: 11)).foregroundStyle(Color(t.fg).opacity(0.6)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bar-network-name-note")
                if let title = wifi.nameAccess.buttonTitle {
                    Spacer(minLength: 4)
                    Button(title) { wifi.allowNetworkName() }.buttonStyle(.plain).foregroundStyle(Color(t.accent))
                        .accessibilityIdentifier("bar-network-allow-location")
                }
            }
        }
        PanelSeparator(theme: t)
        SavedNetworksSection(saved: wifi.store.networks, current: wifi.ssid, highlightedID: highlightedID(), theme: t,
                             onSwitch: { wifi.switchTo($0) }, onForget: { wifi.forget($0) })
        PanelSeparator(theme: t)
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(NetworkPanelModel.joinHeader, theme: t)
            TextField("Network name", text: $joinName).textInputAutocapitalization(.never).autocorrectionDisabled().hardwareKeyboardQuiet()
                .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 28)
                .overlay { Rectangle().strokeBorder(Color(t.fg).opacity(0.4), lineWidth: 1) }
            SecureField("Password (empty for open network)", text: $joinPassword).hardwareKeyboardQuiet()
                .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 28)
                .overlay { Rectangle().strokeBorder(Color(t.fg).opacity(0.4), lineWidth: 1) }
            HStack {
                Text("Save to Saved Networks").font(StockAppearance.font(size: 11)).foregroundStyle(Color(t.fg).opacity(0.6))
                Spacer()
                Button { joinRemember.toggle() } label: { StockToggleSwitch(isOn: joinRemember, theme: t) }.buttonStyle(.plain)
                    .accessibilityLabel("Save to Saved Networks").accessibilityValue(joinRemember ? "On" : "Off")
                    .accessibilityIdentifier("bar-network-remember")
            }
            optionRow("join", glyph: BarGlyph.wifi, wifi.joining ? "Joining…" : "Join network") {
                wifi.join(joinName, joinPassword, remember: joinRemember); joinPassword = ""
            }.disabled(joinName.isEmpty || wifi.joining)
            if !wifi.message.isEmpty { Text(wifi.message).font(StockAppearance.font(size: 11)).foregroundStyle(Color(t.fg).opacity(0.6)) }
        }
        #endif
        PanelSeparator(theme: t)
        NetworkSettingsFooter(highlighted: highlighted("settings"), theme: t, action: openSettings)
        Color.clear.frame(height: 0)
            .onAppear {
                wifi.refresh(); sampler.start(ip: wifi.address)
            }
            .onDisappear { sampler.stop() }
            .onChange(of: wifi.address) { sampler.ip = wifi.address }
            .onReceive(phraseTimer) { _ in phrase += 1 }
    }

    private func actionGlyph(_ id: String, _ glyph: String, label: String) -> some View {
        Button { activate(id) } label: {
            NerdIcon(glyph, size: 15).frame(width: 28, height: 22)
                .background(Color(t.fg).opacity(highlighted(id) ? 0.18 : 0.04))
                .overlay { Rectangle().strokeBorder(Color(t.fg).opacity(highlighted(id) ? 1 : 0.4), lineWidth: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("bar-network-\(id)")
    }

    // MARK: Power

    /// Upstream `plugins/panels/power`: fg battery hero, "Battery" title, uppercase rotating phrase, large percent; the
    /// 8 pt bar (fg @ 0.12 track, FOREGROUND fill, 320 ms width); InfoPairs; a rule; and the Stay-awake switch row.
    @ViewBuilder private var powerBody: some View {
        let p = power.percent
        hero(BarGlyph.battery(percent: p ?? 0, charging: power.charging, full: power.battery == .full),
             PowerPanelModel.title, PowerPanelModel.caption(power.battery, percent: p, phraseIndex: phrase)) {
            Text(PowerPanelModel.percentText(p)).font(StockAppearance.font(size: 24, weight: .bold))
                .accessibilityIdentifier("bar-power-percent")
        }
        PowerBar(percent: p, theme: t)
        InfoPairGrid(pairs: PowerPanelModel.grid(percent: p, battery: power.battery, lowPower: power.lowPower, thermal: power.thermal),
                     theme: t, idPrefix: "bar-power")
        PanelSeparator(theme: t)
        // Upstream switch rows: InfoLabel (11 pt, fg @ 0.6) with a compact ToggleSwitch (track round(11 * 1.2) = 13).
        Button { power.toggle() } label: {
            HStack(spacing: 8) {
                Text("Stay awake").font(StockAppearance.font(size: 11)).foregroundStyle(Color(t.fg).opacity(0.6)).lineLimit(1)
                Spacer(minLength: 8)
                StockToggleSwitch(isOn: power.awake, theme: t, trackHeight: 13)
                    .padding(3)
                    .overlay { if highlighted("awake") { Rectangle().strokeBorder(Color(t.fg), lineWidth: 1) } }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stay awake").accessibilityValue(power.awake ? "On" : "Off")
        .accessibilityIdentifier("bar-row-awake")
        .onReceive(phraseTimer) { _ in if PowerPanelModel.rotates(power.battery, percent: p) { phrase += 1 } }
    }
}

/// Upstream power `barTrack` / `barFill`: 8 pt bar centred in a 12 pt slot, radius 4, track fg @ 0.12, FOREGROUND fill.
private struct PowerBar: View {
    let percent: Int?
    let theme: Theme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: PowerPanelModel.barRadius).fill(Color(theme.fg).opacity(PowerPanelModel.trackAlpha))
                RoundedRectangle(cornerRadius: PowerPanelModel.barRadius).fill(Color(theme.fg))
                    .frame(width: PowerPanelModel.fillWidth(track: g.size.width, percent: percent))
                    .animation(StockMotion.powerBarFill, value: percent)
            }
            .frame(height: PowerPanelModel.barHeight)
            .frame(maxHeight: .infinity)
        }
        .frame(height: PowerPanelModel.barSlot)
        .accessibilityElement()
        .accessibilityLabel("Battery level").accessibilityValue(PowerPanelModel.percentText(percent))
        .accessibilityIdentifier("bar-power-bar")
    }
}

/// Upstream panel `InfoPair` rows in two columns (20 pt apart, 4 pt between lines): label 11 pt fg @ 0.6, value 11 pt
/// fg right-aligned. `cell` decorates a value (cursor ring, tap to copy).
struct InfoPairGrid<Cell: View>: View {
    let pairs: [NetworkPanelModel.InfoPair]
    let theme: Theme
    let idPrefix: String
    @ViewBuilder var cell: (NetworkPanelModel.InfoPair, Text) -> Cell
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 4) {
            ForEach(0..<(pairs.count + 1) / 2, id: \.self) { row in
                GridRow {
                    ForEach(pairs[(row * 2)..<min(pairs.count, row * 2 + 2)], id: \.label) { pair in
                        Text(pair.label).font(StockAppearance.font(size: 11)).foregroundStyle(Color(theme.fg).opacity(0.6)).lineLimit(1)
                        cell(pair, Text(pair.value))
                            .font(StockAppearance.font(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                            .gridColumnAlignment(.trailing)
                            .accessibilityIdentifier("\(idPrefix)-\(pair.label.lowercased().replacingOccurrences(of: " ", with: "-"))")
                    }
                }
            }
        }
        .accessibilityIdentifier("\(idPrefix)-grid")
    }
}
extension InfoPairGrid where Cell == Text {
    init(pairs: [NetworkPanelModel.InfoPair], theme: Theme, idPrefix: String) {
        self.init(pairs: pairs, theme: theme, idPrefix: idPrefix) { _, text in text }
    }
}

/// iOS cannot mute the system output, so mute parks the volume at 0 and restores the previous level on unmute
/// (pure logic in `BarVolume.MuteState`).
@MainActor final class AudioMute: ObservableObject {
    static let shared = AudioMute()
    @Published private(set) var state = BarVolume.MuteState()
    var muted: Bool { state.muted }
    /// The level last applied by a bar scroll: AVAudioSession reports the new volume a beat later, so quick notches
    /// keep stepping from here instead of the stale reading.
    private var pending: (volume: Double, at: Date)?

    func toggle(current: Double) {
        let target = state.toggle(current: current)
        pending = nil
        SystemVolume.shared.set(Float(target))
    }
    func clear() { if state.muted { state.muted = false } }

    /// Bar wheel / two-finger scroll: step ±5 % per notch, unmute, apply, and return the new level for the OSD.
    @discardableResult func scroll(steps: Int, current: Double, now: Date = Date()) -> Double {
        let base = pending.flatMap { now.timeIntervalSince($0.at) < 1 ? $0.volume : nil } ?? current
        let target = BarVolume.scrolled(volume: base, steps: steps, mute: state)
        state.muted = false
        pending = (target, now)
        SystemVolume.shared.set(Float(target))
        return target
    }
}

/// Samples the Wi-Fi interface byte counters (getifaddrs AF_LINK) and a TCP connect round trip for the network grid.
/// iPadOS exposes no default gateway, so that cell stays "—".
@MainActor final class NetworkSampler: ObservableObject {
    @Published private(set) var sample = NetworkPanelModel.Sample()
    var ip: String? { didSet { sample.ip = ip } }
    private var timer: Timer?
    private var last: (rx: UInt64, tx: UInt64, at: Date)?
    private var base: (rx: UInt64, tx: UInt64)?
    private var probing = false

    func start(ip: String?) {
        self.ip = ip
        sample = NetworkPanelModel.Sample(ip: ip)
        last = nil; base = nil
        tick()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        if let counters = Self.counters() {
            let now = Date()
            if base == nil { base = (counters.rx, counters.tx) }
            if let last {
                let seconds = now.timeIntervalSince(last.at)
                sample.receivedPerSecond = NetworkPanelModel.rate(previous: last.rx, current: counters.rx, seconds: seconds)
                sample.sentPerSecond = NetworkPanelModel.rate(previous: last.tx, current: counters.tx, seconds: seconds)
            }
            if let base {
                sample.receivedTotal = counters.rx &- base.rx
                sample.sentTotal = counters.tx &- base.tx
            }
            last = (counters.rx, counters.tx, now)
        }
        probe(burst: 1)
    }

    /// TCP connect latency to a public resolver; a failure counts toward packet loss.
    func probe(burst: Int) {
        guard !probing else { return }
        probing = true
        Task { @MainActor in
            for _ in 0..<max(1, burst) {
                let ms = await Self.connectLatency()
                sample.probes += 1
                if let ms { sample.pingMs = ms } else { sample.failedProbes += 1 }
            }
            probing = false
        }
    }

    private nonisolated static func connectLatency() async -> Double? {
        await withCheckedContinuation { (done: CheckedContinuation<Double?, Never>) in
            let started = DispatchTime.now().uptimeNanoseconds
            let connection = NWConnection(host: "1.1.1.1", port: 443, using: .tcp)
            let queue = DispatchQueue(label: "bar-network-probe")
            let gate = ProbeGate()
            let finish: @Sendable (Double?) -> Void = { value in
                guard gate.claim() else { return }
                connection.cancel()
                done.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) { finish(nil) }
        }
    }

    /// Summed 32-bit counters of the Wi-Fi (`en*`) links.
    private static func counters() -> (rx: UInt64, tx: UInt64)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var rx: UInt64 = 0, tx: UInt64 = 0, found = false
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard String(cString: entry.pointee.ifa_name).hasPrefix("en"),
                  let addr = entry.pointee.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK,
                  let data = entry.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            rx += UInt64(data.pointee.ifi_ibytes); tx += UInt64(data.pointee.ifi_obytes); found = true
        }
        return found ? (rx, tx) : nil
    }
}

/// One-shot latch so a probe resumes its continuation exactly once (ready, failure or timeout).
private final class ProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

@MainActor final class SystemVolume {
    static let shared = SystemVolume()
    private let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
    func set(_ value: Float) {
        if view.superview == nil { (UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)?.addSubview(view) }
        (view.subviews.compactMap { $0 as? UISlider }.first).map { $0.value = value; $0.sendActions(for: .valueChanged) }
    }
}

/// Keeps the invisible AVRoutePickerView reachable so a row (or Return) can open the system output picker.
final class RoutePickerHolder {
    weak var view: AVRoutePickerView?
    func present() { view?.subviews.compactMap { $0 as? UIButton }.first?.sendActions(for: .touchUpInside) }
}

private struct RoutePickerOverlay: UIViewRepresentable {
    let holder: RoutePickerHolder
    func makeUIView(context: Context) -> AVRoutePickerView {
        let p = AVRoutePickerView(); p.tintColor = .clear; p.activeTintColor = .clear
        holder.view = p
        return p
    }
    func updateUIView(_ p: AVRoutePickerView, context: Context) { holder.view = p }
}

/// Records the icon's frame for panel anchoring and draws upstream's 2 pt accent underline while its panel is open.
private struct BarPanelAnchor: ViewModifier {
    let kind: BarPanelKind
    @ObservedObject var wm: WindowManager
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { wm.barIconFrames[kind.rawValue] = $0 }
            .overlay(alignment: .bottom) {
                if wm.panel == kind.rawValue {
                    Rectangle().fill(Color(wm.theme.accent)).frame(width: 10, height: 2).opacity(0.9).padding(.bottom, 2).allowsHitTesting(false)
                }
            }
    }
}
extension View {
    func barPanelAnchor(_ kind: BarPanelKind, wm: WindowManager) -> some View { modifier(BarPanelAnchor(kind: kind, wm: wm)) }
}

/// The identifiers of the panel pieces actually drawn, so a test reads what a panel rendered (SwiftUI builds no
/// accessibility tree in a unit-test host).
struct PanelDrawnIDs: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) { value += nextValue() }
}

extension View {
    func panelPiece(_ id: String) -> some View { accessibilityIdentifier(id).transformPreference(PanelDrawnIDs.self) { $0.append(id) } }
}

/// A 28 pt panel option row: glyph, label, optional check; the keyboard cursor gives it a selected fill and fg border.
struct PanelOptionRow: View {
    var id: String
    var glyph: String
    var title: String
    var checked = false
    var highlighted = false
    var theme: Theme
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                NerdIcon(glyph, size: 13).frame(width: 18)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if checked { NerdIcon("\u{F012C}", size: 13) }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(Color(theme.fg).opacity(highlighted ? 0.18 : (checked ? 0.08 : 0)))
            .overlay { if highlighted { Rectangle().strokeBorder(Color(theme.fg), lineWidth: 1) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(checked ? "Selected" : "")
        .panelPiece("bar-row-\(id)")
    }
}

/// Saved Networks quick-switcher (managed Wi-Fi builds): the active network is checked; tapping another one switches to
/// it in one tap; the trailing button forgets it. Plain data in, so it renders the same in tests.
struct SavedNetworksSection: View {
    var saved: [SavedWiFiNetwork]
    var current: String?
    var highlightedID: String?
    var theme: Theme
    var onSwitch: (String) -> Void
    var onForget: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(NetworkPanelModel.savedHeader, theme: theme)
            if saved.isEmpty {
                Text("Networks you join here are listed for one-tap switching")
                    .font(StockAppearance.font(size: 11)).foregroundStyle(Color(theme.fg).opacity(0.6))
                    .panelPiece("bar-network-saved-empty")
            }
            ForEach(saved) { network in
                HStack(spacing: 4) {
                    PanelOptionRow(id: "saved-" + network.ssid, glyph: network.hasPassphrase ? BarGlyph.wifi : BarGlyph.wifiLimited,
                                   title: network.ssid, checked: network.ssid == current,
                                   highlighted: highlightedID == "saved-" + network.ssid, theme: theme) { onSwitch(network.ssid) }
                        .accessibilityValue(network.ssid == current ? "Connected" : "Saved")
                        .transformPreference(PanelDrawnIDs.self) { if network.ssid == current { $0.append("bar-network-active-" + network.ssid) } }
                    Button { onForget(network.ssid) } label: {
                        NerdIcon(BarGlyph.close, size: 12).frame(width: 24, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(theme.fg).opacity(0.6))
                    .accessibilityLabel("Forget " + network.ssid)
                    .panelPiece("bar-network-forget-" + network.ssid)
                }
            }
        }
        .panelPiece("bar-network-saved")
    }
}

/// Every build's last Network row: iPadOS Settings, and where a brand-new network is joined.
struct NetworkSettingsFooter: View {
    var highlighted = false
    var theme: Theme
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelOptionRow(id: "settings", glyph: BarGlyph.cog, title: NetworkPanelModel.openSettingsTitle,
                           highlighted: highlighted, theme: theme, action: action)
                .panelPiece("bar-network-open-settings")
            Text(NetworkPanelModel.settingsHint).font(StockAppearance.font(size: 11)).foregroundStyle(Color(theme.fg).opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
                .panelPiece("bar-network-settings-hint")
        }
    }
}

// MARK: - Agents (Omarchy 4.6 `omarchy.agents`)

extension AgentUsage.Tone {
    func color(_ t: Theme) -> UIColor { switch self { case .fg: t.fg; case .warn: t.warn; case .err: t.err } }
}

/// The Agents bar icon: clean robot glyph coloured warn at 75% and err at 90% (matching Omarchy's icon-only Waybar
/// style; full percentages and quota bars live inside `AgentsPanel`). Tap opens the Agents popover.
struct AgentsPill: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var usage: AgentUsageController
    var body: some View {
        if usage.showsPill {
            let tone = usage.summary.tone.color(wm.theme)
            let text = AgentUsage.pillText(usage.agents)
            Button { wm.run(BarPanelKind.agents.rawValue) } label: {
                BarIcon(glyph: AgentUsage.glyph, color: tone)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BarPressStyle()).barPanelAnchor(.agents, wm: wm)
            .accessibilityLabel("Agents").accessibilityValue(text)
            .accessibilityIdentifier("bar-agents-pill")
        }
    }
}

/// The Agents popover, after upstream's agents panel: sharp 0 px, theme bg, 2 px accent border. A header (AGENTS, the
/// host, Refresh), a summary row (today's tokens and prompts, active agents), then each agent: name and tier, one bar
/// per limit ("5h · 34% · resets 2h 14m") and today's prompts and tokens.
struct AgentsPanel: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var usage: AgentUsageController
    private var t: Theme { wm.theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            let active = usage.agents.filter(\.isActive)
            if active.isEmpty {
                Text(emptyText).font(StockAppearance.font(size: 11)).foregroundStyle(Color(t.fg).opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .panelPiece("bar-agents-empty")
            } else {
                summaryRow
                PanelSeparator(theme: t)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(active) { agent in AgentUsageRow(agent: agent, theme: t) }
                    }
                }
                .frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
                .scrollClipDisabled(false)
                .clipped()
            }
        }
        .font(StockAppearance.font(size: 12)).foregroundStyle(Color(t.fg))
        .padding(14)
        .frame(width: BarPanelLayout.width, alignment: .leading)
        .background(Color(t.bg))
        .clipped()
        .overlay { Rectangle().strokeBorder(Color(t.accent), lineWidth: 2) }
        .accessibilityIdentifier("bar-panel-agents")
        .onAppear { usage.refresh() }
    }

    private var emptyText: String {
        if usage.hostName == nil { return "Connect to an SSH host to see its coding agents." }
        if usage.loading { return "Reading agent usage…" }
        if usage.failed { return "Couldn't read agent usage on \(usage.hostName ?? "the host")." }
        return "No agent usage on \(usage.hostName ?? "the host") yet. Omarchy writes it to \(AgentUsage.remoteDirectory)."
    }

    private var header: some View {
        HStack(spacing: 0) {
            NerdIcon(AgentUsage.glyph, size: 24).frame(minWidth: 34, alignment: .leading).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("AGENTS").font(StockAppearance.font(size: 14, weight: .bold)).tracking(1.2).lineLimit(1)
                Text((usage.hostName ?? "No host").uppercased()).font(StockAppearance.font(size: 10, weight: .bold)).tracking(1.2)
                    .foregroundStyle(Color(t.fg.qtDarker(1.4))).lineLimit(1)
                    .panelPiece("bar-agents-host")
            }
            .padding(.leading, 14)
            Spacer(minLength: 8)
            Button { usage.refresh() } label: {
                NerdIcon(AgentUsage.refreshGlyph, size: 15).frame(width: 28, height: 22)
                    .opacity(usage.loading ? 0.4 : 1)
                    .background(Color(t.fg).opacity(0.04))
                    .overlay { Rectangle().strokeBorder(Color(t.fg).opacity(0.4), lineWidth: 1) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(usage.hostName == nil)
            .accessibilityLabel("Refresh").accessibilityIdentifier("bar-agents-refresh")
        }
    }

    private var summaryRow: some View {
        let s = usage.summary
        return HStack(spacing: 0) {
            stat("Today tokens", AgentUsage.tokens(s.todayTokens), id: "tokens")
            stat("Today prompts", "\(s.todayPrompts)", id: "prompts")
            stat("Active agents", "\(s.activeAgents)", id: "active")
        }
    }

    private func stat(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(StockAppearance.font(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                .panelPiece("bar-agents-summary-\(id)")
            Text(label).font(StockAppearance.font(size: 10)).foregroundStyle(Color(t.fg).opacity(0.6)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentUsageRow: View {
    let agent: AgentUsage.Agent
    let theme: Theme
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(agent.name).font(StockAppearance.font(size: 12, weight: .bold)).lineLimit(1)
                if let tier = agent.tierLabel {
                    Text(tier.uppercased()).font(StockAppearance.font(size: 9, weight: .bold)).tracking(0.8).lineLimit(1)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay { Rectangle().strokeBorder(Color(theme.fg).opacity(0.5), lineWidth: 1) }
                        .panelPiece("bar-agents-tier-\(agent.id)")
                }
                Spacer(minLength: 4)
                if agent.limitsStale {
                    Text("stale").font(StockAppearance.font(size: 10)).foregroundStyle(Color(theme.fgMuted)).lineLimit(1)
                }
            }
            if let status = agent.usageStatusText {
                Text(status).font(StockAppearance.font(size: 10)).foregroundStyle(Color(theme.fg).opacity(0.6)).lineLimit(2)
            }
            TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 60)) { time in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(agent.limits.enumerated()), id: \.offset) { index, limit in
                        AgentLimitBar(limit: limit, now: time.date, theme: theme)
                            .panelPiece("bar-agents-limit-\(agent.id)-\(index)")
                    }
                }
            }
            Text("Today " + AgentUsage.todayLine(agent)).font(StockAppearance.font(size: 11)).foregroundStyle(Color(theme.fg).opacity(0.6)).lineLimit(1)
                .panelPiece("bar-agents-today-\(agent.id)")
        }
        .accessibilityElement(children: .combine)
    }
}

/// One limit: its line ("5h · 34% · resets 2h 14m") over a sharp 4 pt bar in the limit's tone.
private struct AgentLimitBar: View {
    let limit: AgentUsage.Limit
    let now: Date
    let theme: Theme
    var body: some View {
        let tone = limit.tone.color(theme)
        VStack(alignment: .leading, spacing: 3) {
            Text(AgentUsage.limitLine(limit, now: now)).font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(limit.tone == .fg ? theme.fg : tone)).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(theme.fg).opacity(0.12))
                    Rectangle().fill(Color(tone)).frame(width: g.size.width * CGFloat(limit.percent / 100))
                }
            }
            .frame(height: 4)
        }
    }
}
