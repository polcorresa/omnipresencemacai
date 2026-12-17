import AppKit
import ImageIO
import SwiftUI

/// State shared between `PromptBarController` and the SwiftUI content.
@MainActor
final class PromptBarModel: ObservableObject {
    @Published var text = ""
    @Published private(set) var attachment: URL?
    @Published private(set) var thumbnail: NSImage?
    @Published var hintPrimary = "Copy"
    @Published var hintAlternate = "Show"
    @Published var textHeight: CGFloat = 28

    /// Set by `PromptTextView` so the controller can focus it.
    weak var textView: NSTextView?

    var hasContent: Bool {
        attachment != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func setAttachment(_ url: URL?) {
        guard url != attachment else { return }
        attachment = url
        thumbnail = url.flatMap { Self.loadThumbnail($0, maxPixel: 240) }
    }

    func clear() {
        text = ""
        setAttachment(nil)
    }

    /// Downsampled thumbnail so full-resolution Retina screenshots stay cheap.
    private static func loadThumbnail(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
    }
}

struct PromptBarView: View {
    static let width: CGFloat = 680

    @ObservedObject var model: PromptBarModel
    var onSubmit: (Bool) -> Void
    var onCancel: () -> Void
    var onCapture: () -> Void
    var onRemoveAttachment: () -> Void
    var onHeightChange: (CGFloat) -> Void

    private let font = NSFont.systemFont(ofSize: 20, weight: .regular)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(height: 26)

                ZStack(alignment: .topLeading) {
                    if model.text.isEmpty {
                        Text("Ask anything…")
                            .font(.system(size: 20))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                    PromptTextView(
                        model: model,
                        font: font,
                        maxHeight: 240,
                        onSubmit: onSubmit,
                        onCancel: onCancel
                    )
                    .frame(height: model.textHeight)
                }

                Button(action: onCapture) {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Capture a region of the screen")
            }

            if let thumbnail = model.thumbnail {
                AttachmentThumbnail(image: thumbnail, onRemove: onRemoveAttachment)
                    .padding(.leading, 30)
            }

            Text("↩ \(model.hintPrimary)  ·  ⌘↩ \(model.hintAlternate)  ·  ⇧↩ new line")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.leading, 30)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
    }
}

private struct AttachmentThumbnail: View {
    let image: NSImage
    let onRemove: () -> Void

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: 88, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.65))
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .help("Remove screenshot")
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
    }
}
