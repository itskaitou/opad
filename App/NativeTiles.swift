import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import WebKit
import GameController
import PencilKit
import AVKit
import NetworkExtension
import CoreLocation
import Network
import Darwin
import CryptoKit

/// Bar audio widget (upstream audio `BarIconButton`): click opens the panel, secondary click / two-finger tap toggles
/// mute, wheel or two-finger trackpad scroll steps the output ±5 % and reports the new level for the volume OSD.
struct RouteControl: View {
    var tint: UIColor
    var action: () -> Void = {}
    var onVolumeOSD: (Double) -> Void = { _ in }
    @State private var route = AVAudioSession.sharedInstance().currentRoute
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var wheel = WheelAccumulator()
    @ObservedObject private var mute = AudioMute.shared
    var body: some View {
        Button(action: action) { BarIcon(glyph: glyph, color: tint).contentShape(Rectangle()) }
        .buttonStyle(BarPressStyle()).frame(width: 27)
        .barSecondaryClick { mute.toggle(current: level) }
        .gesture(BarScrollWheel { delta in
            let steps = wheel.add(delta)
            guard steps != 0 else { return }
            level = mute.scroll(steps: steps, current: level)
            onVolumeOSD(level)
        })
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            route = AVAudioSession.sharedInstance().currentRoute
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { level = Double($0) }
    }
    private var glyph: String {
        switch route.outputs.first?.portType {
        case .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return BarGlyph.headphones
        case .airPlay: return BarGlyph.cast
        default: return BarGlyph.volume(level: level, muted: mute.muted)
        }
    }
    private struct RoutePicker: UIViewRepresentable {
        func makeUIView(context: Context) -> AVRoutePickerView {
            let picker = AVRoutePickerView()
            picker.tintColor = .clear
            picker.activeTintColor = .clear
            return picker
        }
        func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
    }
}

final class Wireless: NSObject, ObservableObject {
    enum LinkState { case online, limited, offline }
    @Published private(set) var status = "Offline"
    @Published private(set) var ssid: String?
    @Published private(set) var linkState: LinkState = .offline
    @Published private(set) var address: String?
    #if OPAD_MANAGED_WIFI
    static let managed = true
    private var refreshGeneration = 0
    /// Saved Networks: names and order in UserDefaults, passphrases only in the Keychain (`VaultWiFiSecrets`).
    @Published private(set) var store: SavedWiFiStore
    var saved: [String] { store.ssids }
    @Published private(set) var joining = false
    @Published private(set) var nameAccess: WiFiNameAccess = .notDetermined
    @Published var message = ""
    static let panelTitle = "Join Wi-Fi"
    /// Held for the app's lifetime: a CLLocationManager freed mid-prompt drops the answer.
    let nameAsker = WiFiNameAsker()
    private let defaults: UserDefaults
    private let secrets: WiFiSecretStore
    /// The note's Allow / Open Settings button.
    func allowNetworkName() { nameAsker.allow() }
    #else
    static let managed = false
    static let panelTitle = "Wi-Fi status"
    #endif
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    var symbol: String { linkState == .offline ? "wifi.slash" : "wifi" }

    #if OPAD_MANAGED_WIFI
    init(defaults: UserDefaults = .standard, secrets: WiFiSecretStore = VaultWiFiSecrets()) {
        self.defaults = defaults
        self.secrets = secrets
        store = SavedWiFiStore.load(defaults)
        super.init()
        nameAccess = nameAsker.access
        nameAsker.onChange = { [weak self] in
            guard let self else { return }
            nameAccess = nameAsker.access
            if !nameAsker.message.isEmpty { message = nameAsker.message }
            refresh()
        }
        start()
    }
    #else
    override init() {
        super.init()
        start()
    }
    #endif
    private func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.refresh(path: path) }
        }
        monitor.start(queue: .init(label: "network-state"))
    }
    deinit { monitor.cancel() }
    func refresh() { refresh(path: monitor.currentPath) }
    private func refresh(path: Network.NWPath) {
        let names = Set(path.availableInterfaces.filter { $0.type == .wifi }.map(\.name))
        address = Self.ipAddress(interfaces: names)
        #if OPAD_MANAGED_WIFI
        refreshGeneration += 1
        let generation = refreshGeneration
        NEHotspotNetwork.fetchCurrent { network in DispatchQueue.main.async {
            guard generation == self.refreshGeneration else { return }
            self.updateStatus(path: path, networkName: network?.ssid)
        }}
        NEHotspotConfigurationManager.shared.getConfiguredSSIDs { names in DispatchQueue.main.async {
            guard generation == self.refreshGeneration else { return }
            var store = self.store
            store.adopt(configured: names)
            if store != self.store { self.store = store; store.save(self.defaults) }
        }}
        #else
        updateStatus(path: path, networkName: nil)
        #endif
    }
    private func updateStatus(path: Network.NWPath, networkName: String?) {
        if path.status == .satisfied { linkState = .online }
        else if networkName != nil || address != nil { linkState = .limited }
        else { linkState = .offline }
        ssid = networkName
        status = networkName ?? (linkState == .offline ? "Offline" : "Wi-Fi")
    }
    private static func ipAddress(interfaces: Set<String>) -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var ipv6: String?
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard interfaces.contains(String(cString: entry.pointee.ifa_name)),
                  let addr = entry.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let value = String(cString: buffer)
            if family == AF_INET { return value }
            ipv6 = value
        }
        return ipv6
    }
    #if OPAD_MANAGED_WIFI
    /// Join by name. A successful join is kept in Saved Networks when `remember` is on (the panel's default).
    func join(_ ssid: String, _ password: String, remember: Bool = true) {
        guard let name = SavedWiFiStore.normalized(ssid), !joining else { return }
        joining = true
        message = "Joining…"
        let config = password.isEmpty ? NEHotspotConfiguration(ssid: name) : NEHotspotConfiguration(ssid: name, passphrase: password, isWEP: false)
        NEHotspotConfigurationManager.shared.apply(config) { error in DispatchQueue.main.async {
            self.joining = false
            if let error, (error as NSError).domain != NEHotspotConfigurationErrorDomain || (error as NSError).code != NEHotspotConfigurationError.alreadyAssociated.rawValue {
                self.message = error.localizedDescription
            } else {
                self.message = "Joined " + name
                // Keep the passphrase only after iPadOS accepted it.
                if remember { self.remember(name, password) }
            }
            self.refresh()
        }}
    }

    /// One tap on a saved network: apply it with its Keychain passphrase.
    func switchTo(_ ssid: String) {
        guard ssid != self.ssid else { message = "Already on " + ssid; return }
        join(ssid, secrets.passphrase(for: ssid) ?? "")
    }

    /// Forget a saved network: our entry, its Keychain passphrase and iPadOS's configuration for it.
    func forget(_ ssid: String) {
        var store = self.store
        store.forget(ssid, secrets: secrets)
        self.store = store
        store.save(defaults)
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        message = "Forgot " + ssid
        refresh()
    }

    private func remember(_ ssid: String, _ password: String) {
        var store = self.store
        do { try store.remember(ssid, passphrase: password, secrets: secrets) }
        catch { message += " · Could not keep the password in the Keychain" }
        if !store.contains(ssid) { store.adopt(configured: [ssid]) }
        self.store = store
        store.save(defaults)
    }
    #endif
}

/// Wi-Fi passphrases in the iOS Keychain: this device only, readable while it is unlocked.
struct VaultWiFiSecrets: WiFiSecretStore {
    func passphrase(for ssid: String) -> String? {
        Vault.read(SavedWiFiStore.keychainAccount(ssid)).flatMap { String(data: $0, encoding: .utf8) }
    }
    func save(_ passphrase: String, for ssid: String) throws { try Vault.save(Data(passphrase.utf8), SavedWiFiStore.keychainAccount(ssid)) }
    func remove(for ssid: String) { Vault.delete(SavedWiFiStore.keychainAccount(ssid)) }
}

/// What `WiFiNameAsker` needs from CoreLocation, so a test can stand in for it.
protocol LocationAuthorizing: AnyObject {
    var authorizationStatus: CLAuthorizationStatus { get }
    var delegate: CLLocationManagerDelegate? { get set }
    func requestWhenInUseAuthorization()
}
extension CLLocationManager: LocationAuthorizing {}

/// Asks for When-In-Use Location so iPadOS reports the Wi-Fi name, and never leaves a tap without a result: when iPadOS
/// shows no prompt (already asked this launch, decided, or Location Services off) the tap opens OPad's Settings page.
final class WiFiNameAsker: NSObject, CLLocationManagerDelegate {
    let manager: LocationAuthorizing
    private(set) var access: WiFiNameAccess = .notDetermined
    private(set) var askedThisLaunch = false
    private(set) var message = ""
    var onChange: () -> Void = {}
    var servicesEnabled: () -> Bool = { CLLocationManager.locationServicesEnabled() }
    var openSettings: () -> Void = {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    var promptWait = WiFiNameAllowStep.promptWait
    private var promptShown = false
    private var resignObserver: NSObjectProtocol?

    init(manager: LocationAuthorizing = CLLocationManager()) {
        self.manager = manager
        super.init()
        manager.delegate = self
        access = Self.access(manager.authorizationStatus, servicesOn: true)
    }
    deinit { if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) } }

    static func access(_ status: CLAuthorizationStatus, servicesOn: Bool) -> WiFiNameAccess {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse: return .allowed
        case .denied: return servicesOn ? .denied : .servicesOff
        case .restricted: return .restricted
        default: return .notDetermined
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { update() }

    private func update() {
        access = Self.access(manager.authorizationStatus, servicesOn: access == .servicesOff ? servicesEnabled() : true)
        if access == .allowed { message = "" }
        onChange()
    }

    func allow() {
        if !servicesEnabled() { access = .servicesOff }
        switch WiFiNameAllowStep.onTap(access, askedThisLaunch: askedThisLaunch) {
        case .openSettings:
            message = access == .servicesOff ? "Turn on Location Services in Settings › Privacy & Security"
                : access == .notDetermined ? "iPadOS showed no Location prompt; allow it in OPad's Settings page"
                : "Allow Location While Using in OPad's Settings page"
            onChange()
            openSettings()
        case .ask:
            askedThisLaunch = true
            promptShown = false
            message = ""
            resignObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.promptShown = true
            }
            manager.requestWhenInUseAuthorization()
            DispatchQueue.main.asyncAfter(deadline: .now() + promptWait) { [weak self] in self?.promptTimedOut() }
        }
    }

    private func promptTimedOut() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        access = Self.access(manager.authorizationStatus, servicesOn: true)
        guard WiFiNameAllowStep.afterAsk(promptShown: promptShown, access: access) == .openSettings else { onChange(); return }
        message = "iPadOS showed no Location prompt; allow it in OPad's Settings page"
        onChange()
        openSettings()
    }
}

extension Notification.Name {
    static let omarchyExportCanvas = Notification.Name("omarchypad.exportCanvas")
}

@MainActor final class TileSurfaces: ObservableObject {
    let console = WebConsole()
    weak var web: TileWebView?
    weak var browserContainer: BrowserContainerView?
    weak var canvas: PKCanvasView?
    /// Address bar, find bar, console: while one of ours is open, Esc belongs to it, not the page.
    var chromeOpen = false
    /// R24h P0-6/7: the chrome fields as UIKit views and the one that gets the keyboard back, so a focus chord into
    /// this tile hands first responder over synchronously (TileResponders) instead of through SwiftUI and a retry.
    weak var addressField: UITextField?
    weak var findField: UITextField?
    weak var filterField: UITextField?
    var keyboardTarget: ChromeField?
    var responderToken: UUID?
    let chrome = BrowserChromeState()
    /// Esc should close our chrome or a popup rather than reach the page.
    var wantsEscape: Bool { chromeOpen || browserContainer?.popupOverlays.isEmpty == false }
    /// R22j zj-N2/N3: the page's own dialog, modal or select menu that Esc belongs to before fullscreen.
    var pageEscape: PageEscape = .none
    /// The user acted outside the page (the address bar, a test standing in for a click). `typedURL` is an
    /// address-bar load, which the shield never blocks.
    var userGesture: (_ typedURL: URL?) -> Void = { _ in }
}

/// Observe touch-down without delaying PencilKit, WebKit, or their scroll gestures.
private final class TileTouch: UIGestureRecognizer {
    let focus: () -> Void
    init(_ focus: @escaping () -> Void) {
        self.focus = focus
        super.init(target:nil,action:nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        focus()
        state = .failed
    }
}

private final class TileCanvasView: PKCanvasView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return }
        // Keep a window-sized sheet when the BSP only exposes part of it.
        // Include any strokes restored from a larger display.
        let strokes = drawing.bounds
        contentSize = CGSize(width:max(window.bounds.width, strokes.isNull ? 0 : strokes.maxX),
                             height:max(window.bounds.height, strokes.isNull ? 0 : strokes.maxY))
    }
}

private final class PencilContainerView: UIView {
    let underlayView = UIImageView()
    let canvas = TileCanvasView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        underlayView.contentMode = .scaleAspectFit
        underlayView.isUserInteractionEnabled = false
        underlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        underlayView.frame = bounds
        addSubview(underlayView)

        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.frame = bounds
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic container") }
}

struct PencilSurface: UIViewRepresentable {
    let file: URL
    let surfaces: TileSurfaces
    @Binding var tool: Int
    var paper: UIColor
    var ink: UIColor
    var light: Bool
    var focused: Bool
    var underlay: UIImage? = nil
    var focus: () -> Void
    var report: (String) -> Void
    class Coordinator: NSObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
        var parent: PencilSurface
        var currentTool: Int?
        var currentInk: UIColor?
        var currentStyle: UIUserInterfaceStyle?
        var suppressingSave = false
        weak var canvas: PKCanvasView?
        private var reloadObserver: NSObjectProtocol?
        init(_ parent: PencilSurface) { self.parent = parent }
        deinit {
            if let reloadObserver {
                NotificationCenter.default.removeObserver(reloadObserver)
            }
        }
        func installReloadObserver(for view: PKCanvasView) {
            canvas = view
            guard reloadObserver == nil else { return }
            reloadObserver = NotificationCenter.default.addObserver(
                forName: PencilDrawRequest.reloadNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self, let canvas = self.canvas else { return }
                let matchesID = (note.object as? UUID).map { $0.uuidString + ".drawing" == self.parent.file.lastPathComponent } ?? false
                let matchesURL = (note.object as? URL) == self.parent.file
                guard matchesID || matchesURL else { return }
                guard FileManager.default.fileExists(atPath: self.parent.file.path),
                      let data = try? Data(contentsOf: self.parent.file),
                      let reloaded = try? PKDrawing(data: data) else { return }
                self.suppressingSave = true
                canvas.drawing = reloaded
                self.suppressingSave = false
            }
        }
        func canvasViewDrawingDidChange(_ view: PKCanvasView) {
            guard !suppressingSave else { return }
            do { try view.drawing.dataRepresentation().write(to: parent.file, options: [.atomic, .completeFileProtection]) }
            catch { parent.report("Could not save sketch") }
        }
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            if parent.focused { parent.tool = parent.tool == 2 ? 0 : 2 }
        }
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            if parent.focused && squeeze.phase == .ended { parent.tool = parent.tool == 2 ? 0 : 2 }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let container = PencilContainerView(frame: .zero)
        let view = container.canvas
        view.panGestureRecognizer.allowedScrollTypesMask = [.continuous, .discrete]
        surfaces.canvas = view
        view.addGestureRecognizer(TileTouch { [weak coordinator = context.coordinator] in coordinator?.parent.focus() })
        if FileManager.default.fileExists(atPath: file.path) {
            do { view.drawing = try PKDrawing(data: Data(contentsOf: file)) }
            catch { DispatchQueue.main.async { report("Could not open sketch") } }
        }
        view.delegate = context.coordinator
        context.coordinator.installReloadObserver(for: view)
        let interaction = UIPencilInteraction()
        interaction.delegate = context.coordinator
        view.addInteraction(interaction)
        return container
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        guard let container = uiView as? PencilContainerView else { return }
        let view = container.canvas
        context.coordinator.parent = self
        let style: UIUserInterfaceStyle = light ? .light : .dark
        view.overrideUserInterfaceStyle = style
        view.drawingPolicy = UserDefaults.standard.bool(forKey: "pencilOnly") ? .pencilOnly : .anyInput
        container.backgroundColor = paper
        if let underlay {
            container.underlayView.image = underlay
            container.underlayView.isHidden = false
            view.isOpaque = false
            view.backgroundColor = .clear
        } else {
            container.underlayView.image = nil
            container.underlayView.isHidden = true
            view.isOpaque = true
            view.backgroundColor = paper
        }
        guard context.coordinator.currentTool != tool || context.coordinator.currentInk != ink
                || context.coordinator.currentStyle != style else { return }
        context.coordinator.currentStyle = style
        context.coordinator.currentTool = tool
        context.coordinator.currentInk = ink
        // PencilKit adapts its stored ink from light to dark through its trait environment.
        let color = PKInkingTool.convertColor(ink, from: style, to: .light)
        switch tool {
        case 1: view.tool = PKInkingTool(.marker, color: color, width: 8)
        case 2: view.tool = PKEraserTool(.vector)
        case 3: view.tool = PKLassoTool()
        default: view.tool = PKInkingTool(.pen, color: color, width: 3)
        }
    }
}

