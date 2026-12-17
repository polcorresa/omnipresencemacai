import Foundation

/// Errors thrown by `ScreenCaptureService.capture()`. Messages are user-facing (shown in the error panel).
/// Pressing Esc is not an error: `capture()` returns nil.
enum CaptureError: LocalizedError, Equatable {
    /// Screen Recording permission is missing. Without it `screencapture` silently produces
    /// a wallpaper-only image, so we refuse to capture instead.
    case permissionDenied
    /// A capture is already on screen.
    case alreadyCapturing
    case cacheDirectoryUnavailable(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "OmniPresence needs Screen Recording permission to capture the screen. "
                + "Enable it in System Settings › Privacy & Security › Screen & System Audio Recording, then relaunch OmniPresence."
        case .alreadyCapturing:
            return "A screen capture is already in progress."
        case .cacheDirectoryUnavailable(let reason):
            return "Couldn't create the screenshot folder (~/Library/Caches/OmniPresence): \(reason)"
        case .launchFailed(let reason):
            return "Couldn't start /usr/sbin/screencapture: \(reason)"
        }
    }
}
