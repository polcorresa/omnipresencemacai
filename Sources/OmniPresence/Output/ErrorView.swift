import SwiftUI

@MainActor
final class ErrorModel: ObservableObject {
    @Published var message: String = ""
    var onDismiss: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
}

struct ErrorView: View {
    @ObservedObject var model: ErrorModel

    static let width: CGFloat = 420

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 22))
                .foregroundStyle(.yellow)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("OmniPresence")
                    .font(.system(size: 13, weight: .semibold))
                Text(model.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(12)
                HStack {
                    Spacer()
                    Button("Dismiss") { model.onDismiss?() }
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 6)
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
        .onHover { model.onHoverChange?($0) }
    }
}
