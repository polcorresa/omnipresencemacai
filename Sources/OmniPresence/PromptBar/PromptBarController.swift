import AppKit
import SwiftUI

/// Spotlight-style prompt bar (SPEC §1).
///
/// Behavior:
/// - `show(attachment:)` positions the bar on the screen under the mouse (only when it
///   was hidden), makes it key without activating the app, and focuses the text.
///   Calling it while visible replaces the attachment and keeps the text.
/// - Return submits (ignored if there is no text and no image), ⌘Return submits with
///   `useAlternateOutput = true`. The bar hides, calls `onSubmit`, then clears itself.
/// - Esc, or clicking outside (the panel resigns key), hides, clears, and calls
///   `onCancel(attachment)`.
/// - 📷 hides the bar (keeping text and attachment) and calls `onCaptureRequested`.
/// - ✕ on the thumbnail just drops the attachment from the bar. The file is NOT deleted
///   and no callback fires; stray files are left to the integrator's cache cleanup.
/// - `hide()` only orders the bar out. It fires no callback and keeps the state.
@MainActor
final class PromptBarController: NSObject, PromptBarPresenting, NSWindowDelegate {
    var onSubmit: ((PromptSubmission) -> Void)?
    var onCaptureRequested: (() -> Void)?
    var onCancel: ((URL?) -> Void)?

    /// Labels for the hint line ("↩ primary · ⌘↩ alternate"). Set by the integrator from the config.
    var defaultOutputLabel: (primary: String, alternate: String) = ("Copy", "Show") {
        didSet {
            model.hintPrimary = defaultOutputLabel.primary
            model.hintAlternate = defaultOutputLabel.alternate
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    private let model = PromptBarModel()
    private var panel: PromptPanel?
    private var hostingView: NSHostingView<PromptBarView>?
    /// True while we order the panel out ourselves, so the resulting resign-key isn't treated as a cancel.
    private var isHidingProgrammatically = false
    private var outsideClickMonitor: Any?
    private var appActivationObserver: NSObjectProtocol?
    /// Last height reported by SwiftUI; used to place the panel before it is shown again.
    private var contentHeight: CGFloat = 80

    // MARK: PromptBarPresenting

    func show(attachment: URL?) {
        let panel = panel ?? makePanel()
        model.setAttachment(attachment)

        if !panel.isVisible {
            hostingView?.layoutSubtreeIfNeeded()
            position(panel, height: contentHeight)
        }
        panel.orderFrontRegardless()
        panel.makeKey()
        focusText()
        shownAt = Date()
        installDismissObservers()
    }

    /// When the bar was last shown. Right after the capture crosshair closes, macOS re-activates the
    /// previously frontmost app; that must not count as "the user switched away" and cancel the bar.
    private var shownAt = Date.distantPast
    private static let dismissGracePeriod: TimeInterval = 1.0

    /// True while focus changes are most likely caused by the system, not the user.
    private var inGracePeriod: Bool { Date().timeIntervalSince(shownAt) < Self.dismissGracePeriod }

    /// Inside the grace period, take focus back instead of cancelling.
    private func reclaimFocusOrCancel(_ reason: String) {
        if inGracePeriod {
            AppLog.ui.debug("prompt bar: ignoring \(reason, privacy: .public) during grace period")
            panel?.orderFrontRegardless()
            panel?.makeKey()
            focusText()
        } else {
            AppLog.ui.debug("prompt bar: cancel (\(reason, privacy: .public))")
            cancel()
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        isHidingProgrammatically = true
        panel.orderOut(nil)
        isHidingProgrammatically = false
        removeDismissObservers()
    }

    // MARK: Actions

    private func submit(alternate: Bool) {
        guard model.hasContent else { return }
        let submission = PromptSubmission(
            text: model.text.trimmingCharacters(in: .whitespacesAndNewlines),
            imageURL: model.attachment,
            useAlternateOutput: alternate
        )
        hide()
        onSubmit?(submission)
        model.clear()
    }

    private func cancel() {
        let attachment = model.attachment
        hide()
        model.clear()
        onCancel?(attachment)
    }

    private func requestCapture() {
        hide()
        onCaptureRequested?()
    }

    private func removeAttachment() {
        model.setAttachment(nil)
        focusText()
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard !isHidingProgrammatically, panel?.isVisible == true else { return }
        reclaimFocusOrCancel("resigned key")
    }

    // MARK: Setup

    private func makePanel() -> PromptPanel {
        let initial = NSRect(x: 0, y: 0, width: PromptBarView.width, height: 100)
        let panel = PromptPanel(contentRect: initial)
        panel.delegate = self
        panel.onCancelOperation = { [weak self] in self?.cancel() }

        let background = PromptBackgroundView(frame: initial)
        background.autoresizingMask = [.width, .height]

        let root = PromptBarView(
            model: model,
            onSubmit: { [weak self] alternate in self?.submit(alternate: alternate) },
            onCancel: { [weak self] in self?.cancel() },
            onCapture: { [weak self] in self?.requestCapture() },
            onRemoveAttachment: { [weak self] in self?.removeAttachment() },
            onHeightChange: { [weak self] height in self?.resize(toHeight: height) }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        background.addSubview(hosting)

        panel.contentView = background
        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    /// Centered horizontally, top edge ~25% down the screen that contains the mouse.
    private func position(_ panel: NSPanel, height: CGFloat) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let frame = screen?.frame, let visible = screen?.visibleFrame else { return }
        let width = PromptBarView.width
        let top = min(frame.maxY - frame.height * 0.25, visible.maxY)
        let x = (frame.midX - width / 2).rounded()
        panel.setFrame(NSRect(x: x, y: (top - height).rounded(), width: width, height: height), display: true)
    }

    /// Grow/shrink downward, keeping the top edge fixed.
    private func resize(toHeight height: CGFloat) {
        guard height > 0 else { return }
        contentHeight = ceil(height)
        guard let panel else { return }
        var frame = panel.frame
        guard abs(frame.height - height) > 0.5 else { return }
        let top = frame.maxY
        frame.size.height = ceil(height)
        frame.origin.y = top - frame.size.height
        panel.setFrame(frame, display: true, animate: false)
        panel.invalidateShadow()
    }

    private func focusText() {
        guard let panel else { return }
        if let textView = model.textView {
            panel.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        } else {
            // The SwiftUI tree hasn't built the text view yet; try again next runloop turn.
            DispatchQueue.main.async { [weak self] in
                guard let self, let textView = self.model.textView else { return }
                self.panel?.makeFirstResponder(textView)
            }
        }
    }

    // Backups for "click outside = Esc": because the app is never activated, the panel
    // doesn't always get windowDidResignKey when the user clicks or ⌘Tabs elsewhere.
    // Global mouse monitors need no Accessibility permission.
    private func installDismissObservers() {
        if appActivationObserver == nil {
            appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                MainActor.assumeIsolated {
                    guard let self, self.isVisible else { return }
                    self.reclaimFocusOrCancel("app activated: \(app?.localizedName ?? "?")")
                }
            }
        }
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.cancel()
            }
        }
    }

    private func removeDismissObservers() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver) }
        appActivationObserver = nil
    }
}
