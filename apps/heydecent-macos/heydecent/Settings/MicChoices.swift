import Foundation

/// One entry in a microphone picker: "System Default" (uid nil) or a connected input device.
struct MicChoice: Identifiable, Hashable {
    /// CoreAudio device UID; nil means "follow the system default".
    let uid: String?
    let name: String
    var id: String { uid ?? "system-default" }
}

/// The microphone list shared by Settings → Microphone and the tour's first step.
enum MicChoices {
    static let systemDefaultName = "System Default"

    /// "System Default" first, then every connected input (just "System Default" when none are known).
    static var all: [MicChoice] {
        [MicChoice(uid: nil, name: systemDefaultName)] + MicMonitor.shared.devices.map { MicChoice(uid: $0.id, name: $0.name) }
    }

    /// The input macOS currently uses by default, if known.
    static var systemDefaultDevice: AudioInputDevice? {
        MicMonitor.shared.devices.first(where: \.isDefault)
    }

    /// The picked UID if that device is still connected; otherwise nil (the system default is used).
    static func effectiveUID(_ selected: String?) -> String? {
        guard let selected, MicMonitor.shared.devices.contains(where: { $0.id == selected }) else { return nil }
        return selected
    }

    static func name(for selected: String?) -> String {
        guard let uid = effectiveUID(selected) else { return systemDefaultName }
        return MicMonitor.shared.devices.first { $0.id == uid }?.name ?? systemDefaultName
    }
}
