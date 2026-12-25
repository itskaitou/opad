import SwiftUI

/// Stock-themed embedded userspace Tailscale section embedded in Settings (`Option+,`).
/// Uses OPad's stock theme tokens, 0pt corners, 2pt borders, and monospace JetBrainsMono Nerd Font.
struct TailscaleSettingsSection: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var bridge: TailscaleBridgeController

    @State private var enabled = false
    @State private var hostname = TailscaleConfig.defaultHostname
    @State private var controlURL = ""
    @State private var ephemeral = false
    @State private var authKeyInput = ""
    @State private var statusMessage = ""
    @State private var loaded = false

    private var theme: Theme { wm.theme }

    private var pillColor: UIColor {
        switch bridge.state.pillTone {
        case .ok: return theme.ok
        case .warn: return theme.warn
        case .err: return theme.err
        case nil: return theme.fgMuted
        }
    }

    var body: some View {
        SettingsGroup("Tailscale (embedded)", theme: theme) {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(Color(pillColor))
                    .frame(width: 8, height: 8)
                Text(bridge.state.statusSummary)
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(Color(bridge.state.pillTone == nil ? theme.fgMuted : pillColor))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if bridge.activeForwardCount > 0 {
                    Text("\(bridge.activeForwardCount) active")
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(theme.fgMuted))
                }
            }
            .accessibilityIdentifier("tailscale-status-row")

            Text(TailscaleBuildSupport.userspaceNotice)
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fgMuted))

            if !bridge.isBackendAvailable {
                Text(TailscaleBuildSupport.unavailableMessage)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.warn))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(theme.bg))
                    .overlay {
                        Rectangle().strokeBorder(Color(theme.warn), lineWidth: ShellGeometry.borderWidth)
                    }
                    .accessibilityIdentifier("tailscale-unavailable-banner")
            }

            Toggle("Enable embedded Tailscale", isOn: $enabled)
                .onChange(of: enabled) { _, newValue in
                    guard loaded else { return }
                    persistSettings()
                    if newValue && !bridge.isBackendAvailable {
                        statusMessage = TailscaleBuildSupport.unavailableMessage
                    } else if !newValue {
                        Task { await bridge.disconnect() }
                    }
                }
                .accessibilityIdentifier("tailscale-enable-toggle")

            TextField("Node hostname (default: opad)", text: $hostname)
                .accessibilityIdentifier("tailscale-hostname-field").hardwareKeyboardQuiet()
            TextField("Control URL (optional, Headscale https://…)", text: $controlURL)
                .keyboardType(.URL)
                .accessibilityIdentifier("tailscale-control-url-field").hardwareKeyboardQuiet()
            Toggle("Ephemeral node", isOn: $ephemeral)

            HStack(spacing: 8) {
                Button("Save Tailscale settings") {
                    persistSettings()
                }
                .foregroundStyle(Color(theme.accent))

                if bridge.isBackendAvailable {
                    if bridge.state.isConnected || bridge.state == .starting {
                        Button("Disconnect") {
                            Task {
                                await bridge.disconnect()
                                statusMessage = "Disconnected from tailnet"
                            }
                        }
                        .foregroundStyle(Color(theme.warn))
                    } else if bridge.state.isWaitingForLogin {
                        Button("Open sign-in tile") {
                            _ = bridge.reopenLoginTileIfNeeded()
                        }
                        .foregroundStyle(Color(theme.accent))
                    } else {
                        Button("Connect to tailnet") {
                            connectNow()
                        }
                        .foregroundStyle(Color(theme.ok))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                if bridge.hasStoredAuthKey {
                    HStack {
                        Text("Auth key saved in Keychain")
                            .font(StockAppearance.font(size: 11))
                            .foregroundStyle(Color(theme.ok))
                        Spacer()
                        Button("Clear key") {
                            do {
                                try bridge.clearAuthKey()
                                statusMessage = "Auth key removed from Keychain"
                            } catch {
                                statusMessage = error.localizedDescription
                            }
                        }
                        .foregroundStyle(Color(theme.err))
                    }
                } else {
                    SecureField("Auth key (tskey-auth-… or Headscale pre-auth)", text: $authKeyInput)
                        .accessibilityIdentifier("tailscale-authkey-field").hardwareKeyboardQuiet()
                    Button("Save auth key to Keychain") {
                        saveAuthKey()
                    }
                    .disabled(authKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("Zero-UI setup: drop Documents/\(TailscaleConfig.defaultAuthKeyImportFilename) via Files or USB-C; OPad imports it into Keychain and deletes the file.")
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(theme.fgMuted))
                }
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
            }
        }
        .onAppear {
            syncFromConfig()
        }
    }

    private func syncFromConfig() {
        let current = wm.config.effectiveTailscale
        enabled = current?.effectiveEnabled ?? false
        hostname = current?.hostname ?? TailscaleConfig.defaultHostname
        controlURL = current?.controlURL ?? ""
        ephemeral = current?.effectiveEphemeral ?? false
        bridge.refreshAuthKeyPresence()
        if statusMessage.isEmpty, !bridge.lastMessage.isEmpty {
            statusMessage = bridge.lastMessage
        }
        loaded = true
    }

    private func persistSettings() {
        let trimmedControl = controlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedHost = TailscaleConfig.sanitizedHostname(hostname)
        var updated = wm.config.effectiveTailscale ?? TailscaleConfig()
        updated.enabled = enabled ? true : nil
        updated.hostname = cleanedHost == TailscaleConfig.defaultHostname ? nil : cleanedHost
        updated.controlURL = trimmedControl.isEmpty ? nil : trimmedControl
        updated.ephemeral = ephemeral ? true : nil

        do {
            try updated.validate()
            wm.config.effectiveTailscale = (updated.enabled != nil || updated.hostname != nil || updated.controlURL != nil || updated.ephemeral != nil || updated.hosts != nil || updated.stateDir != nil || updated.authKeyFile != nil) ? updated : nil
            try wm.saveConfig()
            hostname = cleanedHost
            _ = bridge.configure(documents: wm.documents, appSupport: wm.stateFile.deletingLastPathComponent(), config: wm.config)
            statusMessage = enabled && !bridge.isBackendAvailable
                ? TailscaleBuildSupport.unavailableMessage
                : "Tailscale settings saved"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func saveAuthKey() {
        do {
            try bridge.saveAuthKey(authKeyInput)
            authKeyInput = ""
            statusMessage = "Auth key saved in Keychain"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func connectNow() {
        if !enabled {
            enabled = true
        }
        persistSettings()
        guard bridge.isBackendAvailable else {
            statusMessage = TailscaleBuildSupport.unavailableMessage
            return
        }
        Task {
            do {
                try await bridge.ensureStarted(config: wm.config)
                statusMessage = bridge.state.statusSummary
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}

/// Subtle stock-themed Waybar mesh status indicator shown only when embedded Tailscale is active.
struct WaybarTailscalePill: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var bridge: TailscaleBridgeController

    private var theme: Theme { wm.theme }

    private var tint: UIColor {
        switch bridge.state.pillTone {
        case .ok: return theme.ok
        case .warn: return theme.warn
        case .err: return theme.err
        case nil: return theme.fgMuted
        }
    }

    var body: some View {
        if let label = bridge.state.pillLabel {
            Button {
                if bridge.state.isWaitingForLogin {
                    _ = bridge.reopenLoginTileIfNeeded()
                } else {
                    wm.run("Settings / Hosts")
                }
            } label: {
                HStack(spacing: 4) {
                    Rectangle()
                        .fill(Color(tint))
                        .frame(width: 6, height: 6)
                    Text(label)
                        .font(StockAppearance.font(size: 11, weight: .regular))
                }
                .foregroundStyle(Color(tint))
                .padding(.horizontal, 4)
                .frame(minHeight: 20)
            }
            .hoverEffectDisabled(true)
            .accessibilityLabel("Embedded Tailscale")
            .accessibilityValue(bridge.state.statusSummary)
            .accessibilityIdentifier("waybar-tailscale-pill")
        }
    }
}


/// Compact Waybar quick-connect pill shown only when OPad's config relies on Tailscale, Wi-Fi is up,
/// embedded `OPAD_TSNET` isn't active, and the iPadOS Tailscale VPN tunnel hasn't come up (e.g. after reboot).
struct WaybarSystemTailscalePill: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var monitor: SystemTailscaleMonitor

    private var theme: Theme { wm.theme }

    var body: some View {
        if monitor.showsOfflinePill {
            Button {
                monitor.openTailscaleApp()
            } label: {
                HStack(spacing: 4) {
                    Rectangle()
                        .fill(Color(theme.warn))
                        .frame(width: 6, height: 6)
                    Text("TS off")
                        .font(StockAppearance.font(size: 11, weight: .regular))
                }
                .foregroundStyle(Color(theme.warn))
                .padding(.horizontal, 4)
                .frame(minHeight: 20)
            }
            .hoverEffectDisabled(true)
            .accessibilityLabel("Tailscale VPN offline")
            .accessibilityHint("Tap to open Tailscale and connect")
            .accessibilityIdentifier("waybar-system-tailscale-pill")
        }
    }
}
