import AppKit
import OmniCore
import SwiftUI

/// Delivers finished answers (clipboard or floating Markdown panel) and shows error panels.
/// In-memory only: the last answer is lost on quit.
@MainActor
final class OutputController: OutputPresenting {
    private(set) var lastAnswer: String?
    var hasLastAnswer: Bool { lastAnswer != nil }

    private let answerModel = AnswerModel()
    private var answerPanel: FloatingPanel?
    private var answerHosting: NSHostingView<AnswerView>?

    private let errorModel = ErrorModel()
    private var errorPanel: FloatingPanel?
    private var errorDismissTask: Task<Void, Never>?
    private var errorHovered = false

    static let maxAnswerWidth: CGFloat = 720
    static let errorAutoDismiss: Duration = .seconds(8)

    init() {}

    // MARK: - OutputPresenting

    func present(answer: String, mode: OutputMode, playSound: Bool) {
        lastAnswer = answer
        switch mode {
        case .replace:
            // Already pasted over the selection by the integrator: just remember it and chime.
            if playSound { playCompletionSound() }
        case .clipboard:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(answer, forType: .string)
            if playSound { playCompletionSound() }
        case .dialog:
            showAnswerPanel(answer)
        }
    }

    func presentError(_ message: String) {
        let panel = makeErrorPanelIfNeeded()
        errorModel.message = message
        guard let screen = FloatingPanel.screenWithMouse() else { return }
        let measured = NSHostingController(rootView: ErrorView(model: errorModel))
            .sizeThatFits(in: NSSize(width: ErrorView.width, height: screen.visibleFrame.height * 0.7))
        let size = NSSize(width: ErrorView.width, height: ceil(max(60, measured.height)))
        panel.setFrame(FloatingPanel.topCenterFrame(size: size, on: screen), display: true)
        panel.present(takeFocus: false)
        errorHovered = false
        scheduleErrorDismiss()
    }

    func showLastAnswer() {
        guard let lastAnswer else { return }
        showAnswerPanel(lastAnswer)
    }

    // MARK: - Answer panel

    private func showAnswerPanel(_ answer: String) {
        let panel = makeAnswerPanelIfNeeded()
        let screen = FloatingPanel.screenWithMouse()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        answerModel.width = min(Self.maxAnswerWidth, visible.width - 48)
        answerModel.maxContentHeight = max(120, visible.height * 0.7 - AnswerView.headerHeight)
        answerModel.copied = false
        if answerModel.answer != answer {
            answerModel.answer = answer
            answerModel.contentHeight = estimatedHeight(for: answer)
        }

        // Force a layout pass so the measured Markdown height is known before showing.
        answerHosting?.layoutSubtreeIfNeeded()
        let size = answerPanelSize()
        if let screen {
            panel.setFrame(FloatingPanel.topCenterFrame(size: size, on: screen), display: true)
        }
        panel.present(takeFocus: false)
    }

    private func answerPanelSize() -> NSSize {
        let content = max(1, min(answerModel.contentHeight, answerModel.maxContentHeight))
        // header + divider + scroll area
        return NSSize(width: answerModel.width, height: ceil(AnswerView.headerHeight + 1 + content))
    }

    /// Rough initial guess so the first frame isn't wildly off before SwiftUI measures.
    private func estimatedHeight(for answer: String) -> CGFloat {
        let charsPerLine = max(40, answerModel.width / 7.5)
        let lines = answer.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int(ceil(Double($1.count) / charsPerLine))) }
        return CGFloat(lines) * 20 + 28
    }

    /// Resize keeping the top edge fixed when the measured content height changes.
    private func resizeAnswerPanelKeepingTop() {
        guard let panel = answerPanel else { return }
        let size = answerPanelSize()
        var frame = panel.frame
        guard abs(frame.height - size.height) > 0.5 || abs(frame.width - size.width) > 0.5 else { return }
        let top = frame.maxY
        frame.origin.x += (frame.width - size.width) / 2
        frame.size = size
        frame.origin.y = top - size.height
        if let screen = panel.screen ?? FloatingPanel.screenWithMouse(), frame.minY < screen.visibleFrame.minY {
            frame.origin.y = screen.visibleFrame.minY
        }
        panel.setFrame(frame, display: true)
    }

    private func makeAnswerPanelIfNeeded() -> FloatingPanel {
        if let answerPanel { return answerPanel }
        let panel = FloatingPanel()
        answerHosting = panel.setRootView(AnswerView(model: answerModel))
        panel.onEscape = { [weak self] in self?.closeAnswerPanel() }
        answerModel.onClose = { [weak self] in self?.closeAnswerPanel() }
        answerModel.onContentHeightChange = { [weak self] in
            // Defer out of the SwiftUI update pass before touching the window frame.
            DispatchQueue.main.async { self?.resizeAnswerPanelKeepingTop() }
        }
        answerPanel = panel
        return panel
    }

    private func closeAnswerPanel() {
        answerPanel?.dismiss()
    }

    // MARK: - Error panel

    private func makeErrorPanelIfNeeded() -> FloatingPanel {
        if let errorPanel { return errorPanel }
        let panel = FloatingPanel()
        _ = panel.setRootView(ErrorView(model: errorModel))
        panel.onEscape = { [weak self] in self?.closeErrorPanel() }
        errorModel.onDismiss = { [weak self] in self?.closeErrorPanel() }
        errorModel.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.errorHovered = hovering
            if hovering {
                self.errorDismissTask?.cancel()
            } else {
                self.scheduleErrorDismiss()
            }
        }
        errorPanel = panel
        return panel
    }

    private func scheduleErrorDismiss() {
        errorDismissTask?.cancel()
        errorDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.errorAutoDismiss)
            guard !Task.isCancelled, let self, !self.errorHovered else { return }
            self.closeErrorPanel()
        }
    }

    private func closeErrorPanel() {
        errorDismissTask?.cancel()
        errorDismissTask = nil
        errorPanel?.dismiss()
    }

    // MARK: - Sound

    private func playCompletionSound() {
        guard let sound = NSSound(named: "Tink")?.copy() as? NSSound else { return }
        sound.volume = 0.35
        sound.play()
    }
}
