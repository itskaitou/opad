import SwiftUI
import UIKit

/// Main-actor observable state for the opt-in live Co-Pilot HUD overlay.
/// Strictly click-through (`.allowsHitTesting(false)`), NEVER displayed for `opad-ctl bg` sessions,
/// and immediately dismissed on physical hardware input (`input.nack`).
@MainActor final class ControlCoPilotHUDController: ObservableObject {
    @Published private(set) var state = CoPilotHUDState()
    private var autoHideTask: Task<Void, Never>?

    func show(label: String, tapPoint: CGPoint? = nil, runId: String? = nil, autoDismissSeconds: TimeInterval = 2.8) {
        autoHideTask?.cancel()
        var next = state
        next.visible = true
        next.runId = runId ?? next.runId
        next.label = label
        if let tapPoint {
            next.tapPoint = tapPoint
            next.rippleSeq &+= 1
        }
        state = next
        if autoDismissSeconds > 0 {
            autoHideTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(autoDismissSeconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
        }
    }

    func pulseTap(at point: CGPoint, label: String? = nil, runId: String? = nil) {
        show(label: label ?? (state.label.isEmpty ? "Here" : state.label), tapPoint: point, runId: runId, autoDismissSeconds: 2.0)
    }

    func dismiss() {
        autoHideTask?.cancel()
        autoHideTask = nil
        if state.visible {
            state = CoPilotHUDState()
        }
    }
}

/// Strictly click-through SwiftUI overlay displaying an expanding Omarchy-accent tap ripple
/// and minimal `"Here"` spotlight pill during opt-in live co-pilot runs.
struct ControlCoPilotHUDView: View {
    @ObservedObject var hud: ControlCoPilotHUDController
    let theme: Theme
    @State private var rippleExpanded = false

    var body: some View {
        let current = hud.state
        ZStack(alignment: .topLeading) {
            if current.visible {
                if let pt = current.tapPoint {
                    ZStack {
                        Circle()
                            .stroke(Color(theme.accent).opacity(rippleExpanded ? 0.0 : 0.85), lineWidth: 2.5)
                            .frame(width: rippleExpanded ? 54 : 16, height: rippleExpanded ? 54 : 16)
                        Circle()
                            .fill(Color(theme.accent).opacity(0.28))
                            .frame(width: 14, height: 14)
                        Circle()
                            .fill(Color(theme.accent))
                            .frame(width: 6, height: 6)
                    }
                    .position(x: pt.x, y: pt.y)
                    .animation(StockMotion.fadeOut, value: rippleExpanded)
                    .onAppear {
                        rippleExpanded = false
                        DispatchQueue.main.async { rippleExpanded = true }
                    }
                    .onChange(of: current.rippleSeq) { _, _ in
                        rippleExpanded = false
                        DispatchQueue.main.async { rippleExpanded = true }
                    }

                    Text(current.label.isEmpty ? "Here" : current.label)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(theme.bg))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(theme.accent))
                        .position(x: max(56, pt.x), y: max(22, pt.y - 26))
                } else if !current.label.isEmpty {
                    VStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color(theme.accent))
                                .frame(width: 7, height: 7)
                            Text(current.label)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color(theme.fg))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(theme.bg).opacity(0.92))
                        .overlay(Rectangle().stroke(Color(theme.accent), lineWidth: 1.5))
                        .padding(.top, 44)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
