import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Sharp Omarchy-styled pairing and control modal for OPad Wing (`panel == "OPad Wing"`),
/// reachable via Omarchy Menu -> Setup -> OPad Wing or Settings -> OPad Wing.
struct WingPairingPanel: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var host: WingHostController
    @State private var copiedNotice = false
    @State private var showManualQR = false
    @State private var autoHostEnabled = WingHostController.isAutoHostEnabled

    private var t: Theme { wm.theme }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                statusHeader
                arrangementRow
                if host.isConnected {
                    connectedControls
                } else {
                    autoPairCard
                }
                interfacesCard
                if !host.discoveredPeers.isEmpty {
                    discoveredPeersCard
                }
                if let err = host.lastError, !err.isEmpty {
                    Text(err)
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(t.err))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(t.bg))
        .foregroundStyle(Color(t.fg))
        .font(StockAppearance.font(size: 12))
        .buttonStyle(SharpButtonStyle(theme: t))
        .onAppear {
            host.refreshInterfaces()
            autoHostEnabled = WingHostController.isAutoHostEnabled
            if !host.isHosting && !host.isConnected {
                host.startHosting(autoAcceptTrusted: true)
            }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(host.isConnected
                     ? "Connected · \(host.connectedPeerName ?? "Wing Display")"
                     : (host.isHosting ? "Auto-pair active on USB-C & Tailscale · Waiting for Fold…" : "Stopped"))
                    .font(StockAppearance.font(size: 13))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color(host.isConnected ? t.ok : t.fg))
                HStack(spacing: 8) {
                    Text("Monitor 1: iPad")
                        .foregroundStyle(Color(host.activeMonitor == .host ? t.accent : t.fgMuted))
                    Text("·")
                        .foregroundStyle(Color(t.fgMuted))
                    Text("Monitor 2: Wing")
                        .foregroundStyle(Color(host.activeMonitor == .wing ? t.accent : t.fgMuted))
                    if let rtt = host.rttMs {
                        Text(String(format: "· %.1f ms", rtt))
                            .foregroundStyle(Color(t.ok))
                    }
                }
                .font(StockAppearance.font(size: 11))
            }
            Spacer()
            if !host.isHosting && !host.isConnected {
                Button("Start Hosting") {
                    host.startHosting(autoAcceptTrusted: true)
                }
            } else {
                Button(host.isConnected ? "Disconnect" : "Stop") {
                    host.stopHosting()
                }
            }
        }
        .padding(10)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(host.isConnected ? t.ok : t.borderInactive), lineWidth: 1))
    }

    private var arrangementRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("DISPLAY LAYOUT (LIVE SYNC)")
                .font(StockAppearance.font(size: 10))
                .foregroundStyle(Color(t.fgMuted))
            deskDiagram
            HStack(spacing: 8) {
                sideButton(title: "← Wing on Left", side: .wingOnLeft)
                sideButton(title: "Wing on Right →", side: .wingOnRight)
            }
            HStack(spacing: 8) {
                alignButton(title: "Top", value: -1.0)
                alignButton(title: "Center", value: 0.0)
                alignButton(title: "Bottom", value: 1.0)
            }
            Toggle("Map Cmd → Ctrl for editing shortcuts on Wing", isOn: $host.mapCommandToControl)
                .toggleStyle(SharpToggleStyle(theme: t))
                .font(StockAppearance.font(size: 11))
        }
    }

    private var deskDiagram: some View {
        let wingAlignment: Alignment = {
            if host.verticalAlign <= -0.35 { return .top }
            if host.verticalAlign >= 0.35 { return .bottom }
            return .center
        }()
        let hostActive = host.activeMonitor == .host
        let wingActive = host.isConnected && host.activeMonitor == .wing
        return HStack(spacing: 4) {
            if host.arrangement == .wingOnLeft {
                wingDiagramBox(active: wingActive, alignment: wingAlignment)
                hostDiagramBox(active: hostActive)
            } else {
                hostDiagramBox(active: hostActive)
                wingDiagramBox(active: wingActive, alignment: wingAlignment)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
        .accessibilityIdentifier("wing-desk-diagram")
    }

    private func hostDiagramBox(active: Bool) -> some View {
        VStack(spacing: 2) {
            Text("1 · iPad")
                .font(StockAppearance.font(size: 10))
                .fontWeight(.semibold)
            Text("Host")
                .font(StockAppearance.font(size: 9))
                .foregroundStyle(Color(t.fgMuted))
        }
        .frame(width: 96, height: 64)
        .background(Color(t.bg))
        .overlay(Rectangle().strokeBorder(Color(active ? t.accent : t.borderInactive), lineWidth: active ? 2 : 1))
    }

    private func wingDiagramBox(active: Bool, alignment: Alignment) -> some View {
        ZStack(alignment: alignment) {
            Color.clear.frame(width: 68, height: 64)
            VStack(spacing: 1) {
                Text("2 · Wing")
                    .font(StockAppearance.font(size: 9))
                    .fontWeight(.semibold)
                Text(host.isConnected ? "Live" : "Ready")
                    .font(StockAppearance.font(size: 8))
                    .foregroundStyle(Color(host.isConnected ? t.ok : t.fgMuted))
            }
            .frame(width: 68, height: 42)
            .background(Color(t.bg))
            .overlay(Rectangle().strokeBorder(Color(active ? t.accent : (host.isConnected ? t.ok : t.borderInactive)), lineWidth: active ? 2 : 1))
        }
    }

    private func alignButton(title: String, value: Double) -> some View {
        let selected = abs(host.verticalAlign - value) < 0.35
        return Button {
            host.setLayout(side: nil, verticalAlign: value)
        } label: {
            Text(title)
                .font(StockAppearance.font(size: 11))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(Color(selected ? t.accent : t.surface))
                .foregroundStyle(Color(selected ? t.bg : t.fg))
                .overlay(Rectangle().strokeBorder(Color(selected ? t.accent : t.borderInactive), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func sideButton(title: String, side: WingArrangement) -> some View {
        let selected = host.arrangement == side
        return Button {
            host.setArrangement(side)
        } label: {
            Text(title)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color(selected ? t.accent : t.surface))
                .foregroundStyle(Color(selected ? t.bg : t.fg))
                .overlay(Rectangle().strokeBorder(Color(selected ? t.accent : t.borderInactive), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var autoPairCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Zero-Ceremony Auto-Pairing")
                        .fontWeight(.semibold)
                    Text("Fold connects automatically over USB-C tether, private Tailscale (100.64.0.0/10), or agent Control API (`opad-ctl wing pair`) — zero QR scans or PINs.")
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(t.fgMuted))
                }
            }
            Toggle("Auto-host OPad Wing on launch", isOn: Binding(
                get: { autoHostEnabled },
                set: { next in
                    autoHostEnabled = next
                    WingHostController.isAutoHostEnabled = next
                    if next && !host.isHosting {
                        host.startHosting(autoAcceptTrusted: true)
                    }
                }
            ))
            .toggleStyle(SharpToggleStyle(theme: t))

            HStack(spacing: 8) {
                Button(showManualQR ? "Hide Manual QR" : "Manual QR (Public Wi-Fi)") {
                    showManualQR.toggle()
                }
                Text("TCP :\(host.session.defaults.tcpPort) · UDP :\(host.session.defaults.udpPort)")
                    .font(StockAppearance.font(size: 10))
                    .foregroundStyle(Color(t.fgMuted))
            }

            if showManualQR {
                HStack(alignment: .top, spacing: 14) {
                    if let uri = host.pairingURI, let qr = WingQRCodeRenderer.image(for: uri) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 136, height: 136)
                            .padding(6)
                            .background(Color.white)
                            .overlay(Rectangle().strokeBorder(Color(t.accent), lineWidth: 1))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Fallback for untrusted public Wi-Fi")
                            .fontWeight(.semibold)
                        if let code = host.confirmCode {
                            HStack(spacing: 6) {
                                Text("CONFIRM CODE")
                                    .font(StockAppearance.font(size: 10))
                                    .foregroundStyle(Color(t.fgMuted))
                                Text(code)
                                    .font(StockAppearance.font(size: 15))
                                    .fontWeight(.bold)
                                    .foregroundStyle(Color(t.accent))
                            }
                        }
                        HStack(spacing: 8) {
                            Button(copiedNotice ? "Copied" : "Copy Pair URI") {
                                if let uri = host.pairingURI {
                                    UIPasteboard.general.string = uri
                                    copiedNotice = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedNotice = false }
                                }
                            }
                            .disabled(host.pairingURI == nil)
                            Button("Rotate Code") {
                                host.startHosting(rotateSecret: true, autoAcceptTrusted: true)
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(10)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
    }

    private var connectedControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("LIVE DUAL-MONITOR CONTROLS")
                .font(StockAppearance.font(size: 10))
                .foregroundStyle(Color(t.fgMuted))
            HStack(spacing: 8) {
                Button("Sync Theme") {
                    host.syncTheme(wm.theme)
                }
                Button("Throw Active Pane") {
                    wm.throwFocusedPaneToWing()
                }
                Button("Recall Cursor") {
                    host.recallToHost(reason: .superMonitorSwitch, toast: "Cursor returned to iPad")
                }
            }
            Text("Slide cursor past the \(host.arrangement == .wingOnRight ? "right" : "left") edge · Super+←/→ focus · Ctrl+Opt+Shift+Esc panic recall · Tap iPad screen to recall.")
                .font(StockAppearance.font(size: 10))
                .foregroundStyle(Color(t.fgMuted))
        }
        .padding(10)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(t.ok), lineWidth: 1))
    }

    private var interfacesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("OFFLINE-FIRST LINKS")
                    .font(StockAppearance.font(size: 10))
                    .foregroundStyle(Color(t.fgMuted))
                Spacer()
                Button("Refresh") {
                    host.refreshInterfaces()
                    if host.isHosting {
                        host.setArrangement(host.arrangement)
                    }
                }
                .font(StockAppearance.font(size: 10))
            }
            if host.localInterfaces.isEmpty {
                Text("No local interfaces detected — connect USB-C tether, Tailscale, or Wi-Fi.")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.fgMuted))
            } else {
                ForEach(Array(host.localInterfaces.prefix(4).enumerated()), id: \.offset) { _, iface in
                    HStack(spacing: 8) {
                        Text(WingSession.badgeLabel(for: iface.kind))
                            .font(StockAppearance.font(size: 10))
                            .fontWeight(.semibold)
                            .foregroundStyle(Color(t.accent))
                        Text("\(iface.ifaceName) · \(iface.ip)")
                            .font(StockAppearance.font(size: 11))
                        Spacer()
                    }
                }
            }
        }
        .padding(10)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
    }

    private var discoveredPeersCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("NEARBY WINGS (_opad-wing._tcp)")
                .font(StockAppearance.font(size: 10))
                .foregroundStyle(Color(t.fgMuted))
            ForEach(host.discoveredPeers) { peer in
                HStack {
                    Text(peer.name)
                    Spacer()
                    Text(peer.host)
                        .foregroundStyle(Color(t.fgMuted))
                }
                .font(StockAppearance.font(size: 11))
            }
        }
        .padding(10)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
    }
}

