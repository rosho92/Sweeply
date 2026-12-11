import Foundation
import ServiceManagement

/// Wraps SMAppService.mainApp so the gear menu can turn "Launch at login" on and off.
final class LoginItem: ObservableObject {
    @Published private(set) var isEnabled: Bool = false

    init() { refresh() }

    func refresh() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Sweeply: launch at login change failed: \(error)")
        }
        refresh()
    }
}
