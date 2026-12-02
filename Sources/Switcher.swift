import AppKit
import Combine
import SwiftUI

// The status item and visible frame are both expressed in macOS screen coordinates.
enum ProviderPanelPosition {
    static func frame(anchor: NSRect, visibleFrame: NSRect, contentSize: NSSize) -> NSRect {
        let top = min(anchor.minY, visibleFrame.maxY)
        let width = min(contentSize.width, visibleFrame.width)
        let height = min(ceil(contentSize.height), max(0, top - visibleFrame.minY))
        let x = min(max(anchor.midX - width / 2, visibleFrame.minX), visibleFrame.maxX - width)
        return NSRect(x: x, y: top - height, width: width, height: height)
    }
}

private final class ProviderWindow: NSPanel {
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // This accessory panel has no Edit menu to dispatch the paste command.
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           let editor = firstResponder as? NSTextView, editor.isFieldEditor, editor.isEditable {
            editor.paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class Switcher: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: ProviderArtwork.statusItemLength)
    private let panel = ProviderPanelState()
    private let settings = AppSettings()
    private let window = ProviderWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
    private lazy var host = NSHostingController(rootView: ProviderPanel(
        state: panel,
        settings: settings,
        confirm: { [weak self] in self?.confirmSelection() },
        cancel: { [weak self] in self?.closePanel() },
        quit: { NSApp.terminate(nil) }
    ))
    private var appearanceObservation: NSKeyValueObservation?
    private var panelObservation: AnyCancellable?
    private var settingsObservation: AnyCancellable?
    private var layoutScheduled = false
    private let launcher = DesktopLauncher(
        appURL: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            ?? URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true),
        bundleIdentifier: "com.openai.codex",
        providerCLI: Bundle.main.resourceURL!.appendingPathComponent("provider-codex")
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        status.button?.target = self
        status.button?.action = #selector(togglePanel(_:))
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        appearanceObservation = status.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        window.level = .popUpMenu
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        host.sizingOptions = []
        window.contentViewController = host
        window.delegate = self
        window.appearance = settings.appearance.nativeAppearance
        panelObservation = panel.objectWillChange.sink { [weak self] in self?.schedulePanelLayout() }
        settingsObservation = settings.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.applySettings() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let events = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            events.addObserver(self, selector: #selector(applicationsChanged(_:)), name: event, object: nil)
        }
        refresh()
    }

    @objc private func applicationsChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == launcher.bundleIdentifier else { return }
        refresh()
    }

    private func refresh() {
        panel.current = launcher.runningProvider
        panel.cursorAgentActive = launcher.runningCursorAgent
        let selection = panel.current ?? .openAI
        let label = L10n.text(panel.current == nil ? "defaultProvider" : "currentProvider", selection.title)
        let dark = status.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if !panel.busy, let mark = ProviderArtwork.statusImage(for: selection.provider, dark: dark) {
            status.button?.image = mark
        } else {
            status.button?.image = ProviderArtwork.statusFallback(accessibilityDescription: label)
        }
        status.button?.imagePosition = .imageOnly
        status.button?.setAccessibilityLabel(L10n.text("statusLabel", label))
        status.button?.toolTip = "Codex · \(label)"
    }

    @objc private func togglePanel(_ button: NSStatusBarButton) {
        if window.isVisible {
            closePanel()
            return
        }
        refresh()
        panel.prepareToOpen(cursorAgentEnabled: settings.cursorAgentEnabled)
        guard layoutPanel() else { return }
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) { closePanel() }

    @objc private func screenParametersChanged() { schedulePanelLayout() }

    private func applySettings() {
        window.appearance = settings.appearance.nativeAppearance
        refresh()
        schedulePanelLayout()
    }

    private func closePanel() {
        guard window.isVisible else { return }
        window.orderOut(nil)
        panel.showingSettings = false
        panel.cancelKeyEdit()
    }

    private func schedulePanelLayout() {
        guard window.isVisible, !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutScheduled = false
            if self.window.isVisible { _ = self.layoutPanel() }
        }
    }

    private func layoutPanel() -> Bool {
        guard let button = status.button, let statusWindow = button.window else { return false }
        let anchor = statusWindow.convertToScreen(button.convert(button.bounds, to: nil))
            .offsetBy(dx: -ProviderArtwork.statusTrailingInset / 2, dy: 0)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) })
                ?? statusWindow.screen else { return false }
        return layoutPanel(anchor: anchor, visibleFrame: screen.visibleFrame)
    }

    private func layoutPanel(anchor: NSRect, visibleFrame: NSRect) -> Bool {
        let availableHeight = min(anchor.minY, visibleFrame.maxY) - visibleFrame.minY
        guard availableHeight > 0 else { return false }
        let size = host.sizeThatFits(in: NSSize(width: ProviderPanel.width, height: availableHeight))
        let frame = ProviderPanelPosition.frame(anchor: anchor, visibleFrame: visibleFrame, contentSize: size)
        guard frame.height > 0 else { return false }
        window.setFrame(frame, display: true)
        return true
    }

    private func confirmSelection() {
        guard panel.canConfirm else { return }
        let cursorAgentEnabled = panel.cursorAgentEnabled
        let selection = panel.selected
        let restart = panel.keyChangedForCurrentSelection
        panel.error = nil
        panel.busy = true
        refresh()
        Task { @MainActor in
            defer {
                panel.busy = false
                refresh()
            }
            do {
                try await launcher.open(selection, cursorAgentEnabled: cursorAgentEnabled, restart: restart)
                settings.cursorAgentEnabled = cursorAgentEnabled
                panel.didLaunch()
                closePanel()
            } catch {
                panel.error = error.localizedDescription
            }
        }
    }
}

@main
struct EntryPoint {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let switcher = Switcher()
        app.delegate = switcher
        app.run()
    }
}