/// Compact OPad Wing section inside SettingsForm (`Settings -> OPad Wing`).
struct WingSettingsSection: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var host: WingHostController

    var body: some View {
        let t = wm.theme
        SettingsGroup("OPad Wing", theme: t) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.isConnected
                         ? "Connected · \(host.connectedPeerName ?? "Wing")"
                         : (host.isHosting ? "Auto-pair active on USB-C & Tailscale" : "Hosting paused"))
                        .foregroundStyle(Color(host.isConnected ? t.ok : t.fg))
                    Text("Zero-ceremony dual-monitor handoff, live theme sync & native pane throwing over USB-C / Tailscale / Control API.")
                        .foregroundStyle(Color(t.fgMuted))
                }
                Spacer()
                Button("Open OPad Wing…") {
                    wm.run("OPad Wing")
                }
            }
        }
    }
}

enum WingQRCodeRenderer {
    private static let context = CIContext()

    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Top-center 1-tap Omarchy approval banner shown on iPad when a first-time untrusted LAN Wing requests to connect.
struct WingPairApprovalBanner: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var host: WingHostController

    var body: some View {
        if let req = host.pendingPairRequest {
            let t = wm.theme
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(req.deviceName) wants to connect as Wing")
                        .font(StockAppearance.font(size: 12))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(t.fg))
                    Text("\(WingSession.badgeLabel(for: req.transport)) · \(req.peerIP)")
                        .font(StockAppearance.font(size: 10))
                        .foregroundStyle(Color(t.fgMuted))
                }
                Spacer(minLength: 8)
                Button("Allow") {
                    host.approvePendingPair()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(t.accent))
                .foregroundStyle(Color(t.bg))
                .font(StockAppearance.font(size: 11))
                .fontWeight(.bold)
                .buttonStyle(.plain)

