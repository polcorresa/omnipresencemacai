import AppKit
import MarkdownUI
import SwiftUI

@MainActor
final class AnswerModel: ObservableObject {
    @Published var answer: String = ""
    @Published var width: CGFloat = 720
    @Published var maxContentHeight: CGFloat = 600
    @Published var contentHeight: CGFloat = 0
    @Published var copied = false

    var onClose: (() -> Void)?
    var onContentHeightChange: (() -> Void)?

    private var copiedReset: Task<Void, Never>?

    func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(answer, forType: .string)
        copied = true
        copiedReset?.cancel()
        copiedReset = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct AnswerView: View {
    @ObservedObject var model: AnswerModel

    static let headerHeight: CGFloat = 36

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            ScrollView(.vertical) {
                Markdown(model.answer)
                    .markdownTheme(.omni)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                        }
                    )
            }
            .scrollIndicators(.automatic)
            .frame(height: max(1, min(model.contentHeight, model.maxContentHeight)))
        }
        .frame(width: model.width)
        .onPreferenceChange(ContentHeightKey.self) { height in
            let rounded = ceil(height)
            guard abs(rounded - model.contentHeight) > 0.5 else { return }
            model.contentHeight = rounded
            model.onContentHeightChange?()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("OmniPresence")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: model.copy) {
                Label(model.copied ? "Copied" : "Copy",
                      systemImage: model.copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(HeaderButtonStyle())
            .help("Copy answer")

            Button(action: { model.onClose?() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 12, height: 12)
            }
            .buttonStyle(HeaderButtonStyle())
            .help("Close (Esc)")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight)
    }
}

struct HeaderButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.09 : 0)))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension Theme {
    /// Transparent-background theme that sits on the vibrancy material and adapts to light/dark.
    @MainActor static let omni = Theme()
        .text {
            FontSize(14)
            ForegroundColor(.primary)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            BackgroundColor(Color.primary.opacity(0.08))
        }
        .strong { FontWeight(.semibold) }
        .link { ForegroundColor(.accentColor) }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: 16, bottom: 8)
                .markdownTextStyle { FontWeight(.bold); FontSize(.em(1.5)) }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: 14, bottom: 6)
                .markdownTextStyle { FontWeight(.bold); FontSize(.em(1.28)) }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: 12, bottom: 6)
                .markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.12)) }
        }
        .heading4 { configuration in
            configuration.label
                .markdownMargin(top: 10, bottom: 4)
                .markdownTextStyle { FontWeight(.semibold) }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 0, bottom: 10)
        }
        .listItem { configuration in
            configuration.label.markdownMargin(top: .em(0.2))
        }
        .blockquote { configuration in
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 3)
                configuration.label
                    .markdownTextStyle { ForegroundColor(.secondary) }
                    .padding(.leading, 10)
            }
            .fixedSize(horizontal: false, vertical: true)
            .markdownMargin(top: 0, bottom: 10)
        }
        .codeBlock { configuration in
            ScrollView(.horizontal) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.25))
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.86))
                    }
                    .padding(12)
            }
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .markdownMargin(top: 0, bottom: 12)
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(color: Color.primary.opacity(0.15)))
                .markdownMargin(top: 0, bottom: 12)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 { FontWeight(.semibold) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
        }
        .thematicBreak {
            Divider().markdownMargin(top: 12, bottom: 12)
        }
}
