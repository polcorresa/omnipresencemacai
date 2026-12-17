import AppKit
import KeyboardShortcuts
import OmniCore

/// Wires every component together (SPEC.md):
/// hotkeys → (capture) → prompt bar → RequestRunner → clipboard / dialog / error panel,
/// plus the menu bar item, settings, login item and config live-reload.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // Core
    private let configStore = JSONConfigStore()
    private let logger = JSONLLogger()
    private let registry = ProviderRegistry.default
    private var environment: ShellEnvironment?
    private var environmentTask: Task<ShellEnvironment, Never>?
    private var runner: RequestRunner?

    // UI
    private let promptBar = PromptBarController()
    private let output = OutputController()
    private let capture = ScreenCaptureService()
    private let selection = SelectionService()
    private let loginItems = LoginItemManager()
    private lazy var settings = SettingsWindowController(
        configStore: configStore,
        detectedProviders: { [weak self] in
            guard let self, let env = self.environment else { return [] }
            return self.registry.detect(in: env, config: self.configStore.config).map(\.id)
        },
        configFileURL: configStore.fileURL,
        loginItems: loginItems
    )
    private var statusItem: NSStatusItem?

    // Capture files we own until the request that uses them is done.
    /// Screenshot currently attached to the prompt bar.
    private var barAttachment: URL?
    /// Screenshot of the request in flight (deleted when it finishes or is replaced).
    private var inFlightImage: URL?
    private var isCapturing = false

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let firstRun = !UserDefaults.standard.bool(forKey: "didShowWelcome")

        setUpStatusItem()
        setUpPromptBar()
        setUpHotkeys()
        capture.purgeStaleCaptures()
        _ = loginItems.syncWithConfig(configStore.config)
        applyConfig(configStore.config)
        configStore.observe { [weak self] config in
            MainActor.assumeIsolated { self?.applyConfig(config) }
        }

        // GUI apps don't inherit the shell PATH: load it once, in the background.
        let task = Task { await ShellEnvironmentLoader.load() }
        environmentTask = task
        Task { [weak self] in
            let env = await task.value
            self?.environmentDidLoad(env)
        }

        if firstRun {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
            showWelcome()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        runner?.cancelCurrent()
        capture.discard(inFlightImage)
        capture.discard(barAttachment)
        logger.flush()
    }

    private func environmentDidLoad(_ env: ShellEnvironment) {
        environment = env
        let config = configStore.config
        let provider = registry.resolve(id: config.provider, in: env, config: config) ?? ClaudeProvider()
        let runner = RequestRunner(provider: provider, config: config, environment: env, logger: logger)
        runner.onRunningChange = { [weak self] running in self?.setBusy(running) }
        self.runner = runner
    }

    private func applyConfig(_ config: AppConfig) {
        promptBar.defaultOutputLabel = config.defaultOutput == .clipboard ? ("Copy", "Show") : ("Show", "Copy")
        guard let runner else { return }
        runner.config = config
        if runner.provider.id != config.provider, let env = environment,
           let provider = registry.resolve(id: config.provider, in: env, config: config) {
            runner.provider = provider
        }
    }

    // MARK: - Hotkeys

    private func setUpHotkeys() {
        KeyboardShortcuts.onKeyUp(for: .ask) { [weak self] in
            MainActor.assumeIsolated { self?.askHotkey() }
        }
        KeyboardShortcuts.onKeyUp(for: .captureAndAsk) { [weak self] in
            MainActor.assumeIsolated { self?.captureThenAsk() }
        }
        KeyboardShortcuts.onKeyUp(for: .askSelection) { [weak self] in
            MainActor.assumeIsolated { self?.askAboutSelection() }
        }
    }

    /// ⌥⇧T: read the selection in the frontmost app and send it straight away.
    private func askAboutSelection() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let context = try await self.selection.readSelection()
                AppLog.ui.info("selection: \(context.text.count, privacy: .public) chars from \(context.appName, privacy: .public)")
                let config = self.configStore.config
                let prompt = config.selectionPrompt + "\n\n<selected_text>\n" + context.text + "\n</selected_text>"
                self.submit(PromptSubmission(text: prompt, imageURL: nil, useAlternateOutput: false), selection: context)
            } catch let error as SelectionError {
                AppLog.ui.error("selection: \(error.localizedDescription, privacy: .public)")
                self.output.presentError(error.localizedDescription)
                if error == .accessibilityDenied { self.selection.requestPermission() }
            } catch {
                self.output.presentError(error.localizedDescription)
            }
        }
    }

    private func askHotkey() {
        // Re-pressing while open keeps the attachment (show(nil) would drop it).
        promptBar.show(attachment: barAttachment)
    }

    /// ⌥⇧Space, or 📷 in the bar: crosshair first, then the bar with the image attached.
    private func captureThenAsk() {
        guard !isCapturing else { return }
        if promptBar.isVisible { promptBar.hide() }
        isCapturing = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }
            do {
                AppLog.capture.info("capture: starting (permission=\(self.capture.hasPermission, privacy: .public))")
                let url = try await self.capture.capture()
                AppLog.capture.info("capture: finished, file=\(url?.lastPathComponent ?? "none (cancelled)", privacy: .public)")
                let config = self.configStore.config
                if let url, !self.promptBarHasDraft, config.captureAutoSubmit {
                    // ⌥⇧Space: no bar, send the screenshot straight away.
                    self.capture.discard(self.barAttachment)
                    self.barAttachment = nil
                    self.submit(PromptSubmission(text: config.capturePrompt, imageURL: url, useAlternateOutput: false))
                } else if let url {
                    self.capture.discard(self.barAttachment)
                    self.barAttachment = url
                    self.promptBar.show(attachment: url)
                } else if self.barAttachment != nil || self.promptBarHasDraft {
                    // Esc on the crosshair after 📷: bring the bar back as it was.
                    self.promptBar.show(attachment: self.barAttachment)
                }
            } catch let error as CaptureError {
                AppLog.capture.error("capture: failed: \(error.localizedDescription, privacy: .public)")
                self.output.presentError(error.localizedDescription)
                if case .permissionDenied = error { self.capture.requestPermission() }
            } catch {
                self.output.presentError(error.localizedDescription)
            }
        }
    }

    /// True after 📷 hid the bar mid-draft (text is kept by the controller).
    private var promptBarHasDraft = false

    // MARK: - Prompt bar → runner → output

    private func setUpPromptBar() {
        promptBar.onSubmit = { [weak self] submission in self?.submit(submission) }
        promptBar.onCaptureRequested = { [weak self] in
            self?.promptBarHasDraft = true
            self?.captureThenAsk()
        }
        promptBar.onCancel = { [weak self] attachment in
            guard let self else { return }
            AppLog.ui.info("prompt bar cancelled (attachment=\(attachment != nil, privacy: .public))")
            self.promptBarHasDraft = false
            self.capture.discard(attachment)
            if attachment != self.barAttachment { self.capture.discard(self.barAttachment) }
            self.barAttachment = nil
        }
    }

    private func submit(_ submission: PromptSubmission, selection context: SelectionContext? = nil) {
        AppLog.ui.info("submit (image=\(submission.imageURL != nil, privacy: .public), alternate=\(submission.useAlternateOutput, privacy: .public))")
        promptBarHasDraft = false
        // An image removed with ✕ is no longer in the submission: delete it now.
        if let attached = barAttachment, attached != submission.imageURL { capture.discard(attached) }
        barAttachment = nil

        let config = configStore.config
        let mode: OutputMode = context != nil
            ? config.selectionOutput
            : (submission.useAlternateOutput ? config.defaultOutput.other : config.defaultOutput)
        let request = AIRequest(prompt: submission.text, imageURL: submission.imageURL, outputMode: mode)

        // One request at a time: the runner kills the previous one (without calling its completion).
        capture.discard(inFlightImage)
        inFlightImage = submission.imageURL

        Task { [weak self] in
            guard let self else { return }
            if self.runner == nil, let task = self.environmentTask { _ = await task.value }
            guard let runner = self.runner else { return }
            runner.submit(request) { [weak self] result in
                guard let self else { return }
                if self.inFlightImage == request.imageURL {
                    self.capture.discard(self.inFlightImage)
                    self.inFlightImage = nil
                }
                switch result {
                case .success(let answer):
                    let sound = self.configStore.config.completionSound
                    if mode == .replace, let context {
                        self.replace(context, with: answer, playSound: sound)
                    } else {
                        self.output.present(answer: answer, mode: mode, playSound: sound)
                    }
                case .failure(.cancelled):
                    break
                case .failure(let error):
                    self.output.presentError(error.userMessage)
                }
            }
        }
    }

    /// Pastes the answer over the original selection; falls back to the clipboard (plus a notice)
    /// if the user switched apps meanwhile or pasting isn't possible.
    private func replace(_ context: SelectionContext, with answer: String, playSound: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.selection.replaceSelection(in: context, with: answer)
                self.output.present(answer: answer, mode: .replace, playSound: playSound)
            } catch {
                self.output.present(answer: answer, mode: .clipboard, playSound: playSound)
                self.output.presentError(error.localizedDescription)
            }
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.statusBarImage()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// A solid rounded square. Drawn as a template image so the menu bar tints it for light and dark mode.
    private static func statusBarImage() -> NSImage {
        let canvas = NSSize(width: 18, height: 18)
        let side: CGFloat = 13
        let image = NSImage(size: canvas, flipped: false) { _ in
            let rect = NSRect(x: (canvas.width - side) / 2, y: (canvas.height - side) / 2, width: side, height: side)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "OmniPresence"
        return image
    }

    /// The only sign of a running request: the icon dims.
    private func setBusy(_ busy: Bool) {
        statusItem?.button?.alphaValue = busy ? 0.4 : 1
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let error = configStore.lastError {
            let item = NSMenuItem(title: "⚠︎ config.json is invalid — using last good settings", action: #selector(openConfig), keyEquivalent: "")
            item.target = self
            item.toolTip = error
            menu.addItem(item)
        }
        if !selection.hasPermission {
            menu.addItem(item("⚠︎ Grant Accessibility (for selected text)…", #selector(grantAccessibility)))
        }
        if !capture.hasPermission {
            menu.addItem(item("⚠︎ Grant Screen Recording (for capture)…", #selector(grantScreenRecording)))
        }
        if environment != nil, let provider = runner?.provider, let env = environment,
           env.executableURL(named: provider.id) == nil {
            menu.addItem(disabled("⚠︎ \(provider.id) not found on PATH"))
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }

        let ask = item("Ask…", #selector(menuAsk))
        ask.setShortcut(for: .ask)
        menu.addItem(ask)
        let cap = item("Capture & Ask…", #selector(menuCapture))
        cap.setShortcut(for: .captureAndAsk)
        menu.addItem(cap)
        let sel = item("Ask About Selection", #selector(menuSelection))
        sel.setShortcut(for: .askSelection)
        menu.addItem(sel)

        let last = item("Last Answer", #selector(showLastAnswer))
        last.isEnabled = output.hasLastAnswer
        menu.addItem(last)
        if runner?.isRunning == true {
            menu.addItem(item("Stop Current Request", #selector(stopCurrent)))
        }

        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(item("Open Logs", #selector(openLogs)))
        menu.addItem(.separator())
        menu.addItem(item("Quit OmniPresence", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func menuAsk() { askHotkey() }
    @objc private func menuCapture() { captureThenAsk() }
    @objc private func menuSelection() { askAboutSelection() }
    @objc private func grantAccessibility() { selection.requestPermission() }
    @objc private func showLastAnswer() { output.showLastAnswer() }
    @objc private func openSettings() { settings.showSettings() }
    @objc private func grantScreenRecording() { capture.requestPermission() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func stopCurrent() {
        runner?.cancelCurrent()
        capture.discard(inFlightImage)
        inFlightImage = nil
    }

    @objc private func openLogs() {
        try? FileManager.default.createDirectory(at: logger.logsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(logger.logsDirectory)
    }

    @objc private func openConfig() {
        NSWorkspace.shared.open(configStore.fileURL)
    }

    // MARK: - First run

    private func showWelcome() {
        let ask = KeyboardShortcuts.getShortcut(for: .ask)?.description ?? "⌥Space"
        let cap = KeyboardShortcuts.getShortcut(for: .captureAndAsk)?.description ?? "⌥⇧Space"
        let alert = NSAlert()
        alert.messageText = "OmniPresence is running"
        alert.informativeText = """
        \(ask) to ask · \(cap) to capture & ask.
        It lives in the menu bar (✦). Settings: \(configStore.fileURL.path)
        """
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