/// A single-line chrome field that keeps system editing and hardware shortcuts.
struct ChromeTextInput: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var theme: Theme
    var size: CGFloat
    var keyboard: UIKeyboardType = .default
    /// Cmd+L style focus: the whole field is selected so typing replaces it.
    var selectsAll = false
    var submit: () -> Void
    /// The field lost focus (a tap on the page, another field): lets an overlay close instead of lingering.
    var onEndEditing: (() -> Void)? = nil
    /// A permanent address bar must not grab the keyboard when it appears; only Cmd+L (or a tap) focuses it.
    var autofocus = true
    /// The user tapped into the field (a permanent bar is not focused by default).
    var onBeginEditing: (() -> Void)? = nil
    /// R24e f-N2: one select-all per focus session (`selectToken`), shared across re-created fields of that session.
    var selectOnce: SelectAllOnce? = nil
    var selectToken = 0
    /// R24e f-N1: a new value takes the keyboard back (after the lock, Menu → Esc, a focus switch) without selecting.
    var focusRequest = 0
    /// R24f P1-1: the caret this focus session left, put back when the field takes the keyboard again.
    var caret: CaretMemory? = nil
    /// R24h P0-6: the UIKit field, for a synchronous keyboard claim.
    var onField: ((UITextField) -> Void)? = nil

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ChromeTextInput
        var lastFocusRequest = 0
        /// The next begin is a refocus: keep the caret and what was typed, select nothing.
        var restoring = false
        private var typed = false
        private var selected = false
        init(_ parent: ChromeTextInput) { self.parent = parent }
        @objc func edited(_ field: UITextField) {
            typed = true
            parent.selectOnce?.typed(parent.selectToken)
            parent.text = field.text ?? ""
        }
        func textFieldShouldReturn(_ field: UITextField) -> Bool { parent.submit(); return false }
        func textFieldDidEndEditing(_ field: UITextField) {
            typed = false; selected = false
            if let caret = parent.caret, let range = field.selectedTextRange {
                caret.save(token: parent.selectToken, text: field.text ?? "",
                           start: field.offset(from: field.beginningOfDocument, to: range.start),
                           end: field.offset(from: field.beginningOfDocument, to: range.end))
            }
            parent.onEndEditing?()
        }
        /// R24f P1-1: UIKit puts the caret at the end on begin (and again a runloop later); put the saved one back.
        static func restoreCaret(_ field: UITextField, start: Int, end: Int) {
            guard let from = field.position(from: field.beginningOfDocument, offset: start),
                  let to = field.position(from: field.beginningOfDocument, offset: end) else { return }
            field.selectedTextRange = field.textRange(from: from, to: to)
        }
        func textFieldDidBeginEditing(_ field: UITextField) {
            parent.onBeginEditing?()
            var restoring = restoring
            self.restoring = false
            if let spot = parent.caret?.restore(token: parent.selectToken, text: field.text ?? "") {
                // A refocus of this session: no select-all, and the caret goes back where the user left it.
                restoring = true
                Self.restoreCaret(field, start: spot.start, end: spot.end)
                let text = field.text
                DispatchQueue.main.async { [weak field] in
                    guard let field, field.isFirstResponder, field.text == text else { return }
                    Self.restoreCaret(field, start: spot.start, end: spot.end)
                }
            }
            guard parent.selectsAll, !restoring else { return }
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, field.isFirstResponder, !self.typed, !self.selected else { return }
                if let once = self.parent.selectOnce, !once.take(self.parent.selectToken) { return }
                self.selected = true
                field.selectAll(nil)
            }
        }
    }
    /// The field may not be in a window on the next runloop (SwiftUI overlay insertion, a tile still animating in);
    /// keep trying briefly so the first typed keys land in the field, never in the page behind it. Selecting is
    /// `textFieldDidBeginEditing`'s job alone (R24e f-N2).
    static func focus(_ field: UITextField, attempt: Int = 0) {
        if field.isFirstResponder || (field.window != nil && field.becomeFirstResponder()) { return }
        guard attempt < 12 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak field] in
            if let field { focus(field, attempt: attempt + 1) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = HardwareQuietTextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator,action:#selector(Coordinator.edited(_:)),for:.editingChanged)
        field.writingToolsBehavior = .none
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.inputAccessoryView = nil
        field.spellCheckingType = .no; field.autocorrectionType = .no
        field.smartQuotesType = .no; field.smartDashesType = .no; field.smartInsertDeleteType = .no
        field.autocapitalizationType = .none
        field.inlinePredictionType = .no
        field.keyboardType = keyboard
        field.returnKeyType = keyboard == .URL || keyboard == .webSearch ? .go : .search
        field.accessibilityLabel = keyboard == .URL || keyboard == .webSearch ? "URL" : placeholder
        field.setContentHuggingPriority(.defaultLow, for:.horizontal)
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.focusEffect = nil
        context.coordinator.lastFocusRequest = focusRequest
        onField?(field)
        if autofocus {
            DispatchQueue.main.async { [weak field] in
                if let field { Self.focus(field) }
            }
        }
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if focusRequest != context.coordinator.lastFocusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            if !field.isFirstResponder {
                context.coordinator.restoring = true
                DispatchQueue.main.async { [weak field] in if let field { Self.focus(field) } }
            }
        }
        field.font = UIFont(name:"JetBrainsMonoNF-Regular",size:size)
        field.textColor = theme.fg; field.tintColor = theme.accent
        field.attributedPlaceholder = NSAttributedString(string:placeholder,attributes:[.foregroundColor:theme.fgMuted])
        if field.text != text { field.text = text }
    }
}
struct WebPasteImage: Equatable {
    let data: Data
    let mimeType: String
    let filename: String
}

enum WebPasteBridge {
    static let supportedImageTypes: [(uti: String, mimeType: String, filename: String)] = [
        ("com.compuserve.gif", "image/gif", "pasted-image.gif"),
        ("public.png", "image/png", "pasted-image.png"),
        ("public.jpeg", "image/jpeg", "pasted-image.jpg"),
        ("org.webmproject.webp", "image/webp", "pasted-image.webp")
    ]

    /// Extracts raw image bytes from the pasteboard while preserving original format
    /// (GIF, PNG, JPEG, WebP) before falling back to PNG-encoded UIImage data.
    static func extractImage(from pasteboard: UIPasteboard = AppPasteboard.board) -> WebPasteImage? {
        for entry in supportedImageTypes {
            if let data = pasteboard.data(forPasteboardType: entry.uti), !data.isEmpty {
                return WebPasteImage(data: data, mimeType: entry.mimeType, filename: entry.filename)
            }
        }
        if let png = pasteboard.image?.pngData(), !png.isEmpty {
            return WebPasteImage(data: png, mimeType: "image/png", filename: "pasted-image.png")
        }
        return nil
    }

