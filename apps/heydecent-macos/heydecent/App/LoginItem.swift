import ServiceManagement

/// "Open at login" (Settings → General): HeyDecent as a login item, through ServiceManagement.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// Turns it on or off. Returns a note for the user when that didn't fully work.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            return on ? "Couldn't turn this on: \(error.localizedDescription)" : nil
        }
        // macOS may want the user to approve it in System Settings → General → Login Items.
        if on, SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return "Allow \(Brand.name) in System Settings → Login Items to finish."
        }
        return nil
    }
}
