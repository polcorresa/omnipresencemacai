import Foundation
import OmniCore
import ServiceManagement

/// Thin wrapper around `SMAppService.mainApp` (launch at login).
///
/// Registration only works when running from a signed `.app` bundle; under `swift run`
/// `setEnabled(true)` throws. Callers should treat `isEnabled` as the source of truth.
final class LoginItemManager {
    private var service: SMAppService { .mainApp }

    /// True when the app is registered as a login item (including "waiting for the
    /// user's approval in System Settings").
    var isEnabled: Bool {
        switch service.status {
        case .enabled, .requiresApproval: return true
        default: return false
        }
    }

    /// Registered, but the user still has to allow it in System Settings › General › Login Items.
    var requiresApproval: Bool { service.status == .requiresApproval }

    func setEnabled(_ enabled: Bool) throws {
        guard enabled != isEnabled else { return }
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }

    /// Bring the system state in line with `config.launchAtLogin`. Call once at launch.
    /// Returns the error (also logged) if (un)registration failed; never throws.
    @discardableResult
    func syncWithConfig(_ config: AppConfig) -> Error? {
        do {
            try setEnabled(config.launchAtLogin)
            return nil
        } catch {
            NSLog("OmniPresence: could not %@ login item: %@",
                  config.launchAtLogin ? "register" : "unregister", String(describing: error))
            return error
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
