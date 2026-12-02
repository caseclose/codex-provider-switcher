import SwiftUI

@MainActor
final class ProviderPanelState: ObservableObject {
    @Published var current: ProviderSelection? {
        didSet { if current != oldValue { changedKey = nil } }
    }
    @Published private(set) var selected: ProviderSelection = .openAI
    @Published var busy = false
    @Published var cursorAgentActive = false
    @Published private(set) var cursorAgentEnabled = false
    @Published private(set) var showingCursorAgentCredentials = false
    @Published var error: String?
    @Published var showingSettings = false
    @Published var keyDraft = ""
    @Published private(set) var hasKey = false
    @Published private(set) var cursorAgentHasKey = false
    @Published private(set) var editingKey = false
    @Published private var changedKey: ProviderSelection?

    var keyChangedForCurrentSelection: Bool { changedKey == selected && current == selected }
    var hasCredentialKey: Bool { showingCursorAgentCredentials ? cursorAgentHasKey : hasKey }
    var credentialURL: URL? { showingCursorAgentCredentials ? AppSettings.cursorAgentGuide : selected.setupURL }
    var canConfirm: Bool {
        !busy && !editingKey && (selected.keychainService == nil || hasKey || selected.provider == .deepSeek)
            && (!cursorAgentEnabled || cursorAgentHasKey)
            && (selected != current || keyChangedForCurrentSelection || cursorAgentEnabled != cursorAgentActive)
    }

    func prepareToOpen(cursorAgentEnabled: Bool) {
        guard !busy else { return }
        showingSettings = false
        select(current ?? .openAI)
        self.cursorAgentEnabled = cursorAgentEnabled
        cursorAgentHasKey = false
        if cursorAgentEnabled { checkCursorAgentKey() }
    }

    func select(_ provider: Provider) {
        let stored = UserDefaults.standard.string(forKey: "Region.\(provider.rawValue)")
        let region = stored.flatMap(ProviderRegion.init(rawValue:)) ?? .china
        select(ProviderSelection(provider: provider, region: region))
    }

    func selectRegion(_ region: ProviderRegion) {
        let provider = selected.provider
        UserDefaults.standard.set(region.rawValue, forKey: "Region.\(provider.rawValue)")
        select(ProviderSelection(provider: provider, region: region))
    }

    private func select(_ selection: ProviderSelection) {
        selected = selection
        showingCursorAgentCredentials = false
        error = nil
        cancelKeyEdit()
        hasKey = false
        guard let service = selection.keychainService else { return }
        do { hasKey = try ProviderKeychain.contains(service) }
        catch { self.error = error.localizedDescription }
    }

    func showCursorAgentCredentials() {
        guard !showingCursorAgentCredentials else { return }
        cancelKeyEdit()
        error = nil
        showingCursorAgentCredentials = true
        checkCursorAgentKey()
    }

    func setCursorAgentEnabled(_ enabled: Bool) {
        cursorAgentEnabled = enabled
        if enabled { showCursorAgentCredentials() }
    }

    private func checkCursorAgentKey() {
        do { cursorAgentHasKey = try ProviderKeychain.contains(AppSettings.cursorAgentKeychainService) }
        catch { self.error = error.localizedDescription }
    }

    func beginKeyEdit() {
        editingKey = true
        error = nil
    }

    func cancelKeyEdit() {
        keyDraft = ""
        editingKey = false
    }

    func saveKey() {
        let service = showingCursorAgentCredentials ? AppSettings.cursorAgentKeychainService : selected.keychainService
        guard let service else { return }
        do {
            try ProviderKeychain.saveDraft(keyDraft, for: service)
            if showingCursorAgentCredentials {
                cursorAgentHasKey = true
            } else {
                if current == selected { changedKey = selected }
                hasKey = true
            }
            error = nil
            cancelKeyEdit()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func didLaunch() { changedKey = nil }
}

struct ProviderPanel: View {
    static let width: CGFloat = 340

    @ObservedObject var state: ProviderPanelState
    @ObservedObject var settings: AppSettings
    var confirm: () -> Void
    var cancel: () -> Void
    var quit: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if state.showingSettings {
                SettingsPanel(settings: settings, back: { state.showingSettings = false }, quit: quit)
            } else {
                providerContent
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color.primary.opacity(0.14))
                .allowsHitTesting(false)
        }
    }

