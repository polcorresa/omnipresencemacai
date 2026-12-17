import AppKit
import SwiftUI

/// Borderless, non-activating floating panel that can become key (so Esc works)
/// without activating the app, and stays visible when the user clicks elsewhere.
final class FloatingPanel: NSPanel {
    /// Called when Esc is pressed while the panel is key.
    var onEscape: (() -> Void)?

    private var fadeGeneration = 0

    init(cornerRadius: CGFloat = 14) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        contentView = effect
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Hosts a SwiftUI view on top of the vibrancy background.
    func setRootView<V: View>(_ view: V) -> NSHostingView<V> {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let container = contentView!
        container.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return hosting
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 /* Esc */ {
            onEscape?()
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    // MARK: - Showing / hiding

    /// Fades in (or just brings to front if already visible), never activating the app.
    /// With `takeFocus` false the panel appears without stealing keystrokes from whatever the user
    /// is typing in; it becomes key (so Esc works) once clicked.
    func present(takeFocus: Bool = true) {
        fadeGeneration += 1
        let wasVisible = isVisible && alphaValue > 0.99
        if !isVisible { alphaValue = 0 }
        if takeFocus { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
        guard !wasVisible else { alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        guard isVisible else { return }
        fadeGeneration += 1
        let generation = fadeGeneration
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fadeGeneration == generation else { return }
                self.orderOut(nil)
                self.alphaValue = 1
            }
        })
    }

    // MARK: - Placement

    /// The screen containing the mouse cursor (falls back to the main screen).
    static func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Top-center position on `screen` for a panel of `size`.
    static func topCenterFrame(size: NSSize, on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let topInset = min(120, visible.height * 0.1)
        let x = visible.midX - size.width / 2
        let y = visible.maxY - topInset - size.height
        return NSRect(x: x.rounded(), y: max(visible.minY, y).rounded(), width: size.width, height: size.height)
    }
}
