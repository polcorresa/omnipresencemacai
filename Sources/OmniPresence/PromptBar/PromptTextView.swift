import AppKit
import SwiftUI

/// NSTextView with prompt-bar key handling:
/// - Return → submit, ⌘Return → submit with the alternate output
/// - ⇧Return / ⌥Return → newline
/// - Esc → cancel
/// - ⌘X/C/V/A/Z/⇧⌘Z work even though an `.accessory` app has no Edit menu.
final class PromptNSTextView: NSTextView {
    var onSubmit: ((_ alternate: Bool) -> Void)?
    var onCancel: (() -> Void)?

    private static let returnKeyCodes: Set<UInt16> = [36, 76] // Return, keypad Enter
    private static let escapeKeyCode: UInt16 = 53

    override func keyDown(with event: NSEvent) {
        // Let an input method finish its composition first.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if Self.returnKeyCodes.contains(event.keyCode) {
            if mods.contains(.shift) || mods.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSubmit?(mods.contains(.command))
            }
            return
        }
        if event.keyCode == Self.escapeKeyCode {
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command) else { return super.performKeyEquivalent(with: event) }

        if Self.returnKeyCodes.contains(event.keyCode), !hasMarkedText() {
            onSubmit?(true)
            return true
        }
        let shift = mods.contains(.shift)
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "x": cut(nil)
        case "c": copy(nil)
        case "v": pasteAsPlainText(nil)
        case "a": selectAll(nil)
        case "z":
            if shift { undoManager?.redo() } else { undoManager?.undo() }
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

/// Auto-growing multi-line text input with a placeholder, backed by `PromptNSTextView`.
struct PromptTextView: NSViewRepresentable {
    @ObservedObject var model: PromptBarModel
    var font: NSFont
    var maxHeight: CGFloat
    var onSubmit: (Bool) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = PromptNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = model.text

        scrollView.documentView = textView
        context.coordinator.textView = textView
        model.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        if textView.string != model.text {
            textView.string = model.text
            textView.undoManager?.removeAllActions(withTarget: textView.textStorage as Any)
        }
        DispatchQueue.main.async { context.coordinator.remeasure() }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView
        weak var textView: PromptNSTextView?

        init(_ parent: PromptTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if parent.model.text != textView.string { parent.model.text = textView.string }
            remeasure()
        }

        func remeasure() {
            guard let textView, let layoutManager = textView.layoutManager,
                  let container = textView.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let lineHeight = layoutManager.defaultLineHeight(for: parent.font)
            let used = max(layoutManager.usedRect(for: container).height, lineHeight)
            let height = min(ceil(used + textView.textContainerInset.height * 2), parent.maxHeight)
            if abs(parent.model.textHeight - height) > 0.5 { parent.model.textHeight = height }
        }
    }
}
