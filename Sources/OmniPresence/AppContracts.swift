// UI-side contracts for OmniPresence. See SPEC.md.
// Owned by the integrator: parallel tasks code against these and must NOT change them.

import AppKit
import KeyboardShortcuts
import OmniCore

// MARK: - Hotkeys (recorded in Settings, handled by the AppDelegate)

extension KeyboardShortcuts.Name {
    /// ⌥Space: open the text-only prompt bar.
    static let ask = Self("ask", default: .init(.space, modifiers: [.option]))
    /// ⌥⇧Space: capture a region first, then open the prompt bar with it attached.
    static let captureAndAsk = Self("captureAndAsk", default: .init(.space, modifiers: [.option, .shift]))
    /// ⌥⇧T: send the selected text in any app straight to the AI.
    static let askSelection = Self("askSelection", default: .init(.t, modifiers: [.option, .shift]))
}

// MARK: - Prompt bar

struct PromptSubmission: Equatable {
    var text: String
    var imageURL: URL?
    /// true when submitted with ⌘Enter (use `defaultOutput.other`).
    var useAlternateOutput: Bool
}

@MainActor
protocol PromptBarPresenting: AnyObject {
    /// Called with the submission; the bar has already hidden itself.
    var onSubmit: ((PromptSubmission) -> Void)? { get set }
    /// The 📷 button was pressed. The bar hides itself; the integrator runs a capture and calls `show(attachment:)` again.
    var onCaptureRequested: (() -> Void)? { get set }
    /// Esc / dismissed without sending. Passes the attachment (if any) so it can be deleted.
    var onCancel: ((URL?) -> Void)? { get set }

    /// Show centered on the screen containing the mouse, focused, optionally with an attached screenshot.
    /// Showing again while visible replaces the attachment and keeps the typed text.
    func show(attachment: URL?)
    func hide()
    var isVisible: Bool { get }
}

// MARK: - Output

@MainActor
protocol OutputPresenting: AnyObject {
    /// Deliver a finished answer: clipboard (+ optional sound) or the floating Markdown dialog.
    func present(answer: String, mode: OutputMode, playSound: Bool)
    /// Show the error panel (always visible, breaks the silence).
    func presentError(_ message: String)
    /// Reopen the most recent answer in the dialog. No-op if none.
    func showLastAnswer()
    var hasLastAnswer: Bool { get }
}

// MARK: - Screen capture

@MainActor
protocol ScreenCapturing: AnyObject {
    /// Runs the native crosshair (`screencapture -i`). Returns the PNG URL in
    /// ~/Library/Caches/OmniPresence/, or nil if the user pressed Esc.
    func capture() async throws -> URL?
    /// Delete a capture file. Safe to call with nil or an already-deleted URL.
    func discard(_ url: URL?)
    /// CGPreflightScreenCaptureAccess().
    var hasPermission: Bool { get }
    /// Request access and/or open the Screen Recording pane in System Settings.
    func requestPermission()
}

// MARK: - Settings window

@MainActor
protocol SettingsPresenting: AnyObject {
    func showSettings()
}
