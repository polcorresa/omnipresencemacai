import KeyboardShortcuts
import OmniCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    private enum Field: Hashable { case model, systemPrompt }
    @FocusState private var focus: Field?

    var body: some View {
        Form {
            shortcuts
            ai
            output
            systemPrompt
            general
            if let error = model.saveError {
                Section { ErrorCaption(text: error) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 560, idealHeight: 720)
        .onChange(of: focus) { old, _ in
            switch old {
            case .model: model.commitModel()
            case .systemPrompt: model.commitSystemPrompt()
            case nil: break
            }
        }
    }

    // MARK: Sections

    private var shortcuts: some View {
        Section("Shortcuts") {
            KeyboardShortcuts.Recorder("Ask", name: .ask)
            KeyboardShortcuts.Recorder("Capture & ask", name: .captureAndAsk)
            KeyboardShortcuts.Recorder("Ask about selection", name: .askSelection)
        }
    }

    private var ai: some View {
        Section("AI") {
            if model.providers.count > 1 {
                Picker("Provider", selection: model.binding(\.provider)) {
                    ForEach(model.providers, id: \.self) { Text($0).tag($0) }
                }
            } else {
                LabeledContent("Provider", value: model.config.provider)
            }

            LabeledContent("Model") {
                HStack(spacing: 4) {
                    TextField("Model", text: $model.modelDraft, prompt: Text("CLI default"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .model)
                        .onSubmit { model.commitModel() }
                        .frame(maxWidth: 180)
                    Menu {
                        ForEach(SettingsModel.modelSuggestions(for: model.config.provider), id: \.self) { name in
                            Button(name.isEmpty ? "CLI default" : name) { model.chooseModel(name) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Suggestions")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                TextField("Custom command", text: model.binding(\.customCommand),
                          prompt: Text("mycli --model {model} {prompt}"))
                Text("Any CLI, run without a shell. Placeholders: {prompt} {image} {model} {system}; without {prompt} the prompt goes to stdin. Once set, \"custom\" appears as a provider. No read-only sandbox.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Stepper(value: model.timeoutBinding, in: SettingsModel.timeoutRange, step: 10) {
                LabeledContent("Timeout", value: "\(model.config.timeoutSeconds) s")
            }
        }
    }

    private var output: some View {
        Section {
            Picker("Default output", selection: model.binding(\.defaultOutput)) {
                Text("Clipboard").tag(OutputMode.clipboard)
                Text("Dialog").tag(OutputMode.dialog)
            }
            .pickerStyle(.segmented)
            Toggle("Completion sound", isOn: model.binding(\.completionSound))
            Toggle("Capture & ask sends immediately", isOn: model.binding(\.captureAutoSubmit))
            Picker("Selected text answer", selection: model.binding(\.selectionOutput)) {
                Text("Replace selection").tag(OutputMode.replace)
                Text("Clipboard").tag(OutputMode.clipboard)
                Text("Dialog").tag(OutputMode.dialog)
            }
        } header: {
            Text("Output")
        } footer: {
            Text("⌘↩ uses the other one. Capture & ask without the bar sends the screenshot with \"capturePrompt\" from config.json.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var systemPrompt: some View {
        Section {
            TextEditor(text: $model.systemPromptDraft)
                .font(.body)
                .frame(minHeight: 100, idealHeight: 120)
                .focused($focus, equals: .systemPrompt)
                .scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Reset to default") { model.resetSystemPrompt() }
                    .disabled(model.config.systemPrompt == AppConfig.defaultSystemPrompt
                              && model.systemPromptDraft == AppConfig.defaultSystemPrompt)
            }
        } header: {
            Text("System prompt")
        }
    }

    private var general: some View {
        Section("General") {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Launch at login", isOn: model.launchAtLoginBinding)
                if let error = model.loginItemError {
                    ErrorCaption(text: error)
                } else if model.loginItemNeedsApproval {
                    HStack(spacing: 4) {
                        Text("Needs approval in System Settings › Login Items.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Open…") { model.openLoginItemsSettings() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            HStack {
                Button("Open config.json") { model.openConfigFile() }
                Button("Show in Finder") { model.revealConfigFile() }
                Spacer()
            }
        }
    }
}

private struct ErrorCaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}