                Button("Decline") {
                    host.declinePendingPair()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(t.surface))
                .foregroundStyle(Color(t.fgMuted))
                .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                .font(StockAppearance.font(size: 11))
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(t.bg).opacity(0.96))
            .overlay(Rectangle().strokeBorder(Color(t.accent), lineWidth: 1.5))
            .frame(maxWidth: 460)
            .padding(.top, 36)
            .accessibilityIdentifier("wing-pair-approval-banner")
        }
    }
}


/// Crisp Omarchy Waybar popover anchored to the Wing status icon (`panel == BarPanelKind.wing.rawValue`).
struct WingStatusPopover: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var host: WingHostController

    private var t: Theme { wm.theme }

    var body: some View {
        let summary = WingSession.statusSummary(
            transport: host.activeTransport,
            rttMs: host.rttMs,
            isConnected: host.isConnected,
            isHosting: host.isHosting
        )
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(host.isConnected ? (host.activeMonitor == .wing ? t.accent : t.ok) : t.fgMuted))
                    .frame(width: 7, height: 7)
                Text("OPad Wing")
                    .font(StockAppearance.font(size: 13))
                    .fontWeight(.semibold)
                Spacer()
                Text(summary)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(host.isConnected ? t.ok : t.fgMuted))
            }

            if host.isConnected {
                HStack(spacing: 6) {
                    Text(host.connectedPeerName ?? "Fold Wing")
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(t.fg))
                    Spacer()
                    Text(host.activeMonitor == .wing ? "Cursor on Fold" : "Cursor on iPad")
                        .font(StockAppearance.font(size: 10))
                        .foregroundStyle(Color(host.activeMonitor == .wing ? t.accent : t.fgMuted))
                }
            } else {
                Text("Auto-pair active on USB-C & Tailscale.")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.fgMuted))
            }

            // Left / Right placement toggle
            HStack(spacing: 6) {
                Button {
                    host.setArrangement(.wingOnLeft)
                } label: {
                    Text("Fold Left")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(host.arrangement == .wingOnLeft ? Color(t.accent).opacity(0.18) : Color(t.surface))
                        .overlay(Rectangle().strokeBorder(Color(host.arrangement == .wingOnLeft ? t.accent : t.borderInactive), lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    host.setArrangement(.wingOnRight)
                } label: {
                    Text("Fold Right")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(host.arrangement == .wingOnRight ? Color(t.accent).opacity(0.18) : Color(t.surface))
                        .overlay(Rectangle().strokeBorder(Color(host.arrangement == .wingOnRight ? t.accent : t.borderInactive), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            if host.isConnected {
                HStack(spacing: 8) {
                    Button {
                        wm.dismiss()
                        wm.throwFocusedPaneToWing()
                    } label: {
                        Text("Throw Active Pane")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(t.accent))
                            .foregroundStyle(Color(t.bg))
                    }
                    .buttonStyle(.plain)
                    .disabled(wm.currentTile == nil)

                    Button {
                        wm.dismiss()
                        host.stopHosting()
                    } label: {
                        Text("Disconnect")
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(t.surface))
                            .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        if host.isHosting {
                            host.stopHosting()
                        } else {
                            host.startHosting(autoAcceptTrusted: true)
                        }
                    } label: {
                        Text(host.isHosting ? "Pause Hosting" : "Start Hosting")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(t.surface))
                            .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        wm.run("OPad Wing")
                    } label: {
                        Text("Setup…")
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(t.surface))
                            .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(StockAppearance.font(size: 12))
        .foregroundStyle(Color(t.fg))
        .padding(14)
        .frame(width: BarPanelLayout.width, alignment: .leading)
        .background(Color(t.bg))
        .clipped()
        .overlay { Rectangle().strokeBorder(Color(t.accent), lineWidth: 2) }
        .accessibilityIdentifier("bar-panel-wing")
    }
}
