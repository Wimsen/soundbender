import CoreAudio
import Foundation
import Observation

/// The observable list of audio devices and the three system default devices.
///
/// Refreshes itself on hot-plug and whenever a default device changes, so the UI stays in step
/// with Sound settings and with the keyboard volume keys.
@MainActor
@Observable
final class DeviceRepository {
    private(set) var devices: [AudioDevice] = []
    private(set) var defaultOutputUID: String?
    private(set) var defaultInputUID: String?
    private(set) var defaultSoundEffectsUID: String?

    var outputDevices: [AudioDevice] { devices.filter(\.isOutput) }
    var inputDevices: [AudioDevice] { devices.filter(\.isInput) }

    private let system = AudioHardwareSystem.shared
    private var observer: AudioObserver?

    init() {
        refresh()
        observer = AudioObserver(
            selectors: [
                kAudioHardwarePropertyDevices,
                kAudioHardwarePropertyDefaultOutputDevice,
                kAudioHardwarePropertyDefaultInputDevice,
                kAudioHardwarePropertyDefaultSystemOutputDevice,
            ]
        ) { [weak self] in
            self?.refresh()
        }
    }

    func device(uid: String) -> AudioDevice? { devices.first { $0.uid == uid } }

    func refresh() {
        let latest = ((try? system.devices) ?? []).compactMap(Self.snapshot)
        if latest != devices { devices = latest }

        let output = try? system.defaultOutputDevice?.uid
        if output != defaultOutputUID { defaultOutputUID = output }
        let input = try? system.defaultInputDevice?.uid
        if input != defaultInputUID { defaultInputUID = input }
        let effects = try? system.defaultSoundEffectsDevice?.uid
        if effects != defaultSoundEffectsUID { defaultSoundEffectsUID = effects }
    }

    // MARK: - System defaults

    func setDefaultOutput(uid: String) {
        guard let device = try? system.device(forUID: uid) else { return }
        try? system.setDefaultOutputDevice(device)
        refresh()
    }

    func setDefaultInput(uid: String) {
        guard let device = try? system.device(forUID: uid) else { return }
        try? system.setDefaultInputDevice(device)
        refresh()
    }

    func setDefaultSoundEffects(uid: String) {
        guard let device = try? system.device(forUID: uid) else { return }
        try? system.setDefaultSoundEffectsDevice(device)
        refresh()
    }

    /// Resolves a live device object for the engine. Kept here so the transient
    /// `AudioObjectID` never escapes into the UI layer.
    func liveDevice(uid: String) -> AudioHardwareDevice? {
        try? system.device(forUID: uid)
    }

    private static func snapshot(_ device: AudioHardwareDevice) -> AudioDevice? {
        guard let uid = try? device.uid, let name = try? device.name else { return nil }
        // A device with neither inputs nor outputs is not useful to show.
        let inputs = ((try? device.inputStreamConfiguration) ?? [])
            .reduce(0) { $0 + Int($1.mNumberChannels) }
        let outputs = ((try? device.outputStreamConfiguration) ?? [])
            .reduce(0) { $0 + Int($1.mNumberChannels) }
        guard inputs > 0 || outputs > 0 else { return nil }
        // Hide our own private route aggregates, which should never be user-selectable.
        if uid.hasPrefix(RouteEngine.aggregateUIDPrefix) { return nil }
        return AudioDevice(
            uid: uid,
            name: name,
            inputChannels: inputs,
            outputChannels: outputs,
            transportType: (try? device.transportType) ?? 0,
            objectID: device.id,
            iconURL: (try? device.icon) ?? nil)
    }
}
