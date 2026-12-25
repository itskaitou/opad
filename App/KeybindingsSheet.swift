import GameController
import SwiftUI

/// Searchable, categorized 2-column Omarchy keybindings cheat-sheet (`Option+Shift+/`).
struct KeybindingsSheet: View {
    @ObservedObject var wm: WindowManager
    @State private var query = ""
    @State private var showAllProbeable = false
    @State private var contentHeight: CGFloat = 430
    /// The tallest the result list has been since the sheet opened; filtering never shrinks the card below it.
    @State private var settledHeight: CGFloat = 0

    private var theme: Theme { wm.theme }

    @State private var addingCustom = false
    @State private var customActionText = ""

    private var customBindings: [String: CustomKeybindingValue] { wm.config.keybindings ?? [:] }

    private var sections: [KeybindingSection] {
        let source = (wm.leader == .cmdOption && showAllProbeable)
            ? KeybindingsCatalog.probeableEntries(leader: wm.leader)
            : KeybindingsCatalog.entries(
                leader: wm.leader,
                graveAsEscape: wm.graveAsEscape,
                dictationHotkey: wm.dictationHotkey,
                customBindings: customBindings
            )
        return KeybindingsCatalog.sections(
            query: query,
            leader: wm.leader,
            graveAsEscape: wm.graveAsEscape,
            dictationHotkey: wm.dictationHotkey,
            customBindings: customBindings,
            entries: source
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)

            if let target = wm.rebindingTarget {
                rebindBanner(target)
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            }

            if addingCustom {
                customComposer
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            }

            if wm.leader == .cmdOption {
                cmdOptionBanner
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            }

            GeometryReader { geo in
                let twoColumn = geo.size.width >= 540
                ScrollView {
                    Group {
                    if sections.isEmpty {
                        Text("No shortcuts match \"\(query)\"")
                            .font(StockAppearance.font(size: 12))
                            .foregroundStyle(Color(theme.fgMuted))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 36)
                    } else if twoColumn {
                        let split = splitColumns(sections)
                        HStack(alignment: .top, spacing: 18) {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(split.left) { section in
                                    categoryBlock(section)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(split.right) { section in
                                    categoryBlock(section)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .padding(14)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(sections) { section in
                                categoryBlock(section)
                            }
                        }
                        .padding(14)
                    }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        contentHeight = $0
                        settledHeight = KeybindingsSheetLayout.settled(settledHeight, content: $0)
                    }
                }
                .scrollClipDisabled(false)
                .clipped()
            }
            // R24b n-N9: the card used to re-centre as results shrank, sliding the search box from y170 to y575.
            .frame(height: KeybindingsSheetLayout.height(settled: settledHeight, content: contentHeight,
                                                         cap: max(430, UIScreen.main.bounds.height * 0.6)))
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keybindings-sheet")
    }

    private var searchHeader: some View {
        HStack(spacing: 8) {
            NerdIcon(BarGlyph.magnify, size: 15)
                .foregroundStyle(Color(theme.accent))
                .accessibilityHidden(true)
            KeybindingsSearchInput(text: $query, theme: theme, hardware: wm.hardwarePanel)
                .frame(height: 30)
            if !query.isEmpty {
                Button("Clear") { query = "" }
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
            }
            Button(addingCustom ? "Done" : "+ Custom") {
                addingCustom.toggle()
                if addingCustom { wm.rebindingTarget = nil }
            }
            .buttonStyle(.plain)
            .font(StockAppearance.font(size: 11, weight: .semibold))
            .foregroundStyle(Color(addingCustom ? theme.bg : theme.accent))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(addingCustom ? theme.accent : theme.bg))
            .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
            if !customBindings.isEmpty {
                Button("Reset all") { wm.resetCustomKeybindings() }
                    .buttonStyle(.plain)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.warn))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(theme.bg))
                    .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
            }
            Text("Super \(wm.leader.glyph)")
                .font(StockAppearance.font(size: 11, weight: .semibold))
                .foregroundStyle(Color(theme.accent))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(theme.bg))
                .overlay {
                    Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(theme.surface))
    }

    private var cmdOptionBanner: some View {
        HStack(spacing: 8) {
            Text("Cmd+Option mode · tap Check on any binding to verify iPadOS delivery.")
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fgMuted))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(showAllProbeable ? "Grouped view" : "All bindings (\(BindingKey.all.count))") {
                showAllProbeable.toggle()
            }
            .font(StockAppearance.font(size: 11, weight: .medium))
            .foregroundStyle(Color(theme.accent))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(theme.bg))
            .overlay {
                Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(theme.bg))
    }

    private func categoryBlock(_ section: KeybindingSection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(section.category.rawValue.uppercased())
                    .font(StockAppearance.font(size: 11, weight: .bold))
                    .foregroundStyle(Color(theme.accent))
                Rectangle()
                    .fill(Color(theme.borderInactive))
                    .frame(height: 1)
            }

            VStack(spacing: 4) {
                ForEach(section.items) { entry in
                    entryRow(entry)
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: KeybindingEntry) -> some View {
        let probeKey = entry.probeSignature.flatMap { sig in
            BindingKey.all.first { $0.signature == sig }
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(entry.title)
                    .font(StockAppearance.font(size: 12))
                    .foregroundStyle(Color(theme.fg))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if wm.leader == .cmdOption, let key = probeKey {
                    if wm.unavailableChords.contains(key.signature) {
                        Text("Unavailable")
                            .font(StockAppearance.font(size: 10, weight: .medium))
                            .foregroundStyle(Color(theme.warn))
                    }
                    Button("Check") {
                        wm.probeDelivered = false
                        wm.chordProbe = key.signature
                    }
                    .font(StockAppearance.font(size: 10, weight: .medium))
                    .foregroundStyle(Color(theme.accent))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color(theme.bg))
                    .overlay {
                        Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
                    }
                }
                if entry.rebindable {
                    let isRebinding = wm.rebindingTarget?.action == entry.action
                    Button {
                        addingCustom = false
                        wm.chordProbe = nil
                        wm.rebindingTarget = isRebinding ? nil : WindowManager.RebindTarget(action: entry.action, title: entry.title)
                    } label: {
                        Text(isRebinding ? "Press keys…" : entry.shortcut)
                            .font(StockAppearance.font(size: 11, weight: .medium))
                            .foregroundStyle(Color(isRebinding ? theme.bg : (entry.isCustom ? theme.accent : theme.fg)))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(isRebinding ? theme.accent : theme.bg))
                            .overlay {
                                Rectangle().strokeBorder(Color(isRebinding || entry.isCustom ? theme.accent : theme.borderInactive), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                } else {
                    Text(entry.shortcut)
                        .font(StockAppearance.font(size: 11, weight: .medium))
                        .foregroundStyle(Color(theme.fg))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(theme.bg))
                        .overlay {
                            Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
                        }
                        .fixedSize()
                }
            }

            if wm.leader == .cmdOption, let key = probeKey, wm.chordProbe == key.signature {
                VStack(alignment: .leading, spacing: 6) {
                    if wm.probeDelivered {
                        Button("Shortcut received · Done") {
                            wm.recordChord(key, available: true)
                        }
                        .font(StockAppearance.font(size: 11, weight: .semibold))
                        .foregroundStyle(Color(theme.ok))
                    } else {
                        Text("Press this shortcut. If iPadOS handles it, return here and mark it unavailable.")
                            .font(StockAppearance.font(size: 11))
                            .foregroundStyle(Color(theme.fgMuted))
                        HStack(spacing: 10) {
                            Button("Mark unavailable") {
                                wm.recordChord(key, available: false)
                            }
                            .font(StockAppearance.font(size: 11, weight: .medium))
                            .foregroundStyle(Color(theme.warn))
                            Button("Cancel") {
                                wm.chordProbe = nil
                            }
                            .font(StockAppearance.font(size: 11))
                            .foregroundStyle(Color(theme.fgMuted))
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(theme.bg))
                .overlay {
                    Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: 1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func rebindBanner(_ target: WindowManager.RebindTarget) -> some View {
        HStack(spacing: 10) {
            Text("Press new shortcut for \(target.title) (Esc to cancel)")
                .font(StockAppearance.font(size: 11, weight: .semibold))
                .foregroundStyle(Color(theme.accent))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Unbind") { wm.unbindAction(target.action, title: target.title) }
                .buttonStyle(.plain)
                .font(StockAppearance.font(size: 11, weight: .medium))
                .foregroundStyle(Color(theme.warn))
            Button("Reset") { wm.resetCustomKeybindings(action: target.action) }
                .buttonStyle(.plain)
                .font(StockAppearance.font(size: 11, weight: .medium))
                .foregroundStyle(Color(theme.fgMuted))
            Button("Cancel") { wm.rebindingTarget = nil }
                .buttonStyle(.plain)
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fgMuted))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(theme.bg))
    }

    private var customComposer: some View {
        HStack(spacing: 8) {
            TextField("ssh:mac-pro:cmd · open:https://… · panel:Audio", text: $customActionText)
                .font(StockAppearance.font(size: 12))
                .foregroundStyle(Color(theme.fg))
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .hardwareKeyboardQuiet()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(theme.bg))
                .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
            Button("Record key") {
                let act = customActionText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !act.isEmpty else { return }
                addingCustom = false
                customActionText = ""
                wm.rebindingTarget = WindowManager.RebindTarget(action: act, title: KeybindingsCatalog.humanTitle(for: act))
            }
            .buttonStyle(.plain)
            .font(StockAppearance.font(size: 11, weight: .semibold))
            .foregroundStyle(Color(theme.bg))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(theme.accent))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(theme.surface))
    }

    /// Balances categories across two columns while preserving category order.
    private func splitColumns(_ list: [KeybindingSection]) -> (left: [KeybindingSection], right: [KeybindingSection]) {
        var left: [KeybindingSection] = []
        var right: [KeybindingSection] = []
        var leftWeight = 0
        var rightWeight = 0
        for section in list {
            let weight = section.items.count + 2
            if leftWeight <= rightWeight {
                left.append(section)
                leftWeight += weight
            } else {
                right.append(section)
                rightWeight += weight
            }
        }
        return (left, right)
    }
}

private struct KeybindingsSearchInput: UIViewRepresentable {
    @Binding var text: String
    var theme: Theme
    var hardware: Bool

    final class Field: UITextField {
        var hardware = false
        private let hardwareInput = UIView(frame: .zero)
        override var inputView: UIView? {
            get { hardware || GCKeyboard.coalesced != nil ? hardwareInput : super.inputView }
            set { super.inputView = newValue }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: KeybindingsSearchInput
        init(_ parent: KeybindingsSearchInput) { self.parent = parent }
        @objc func edited(_ field: UITextField) { parent.text = field.text ?? "" }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.hardware = hardware
        field.writingToolsBehavior = .none
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.font = UIFont(name: "JetBrainsMonoNF-Regular", size: 13)
        field.placeholder = "Filter keybindings…"
        field.accessibilityIdentifier = "keybindings-search-input"
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.textColor = theme.fg
        field.tintColor = theme.accent
        field.attributedPlaceholder = NSAttributedString(
            string: "Filter keybindings…",
            attributes: [.foregroundColor: theme.fgMuted]
        )
        if field.text != text { field.text = text }
    }
}
