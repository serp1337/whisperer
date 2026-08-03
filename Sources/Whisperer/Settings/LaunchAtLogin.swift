import Foundation
import ServiceManagement

/// Login-item registration through `SMAppService`. Works for a hand-assembled bundle
/// as long as it is signed and lives somewhere stable (i.e. /Applications).
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns the error if macOS refused — usually because the app is running from a
    /// quarantined or temporary location.
    @discardableResult
    static func set(_ enabled: Bool) -> Error? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error
        }
    }
}
