// ScreenCaptureService: region capture via the system `screencapture -i` crosshair.
//
// Design notes
// ------------
// * The crosshair is the native one (same as ⌘⇧4): Space toggles window mode, Esc cancels.
//   `-x` mutes the shutter sound (the app is silent by design).
// * The process is awaited through `terminationHandler` + a continuation, so the main
//   thread is never blocked. Cancelling the awaiting Task terminates screencapture.
// * Cancel detection: when the user presses Esc, screencapture exits without writing the
//   output file. We don't rely on the exit status (it's not documented and has changed
//   between macOS releases); "no file / empty file" ⇒ nil.
// * Permission: `screencapture` is a platform binary, but TCC attributes the capture to the
//   *responsible* process — i.e. this app (or the terminal when run with `swift run`).
//   Without Screen Recording access, since macOS 10.15 it does NOT fail: the crosshair still
//   appears and it writes a PNG that contains only the desktop wallpaper, the menu bar and
//   the calling app's own windows (other apps' window contents are omitted). That silent
//   garbage would be sent to the AI, so `capture()` checks `hasPermission` first and throws
//   `CaptureError.permissionDenied` for the integrator to show in the error panel.
// * Downscaling: Retina captures are 2× in pixels, so a large region can easily be
//   4000–6000 px wide. We downscale in-process with ImageIO
//   (`CGImageSourceCreateThumbnailAtIndex`, max 2000 px on the long edge, keeps aspect ratio,
//   applies EXIF orientation) and rewrite the PNG in place. ImageIO was preferred over `sips`
//   because it avoids spawning a second process and gives typed errors. The resize runs off
//   the main actor. If it fails for any reason the original capture is kept (never fatal).

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ScreenCaptureService: ScreenCapturing {
    /// Longest edge, in pixels, of the PNG handed to the AI.
    nonisolated static let maxPixelSize = 2000
    /// Filename prefix of every capture this service writes (used by the purge helper).
    nonisolated static let filePrefix = "capture-"

    /// ~/Library/Caches/OmniPresence/
    nonisolated static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OmniPresence", isDirectory: true)
    }

    private static let screenCaptureTool = URL(fileURLWithPath: "/usr/sbin/screencapture")
    private static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    private var isCapturing = false

    init() {}

    // MARK: - ScreenCapturing

    var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    func requestPermission() {
        // Shows the system prompt the first time; afterwards it returns false immediately.
        // Note: a grant usually only takes effect after the app is relaunched.
        if CGRequestScreenCaptureAccess() { return }
        NSWorkspace.shared.open(Self.settingsURL)
    }

    func capture() async throws -> URL? {
        guard hasPermission else { throw CaptureError.permissionDenied }
        guard !isCapturing else { throw CaptureError.alreadyCapturing }
        isCapturing = true
        defer { isCapturing = false }

        let dir = Self.cacheDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw CaptureError.cacheDirectoryUnavailable(error.localizedDescription)
        }

        let output = dir.appendingPathComponent("\(Self.filePrefix)\(UUID().uuidString).png")
        try await Self.runScreencapture(output: output)

        guard let size = (try? output.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 else {
            // Esc: no file. (An empty file shouldn't happen, but treat it as cancel and clean up.)
            discard(output)
            return nil
        }

        if Task.isCancelled {
            discard(output)
            return nil
        }

        await Task.detached(priority: .userInitiated) {
            Self.downscaleIfNeeded(output, maxPixelSize: Self.maxPixelSize)
        }.value

        return output
    }

    func discard(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Maintenance

    /// Deletes captures left behind by crashes or attachments removed with ✕.
    /// Only touches `capture-*.png` files in the cache directory whose modification date is
    /// older than `age` seconds. Call once at launch. Errors are ignored.
    func purgeStaleCaptures(olderThan age: TimeInterval = 3600) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: Self.cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-age)
        for file in files where file.lastPathComponent.hasPrefix(Self.filePrefix) {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true
            else { continue }
            if let modified = values.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }

    // MARK: - Process

    /// Runs `screencapture -i -x <output>` and waits for it to exit without blocking.
    private static func runScreencapture(output: URL) async throws {
        let process = Process()
        process.executableURL = screenCaptureTool
        process.arguments = ["-i", "-x", output.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in continuation.resume() }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: CaptureError.launchFailed(error.localizedDescription))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    // MARK: - Downscaling

    /// Rewrites `url` in place as a PNG whose long edge is ≤ `maxPixelSize`. No-op if already small
    /// enough; keeps the original on any failure.
    nonisolated private static func downscaleIfNeeded(_ url: URL, maxPixelSize: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > maxPixelSize
        else { return }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return }

        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp")
        guard let dest = CGImageDestinationCreateWithURL(temp as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: temp)
            return
        }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
        }
    }
}