    private var providerContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.text("panelTitle"))
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    state.cancelKeyEdit()
                    state.showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .disabled(state.busy)
                .help(L10n.text("settings"))
                .accessibilityLabel(L10n.text("settings"))
            }

            ViewThatFits(in: .vertical) {
                options.fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    options
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .disabled(state.busy)

            if let setupURL = state.credentialURL {
                credentials(setupURL: setupURL).disabled(state.busy)
            }

            VStack(alignment: .leading, spacing: 11) {
                if let error = state.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                } else if state.current != nil {
                    Text(L10n.text("restartNotice"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Spacer()
                    Button(L10n.text("cancel"), action: cancel)
                        .keyboardShortcut(.cancelAction)
                    if state.busy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(L10n.text("switching"))
                    }
                    Button(L10n.text(state.current == nil ? "confirmOpen" : "confirmRestart"), action: confirm)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!state.canConfirm)
                }
                .controlSize(.regular)
            }
        }
    }

    private var options: some View {
        VStack(spacing: 5) {
            ForEach(Provider.allCases) { provider in
                row(provider)
                if provider == .kimiCoding { cursorAgentRow }
            }
        }
    }

    private var cursorAgentRow: some View {
        HStack(spacing: 10) {
            Button(action: state.showCursorAgentCredentials) {
                ProviderOptionLabel(
                    title: "Cursor Agent",
                    details: L10n.text(state.cursorAgentEnabled && !state.cursorAgentHasKey ? "cursorAgentKeyRequired" : "cursorAgentDetails"),
                    logo: ProviderArtwork.cursorAgentLogo(dark: colorScheme == .dark)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("cursorAgentConfigure"))
            if state.cursorAgentActive { InUseLabel() }
            Toggle("Cursor Agent", isOn: Binding(get: { state.cursorAgentEnabled }, set: state.setCursorAgentEnabled))
                .toggleStyle(ProviderSelectionToggleStyle())
        }
        .providerCard(selected: state.cursorAgentEnabled)
    }

    private func row(_ provider: Provider) -> some View {
        ProviderOption(
            provider: provider,
            selected: state.selected.provider == provider,
            current: state.current?.provider == provider,
            select: { state.select(provider) }
        )
    }

    private func credentials(setupURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if !state.showingCursorAgentCredentials && state.selected.usesRegion {
                    Picker(L10n.text("region"), selection: Binding(get: { state.selected.region }, set: state.selectRegion)) {
                        ForEach(ProviderRegion.allCases) { region in
                            Text(region.title).tag(region)
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                if !state.editingKey {
                    Button(L10n.text(state.hasCredentialKey ? "replaceKey" : "setKey"), action: state.beginKeyEdit)
                }
            }
            if state.editingKey {
                HStack {
                    SecureField("API Key", text: $state.keyDraft)
                        .onSubmit(state.saveKey)
                    Button(L10n.text("save"), action: state.saveKey)
                    Button(L10n.text("close"), action: state.cancelKeyEdit)
                }
            }
            HStack {
                Text(L10n.text(state.hasCredentialKey ? "keySaved" : keyRequiredMessage))
                    .foregroundStyle(.secondary)
                Spacer()
                Link(L10n.text("providerGuide"), destination: setupURL)
            }
            .font(.system(size: 11))
        }
    }

    private var keyRequiredMessage: String {
        if state.showingCursorAgentCredentials { return "cursorAgentKeyRequired" }
        return state.selected.provider == .deepSeek ? "deepSeekKeyRequired" : "keyRequired"
    }
}

private struct ProviderOption: View {
    let provider: Provider
    let selected: Bool
    let current: Bool
    let select: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                ProviderOptionLabel(title: provider.title, details: provider.details,
                                    logo: ProviderArtwork.logo(for: provider, dark: colorScheme == .dark))
                if current { InUseLabel() }
                ProviderSelectionIndicator(selected: selected)
            }
            .providerCard(selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct ProviderSelectionToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ProviderSelectionIndicator(selected: configuration.isOn)
                .frame(minWidth: 26, minHeight: 30, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}

private struct ProviderSelectionIndicator: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.48))
            .accessibilityHidden(true)
    }
}

private struct ProviderOptionLabel: View {
    let title: String
    let details: String
    let logo: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let logo {
                    Image(nsImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 19, height: 19)
                } else {
                    Image(systemName: "cpu").font(.system(size: 17, weight: .semibold))
                }
            }
            .frame(width: 30, height: 30)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(details).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct InUseLabel: View {
    var body: some View {
        Text(L10n.text("inUse")).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
    }
}

private extension View {
    func providerCard(selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return padding(7)
            .background(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035), in: shape)
            .overlay {
                shape.strokeBorder(selected ? Color.accentColor.opacity(0.56) : Color.primary.opacity(0.09))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}
