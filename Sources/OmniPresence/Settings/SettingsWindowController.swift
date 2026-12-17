import AppKit
import OmniCore
import SwiftUI

/// Owns the single, reusable settings window.
@MainActor
final class SettingsWindowController: NSObject, SettingsPresenting, NSWindowDelegate {
    private let model: SettingsModel
    private var window: NSWindow?

    init(configStore: ConfigStoring,
         detectedProviders: @escaping () -> [String],
         configFileURL: URL,
         loginItems: LoginItemManager = LoginItemManager()) {
        self.model = SettingsModel(store: configStore, loginItems: loginItems,
                                   detectedProviders: detectedProviders, configFileURL: configFileURL)
        super.init()
    }

    func showSettings() {
        model.refresh()
        let window = self.window ?? makeWindow()
        self.window = window
        if !window.isVisible { window.center() }

        // .accessory apps are not active by default: activate first, then order front and make key.
        // `activate()` is cooperative and can be refused when the request doesn't come from the
        // frontmost app; the deprecated variant still forces it for an accessory app.
        NSApp.activate()
        if !NSApp.isActive { forceActivate() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func forceActivate() {
        (NSApp as LegacyActivating).activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = "OmniPresence Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.setFrameAutosaveName("") // always centered
        window.delegate = self
        window.center()
        return window
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        model.flushPendingEdits()
        // Give key status back to nothing in particular; the app stays an accessory app.
        window?.makeFirstResponder(nil)
    }
}

/// Calls the deprecated `activate(ignoringOtherApps:)` without a deprecation warning.
private protocol LegacyActivating { func activate(ignoringOtherApps flag: Bool) }
extension NSApplication: LegacyActivating {}
