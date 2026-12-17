import AppKit
import ApplicationServices

/// The selected text and the app it came from (where a "replace" answer is pasted back).
struct SelectionContext: Equatable {
    var text: String
    var appPID: pid_t
    var appName: String
}

enum SelectionError: LocalizedError, Equatable {
    case accessibilityDenied
    case noSelection
    case targetChanged(String)

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            return "OmniPresence needs Accessibility permission to read and replace selected text. "
                + "Enable it in System Settings › Privacy & Security › Accessibility."
        case .noSelection:
            return "No text selected."
        case .targetChanged(let app):
            return "You switched away from \(app), so the answer was copied to the clipboard instead of replacing the selection."
        }
    }
}

/// Reads the selection in the frontmost app and pastes answers over it.
///
/// Reading tries the Accessibility API first (`kAXSelectedTextAttribute`: no clipboard
/// side-effects, works in most native apps), then falls back to a synthetic ⌘C (browsers,
/// Electron apps), restoring the clipboard afterwards. Replacing always pastes with a
/// synthetic ⌘V and then restores the clipboard. Both need the Accessibility permission.
@MainActor
final class SelectionService {
    static let maxLength = 20_000

    var hasPermission: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt (which also adds the app to the Accessibility list).
    func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    // MARK: - Read

    func readSelection() async throws -> SelectionContext {
        guard hasPermission else { throw SelectionError.accessibilityDenied }
        guard let app = NSWorkspace.shared.frontmostApplication else { throw SelectionError.noSelection }
        let pid = app.processIdentifier
        let name = app.localizedName ?? "the previous app"

        // The hotkey's modifiers may still be held; they would turn ⌘C into ⌥⇧⌘C.
        await waitForModifierRelease()

        var text = axSelectedText(pid: pid)
        if text?.isEmpty ?? true {
            text = await copySelectionViaPasteboard()
        }
        guard var text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SelectionError.noSelection
        }
        if text.count > Self.maxLength { text = String(text.prefix(Self.maxLength)) }
        return SelectionContext(text: text, appPID: pid, appName: name)
    }

    private func axSelectedText(pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    private func copySelectionViaPasteboard() async -> String? {
        let pasteboard = NSPasteboard.general
        let saved = PasteboardSnapshot(pasteboard)
        let before = pasteboard.changeCount
        postKey(KeyCode.c, command: true)

        // Wait up to ~400 ms for the app to put the selection on the clipboard.
        var copied: String?
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(20))
            if pasteboard.changeCount != before {
                copied = pasteboard.string(forType: .string)
                break
            }
        }
        if pasteboard.changeCount != before { saved.restore(to: pasteboard) }
        return copied
    }

    // MARK: - Replace

    /// Pastes `text` over the selection in `context`'s app. Throws `.targetChanged` (without
    /// pasting) if that app is no longer frontmost.
    func replaceSelection(in context: SelectionContext, with text: String) async throws {
        guard hasPermission else { throw SelectionError.accessibilityDenied }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == context.appPID else {
            throw SelectionError.targetChanged(context.appName)
        }
        await waitForModifierRelease()

        let pasteboard = NSPasteboard.general
        let saved = PasteboardSnapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        postKey(KeyCode.v, command: true)

        // Give the target app time to read the clipboard before restoring it.
        try? await Task.sleep(for: .milliseconds(500))
        saved.restore(to: pasteboard)
    }

    // MARK: - Helpers

    private enum KeyCode {
        static let c: CGKeyCode = 8
        static let v: CGKeyCode = 9
    }

    private func postKey(_ key: CGKeyCode, command: Bool) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        let flags: CGEventFlags = command ? .maskCommand : []
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    private func waitForModifierRelease() async {
        for _ in 0..<50 { // up to ~1 s
            let held = NSEvent.modifierFlags.intersection([.command, .option, .shift, .control])
            if held.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// A full copy of the clipboard (every item and type), so it can be put back exactly.
private struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