    static func extractURLString(from pasteboard: UIPasteboard = AppPasteboard.board, fallbackText: String? = nil) -> String? {
        if pasteboard.hasURLs, let url = pasteboard.url?.absoluteString, !url.isEmpty {
            return url
        }
        if let trimmed = fallbackText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty,
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme),
           url.host != nil {
            return trimmed
        }
        return nil
    }

    /// Observes trusted native WebKit paste events so synthetic non-editable fallback never double-pastes.
    static let nativePasteTrackerScript = #"""
    (() => {
      if (window.__opadPasteTrackerInstalled) return;
      window.__opadPasteTrackerInstalled = true;
      window.addEventListener('paste', function(event) {
        if (event && event.isTrusted) {
          window.__opadLastNativePasteAt = performance.now();
        }
      }, true);
    })();
    """#
}

extension UIView {
    /// R24d f-1: this view or one inside it (WKWebView's content view) is the first responder.
    var holdsFirstResponder: Bool { isFirstResponder || subviews.contains { $0.holdsFirstResponder } }
}

final class TileWebView: WKWebView {
    /// Desktop Safari UA matching `preferredContentMode = .desktop` so Google and
    /// other OAuth providers do not reject embedded WebViews with `disallowed_useragent`.
    static let desktopSafariUserAgent = WebLayoutPolicy.desktopSafariUserAgent
    /// The content mode the current page was navigated with; a width change across 768 pt reloads it in the other.
    var layoutMode: WebLayoutPolicy.Mode?
    private var modeReload: DispatchWorkItem?
    private var zoomRenderWork: DispatchWorkItem?
    private var surfaceProbeWork: DispatchWorkItem?
    /// Coalescing delay for layout-driven `BrowserZoom.render` so live drags never spam JS IPC.
    static var zoomRenderDebounce: TimeInterval = 0.06
    /// Last zoom level applied via `BrowserZoom.render`; lets 100% responsive pages skip redundant resize JS.
    var appliedZoom: CGFloat = 1
    /// `false` once a finished page is verified to have no fixed numeric `width=N` viewport meta.
    var pageHasFixedViewportWidth: Bool? = nil
    /// Real painted CSS background of the loaded page (synced into `underPageBackgroundColor` to prevent gray flashes).
    private(set) var syncedPageBackgroundColor: UIColor? = nil
    /// Number of layout-driven `BrowserZoom.render` calls actually dispatched (exposed for tests).
    private(set) var layoutZoomRenderCount = 0
    /// Number of distinct width changes observed in `layoutSubviews()` (exposed for tests).
    private(set) var layoutWidthChangeCount = 0
    /// Widths observed in `layoutSubviews()` whenever width changed by > 0.5 pt (exposed for tests).
    private(set) var layoutWidthHistory: [CGFloat] = []
    func resetLayoutMetrics() {
        layoutWidthChangeCount = 0
        layoutWidthHistory.removeAll()
        layoutZoomRenderCount = 0
    }
    /// Where a mode reload left the page; didFinish scrolls back there.
    var pendingScrollRestore: (x: Double, y: Double)?

    /// A page keeps its own Copy / Paste and Password AutoFill; Speak, Look Up and Writing Tools leave its callout.
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        EditMenuQuiet.strip(builder, for: .webPage)
        if WebContextMenu.quietsEditMenu(secondaryAt: secondaryPressAt, now: ProcessInfo.processInfo.systemUptime, fromCommand: false) {
            EditMenuQuiet.strip(builder, for: .remoteDisplay)
        }
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if EditMenuPolicy.refuses(NSStringFromSelector(action), on: .webPage, fromCommand: sender is UICommand) { return false }
        // A secondary click opens Omarchy's own menu (WebContextMenu); Apple's edit menu stays away from it.
        if WebContextMenu.quietsEditMenu(secondaryAt: secondaryPressAt, now: ProcessInfo.processInfo.systemUptime,
                                         fromCommand: sender is UICommand) { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    /// When the last pointer press in the page was a secondary one (two-finger click, right button); a plain press
    /// clears it. Text selection and the keyboard's Cmd+C / V / X / A are untouched.
    var secondaryPressAt: TimeInterval?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let event, event.type == .touches {
            secondaryPressAt = event.buttonMask.contains(.secondary) ? ProcessInfo.processInfo.systemUptime : nil
        }
        return super.hitTest(point, with: event)
    }

    /// R22j s-J1: a stopped reload never reaches didFinish, so its spot used to stay pending and the next ⌘R landed there.
    override func stopLoading() {
        pendingScrollRestore = nil
        super.stopLoading()
    }

    /// R22c n-N-1: a reload of a zoomed page (Cmd+R, the toolbar, a crash) reads the scroll first; didFinish puts it back
    /// after the zoom renders, since the zoom re-lays the viewport before WebKit restores the position.
    /// R22f P1-4: told the moment a load or reload is issued, before WebKit starts it (the slow-load timer of the
    /// previous load must not fire into this one).
    var onLoadIssued: (() -> Void)?
    /// R22f P1-3: where a 100% reload left the page (in CSS px), in case the zoom changes while it loads.
    var reloadSpot: (x: Double, y: Double)?
    /// A ⌘= / ⌘- while a reload is loading keeps the reload's spot as the restore didFinish puts back.
    func zoomChangedWhileLoading() {
        guard WebModeReload.keepsSpot(afterZoomChange: isLoading, pending: pendingScrollRestore != nil,
                                      recorded: reloadSpot != nil), let spot = reloadSpot else { return }
        pendingScrollRestore = spot
    }

    /// The tile this page belongs to, for the web microphone tracker (popups take their opener's tile).
    var micTile: UUID? {
        didSet {
            guard micTile != oldValue else { return }
            if micTile != nil { MediaPlayback.shared.track(self) }
            if let micTile { WebMicTracker.shared.register(self, tile: micTile) } else { WebMicTracker.shared.unregister(self) }
        }
    }

    /// R22g Z-N1: the reload in flight is the automatic one after a web-process crash (it does not renew the allowance).
    private(set) var reloadingAfterCrash = false
    func reloadAfterCrash() {
        reloadingAfterCrash = true
        defer { reloadingAfterCrash = false }
        reload()
    }

    /// R22g N1: back and forward are new navigations too: the settle passes of the last reload are dropped at once.
    @discardableResult
    override func goBack() -> WKNavigation? {
        onLoadIssued?()
        return super.goBack()
    }
    @discardableResult
    override func goForward() -> WKNavigation? {
        onLoadIssued?()
        return super.goForward()
    }
    @discardableResult
    override func go(to item: WKBackForwardListItem) -> WKNavigation? {
        onLoadIssued?()
        return super.go(to: item)
    }

    /// The last start page drawn from a string, so a reload draws it again rather than an empty page.
    private(set) var startHTML: String?
    @discardableResult
    override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
        startHTML = baseURL == nil ? string : nil
        return super.loadHTMLString(string, baseURL: baseURL)
    }
    @discardableResult
    override func load(_ request: URLRequest) -> WKNavigation? {
        onLoadIssued?()
        reloadSpot = nil
        return super.load(request)
    }
    @discardableResult
    override func loadFileURL(_ url: URL, allowingReadAccessTo readAccessURL: URL) -> WKNavigation? {
        onLoadIssued?()
        reloadSpot = nil
        return super.loadFileURL(url, allowingReadAccessTo: readAccessURL)
    }

    @discardableResult
    override func reload() -> WKNavigation? {
        // The start page is an HTML string with no base URL: WebKit's own reload of it is an empty about:blank (a
        // floated Private tile went black when the width breakpoint reloaded it). Draw the page again instead.
        if let startHTML, BrowserTile.showsStartPage(url) { return loadHTMLString(startHTML, baseURL: nil) }
        onLoadIssued?()
        let zoom = scrollView.zoomScale > 0 ? scrollView.zoomScale : 1
        reloadSpot = url == nil ? nil : (max(0, Double(scrollView.contentOffset.x / zoom)), max(0, Double(scrollView.contentOffset.y / zoom)))
        guard WebModeReload.capturesScroll(zoom: Double(BrowserZoom.stored(for: url)), hasPage: url != nil,
                                           pending: pendingScrollRestore != nil) else { return super.reload() }
        evaluateJavaScript(WebModeReload.scrollProbeScript, in: nil, in: WebConsole.world) { [weak self] result in
            guard let self else { return }
            if let scroll = WebModeReload.scroll(from: try? result.get()) { self.pendingScrollRestore = scroll }
            self.reloadNow()
        }
        return nil
    }
    private func reloadNow() { _ = super.reload() }

    private var hasHardwareKeyboard = GCKeyboard.coalesced != nil
    private var isReloadingInputViews = false
    private var wakeQuiet = WakeKeyboardQuiet()
    private var wakeGeneration = 0
    /// Tests: how many times the focused editing view reloaded its input views.
    private(set) var inputViewReloads = 0
    /// WebKit repopulates these groups when a focused HTML control opens its
    /// editing session, even after the app cleared the original assistant.
    private final class HardwareAssistant: UITextInputAssistantItem {
        override var leadingBarButtonGroups: [UIBarButtonItemGroup] {
            get { [] }
            set { }
        }
        override var trailingBarButtonGroups: [UIBarButtonItemGroup] {
            get { [] }
            set { }
        }
    }
    private let hardwareAssistant = HardwareAssistant()
    /// G-kce4059eb: the empty keyboard view WebKit's editing view answers while a hardware keyboard is attached.
    private let hardwareInput = UIView(frame: .zero)

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame:frame,configuration:configuration)
        customUserAgent = Self.desktopSafariUserAgent
        focusEffect = nil
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        installSideLock()
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(connected),name:.GCKeyboardDidConnect,object:nil)
        center.addObserver(self,selector:#selector(disconnected),name:.GCKeyboardDidDisconnect,object:nil)
        center.addObserver(self,selector:#selector(becameActive),name:UIApplication.didBecomeActiveNotification,object:nil)
        center.addObserver(self,selector:#selector(keyboardPresented),name:UIResponder.keyboardWillShowNotification,object:nil)
        center.addObserver(self,selector:#selector(keyboardPresented),name:UIResponder.keyboardDidShowNotification,object:nil)
        center.addObserver(self,selector:#selector(zoomChanged(_:)),name:BrowserZoom.changed,object:nil)
    }
    /// Sideways range of the page's own scroller, in points.
    var sideRange: (minX: CGFloat, maxX: CGFloat) {
        let inset = scrollView.adjustedContentInset
        return (-inset.left, scrollView.contentSize.width + inset.right - scrollView.bounds.width)
    }
    /// The tile is a web app: it never pans sideways (`WebSideLock`).
    var holdsSideAsApp = false { didSet { if holdsSideAsApp != oldValue { syncSideIndicator() } } }
    /// A sideways swipe never moves this page.
    var isSideLocked: Bool {
        let range = sideRange
        return WebSideLock.locks(webApp: holdsSideAsApp,
                                 pinched: WebSideLock.pinched(zoomScale: scrollView.zoomScale, minimum: scrollView.minimumZoomScale,
                                                              applied: appliedZoom, fixedWidth: pageHasFixedViewportWidth == true),
                                 minX: range.minX, maxX: range.maxX)
    }
    /// The loaded page reads right to left, so its resting edge is the right one.
    private(set) var pageReadsRightToLeft = false
    private var sideObservations: [NSKeyValueObservation] = []
    private func installSideLock() {
        sideObservations = [
            scrollView.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.holdSide() } },
            scrollView.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.syncSideIndicator() } }
        ]
    }
    private func syncSideIndicator() {
        let shows = !isSideLocked
        if scrollView.showsHorizontalScrollIndicator != shows { scrollView.showsHorizontalScrollIndicator = shows }
    }
    private func holdSide() {
        guard !scrollView.isZooming, !scrollView.isZoomBouncing,
              scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        // WebKit turns `bouncesHorizontally` back on with each page's overscroll-behavior, so the sides are held here.
        let range = sideRange, x = scrollView.contentOffset.x
        let held = WebSideLock.held(offsetX: x, locked: isSideLocked, rightToLeft: pageReadsRightToLeft, minX: range.minX, maxX: range.maxX)
        if abs(x - held) > 0.01 { scrollView.contentOffset.x = held }
    }
    /// Another tile changed the zoom of the host this tile shows: follow it live.
    @objc private func zoomChanged(_ note: Notification) {
        guard (note.object as AnyObject?) !== self, let host = note.userInfo?["host"] as? String,
              BrowserZoom.follows(url, changedHost: host) else { return }
        BrowserZoom.render(BrowserZoom.stored(for: url), in: self)
    }
    required init?(coder: NSCoder) { fatalError("Create the web tile with a WebKit configuration") }
    /// The width the page zoom was last laid out for; a split, rotation or resize re-renders it.
    private var zoomedWidth: CGFloat = 0
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { EditMenuQuiet.removeContextMenus(in: self) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, abs(bounds.width - zoomedWidth) > 0.5 else { return }
        zoomedWidth = bounds.width
        syncSideIndicator()
        layoutWidthChangeCount += 1
        layoutWidthHistory.append(bounds.width)
        let ua = WebLayoutPolicy.userAgent(for: WebLayoutPolicy.mode(forWidth: bounds.width, host: url?.host))
        if customUserAgent != ua { customUserAgent = ua }
        guard url != nil else { return }
        // Coalesce viewport refit so rapid divider/float drags issue ONE JS pass instead of 60-120/sec.
        scheduleZoomRender()
        if WebLayoutPolicy.needsReload(laidOutAs: layoutMode, nowWidth: bounds.width, host: url?.host), !isCapturing { scheduleModeReload() }
    }

    private func scheduleZoomRender() {
        zoomRenderWork?.cancel()
        let stored = BrowserZoom.stored(for: url)
        guard WebPageSurfaceProbe.needsZoomRenderOnResize(
            storedZoom: stored,
            appliedZoom: appliedZoom,
            pageHasFixedViewportWidth: pageHasFixedViewportWidth
        ) else {
            zoomRenderWork = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.url != nil, self.bounds.width > 0 else { return }
            let currentZoom = BrowserZoom.stored(for: self.url)
            guard WebPageSurfaceProbe.needsZoomRenderOnResize(
                storedZoom: currentZoom,
                appliedZoom: self.appliedZoom,
                pageHasFixedViewportWidth: self.pageHasFixedViewportWidth
            ) else { return }
            self.layoutZoomRenderCount += 1
            BrowserZoom.render(currentZoom, in: self)
        }
        zoomRenderWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.zoomRenderDebounce, execute: work)
    }

    func applySyncedBackdropColor(_ color: UIColor?, fallback: UIColor) {
        syncedPageBackgroundColor = color
        let effective = color ?? fallback
        backgroundColor = effective
        scrollView.backgroundColor = effective
        underPageBackgroundColor = effective
        superview?.backgroundColor = effective
    }

    func schedulePostHydrationSurfaceProbe(fallback: UIColor) {
        surfaceProbeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.probeSurfaceMetadata(fallback: fallback)
        }
        surfaceProbeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func probeSurfaceMetadata(fallback: UIColor) {
        evaluateJavaScript(WebPageSurfaceProbe.script, in: nil, in: WebConsole.world) { [weak self] result in
            guard let self, let dict = try? result.get() as? [String: Any] else { return }
            if let fixed = dict["fixedWidth"] as? Bool {
                self.pageHasFixedViewportWidth = fixed
            }
            self.pageReadsRightToLeft = dict["rtl"] as? Bool ?? false
            if let rgba = WebPageSurfaceProbe.parseCSSColor(dict["bg"] as? String) {
                let color = UIColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
                self.applySyncedBackdropColor(color, fallback: fallback)
            } else if let themeColor = self.themeColor {
                self.applySyncedBackdropColor(themeColor, fallback: fallback)
            } else {
                self.applySyncedBackdropColor(nil, fallback: fallback)
            }
        }
    }

    func cancelPendingLayoutWork() {
        zoomRenderWork?.cancel()
        zoomRenderWork = nil
        modeReload?.cancel()
        modeReload = nil
        surfaceProbeWork?.cancel()
        surfaceProbeWork = nil
    }
    /// The page holds the microphone or camera (a call): a breakpoint reload would drop it, so the page keeps the
    /// layout it was loaded with until the capture ends and the width changes again.
    var isCapturing: Bool { Self.capturing(self) }
    /// Test seam: whether a page captures (WebKit's capture states by default).
    static var capturing: (WKWebView) -> Bool = { $0.microphoneCaptureState != .none || $0.cameraCaptureState != .none }
    /// Debounced so a live resize drag reloads once, when it settles on the other side of the breakpoint.
    private func scheduleModeReload() {
        modeReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.url != nil, !self.isCapturing,
                  WebLayoutPolicy.needsReload(laidOutAs: self.layoutMode, nowWidth: self.bounds.width, host: self.url?.host) else { return }
            self.layoutMode = WebLayoutPolicy.mode(forWidth: self.bounds.width, host: self.url?.host)
            // w-NEW-1: never wipe typed form text; a clean page reloads and returns to its scroll position.
            self.evaluateJavaScript(WebModeReload.probeScript, in: nil, in: WebConsole.world) { [weak self] result in
                guard let self else { return }
                let probe = try? result.get()
                guard case let .reload(x, y) = WebModeReload.decision(probe: probe, capturing: self.isCapturing) else { return }
                self.pendingScrollRestore = (x, y)
                self.reload()
            }
        }
        modeReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }
    deinit {
        zoomRenderWork?.cancel()
        modeReload?.cancel()
        surfaceProbeWork?.cancel()
        NotificationCenter.default.removeObserver(self)
    }
    // WebKit asks the enclosing WKWebView for its form accessory and assistant
    // item. Keep the normal date/select/input controls available on a detached iPad.
    override var inputAccessoryView: UIView? { keyboardAttached ? nil : super.inputAccessoryView }
    override var inputAssistantItem: UITextInputAssistantItem {
        keyboardAttached ? hardwareAssistant : super.inputAssistantItem
    }
    /// The page-field pill: the cached flag alone went stale. A wake before GameController reported the keyboard again
    /// set it false, and with no later GCKeyboardDidConnect (the keyboard never left) every page field focused after
    /// that floated the iPadOS pill until the keyboard was re-attached. GameController's live answer is asked too,
    /// each time WebKit's editing view asks, so a keyboard seen now always quiets the field.
    var keyboardAttached: Bool { hasHardwareKeyboard || HardwareKeyboardInput.attached }
    /// G-kce4059eb: with a hardware keyboard attached iPadOS floats its keyboard pill over a focused page field unless
    /// the field answers an empty input view, the way the Terminal does. WebKit's editing view asks this web view for
    /// it (as it does for the assistant and accessory above), so no class swizzling and no reload per focus: the
    /// R24l k-M3 session churn came from swapping the editing view's class and reloading on every keyboard show.
    /// A control WebKit gives its own input view (a picker) keeps it.
    override var inputView: UIView? {
        let own = super.inputView
        return own == nil && keyboardAttached ? hardwareInput : own
    }
    /// Tests: the empty view the editing view must answer.
    var quietInputView: UIView { hardwareInput }
    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if keyboardAttached {
            _ = stripDescendantInputAssistantIfNeeded()
        }
        return became
    }
    @objc private func connected() { setHardwareKeyboard(true) }
    @objc private func disconnected() { setHardwareKeyboard(GCKeyboard.coalesced != nil) }
    /// G-kce4059eb: right after a wake the keyboard can be attached before GameController reports it again. Reading it
    /// then turned the quiet off on every tile and the pill came back; only a keyboard seen counts at once, and an
    /// absent one is believed once it has had time to come back (a real detach also posts GCKeyboardDidDisconnect).
    /// P1-5: a keyboard GameController reports late after a wake, even with no connect (the keyboard never left),
    /// reloads the focused field's input views once so a pill it already floated drops (`WakeKeyboardQuiet`).
    @objc private func becameActive() {
        let seen = HardwareKeyboardInput.attached
        wakeQuiet.woke(keyboardSeen: seen)
        if seen { setHardwareKeyboard(true); return }
        wakeGeneration += 1
        let generation = wakeGeneration
        for delay in WakeKeyboardQuiet.probeDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.wakeGeneration else { return }
                switch self.wakeQuiet.probe(at: delay, keyboardSeen: HardwareKeyboardInput.attached) {
                case .quiet: self.setHardwareKeyboard(true)
                case .believeAbsent: self.setHardwareKeyboard(false)
                case .wait, .done: break
                }
            }
        }
    }
    @objc private func keyboardPresented() {
        if wakeQuiet.awaiting && HardwareKeyboardInput.attached { setHardwareKeyboard(true); return }
        _ = stripDescendantInputAssistantIfNeeded()
    }
    @discardableResult
    func stripDescendantInputAssistantIfNeeded(reload: Bool = false) -> Bool {
        guard keyboardAttached else { return false }
        // WebKit's editing view is what iPadOS actually asks for the keyboard UI: quiet it as well as the web view.
        guard let responder = HardwareKeyboardInput.quietDescendant(in: self) else { return false }
        // R24l k-M3: reload only when the keyboard itself came or went. A reload on every claim or keyboard-show (the
        // groups UIKit refills each time) left iOS's text-input sessions open and re-begun on every later hop.
        if reload && !isReloadingInputViews {
            isReloadingInputViews = true
            inputViewReloads += 1
            responder.reloadInputViews()
            isReloadingInputViews = false
        }
        return true
    }
    func setHardwareKeyboard(_ attached: Bool) {
        let changed = hasHardwareKeyboard != attached
        hasHardwareKeyboard = attached
        // The actual editing responder can be a descendant. Use UIKit's public
        // responder state, without depending on WebKit's internal view classes.
        if attached {
            _ = stripDescendantInputAssistantIfNeeded(reload: wakeQuiet.seen(flagChanged: changed))
        } else if changed, let responder = HardwareKeyboardInput.descendantFirstResponder(in: self) {
            responder.reloadInputViews()
        }
    }

    @discardableResult
    func dispatchSyntheticImagePaste(_ image: WebPasteImage, text: String? = nil, urlString: String? = nil) async -> Bool {
        let script = #"""
        var doc = document;
        var target = doc.activeElement;
        for (var depth = 0; depth < 16 && target; depth++) {
          if (target.shadowRoot && target.shadowRoot.activeElement) {
            target = target.shadowRoot.activeElement;
            continue;
          }
          if (target.tagName === 'IFRAME') {
            try {
              if (!target.contentDocument) break;
              doc = target.contentDocument;
              target = doc.activeElement;
              continue;
            } catch (e) {
              break;
            }
          }
          break;
        }
        if (!target || target === doc.documentElement) {
          target = doc.body || doc.documentElement;
        }
        if (!target) return false;
        var win = doc.defaultView || window;
        var bin = win.atob(b64);
        var bytes = new Uint8Array(bin.length);
        for (var i = 0; i < bin.length; i++) {
          bytes[i] = bin.charCodeAt(i);
        }
        var file = new win.File([bytes], filename, { type: mime });
        var dt = new win.DataTransfer();
        dt.items.add(file);
        if (typeof plainText === 'string' && plainText.length > 0) {
          try { dt.setData('text/plain', plainText); } catch (e) {}
        }
        if (typeof uriList === 'string' && uriList.length > 0) {
          try { dt.setData('text/uri-list', uriList); } catch (e) {}
        }
        var evt = new win.ClipboardEvent('paste', {
          bubbles: true,
          cancelable: true,
          clipboardData: dt
        });
        if (!evt.clipboardData || evt.clipboardData.files.length === 0) {
          try {
            Object.defineProperty(evt, 'clipboardData', { value: dt, configurable: true });
          } catch (e) {}
        }
        target.dispatchEvent(evt);
        return true;
        """#
        let args: [String: Any] = [
            "b64": image.data.base64EncodedString(),
            "mime": image.mimeType,
            "filename": image.filename,
            "plainText": text ?? "",
            "uriList": urlString ?? ""
        ]
        return (try? await callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: .page)) as? Bool ?? false
    }

    func shouldDispatchSyntheticTextPaste(nativeGraceMs: Double = 150) async -> Bool {
        let script = #"""
        var doc = document;
        var target = doc.activeElement;
        for (var depth = 0; depth < 16 && target; depth++) {
          if (target.shadowRoot && target.shadowRoot.activeElement) {
            target = target.shadowRoot.activeElement;
            continue;
          }
          if (target.tagName === 'IFRAME') {
            try {
              if (!target.contentDocument) break;
              doc = target.contentDocument;
              target = doc.activeElement;
              continue;
            } catch (e) {
              break;
            }
          }
          break;
        }
        if (target) {
          if (target.isContentEditable) return false;
          var tag = (target.tagName || '').toUpperCase();
          if (tag === 'TEXTAREA' && !target.readOnly && !target.disabled) return false;
          if (tag === 'INPUT' && !target.readOnly && !target.disabled) {
            var type = (target.type || 'text').toLowerCase();
            var nonText = ['button', 'checkbox', 'color', 'file', 'hidden', 'image', 'radio', 'range', 'reset', 'submit'];
            if (nonText.indexOf(type) === -1) return false;
          }
        }
        var win = doc.defaultView || window;
        var lastNative = Math.max(
          Number(window.__opadLastNativePasteAt || -1e9),
          Number(win.__opadLastNativePasteAt || -1e9)
        );
        if (win.performance && (win.performance.now() - lastNative) < graceMs) {
          return false;
        }
        return true;
        """#
        return (try? await callAsyncJavaScript(script, arguments: ["graceMs": nativeGraceMs], in: nil, contentWorld: .page)) as? Bool ?? false
    }

    @discardableResult
    func dispatchSyntheticTextPaste(text: String?, urlString: String? = nil) async -> Bool {
        let script = #"""
        var doc = document;
        var target = doc.activeElement;
        for (var depth = 0; depth < 16 && target; depth++) {
          if (target.shadowRoot && target.shadowRoot.activeElement) {
            target = target.shadowRoot.activeElement;
            continue;
          }
          if (target.tagName === 'IFRAME') {
            try {
              if (!target.contentDocument) break;
              doc = target.contentDocument;
              target = doc.activeElement;
              continue;
            } catch (e) {
              break;
            }
          }
          break;
        }
        if (target) {
          if (target.isContentEditable) return false;
          var tag = (target.tagName || '').toUpperCase();
          if (tag === 'TEXTAREA' && !target.readOnly && !target.disabled) return false;
          if (tag === 'INPUT' && !target.readOnly && !target.disabled) {
            var type = (target.type || 'text').toLowerCase();
            var nonText = ['button', 'checkbox', 'color', 'file', 'hidden', 'image', 'radio', 'range', 'reset', 'submit'];
            if (nonText.indexOf(type) === -1) return false;
          }
        }
        if (!target || target === doc.documentElement) {
          target = doc.body || doc.documentElement;
        }
        if (!target) return false;
        var effectiveText = (typeof plainText === 'string' && plainText.length > 0)
          ? plainText
          : (typeof uriList === 'string' ? uriList : '');
        if (!effectiveText) return false;
        var win = doc.defaultView || window;
        var dt = new win.DataTransfer();
        dt.setData('text/plain', effectiveText);
        if (typeof uriList === 'string' && uriList.length > 0) {
          try { dt.setData('text/uri-list', uriList); } catch (e) {}
        }
        var evt = new win.ClipboardEvent('paste', {
          bubbles: true,
          cancelable: true,
          clipboardData: dt
        });
        if (!evt.clipboardData || evt.clipboardData.getData('text/plain') !== effectiveText) {
          try {
            Object.defineProperty(evt, 'clipboardData', { value: dt, configurable: true });
          } catch (e) {}
        }
        target.dispatchEvent(evt);
        return true;
        """#
        let args: [String: Any] = [
            "plainText": text ?? "",
            "uriList": urlString ?? ""
        ]
        return (try? await callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: .page)) as? Bool ?? false
    }

    @discardableResult
    /// Inserts dictated text at the page's caret. `spaced`: the utterance gets its trailing space, and a leading one
    /// when the character before the caret is a word character (`DictationSpacing`, judged inside the page).
    func insertDictatedText(_ text: String, spaced: Bool = false) async -> Bool {
        guard !text.isEmpty else { return false }
        let candidates = spaced ? DictationSpacing.candidates(text) : (plain: text, led: text)
        let script = #"""
        function spacedFor(prev) {
          if (ledText === null || !prev) return dictatedText;
          if (/\s/.test(prev) || openers.indexOf(prev) !== -1) return dictatedText;
          return ledText;
        }
        var doc = document;
        var target = doc.activeElement;
        for (var depth = 0; depth < 16 && target; depth++) {
          if (target.shadowRoot && target.shadowRoot.activeElement) {
            target = target.shadowRoot.activeElement;
            continue;
          }
          if (target.tagName === 'IFRAME') {
            try {
              if (!target.contentDocument) break;
              doc = target.contentDocument;
              target = doc.activeElement;
              continue;
            } catch (e) {
              break;
            }
          }
          break;
        }
        if (!target) return false;
        var win = doc.defaultView || window;
        var tag = (target.tagName || '').toUpperCase();
        var isTextControl = false;
        if (tag === 'TEXTAREA' && !target.readOnly && !target.disabled) {
          isTextControl = true;
        } else if (tag === 'INPUT' && !target.readOnly && !target.disabled) {
          var type = (target.type || 'text').toLowerCase();
          var nonText = ['button', 'checkbox', 'color', 'file', 'hidden', 'image', 'radio', 'range', 'reset', 'submit'];
          if (nonText.indexOf(type) === -1) isTextControl = true;
        }
        if (isTextControl) {
          var before = String(target.value || '');
          var caretAt = typeof target.selectionStart === 'number' ? target.selectionStart : before.length;
          dictatedText = spacedFor(caretAt > 0 ? before.charAt(caretAt - 1) : '');
          var inserted = false;
          try {
            inserted = Boolean(doc.execCommand('insertText', false, dictatedText));
          } catch (e) {
            inserted = false;
          }
          if (!inserted || String(target.value || '') === before) {
            var start = typeof target.selectionStart === 'number' ? target.selectionStart : before.length;
            var end = typeof target.selectionEnd === 'number' ? target.selectionEnd : before.length;
            var nextValue = before.slice(0, start) + dictatedText + before.slice(end);
            var proto = tag === 'TEXTAREA' ? win.HTMLTextAreaElement.prototype : win.HTMLInputElement.prototype;
            var descriptor = proto ? Object.getOwnPropertyDescriptor(proto, 'value') : null;
            if (descriptor && typeof descriptor.set === 'function') {
              descriptor.set.call(target, nextValue);
            } else {
              target.value = nextValue;
            }
            var caret = start + dictatedText.length;
            try { target.setSelectionRange(caret, caret); } catch (e) {}
            try {
              target.dispatchEvent(new win.InputEvent('input', { bubbles: true, inputType: 'insertText', data: dictatedText }));
            } catch (e) {
              target.dispatchEvent(new win.Event('input', { bubbles: true }));
            }
          }
          return true;
        }
        if (target.isContentEditable) {
          var prevChar = '';
          try {
            var caretSel = win.getSelection && win.getSelection();
            if (caretSel && caretSel.rangeCount > 0) {
              var lead = doc.createRange();
              lead.selectNodeContents(target);
              var caretRange = caretSel.getRangeAt(0);
              lead.setEnd(caretRange.startContainer, caretRange.startOffset);
              var leadText = lead.toString();
              prevChar = leadText.length ? leadText.charAt(leadText.length - 1) : '';
            }
          } catch (e) {}
          dictatedText = spacedFor(prevChar);
          var beforeText = String(target.textContent || '');
          // Tier 1: Rich React editors (Draft.js on X, Slate on Discord, Lexical, ProseMirror) listen for paste
          // events and update their own model cleanly without DOM corruption or duplicate text nodes.
          try {
            var dt = new win.DataTransfer();
            dt.setData('text/plain', dictatedText);
            var pasteEvt = new win.ClipboardEvent('paste', {
              bubbles: true,
              cancelable: true,
              clipboardData: dt
            });
            if (!pasteEvt.clipboardData || pasteEvt.clipboardData.getData('text/plain') !== dictatedText) {
              try {
                Object.defineProperty(pasteEvt, 'clipboardData', { value: dt, configurable: true });
              } catch (e) {}
            }
            target.dispatchEvent(pasteEvt);
            if (pasteEvt.defaultPrevented || String(target.textContent || '') !== beforeText) {
              return true;
            }
          } catch (e) {}
          // Tier 2: Standard contenteditable via execCommand; check textContent too so a cancelled return value
          // never triggers a duplicate fallback node.
          var ceInserted = false;
          try {
            ceInserted = Boolean(doc.execCommand('insertText', false, dictatedText));
          } catch (e) {
            ceInserted = false;
          }
          if (ceInserted || String(target.textContent || '') !== beforeText) {
            return true;
          }
          // Tier 3: Bare contenteditable fallback when neither paste nor execCommand changed anything.
          var selection = win.getSelection && win.getSelection();
          if (selection && selection.rangeCount > 0) {
            var range = selection.getRangeAt(0);
            range.deleteContents();
            var node = doc.createTextNode(dictatedText);
            range.insertNode(node);
            range.setStartAfter(node);
            range.collapse(true);
            selection.removeAllRanges();
            selection.addRange(range);
            try {
              target.dispatchEvent(new win.InputEvent('input', { bubbles: true, inputType: 'insertText', data: dictatedText }));
            } catch (e) {
              target.dispatchEvent(new win.Event('input', { bubbles: true }));
            }
            return true;
          }
          return false;
        }
        return false;
        """#
        let led: Any = spaced ? candidates.led : NSNull()
        let arguments: [String: Any] = ["dictatedText": candidates.plain, "ledText": led,
                                        "openers": String(DictationSpacing.openers)]
        return (try? await callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)) as? Bool ?? false
    }
}

final class BrowserPopupOverlayView: UIView {
    static let barHeight: CGFloat = 24

    let webView: TileWebView
    let headerBar = UIView()
    let separator = UIView()
    let hostLabel = UILabel()
    let closeButton = UIButton(type: .system)
    private let onClose: () -> Void

    init(webView: TileWebView, initialURL: URL?, theme: Theme, onClose: @escaping () -> Void) {
        self.webView = webView
        self.onClose = onClose
        super.init(frame: .zero)
        let font = UIFont(name: "JetBrainsMonoNF-Regular", size: 11) ?? .monospacedSystemFont(ofSize: 11, weight: .regular)
        hostLabel.font = font
        hostLabel.lineBreakMode = .byTruncatingMiddle
        hostLabel.accessibilityIdentifier = "browser-popup-host"
        headerBar.addSubview(hostLabel)

        closeButton.setTitle("× Close", for: .normal)
        closeButton.titleLabel?.font = font
        closeButton.contentHorizontalAlignment = .right
        closeButton.accessibilityLabel = "Close popup"
        closeButton.accessibilityIdentifier = "browser-popup-close"
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        headerBar.addSubview(closeButton)

        headerBar.addSubview(separator)
        addSubview(headerBar)
        addSubview(webView)
        updateHost(for: initialURL)
        applyTheme(theme)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic popup overlay") }

    @objc private func handleClose() { onClose() }
    /// Esc / Cmd+W on a popup.
    func requestClose() { onClose() }

    func updateHost(for url: URL?) {
        let host = url?.host?.trimmingCharacters(in: .whitespacesAndNewlines)
        hostLabel.text = (host?.isEmpty == false) ? host : "Popup"
    }

    func applyTheme(_ theme: Theme) {
        backgroundColor = theme.bg
        headerBar.backgroundColor = theme.surface
        separator.backgroundColor = theme.borderInactive
        hostLabel.textColor = theme.fgMuted
        closeButton.setTitleColor(theme.fg, for: .normal)
        closeButton.setTitleColor(theme.accent, for: .highlighted)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barHeight = Self.barHeight
        headerBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        separator.frame = CGRect(x: 0, y: barHeight - 1, width: bounds.width, height: 1)
        let closeWidth = max(60, ceil(closeButton.sizeThatFits(CGSize(width: 140, height: barHeight)).width) + 8)
        closeButton.frame = CGRect(x: max(0, bounds.width - closeWidth - 8), y: 0, width: closeWidth, height: barHeight - 1)
        hostLabel.frame = CGRect(x: 8, y: 0, width: max(0, closeButton.frame.minX - 16), height: barHeight - 1)
        webView.frame = CGRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
    }
}

/// Honest web-tile state: never leave a silent blank panel. Only the Reload button takes touches.
final class WebTileStatusView: UIView {
    private let glyph = UILabel()
    private let title = UILabel()
    private let detail = UILabel()
    let reload = UIButton(type: .system)
    var onReload: () -> Void = {}
    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        glyph.font = UIFont(name: BarGlyph.fontName, size: 34) ?? .monospacedSystemFont(ofSize: 34, weight: .regular)
        glyph.isHidden = true
        title.font = UIFont(name: "JetBrainsMonoNF-SemiBold", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .semibold)
        detail.font = UIFont(name: BarGlyph.fontName, size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        detail.numberOfLines = 0
        detail.textAlignment = .center
        title.textAlignment = .center
        title.numberOfLines = 0
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        config.background.cornerRadius = 0
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont(name: "JetBrainsMonoNF-SemiBold", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .semibold)
            return attributes
        }
        config.title = "Reload"
        reload.configuration = config
        reload.layer.borderWidth = ShellGeometry.borderWidth
        reload.layer.cornerRadius = 0
        reload.accessibilityIdentifier = "web-tile-reload"
        reload.addAction(UIAction { [weak self] _ in self?.onReload() }, for: .touchUpInside)
        // Nerd Font globes ink past their advance width; a square slot with centred text keeps the whole glyph.
        glyph.textAlignment = .center
        glyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([glyph.widthAnchor.constraint(equalToConstant: 56), glyph.heightAnchor.constraint(equalToConstant: 48)])
        let stack = UIStackView(arrangedSubviews: [glyph, title, detail, reload])
        stack.axis = .vertical
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
        ])
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError("Programmatic status view") }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit is UIButton ? hit : nil
    }
    func show(_ copy: WebFailureCopy) {
        show(copy.title, copy.detail)
        glyph.text = copy.glyph
        glyph.isHidden = false
    }
    func show(_ headline: String, _ message: String) {
        glyph.isHidden = true
        title.text = headline
        detail.text = message
        accessibilityLabel = headline + ". " + message
        isHidden = false
    }
    func clear() { isHidden = true }
    func applyTheme(_ theme: Theme) {
        backgroundColor = theme.bg
        title.textColor = theme.fg
        detail.textColor = theme.fgMuted
        glyph.textColor = theme.fgMuted
        reload.tintColor = theme.fg
        reload.configuration?.baseForegroundColor = theme.fg
        reload.backgroundColor = theme.bg
        reload.layer.borderColor = theme.fg.cgColor
    }
}

final class BrowserContainerView: UIView {
    let webView: TileWebView
    let status = WebTileStatusView()
    var retryURL: URL?
    var lastFailedErrorCode: Int?
    private var networkRecoveredObserver: NSObjectProtocol?
    private(set) var popupOverlays: [BrowserPopupOverlayView] = []
    var activeWebView: TileWebView { popupOverlays.last?.webView ?? webView }
    /// The view the user is looking at changed (a popup opened or closed).
    var onActiveChange: (TileWebView) -> Void = { _ in }
    /// Two-finger trackpad Back/Forward over this tile: every swipe but an Option one (Option switches workspaces).
    var historySwipeAllowed: (UIKeyModifierFlags) -> Bool = { !$0.contains(.alternate) }
    var onHistorySwipe: (WebHistorySwipeMachine.Output) -> Void = { _ in }
    private var swipeMachine = WebHistorySwipeMachine()
    private let swipeIndicator = HistorySwipeIndicator()
    private lazy var historyPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleHistoryPan(_:)))
        pan.name = "opad.web.historySwipe"
        pan.allowedScrollTypesMask = .continuous
        pan.allowedTouchTypes = []
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        return pan
    }()
    private var swipeActive = false
    /// The swipe in progress is a plain one (no Cmd): it obeys the page's sideways scrolling.
    private var swipePlain = false
    /// One-finger pull from the tile's left (Back) or right (Forward) edge on the touchscreen.
    private(set) lazy var edgePan: EdgePullRecognizer = {
        let pan = EdgePullRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.name = "opad.web.edgeHistory"
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.allowedScrollTypesMask = []
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        return pan
    }()
    private var edgeDirection: WebHistorySwipeMachine.Direction?
    /// Where the edge pull's finger came down. A pan's translation at `.began` leaves out UIKit's touch slop (~7 pt),
    /// so rebuilding the start from it put a touch 17 pt in at 24 pt, outside the band (Batch B g P1-1).
    private var edgeTouchDown: CGPoint?
    private var edgeTouchTime: TimeInterval?

    /// When the page last took a horizontal wheel event itself (inner scroller, map, canvas app): a two-finger
    /// workspace swipe starting around then is the page's.
    private(set) var lastSidewaysScroll: TimeInterval?

    func pageScrolledSideways() {
        let now = ProcessInfo.processInfo.systemUptime
        lastSidewaysScroll = now
        // A plain swipe the page scrolled with is the page's (carousels, wide tables, maps); Cmd says it is navigation.
        if swipeActive, swipePlain, swipeMachine.pageScrolled(now: now) { show(.init()) }
    }

    init(webView: TileWebView) {
        self.webView = webView
        super.init(frame: .zero)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = bounds
        addSubview(webView)
        status.frame = bounds
        status.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        status.onReload = { [weak self, weak webView] in
            guard let webView else { return }
            if webView.url != nil { webView.reload() } else if let last = self?.retryURL { webView.load(URLRequest(url: last)) }
        }
        addSubview(status)
        addSubview(swipeIndicator)
        addGestureRecognizer(historyPan)
        addGestureRecognizer(edgePan)
        networkRecoveredObserver = NotificationCenter.default.addObserver(
            forName: SystemTailscaleMonitor.networkRecoveredNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      let code = self.lastFailedErrorCode,
                      SystemTailscaleDetector.shouldAutoReloadWebError(code: code),
                      !self.webView.isLoading else { return }
                self.lastFailedErrorCode = nil
                self.status.clear()
                if self.webView.url != nil {
                    self.webView.reload()
                } else if let last = self.retryURL {
                    self.webView.load(URLRequest(url: last))
                }
            }
        }
    }

    deinit {
        if let networkRecoveredObserver {
            NotificationCenter.default.removeObserver(networkRecoveredObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic browser container") }

    @objc private func handleHistoryPan(_ pan: UIPanGestureRecognizer) {
        historySwipe(state: pan.state, translation: pan.translation(in: self), flags: pan.modifierFlags)
    }

    /// One trackpad sample of the two-finger history swipe (the pan's handler; tests drive it directly).
    /// - Returns: where it navigated, on the sample that fired.
    @discardableResult
    func historySwipe(state: UIGestureRecognizer.State, translation: CGPoint, flags: UIKeyModifierFlags) -> WebHistorySwipeMachine.Direction? {
        let web = activeWebView
        let now = ProcessInfo.processInfo.systemUptime
        switch state {
        case .began:
            swipeActive = historySwipeAllowed(flags)
            guard swipeActive else { swipeMachine.cancel(); return nil }
            swipePlain = !WorkspaceGestureController.isCommandHeld(flags)
            // Plain: a page that scrolls sideways scrolls first, and only a swipe from its edge navigates (Safari).
            // Cmd says it is navigation: no edge rule.
            var gate = TwoFingerSwipe.EdgeGate.open
            if swipePlain, (web as? TileWebView)?.isSideLocked != true {
                let scroll = web.scrollView
                gate = .scroll(offsetX: scroll.contentOffset.x, minX: -scroll.adjustedContentInset.left,
                               maxX: scroll.contentSize.width + scroll.adjustedContentInset.right - scroll.bounds.width)
            }
            swipeMachine.begin(now: now, atLeftEdge: gate.allowsPrevious, atRightEdge: gate.allowsNext,
                               canGoBack: web.canGoBack, canGoForward: web.canGoForward)
            show(swipeMachine.update(translation: translation))
        case .changed:
            guard swipeActive else { return nil }
            show(swipeMachine.update(translation: translation))
        case .ended:
            guard swipeActive else { return nil }
            swipeActive = false
            _ = swipeMachine.update(translation: translation)
            let output = swipeMachine.end(now: now)
            show(.init())
            switch output.fire {
            case .back?: web.goBack()
            case .forward?: web.goForward()
            case nil: break
            }
            if output.fire != nil { onHistorySwipe(output) }
            return output.fire
        default:
            swipeActive = false
            swipeMachine.cancel()
            show(.init())
        }
        return nil
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        let web = activeWebView
        let translation = pan.translation(in: self)
        switch pan.state {
        case .began:
            let start = edgeTouchDown ?? CGPoint(x: pan.location(in: self).x - translation.x, y: 0)
            edgeDirection = WebEdgePan.edge(x: start.x, width: bounds.width)
            if edgeDirection == .back && !web.canGoBack || edgeDirection == .forward && !web.canGoForward { edgeDirection = nil }
            let held = edgeTouchTime.map {
                WebEdgePan.held(downAt: $0, firstMoveAt: edgePan.firstMoveAt, now: ProcessInfo.processInfo.systemUptime)
            } ?? 0
            if !WebEdgePan.proceeds(heldFor: held, pageGesture: false) { edgeDirection = nil }
            fallthrough
        case .changed:
            guard let edge = edgeDirection else { return }
            // r2 P0-6: a selection, long-press or horizontal scroll inside the page wins; the pull steps aside.
            if !WebEdgePan.proceeds(heldFor: 0, pageGesture: pageGestureActive(in: web, toward: edge)) {
                edgeDirection = nil; show(.init()); return
            }
            let progress = WebEdgePan.progress(edge: edge, translation: edgeTravel(pan, translation))
            show(progress > 0.2 ? .init(indicator: edge, progress: progress) : .init())
        case .ended:
            defer { edgeDirection = nil; edgeTouchDown = nil; edgeTouchTime = nil; show(.init()) }
            guard let edge = edgeDirection, WebEdgePan.proceeds(heldFor: 0, pageGesture: pageGestureActive(in: web, toward: edge)),
                  WebEdgePan.fires(edge: edge, translation: edgeTravel(pan, translation), velocity: pan.velocity(in: self)) else { return }
            if edge == .back { web.goBack() } else { web.goForward() }
            onHistorySwipe(.init(fire: edge))
        default:
            edgeDirection = nil
            edgeTouchDown = nil
            show(.init())
        }
    }

    /// r2 P0-6: the page is doing something with this touch itself: a long-press (text selection, loupe, link preview)
    /// has begun, or a scroller that overflows sideways (the page zoomed in, or an inner `overflow-x` box) is being
    /// dragged and can still scroll the way the pull goes. A page already at that edge lets the pull through (Safari).
    private func pageGestureActive(in web: WKWebView, toward edge: WebHistorySwipeMachine.Direction) -> Bool {
        func scan(_ view: UIView) -> Bool {
            for g in view.gestureRecognizers ?? [] where g !== edgePan && (g.state == .began || g.state == .changed) {
                if Self.blocksPull(g) { return true }
                if let scroll = view as? UIScrollView, g === scroll.panGestureRecognizer, scroll.isDragging {
                    let minX = -scroll.adjustedContentInset.left
                    let maxX = scroll.contentSize.width - scroll.bounds.width + scroll.adjustedContentInset.right
                    // A pull from the left edge drags the content right: it scrolls while there is room to the left.
                    let locked = scroll === web.scrollView && (web as? TileWebView)?.isSideLocked == true
                    if !locked, maxX - minX > 1, edge == .back ? scroll.contentOffset.x > minX + 1 : scroll.contentOffset.x < maxX - 1 {
                        return true
                    }
                }
                // WebKit's text-selection drags and the loupe are their own recognizers on the content view.
                let name = NSStringFromClass(type(of: g))
                if name.localizedCaseInsensitiveContains("select") || name.localizedCaseInsensitiveContains("loupe") { return true }
            }
            return view.subviews.contains(where: scan)
        }
        return scan(web)
    }

    /// The whole pull, slop included: from the touch-down point when known.
    private func edgeTravel(_ pan: UIPanGestureRecognizer, _ translation: CGPoint) -> CGPoint {
        guard let down = edgeTouchDown else { return translation }
        let now = pan.location(in: self)
        return CGPoint(x: now.x - down.x, y: now.y - down.y)
    }

    private func show(_ output: WebHistorySwipeMachine.Output) {
        swipeIndicator.show(output, in: self)
    }

    /// UIKit updates the swipe chevron has made (tests).
    var indicatorUpdates: Int { swipeIndicator.updates }

    /// Whether a trackpad scroll starting with this motion may run the history swipe: a deliberate sideways start,
    /// no Option, and history to walk. Anything else stays the page's native scroll, untouched.
    func historySwipeMayBegin(translation: CGPoint, velocity: CGPoint, flags: UIKeyModifierFlags) -> Bool {
        let web = activeWebView
        return historySwipeAllowed(flags)
            && WebHistorySwipeMachine.mayBegin(translation: translation, velocity: velocity, canGoBack: web.canGoBack, canGoForward: web.canGoForward)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === historyPan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        return historySwipeMayBegin(translation: historyPan.translation(in: self), velocity: historyPan.velocity(in: self),
                                    flags: historyPan.modifierFlags)
    }

    @discardableResult
    func presentPopup(_ popup: TileWebView, initialURL: URL?, theme: Theme, onClose: @escaping (TileWebView) -> Void) -> BrowserPopupOverlayView {
        let overlay = BrowserPopupOverlayView(webView: popup, initialURL: initialURL, theme: theme) { [weak popup] in
            guard let popup else { return }
            onClose(popup)
        }
        overlay.frame = bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlay)
        popupOverlays.append(overlay)
        bringSubviewToFront(swipeIndicator)
        onActiveChange(activeWebView)
        return overlay
    }

    func dismissPopup(_ webView: WKWebView) {
        guard let index = popupOverlays.firstIndex(where: { $0.webView === webView }) else { return }
        let overlay = popupOverlays.remove(at: index)
        overlay.removeFromSuperview()
        onActiveChange(activeWebView)
    }

    /// Close every popup (typing a new address replaces what the tile shows).
    func dismissAllPopups() {
        for overlay in popupOverlays.reversed() { overlay.requestClose() }
    }

    func updatePopupHost(for webView: WKWebView) {
        popupOverlays.first(where: { $0.webView === webView })?.updateHost(for: webView.url)
    }

    func applyTheme(_ theme: Theme) {
        backgroundColor = theme.bg
        swipeIndicator.theme = theme
        status.applyTheme(theme)
        for overlay in popupOverlays {
            overlay.applyTheme(theme)
        }
    }
}

extension BrowserContainerView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // r2 P0-6: the edge pull never runs alongside a long-press (text selection, loupe, link preview).
        !(gestureRecognizer === edgePan && Self.blocksPull(other))
    }

    /// A long-press that means something (text selection, loupe, link preview); WebKit's Live Text one does not.
    static func blocksPull(_ g: UIGestureRecognizer) -> Bool {
        g is UILongPressGestureRecognizer && !WebEdgePan.isPassiveLongPress(className: NSStringFromClass(type(of: g)))
    }

    /// The edge pull only takes touches that land in the tile's edge band.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === edgePan else { return true }
        let point = touch.location(in: self)
        guard WebEdgePan.edge(x: point.x, width: bounds.width) != nil else { return false }
        if edgePan.state == .possible { edgeTouchDown = point; edgeTouchTime = touch.timestamp }
        return true
    }
}

/// Batch B r3 P0-2: the edge pull's pan, noting when the finger first moved, so the hold is touch-down to movement.
final class EdgePullRecognizer: UIPanGestureRecognizer {
    private var downPoint: CGPoint?
    private(set) var firstMoveAt: TimeInterval?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if downPoint == nil, let touch = touches.first { downPoint = touch.location(in: nil); firstMoveAt = nil }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if firstMoveAt == nil, let down = downPoint, let touch = touches.first {
            let point = touch.location(in: nil)
            if hypot(point.x - down.x, point.y - down.y) > WebEdgePan.moveSlop { firstMoveAt = touch.timestamp }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        downPoint = nil
        firstMoveAt = nil
    }
}

struct BrowserTile: UIViewRepresentable {
    /// A tile's first page: a web address, or a Game Vibes game from Documents, loaded with read access to
    /// Games/vibes only (its `../three.min.js` loads; Notes, keys and config never do). False when it is neither.
    @discardableResult
    static func startLoad(_ web: WKWebView, address: String?, documents: URL?) -> Bool {
        guard let address else { return false }
        if let documents, let page = GameVibes.playableURL(address, documents: documents) {
            // The fence goes up before the page loads; if WebKit can't build it, the game doesn't load at all.
            let controller = web.configuration.userContentController
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "opad-game-vibes", encodedContentRuleList: GameVibes.contentRules(documents: documents)
            ) { [weak web] list, _ in
                guard let web, let list else { return }
                controller.add(list)
                web.loadFileURL(page, allowingReadAccessTo: GameVibes.readAccessURL(documents: documents))
            }
            return true
        }
        guard let url = URL(string: address), ["https", "http"].contains(url.scheme) else { return false }
        web.load(URLRequest(url: url))
        return true
    }

    let surfaces: TileSurfaces
    let address: String?
    let preset: WebPreset?
    /// The tile the page belongs to (the web microphone tracker reports and focuses it).
    var tileID: UUID? = nil
    /// A throwaway store (nothing kept after the tile closes). Every other Web tile shares the persistent default
    /// store, so one sign-in covers all tiles and survives relaunches (`WebDataStorePolicy`).
    var ephemeral: Bool = false
    var dataStoreIdentifier: UUID? = nil
    /// A web app, not a browser tab: the page holds still sideways (`WebSideLock`).
    var webApp: Bool = false
    /// False while the tile sits on a non-active workspace; defers hiding the UIView container after
    /// the slide transition so WebKit drops compositor rasterization and throttles idle JS/RAF without cold reload.
    var shown: Bool = true
    var palette: Theme
    var focus: () -> Void
    var newTile: (String) -> Void
    /// G-k079e6d8f: custom schemes the page may hand over; such a link goes to `newTile`, which runs its handler.
    var urlHandlers: [URLHandlerSpec] = []
    var onFailure: (() -> Void)? = nil
    var onURL: (String) -> Void
    /// Whether a two-finger trackpad swipe over this tile walks its history: yes unless Option (a workspace switch).
    var historySwipeAllowed: (UIKeyModifierFlags) -> Bool = { !$0.contains(.alternate) }
    var notify: (String, NotificationKind) -> Void = { _, _ in }
    /// A page's `Notification` (the shim in `WebNotificationMessage.shimScript`) and the host that sent it.
    var onWebNotification: (WebNotificationMessage, String?) -> Void = { _, _ in }
    var onWebFilePick: WebFilePickerBridge.Handler = { _, _, reply in reply(["action": "cancel"]) }
    /// `opadFileCopy` and the origin (scheme, host, port) that posted it.
    var onWebFileCopy: (Any, WKSecurityOrigin) -> Void = { _, _ in }
    /// `opadFileDrag`, likewise, and the page that posted it (a popup's own when it is in front).
    var onWebFileDrag: (Any, WKSecurityOrigin, TileWebView) -> Void = { _, _, _ in }
    /// The shell's Documents: a Game Vibes page there (Documents/Games/vibes/<slug>/index.html) plays offline.
    var documents: URL? = nil
    class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        var parent: BrowserTile
        /// Last trusted click/key/touch in the page (system uptime); popups need one within the gesture window.
        var lastGesture: TimeInterval = -.infinity
        var recentGesture: Bool { ProcessInfo.processInfo.systemUptime - lastGesture < BrowserShield.gestureWindow }
        /// The address-bar load in flight skips the shield (typing doubleclick.net must not dead-end). Only that
        /// exact request: a page redirecting by script right after still meets the shield.
        var typedURL: URL?
        /// How the main-frame load in flight started; back/forward and reload keep WebKit's restored scroll position.
        var lastMainNavigation: WKNavigationType = .other
        /// Popups that opened as about:blank, with their opener's URL, until their first real navigation.
        var blankPopupOpeners: [ObjectIdentifier: URL?] = [:]
        /// Only main-frame clicks count: a click inside an ad iframe or overlay frame is not consent to a popup.
        lazy var gestureRelay = BrowserMessageRelay { [weak self] message in
            guard message.frameInfo.isMainFrame else { return }
            self?.lastGesture = ProcessInfo.processInfo.systemUptime
        }
        lazy var wheelRelay = BrowserMessageRelay { [weak self] message in
            guard let self, message.webView === self.container?.activeWebView else { return }
            self.container?.pageScrolledSideways()
        }
        /// R22j zj-N2/N3: the page has its own dialog, modal or select menu open (see BrowserPageHooks.escapeScript).
        lazy var escapeRelay = BrowserMessageRelay { [weak self] message in
            guard let self, message.webView === self.primaryWebView else { return }
            self.parent.surfaces.pageEscape = PageEscape(rawValue: message.body as? String ?? "") ?? .none
        }
        /// A page's `Notification` / `showNotification` (popups count as their opener's tile).
        /// Only the page's main frame, and only once the site is allowed (asked first, remembered per origin).
        lazy var notificationRelay = WebNotificationBridge { [weak self] parsed, host in
            self?.parent.onWebNotification(parsed, host)
        }
        lazy var filePickerRelay = WebFilePickerBridge { [weak self] req, source, reply in
            guard let self else { reply(["action": "cancel"]); return }
            self.parent.onWebFilePick(req, source, reply)
        }
        lazy var fileCopyRelay = BrowserMessageRelay { [weak self] message in
            guard message.frameInfo.isMainFrame else { return }
            self?.parent.onWebFileCopy(message.body, message.frameInfo.securityOrigin)
        }
        lazy var fileDragRelay = BrowserMessageRelay { [weak self] message in
            guard message.frameInfo.isMainFrame, let page = message.webView as? TileWebView else { return }
            self?.parent.onWebFileDrag(message.body, message.frameInfo.securityOrigin, page)
        }
        lazy var webMediaRecRelay = BrowserMessageRelay { message in
            WebMediaRecorderRouter.shared.receive(message.body)
        }
        lazy var pointerLockRelay = WebPointerLockBridge { [weak self] req, webView, frame in
            guard let self, webView === self.container?.activeWebView else {
                return ["locked": false, "reason": "inactive"]
            }
            if case .lock = req {
                self.parent.focus()
            }
            return WebPointerLockController.shared.handle(req, from: webView, frame: frame, tileID: self.parent.tileID)
        }
        /// A secondary click the page left alone (no `preventDefault()` on `contextmenu`): Omarchy's own popup menu.
        lazy var contextMenu: WebContextMenuPresenter = {
            let menu = WebContextMenuPresenter()
            menu.openInNewTile = { [weak self] url in self?.openHandled(url.absoluteString) }
            menu.userLoad = { [weak self] url in
                self?.lastGesture = ProcessInfo.processInfo.systemUptime
                self?.typedURL = url
            }
            return menu
        }()
        lazy var contextMenuRelay = BrowserMessageRelay { [weak self] message in
            guard let self, let web = message.webView,
                  !(WebPointerLockController.shared.isLocked && WebPointerLockController.shared.lockedWebView === web),
                  let hit = WebContextMenu.parse(message.body), let container = self.container else { return }
            self.contextMenu.show(hit, in: web, over: container, theme: self.parent.palette)
        }
        /// Apple's long-press and right-click menu never shows in a tile; a secondary click gets `contextMenu` instead.
        func webView(_ web: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                     completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
            completionHandler(nil)
        }
        /// R24i: a key the shell counted reached the page; a chord waiting on it may run.
        lazy var keyRelay = BrowserMessageRelay { message in
            NotificationCenter.default.post(name: ShellWindow.notesTypedNotification, object: message.webView)
        }
        lazy var hoverRelay = BrowserMessageRelay { [weak self] message in
            guard let self, message.webView === self.container?.activeWebView else { return }
            let href = message.body as? String ?? ""
            if self.parent.surfaces.chrome.hoverURL != href { self.parent.surfaces.chrome.hoverURL = href }
        }
        lazy var downloads: BrowserDownloads = {
            let downloads = BrowserDownloads()
            downloads.onFinish = { [weak self] name, ok in
                self?.parent.notify(ok ? "Downloaded \(name) to Files › Downloads" : "Download failed: \(name)", ok ? .confirmation : .warning)
            }
            return downloads
        }()
        private func shieldBlocked(_ reason: BrowserShield.Reason, _ url: URL?) {
            parent.surfaces.chrome.stats.popups += 1
            NSLog("OPad shield: blocked \(reason.rawValue) \(url?.host ?? "")")
        }
        /// Tracking parameters stripped from the navigation about to start; they count toward the next page.
        private var pendingParams = 0
        /// Which Shields state this tile's page scripts were installed for.
        var scriptsKey = ""
        /// WebKit reports each content-rule action to the navigation delegate (WKNavigationDelegatePrivate); count the
        /// loads the lists stopped so the shield shows real blocks, not just popups.
        @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
        func contentRuleList(_ web: WKWebView, identifier: String, performedAction action: NSObject, forURL url: URL) {
            guard action.responds(to: NSSelectorFromString("blockedLoad")),
                  (action.value(forKey: "blockedLoad") as? Bool) == true else { return }
            parent.surfaces.chrome.stats.ads += 1
        }
        /// Main-frame navigation in the tile: attach or detach the lists for that site and refresh page scripts.
        func applyShields(_ web: WKWebView, host: String?) {
            let controller = web.configuration.userContentController
            let on = ContentBlockerStore.shared.apply(to: controller, host: host)
            let key = ShieldsSettings.scriptKey()
            if key != scriptsKey {
                scriptsKey = key
                parent.reinstallScripts(on: controller)
            }
            if parent.surfaces.chrome.siteOn != on { parent.surfaces.chrome.siteOn = on }
        }
        weak var container: BrowserContainerView?
        weak var primaryWebView: TileWebView?
        var titleObservation: NSKeyValueObservation?
        var popupURLObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
        var themeID: String?
        var lastShown: Bool?
        var hideWorkItem: DispatchWorkItem?
        init(_ parent: BrowserTile) { self.parent = parent }
        deinit {
            hideWorkItem?.cancel()
            popupURLObservations.values.forEach { $0.invalidate() }
        }
        func syncVisibility(_ shown: Bool, container: BrowserContainerView) {
            guard lastShown != shown else { return }
            lastShown = shown
            hideWorkItem?.cancel()
            hideWorkItem = nil
            if shown {
                if container.isHidden { container.isHidden = false }
            } else {
                // Keep visible during the ~200 ms WorkspaceSlide exit animation, then hide so WebKit throttles.
                let work = DispatchWorkItem { [weak container, weak self] in
                    guard let self, self.lastShown == false, let container else { return }
                    container.isHidden = true
                }
                hideWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            }
        }

        private var lastSplit: (url: String, at: Date)?
        /// Cmd+Click / middle-click can reach WebKit twice (native navigation and the page-side fallback); one split per link.
        func openSplit(_ url: URL) { openHandled(url.absoluteString) }
        /// Hands a link to a new tile once (one click can reach both the navigation and the new-window delegate).
        func openHandled(_ raw: String) {
            if let last = lastSplit, last.url == raw, Date().timeIntervalSince(last.at) < 0.6 { return }
            lastSplit = (raw, Date())
            parent.newTile(raw)
        }
        /// Cmd held, or the middle (third) mouse button: open the link in an adjacent split Web tile.
        static func wantsSplit(_ action: WKNavigationAction) -> Bool {
            if #available(iOS 18.4, *) {
                return action.modifierFlags.contains(.command) || action.buttonNumber.contains(.button(3))
            }
            return false
        }

        func closePopup(_ webView: WKWebView) {
            guard webView !== primaryWebView else { return }
            popupURLObservations.removeValue(forKey: ObjectIdentifier(webView))?.invalidate()
            blankPopupOpeners.removeValue(forKey: ObjectIdentifier(webView))
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            (webView as? TileWebView)?.micTile = nil
            container?.dismissPopup(webView)
        }

        /// Main-frame navigations take the tile's layout mode: mobile below 768 pt, desktop above and for Google sign-in.
        /// The UA is part of the request already built, so a mismatch (entering or leaving Google sign-in on a narrow
        /// tile) cancels the GET and loads it again with the right UA.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                     decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            if action.targetFrame?.isMainFrame != false, let tile = web as? TileWebView, !action.shouldPerformDownload {
                let mode = WebLayoutPolicy.mode(forWidth: tile.bounds.width, host: action.request.url?.host)
                let ua = WebLayoutPolicy.userAgent(for: mode)
                let method = action.request.httpMethod?.uppercased() ?? "GET"
                if tile.customUserAgent != ua, method == "GET", let url = action.request.url,
                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    tile.customUserAgent = ua
                    decisionHandler(.cancel, preferences)
                    tile.load(action.request)
                    return
                }
                preferences.preferredContentMode = mode == .mobile ? .mobile : .desktop
                decidePolicy(web, for: action) { policy in
                    if policy == .allow {
                        tile.layoutMode = mode
                        // R22f n-N2: the next document starts zoomed, before its first paint.
                        if let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                            // R22g N2: a reload the app restores itself switches WebKit's stale history restore off.
                            let restore = action.navigationType == .reload ? tile.pendingScrollRestore : nil
                            BrowserZoom.installDocumentStart(BrowserZoom.stored(for: url), host: url.host, restore: restore, in: tile)
                        }
                    }
                    decisionHandler(policy, preferences)
                }
                return
            }
            decidePolicy(web, for: action) { decisionHandler($0, preferences) }
        }

        private func decidePolicy(_ web: WKWebView, for action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let command = Self.wantsSplit(action)
            // G-k079e6d8f: a configured custom scheme never navigates; it opens its Terminal tile beside this one, and
            // only for a click or key the user made (a page's script alone cannot start a command on a host).
            if let handled = URLHandlerPolicy.match(action.request.url?.absoluteString, handlers: parent.urlHandlers) {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated || recentGesture { openHandled(handled.url) }
                return
            }
            if action.shouldPerformDownload { decisionHandler(.download); return }
            if action.targetFrame?.isMainFrame != false { lastMainNavigation = action.navigationType }
            let linkActivated = action.navigationType == .linkActivated
            let gesture = linkActivated || recentGesture
            var typed = false
            if web === primaryWebView, let typedURL, action.targetFrame?.isMainFrame != false {
                // The typed load is the next main-frame action, so the exemption is spent on it either way.
                typed = BrowserShield.sameRequest(action.request.url, typedURL)
                self.typedURL = nil
            }
            if web !== primaryWebView && ContentBlockerRules.isEnabled() && BrowserShield.isPopupNetwork(action.request.url?.host) {
                decisionHandler(.cancel)
                shieldBlocked(.adNetwork, action.request.url)
                closePopup(web)
                return
            }
            if !typed, web === primaryWebView, ContentBlockerRules.isEnabled(), action.targetFrame?.isMainFrame != false {
                let source = action.sourceFrame as WKFrameInfo?
                let verdict = BrowserShield.navigation(url: action.request.url, current: web.url,
                                                       sourceHost: source?.securityOrigin.host,
                                                       sourceIsMainFrame: source?.isMainFrame ?? true, userGesture: gesture,
                                                       linkActivated: linkActivated)
                if case .block(let reason) = verdict {
                    decisionHandler(.cancel)
                    shieldBlocked(reason, action.request.url)
                    return
                }
            }
            if web !== primaryWebView {
                // Keep OAuth / scripted popup redirects inside the child popup so window.opener survives.
                guard let url = action.request.url else { decisionHandler(.cancel); return }
                let raw = url.absoluteString.lowercased()
                if raw == "about:blank" { decisionHandler(.allow); return }
                guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                    decisionHandler(.cancel)
                    return
                }
                if action.targetFrame?.isMainFrame != false,
                   let opener = blankPopupOpeners.removeValue(forKey: ObjectIdentifier(web)),
                   ContentBlockerRules.isEnabled(),
                   case .block(let reason) = BrowserShield.blankPopupTarget(
                       url: url, opener: opener,
                       allowedHosts: ShieldsSettings.popupAllowlist(),
                       openerExempt: !ShieldsSettings.isOn(for: opener?.host)
                   ) {
                    decisionHandler(.cancel)
                    shieldBlocked(reason, url)
                    if reason == .scriptedPopup { parent.surfaces.chrome.blockedPopup = url }
                    closePopup(web)
                    return
                }
                if action.navigationType == .linkActivated && command {
                    decisionHandler(.cancel)
                    openSplit(url)
                    return
                }
                decisionHandler(.allow)
                return
            }
            let decision = BrowserLinkPolicy.decide(url:action.request.url,current:web.url,
                newWindow:action.targetFrame == nil,mainFrame:action.targetFrame?.isMainFrame == true,
                userLink:action.navigationType == .linkActivated,commandClick:command,appTile:parent.preset != nil,
                home:BrowserLinkPolicy.home(parent.preset?.url),
                localGame:action.request.url.map { url in parent.documents.map { GameVibes.isPlayable(url, documents: $0) } ?? false } ?? false)
            if decision == .allow, action.targetFrame?.isMainFrame == true, let url = action.request.url {
                if action.navigationType != .reload, action.navigationType != .backForward,
                   (action.request.httpMethod ?? "GET") == "GET", ShieldsSettings.isOn(for: url.host),
                   let clean = TrackingParamStripper.strip(url) {
                    // Load the clean URL instead; it is our own load of an approved navigation, so the shield lets it by.
                    decisionHandler(.cancel)
                    pendingParams += TrackingParamStripper.removedCount(url, clean)
                    typedURL = clean
                    web.load(URLRequest(url: clean))
                    return
                }
                applyShields(web, host: url.host)
            }
            decisionHandler(decision == .allow ? .allow : .cancel)
            if decision == .openTile, let url = action.request.url { openSplit(url) }
        }
        func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let http = response.response as? HTTPURLResponse,
               http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true {
                decisionHandler(.download)
                return
            }
            decisionHandler(response.canShowMIMEType || !response.isForMainFrame ? .allow : .download)
        }
        func webView(_ web: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = downloads
        }
        func webView(_ web: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = downloads
        }
        /// Mic/camera for Hold-Space dictation and web apps: ask once per site, then remember. Main page and popups.
        func webView(_ web: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                     type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            WebMediaPrompter.shared.request(origin: origin, type: type, decisionHandler: decisionHandler)
        }
        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let handled = URLHandlerPolicy.match(action.request.url?.absoluteString, handlers: parent.urlHandlers) {
                if action.navigationType == .linkActivated || recentGesture { openHandled(handled.url) }
                return nil
            }
            if ContentBlockerRules.isEnabled() {
                let linkActivated = action.navigationType == .linkActivated
                if case .block(let reason) = BrowserShield.popup(url: action.request.url, opener: web.url,
                                                                 userGesture: linkActivated || recentGesture,
                                                                 linkActivated: linkActivated,
                                                                 allowedHosts: ShieldsSettings.popupAllowlist(),
                                                                 openerExempt: !ShieldsSettings.isOn(for: web.url?.host)) {
                    shieldBlocked(reason, action.request.url)
                    if reason == .scriptedPopup, let url = action.request.url { parent.surfaces.chrome.blockedPopup = url }
                    return nil
                }
            }
            let hasWindowFeatures = windowFeatures.width != nil || windowFeatures.height != nil
            if BrowserLinkPolicy.shouldOpenPopup(url: action.request.url, hasWindowFeatures: hasWindowFeatures) {
                guard let container else { return nil }
                let popupFrame = CGRect(
                    x: 0,
                    y: BrowserPopupOverlayView.barHeight,
                    width: container.bounds.width,
                    height: max(0, container.bounds.height - BrowserPopupOverlayView.barHeight)
                )
                let popup = TileWebView(frame: popupFrame, configuration: configuration)
                WebFullscreenExit.shared.register(popup)
                popup.micTile = (web as? TileWebView)?.micTile ?? parent.tileID
                let initial = action.request.url?.absoluteString ?? ""
                if initial.isEmpty || initial == "about:blank" { blankPopupOpeners[ObjectIdentifier(popup)] = web.url }
                popup.navigationDelegate = self
                popup.uiDelegate = self
                popup.isOpaque = false
                parent.applySurface(to: popup)
                popup.addGestureRecognizer(TileTouch { [weak self, weak popup] in
                    self?.parent.focus()
                    popup?.stripDescendantInputAssistantIfNeeded()
                    DispatchQueue.main.async { popup?.stripDescendantInputAssistantIfNeeded() }
                })
                let overlay = container.presentPopup(popup, initialURL: action.request.url, theme: parent.palette) { [weak self] closed in
                    self?.closePopup(closed)
                }
                popupURLObservations[ObjectIdentifier(popup)] = popup.observe(\.url, options: [.new]) { [weak overlay] webView, _ in
                    DispatchQueue.main.async {
                        overlay?.updateHost(for: webView.url)
                    }
                }
                return popup
            }
            let decision = BrowserLinkPolicy.decide(url:action.request.url,current:web.url,
                newWindow:true,mainFrame:true,userLink:false,commandClick:false)
            if decision == .openTile, let url = action.request.url { openSplit(url) }
            return nil
        }
        func webViewDidClose(_ webView: WKWebView) {
            closePopup(webView)
        }
        func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) {
            EditMenuQuiet.removeContextMenus(in: web)
            if web === primaryWebView { parent.surfaces.chrome.failedURL = nil }
            if web !== primaryWebView {
                container?.updatePopupHost(for: web)
            }
            if web === primaryWebView, parent.surfaces.chrome.blockedPopup != nil { parent.surfaces.chrome.blockedPopup = nil }
            if let tile = web as? TileWebView, web === primaryWebView,
               !WebModeReload.keepsRestore(afterCommitting: lastMainNavigation == .reload) {
                tile.pendingScrollRestore = nil
                tile.reloadSpot = nil
            }
            (web as? TileWebView)?.pageHasFixedViewportWidth = nil
            let zoom = BrowserZoom.stored(for: web.url)
            BrowserZoom.render(zoom, in: web)
            // The zoom changes the viewport while the new page commits; without this a typed address can open mid-page.
            if zoom != 1, web.url?.fragment == nil, web === primaryWebView,
               lastMainNavigation != .backForward, lastMainNavigation != .reload {
                BrowserZoom.scrollToTopForNewLoad(web)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak web] in
                    guard let web, !web.scrollView.isDragging, !web.scrollView.isDecelerating else { return }
                    BrowserZoom.scrollToTopForNewLoad(web)
                }
            }
            // A #fragment load lands on its anchor in the zoomed layout, not at the 100% offset (R23b P2-a).
            pendingFragmentScroll = zoom != 1 && web.url?.fragment?.isEmpty == false && web === primaryWebView &&
                lastMainNavigation != .backForward && lastMainNavigation != .reload
            if parent.surfaces.chrome.hoverURL != "" { parent.surfaces.chrome.hoverURL = "" }
        }
        private var loadGeneration = 0
        /// R22f P1-4: the "Connecting to…" timer of the load in flight; cancelled when a new load is issued or it ends.
        private var slowLoad: DispatchWorkItem?
        func loadIssued() {
            loadGeneration += 1
            slowLoad?.cancel(); slowLoad = nil
            cancelSettles()
            if primaryWebView?.reloadingAfterCrash != true { crashReload.reset() }
        }
        /// R22g N1: the settle passes of the last restore, dropped by any new navigation.
        private var settles: [DispatchWorkItem] = []
        func cancelSettles() {
            settles.forEach { $0.cancel() }
            settles.removeAll()
        }
        private func hostLabel(_ web: WKWebView, fallback: URL? = nil) -> String {
            (fallback ?? web.url)?.host ?? "page"
        }
        func webView(_ web: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            WebPointerLockController.shared.unlockIfWebView(web, reason: "navigation")
            guard web === primaryWebView else { return }
            container?.lastFailedErrorCode = nil
            // R22i s-N1: the document being left hands WebKit's scroll restoration back, even before its load.
            web.evaluateJavaScript(WebModeReload.handBackScript, completionHandler: nil)
            parent.surfaces.chrome.stats = ShieldStats(params: pendingParams)
            pendingParams = 0
            loadGeneration += 1
            cancelSettles()
            let generation = loadGeneration
            slowLoad?.cancel()
            let work = DispatchWorkItem { [weak self, weak web] in
                guard let self, let web, generation == self.loadGeneration, web.isLoading, web.estimatedProgress < 1,
                      let host = web.url?.host else { return }
                self.container?.status.show("Connecting to \(host)…", "Still waiting for a response. The host may be offline or the tunnel down.")
            }
            slowLoad = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
        }
        /// R22g Z-N1: one automatic reload per page; a page that keeps killing its web process gets the banner.
        private var crashReload = CrashReload()
        func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
            guard web === primaryWebView else { return }
            loadGeneration += 1
            cancelSettles()
            slowLoad?.cancel(); slowLoad = nil
            if crashReload.autoReloads(web.url, now: ProcessInfo.processInfo.systemUptime) {
                container?.status.show("Page process stopped", "iPadOS ended this tile's web content process. Reloading…")
                (web as? TileWebView)?.reloadAfterCrash()
            } else {
                // R22h Z-H2: WebKit drops `web.url` once the process is gone; the bar keeps the page's address (as for a
                // failed load) so the user sees which page stopped and ⌘L edits it.
                let last = web.url ?? parent.surfaces.chrome.url ?? parent.surfaces.chrome.failedURL
                container?.retryURL = last
                parent.surfaces.chrome.failedURL = last
                container?.status.show("Page stopped again", "iPadOS ended this page's web content process twice. Reload to try once more, or open another address.")
            }
        }
        private func fail(_ web: WKWebView, _ error: Error, url: URL?) {
            guard web === primaryWebView else { return }
            // R22j s-J1: a reload that failed or was cancelled (a 204 or download link mid-load) drops its spot, unless
            // another load is already under way (⌘R again cancels the last one; that reload carries its own spot).
            if let tile = web as? TileWebView, tile.pendingScrollRestore != nil {
                DispatchQueue.main.async { [weak tile] in if let tile, !tile.isLoading { tile.pendingScrollRestore = nil } }
            }
            let code = (error as NSError).code
            // 102 = a download or other policy hand-off interrupted the load; the page is still fine.
            if code == NSURLErrorCancelled || ((error as NSError).domain == "WebKitErrorDomain" && code == 102) { return }
            loadGeneration += 1
            slowLoad?.cancel(); slowLoad = nil
            container?.retryURL = url ?? web.url
            container?.lastFailedErrorCode = code
            parent.surfaces.chrome.failedURL = url ?? web.url
            container?.status.show(WebFailureCopy.forError(code: code, host: hostLabel(web, fallback: url), description: error.localizedDescription))
            parent.onFailure?()
        }
        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(web, error, url: (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL)
        }
        func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(web, error, url: web.url)
        }
        /// A page that loaded but painted nothing (e.g. a SPA stuck on an unauthenticated 401) must say so.
        private func checkBlank(_ web: WKWebView, attempt: Int, generation: Int) {
            guard generation == loadGeneration, web.url?.scheme?.hasPrefix("http") == true else { return }
            let js = BlankPageCheck.script
            web.evaluateJavaScript(js) { [weak self, weak web] result, _ in
                guard let self, let web, generation == self.loadGeneration else { return }
                let weight = (result as? Int) ?? 0
                if weight > 0 { self.container?.status.clear(); return }
                if attempt < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak web] in
                        guard let self, let web else { return }
                        self.checkBlank(web, attempt: attempt + 1, generation: generation)
                    }
                } else {
                    self.container?.status.show("\(self.hostLabel(web)) rendered nothing", "The page loaded but has no visible content. It may need sign-in or its backend is unreachable.")
                }
            }
        }
        private var pendingFragmentScroll = false
        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            let storedZoom = BrowserZoom.stored(for: web.url)
            BrowserZoom.render(storedZoom, in: web)
            if let tile = web as? TileWebView {
                let fallbackBG = parent.palette.bg
                tile.probeSurfaceMetadata(fallback: fallbackBG)
                tile.schedulePostHydrationSurfaceProbe(fallback: fallbackBG)
            }
            (web as? TileWebView)?.reloadSpot = nil
            if let tile = web as? TileWebView, let scroll = tile.pendingScrollRestore {
                tile.pendingScrollRestore = nil
                let scrollView = web.scrollView
                guard WebModeReload.restoresAtFinish(tracking: scrollView.isTracking, dragging: scrollView.isDragging,
                                                     decelerating: scrollView.isDecelerating) else { return finishLoad(web) }
                // R22f P1-1: the restore arms a hold against WebKit's stale history jump (33-50 ms later), and the settle
                // passes repair whatever still moved it, unless the user has touched the page since (finger, key, wheel).
                // R22g N1: bound to this load and this history item; a back/forward inside the window drops them.
                let generation = loadGeneration
                let item = web.backForwardList.currentItem
                cancelSettles()
                web.evaluateJavaScript(WebModeReload.restoreReportingScript(scrollX: scroll.x, scrollY: scroll.y, token: generation)) { [weak self] result, _ in
                    // R22h S-1 / S-2: the user scrolled while it loaded, or the page places itself: no settles either.
                    guard let self, generation == self.loadGeneration, !WebModeReload.restoreSkipped(result) else { return }
                    for delay in WebModeReload.settleDelays {
                        let work = DispatchWorkItem { [weak self, weak web] in
                            guard let self, let web,
                                  WebModeReload.settleApplies(generation: generation, current: self.loadGeneration,
                                                              itemUnchanged: web.backForwardList.currentItem === item),
                                  WebModeReload.restoresAtFinish(tracking: web.scrollView.isTracking, dragging: web.scrollView.isDragging,
                                                                 decelerating: web.scrollView.isDecelerating) else { return }
                            web.evaluateJavaScript(WebModeReload.settleScript(scrollX: scroll.x, scrollY: scroll.y, token: generation))
                        }
                        self.settles.append(work)
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                    }
                }
            }
            finishLoad(web)
        }
        private func finishLoad(_ web: WKWebView) {
            if web === primaryWebView, pendingFragmentScroll {
                pendingFragmentScroll = false
                BrowserZoom.scrollToFragment(web)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak web] in
                    guard let web, !web.scrollView.isDragging, !web.scrollView.isDecelerating else { return }
                    BrowserZoom.scrollToFragment(web)
                }
            }
            if web !== primaryWebView {
                container?.updatePopupHost(for: web)
                return
            }
            slowLoad?.cancel(); slowLoad = nil
            container?.status.clear()
            parent.onURL(web.url?.absoluteString ?? "")
            let generation = loadGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak web] in
                guard let self, let web else { return }
                self.checkBlank(web, attempt: 0, generation: generation)
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    /// Safari's safe-browsing warning for known phishing and malware sites, and HTTPS for hosts known to support it.
    static func applySafety(to config: WKWebViewConfiguration) {
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        config.upgradeKnownHostsToHTTPS = true
    }
    func makeUIView(context: Context) -> BrowserContainerView {
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        // WebKit's own popup blocker: window.open needs a user gesture. BrowserShield then vets what remains.
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = true
        Self.applySafety(to: config)
        config.userContentController.add(surfaces.console,contentWorld:WebConsole.world,name:"opadConsole")
        config.userContentController.add(context.coordinator.gestureRelay,contentWorld:WebConsole.world,name:BrowserPageHooks.gestureHandler)
        config.userContentController.add(context.coordinator.hoverRelay,contentWorld:WebConsole.world,name:BrowserPageHooks.hoverHandler)
        config.userContentController.add(context.coordinator.wheelRelay,contentWorld:WebConsole.world,name:BrowserPageHooks.wheelHandler)
        config.userContentController.add(context.coordinator.keyRelay,contentWorld:WebConsole.world,name:BrowserPageHooks.keyHandler)
        config.userContentController.add(context.coordinator.escapeRelay,contentWorld:WebConsole.world,name:BrowserPageHooks.escapeHandler)
        config.userContentController.add(context.coordinator.contextMenuRelay,contentWorld:WebConsole.world,name:WebContextMenu.handlerName)
        // The page's own world: the shim replaces the page's `window.Notification`, so it posts from there.
        config.userContentController.addScriptMessageHandler(context.coordinator.notificationRelay,contentWorld:.page,
                                                             name:WebNotificationMessage.handlerName)
        config.userContentController.addScriptMessageHandler(context.coordinator.filePickerRelay, contentWorld: .page,
                                                             name: WebFilePicker.handlerName)
        config.userContentController.add(context.coordinator.fileCopyRelay, contentWorld: .page, name: WebFilePicker.copyHandlerName)
        config.userContentController.add(context.coordinator.fileDragRelay, contentWorld: .page, name: WebFilePicker.dragHandlerName)
        config.userContentController.addScriptMessageHandler(context.coordinator.pointerLockRelay, contentWorld: .page,
                                                             name: WebPointerLock.handlerName)
        config.userContentController.add(context.coordinator.webMediaRecRelay, contentWorld: .page,
                                         name: WebMediaRecorder.handlerName)
        installScripts(on: config.userContentController)
        context.coordinator.scriptsKey = ShieldsSettings.scriptKey()
        if let storeID = dataStoreIdentifier {
            if #available(iOS 17.0, *) {
                config.websiteDataStore = WKWebsiteDataStore(forIdentifier: storeID)
            } else {
                config.websiteDataStore = .nonPersistent()
            }
        } else {
            switch WebDataStorePolicy.store(ephemeral: ephemeral) {
            case .shared: config.websiteDataStore = .default()
            case .ephemeral: config.websiteDataStore = .nonPersistent()
            }
        }
        let web = TileWebView(frame:.zero,configuration: config)
        web.holdsSideAsApp = webApp
        let container = BrowserContainerView(webView: web)
        surfaces.web = web
        surfaces.browserContainer = container
        context.coordinator.container = container
        context.coordinator.primaryWebView = web
        web.onLoadIssued = { [weak coordinator = context.coordinator] in coordinator?.loadIssued() }
        WebFullscreenExit.shared.register(web)
        web.micTile = tileID
        surfaces.userGesture = { [weak coordinator = context.coordinator] typedURL in
            coordinator?.lastGesture = ProcessInfo.processInfo.systemUptime
            if let typedURL { coordinator?.typedURL = typedURL }
        }
        surfaces.chrome.openBlockedPopup = { [weak coordinator = context.coordinator] url in coordinator?.openSplit(url) }
        // Gestures come from the page's main frame only (BrowserPageHooks), so a tap on an ad iframe doesn't count.
        web.addGestureRecognizer(TileTouch { [weak coordinator = context.coordinator, weak web] in
            coordinator?.parent.focus()
            web?.stripDescendantInputAssistantIfNeeded()
            DispatchQueue.main.async { web?.stripDescendantInputAssistantIfNeeded() }
        })
        context.coordinator.titleObservation = web.observe(\.title, options:[.new]) { [weak coordinator = context.coordinator] web, _ in
            // WebKit can publish the document title after reporting didFinish.
            DispatchQueue.main.async { coordinator?.parent.onURL(web.url?.absoluteString ?? "") }
        }
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        // WebKit's own swipe would fight the shell: plain two fingers switch workspaces. Back/Forward is Cmd + two
        // fingers on the trackpad, a one-finger pull from the tile's edge on the touchscreen, or Cmd+[ / Cmd+].
        web.allowsBackForwardNavigationGestures = false
        web.isOpaque = true
        applySurface(to: web)
        container.applyTheme(palette)
        context.coordinator.themeID = palette.id
        let chrome = surfaces.chrome
        chrome.observe(web)
        container.onActiveChange = { [weak chrome] active in chrome?.observe(active) }
        container.historySwipeAllowed = { [weak coordinator = context.coordinator] flags in coordinator?.parent.historySwipeAllowed(flags) ?? false }
        let address = address
        let home = home
        let documents = documents
        // Attach the shield before the first request so the opening page is filtered too.
        ContentBlockerStore.shared.attach(to: config.userContentController) { [weak web] in
            // The wait can outlast a page the user (or a link) already started; never replace it with the opening page.
            // The first load also waits for the one-time legacy cookie copy, so a web app opens signed in.
            WebStoreMigration.shared.whenReady { [weak web] in
                guard let web, web.url == nil, !web.isLoading else { return }
                if !Self.startLoad(web, address: address, documents: documents) { web.loadHTMLString(home, baseURL: nil) }
            }
        }
        return container
    }
    static func dismantleUIView(_ container: BrowserContainerView, coordinator: Coordinator) {
        let views = [container.webView] + container.popupOverlays.map(\.webView)
        for web in views {
            WebPointerLockController.shared.unlockIfWebView(web, reason: "dismantle")
            web.cancelPendingLayoutWork()
            web.micTile = nil
            web.stopLoading()
            web.pauseAllMediaPlayback()
            web.navigationDelegate = nil
            web.uiDelegate = nil
        }
    }
    func updateUIView(_ container: BrowserContainerView, context: Context) {
        let view = container.webView
        context.coordinator.parent = self
        view.holdsSideAsApp = webApp
        context.coordinator.syncVisibility(shown, container: container)
        guard context.coordinator.themeID != palette.id else { return }
        context.coordinator.themeID = palette.id
        applySurface(to: view)
        container.applyTheme(palette)
        for overlay in container.popupOverlays {
            applySurface(to: overlay.webView)
        }
        let controller = view.configuration.userContentController
        // This configuration belongs to this tile. Restore its link hook with the new theme hook.
        reinstallScripts(on: controller)
        view.evaluateJavaScript(themeScript, in: nil, in: WebConsole.world) { _ in }
        // The start page bakes the theme's colours in; repaint it so a light theme never sits on the old dark page.
        if Self.showsStartPage(view.url), !view.isLoading { view.loadHTMLString(home, baseURL: nil) }
    }
    /// The start page is loaded with no base URL, so WebKit reports it as about:blank (or no URL before the first load).
    static func showsStartPage(_ url: URL?) -> Bool { url == nil || url?.absoluteString == "about:blank" }
    private func applySurface(to web: WKWebView) {
        let effective = (web as? TileWebView)?.syncedPageBackgroundColor ?? palette.bg
        web.backgroundColor = effective
        web.scrollView.panGestureRecognizer.allowedScrollTypesMask = [.continuous, .discrete]
        web.scrollView.backgroundColor = effective
        web.underPageBackgroundColor = effective
        web.superview?.backgroundColor = effective
        web.overrideUserInterfaceStyle = palette.isLight ? .light : .dark
    }
    private var consoleToken: String { "__opad_" + String(surfaces.console.hashValue, radix: 36).replacingOccurrences(of: "-", with: "n") }
    func reinstallScripts(on controller: WKUserContentController) {
        controller.removeAllUserScripts()
        installScripts(on: controller)
    }
    private func installScripts(on controller: WKUserContentController) {
        if ShieldsSettings.isOn(for: "www.youtube.com") {
            // YouTube's ads ride inside the player JSON; prune them in the page world before the player reads it.
            controller.addUserScript(WKUserScript(source:ShieldScriptlets.youTube,injectionTime:.atDocumentStart,
                                                  forMainFrameOnly:false,in:.page))
        }
        controller.addUserScript(WKUserScript(source:WebConsole.script(token:consoleToken),injectionTime:.atDocumentStart,forMainFrameOnly:true,in:.page))
        controller.addUserScript(WKUserScript(source:WebConsole.relayScript(token:consoleToken),injectionTime:.atDocumentStart,forMainFrameOnly:true,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:WebPasteBridge.nativePasteTrackerScript,injectionTime:.atDocumentStart,forMainFrameOnly:false))
        controller.addUserScript(WKUserScript(source:WebNotificationMessage.shimScript(initialPermissions: WebNotificationPermissionStore.shared.initialPageStates()),injectionTime:.atDocumentStart,forMainFrameOnly:true,in:.page))
        controller.addUserScript(WKUserScript(source: WebFilePicker.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(source: WebPointerLock.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(source: WebMediaRecorder.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(source: CloudGamingPWAShim.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(source:themeScript,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:true,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:BrowserPageHooks.gestureScript,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:true,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:BrowserPageHooks.wheelScript,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:false,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:BrowserPageHooks.keyScript,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:false,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:BrowserPageHooks.escapeScript,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:true,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:WebContextMenu.script,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:false,in:WebConsole.world))
        if ContentBlockerRules.isEnabled() {
            controller.addUserScript(WKUserScript(source:ShieldsSettings.gate(BrowserPageHooks.adCollapseScript),injectionTime:.atDocumentEnd,
                                                  forMainFrameOnly:true,in:WebConsole.world))
        }
        controller.addUserScript(WKUserScript(source:BrowserPageHooks.hoverScript,injectionTime:.atDocumentEnd,
                                              forMainFrameOnly:true,in:WebConsole.world))
        controller.addUserScript(WKUserScript(source:WebModeReload.editTrackerScript,injectionTime:.atDocumentStart,
                                              forMainFrameOnly:true,in:WebConsole.world))
        // Middle-click a link: the page sees `auxclick` button 1; route it through the new-window path into a split.
        controller.addUserScript(WKUserScript(source: """
            document.addEventListener('auxclick', function(event) {
                const link = event.button === 1 && event.target.closest && event.target.closest('a[href]');
                if (link && !event.defaultPrevented) {
                    event.preventDefault();
                    window.open(link.href, '_blank');
                }
            }, true);
            """, injectionTime:.atDocumentEnd,forMainFrameOnly:false))
        if #unavailable(iOS 18.4) {
            // Before WebKit exposed modifierFlags, let its standard new-window callback carry Cmd-clicks.
            controller.addUserScript(WKUserScript(source: """
                document.addEventListener('click', function(event) {
                    const link = event.target.closest && event.target.closest('a[href]');
                    if (event.metaKey && link && !event.defaultPrevented) {
                        event.preventDefault();
                        window.open(link.href, '_blank');
                    }
                }, true);
                """, injectionTime:.atDocumentEnd,forMainFrameOnly:false))
        }
    }
    private var themeScript: String {
        let background = String(format:"#%06x",palette.palette.values["background"]!)
        let foreground = String(format:"#%06x",palette.palette.values["foreground"]!)
        let scheme = palette.isLight ? "light" : "dark"
        // A low-priority cascade layer supplies defaults while preserving the author's CSS.
        return """
        (() => {
          const root = document.documentElement;
          if (!root) return;
          const style = globalThis.__opadStyle || document.createElement("style");
          globalThis.__opadStyle = style;
          const themed = "@layer opad-defaults { :where(html) { color-scheme: \(scheme); background-color: \(background); } }";
          // A page that keeps its own look still needs an opaque canvas: the web view is transparent over the theme colour,
          // so an unpainted html would show dark behind the page's dark text (text.npr.org, Hacker News margins). Canvas
          // follows the page's own color-scheme (white unless it opts into dark).
          const ownLook = "@layer opad-defaults { :where(html) { background-color: Canvas; } }";
          // A theme change re-runs this script; keep the page's own look if it was already decided.
          // A page that paints html or body itself needs no Canvas: a Canvas html would stop the body's colour propagating to the
          // whole viewport and leave a band below short pages.
          style.textContent = globalThis.__opadOwnLook === "canvas" ? ownLook : globalThis.__opadOwnLook ? "" : themed;
          if (!style.isConnected) root.prepend(style);
          // Pages that colour their own body (light sites) get the page's look: a dark html behind a light body is a frame.
          if (!globalThis.__opadThemeWatch) {
            globalThis.__opadThemeWatch = true;
            // Measure the page with our defaults switched off: a site that paints html or body itself, or declares its
            // own color-scheme, keeps its look (a white html with our dark scheme renders white-on-white text).
            const painted = (el) => {
              if (!el) return false;
              const bg = getComputedStyle(el).backgroundColor || "";
              return bg !== "" && bg !== "transparent" && !/rgba\\(.*,\\s*0(\\.0+)?\\)$/.test(bg);
            };
            const decide = () => {
              if (!style.isConnected || !document.body) return;
              style.media = "not all";
              const bare = !painted(root) && !painted(document.body);
              const own = !bare
                || (getComputedStyle(root).colorScheme || "normal") !== "normal"
                || !!document.querySelector('meta[name="color-scheme"]')
                // Any author styling (linked or inline stylesheet, bgcolor/text attributes) means the page designed its own
                // look, even when it never paints html or body (Hacker News, text.npr.org).
                || Array.from(document.styleSheets).some((sheet) => sheet.ownerNode !== style)
                || !!document.querySelector('[bgcolor],body[text],body[link]');
              style.media = "";
              if (own) {
                globalThis.__opadOwnLook = bare ? "canvas" : "painted";
                style.textContent = bare ? ownLook : "";
              }
            };
            document.addEventListener("DOMContentLoaded", decide);
            window.addEventListener("load", () => { decide(); setTimeout(decide, 600); });
          }
          if (location.href === "about:blank") {
            root.style.colorScheme = "\(scheme)";
            if (document.body) document.body.style.color = "\(foreground)";
          }
        })()
        """
    }
    var home: String {
        let ink = String(format: "#%06x", palette.palette.values["foreground"]!)
        let bg = String(format: "#%06x", palette.palette.values["background"]!)
        return """
        <meta name="viewport" content="width=device-width,initial-scale=1"><style>
        :root{color-scheme:\(palette.isLight ? "light" : "dark")}body{background:\(bg);color:\(ink);font:13px ui-monospace,monospace;margin:8%}
        small{letter-spacing:.1em}h1{font-size:24px;font-weight:500}p{line-height:1.7}
        </style><small>LOCAL PAGE</small><h1>Browser workspace</h1><p>Open another browser tile with your leader + B (Option+B by default).<br>Press ⌘L to edit this tile’s address.</p>
        """
    }
}
