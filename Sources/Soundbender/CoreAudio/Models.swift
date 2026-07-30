import CoreAudio
import Foundation

/// A snapshot of an audio device. A value type on purpose: the UI observes these, and
/// `AudioObjectID`s are transient, so nothing in the UI layer should hold a live object.
struct AudioDevice: Identifiable, Hashable, Sendable {
    /// Stable across reboots and reconnects — the key everything persists against.
    let uid: String
    let name: String
    let inputChannels: Int
    let outputChannels: Int
    let transportType: UInt32
    /// Transient. Valid only for the snapshot it came from; never persist it.
    let objectID: AudioObjectID
    /// The device's own icon, as supplied by its driver — the same artwork Sound settings shows
    /// (for example the built-in microphone's badged icon). Falls back to `symbolName`.
    var iconURL: URL? = nil

    var id: String { uid }
    var isOutput: Bool { outputChannels > 0 }
    var isInput: Bool { inputChannels > 0 }

    /// SF Symbol chosen from the transport, so a device looks like what it is.
    var symbolName: String {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn:
            outputChannels > 0 ? "laptopcomputer" : "microphone.fill"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            "airpodspro"
        case kAudioDeviceTransportTypeUSB:
            "cable.connector"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            "tv"
        case kAudioDeviceTransportTypeAirPlay:
            "airplayaudio"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            "waveform.circle"
        case kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire:
            "bolt.horizontal"
        default:
            "speaker.wave.2.fill"
        }
    }
}

/// An application that can produce audio, whether or not it is producing any right now.
struct AudioApp: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    /// True when CoreAudio currently reports this app as producing output.
    var isPlaying: Bool
    /// Present only while running.
    var processIDs: [pid_t]

    var id: String { bundleID }
}

/// Where a source's audio should go. Persisted by device UID, so a redirect survives the
/// device being unplugged and plugged back in.
enum Destination: Hashable, Sendable, Codable {
    /// Leave the audio alone — no tap is created, nothing is intercepted.
    case noRedirect
    case device(uid: String)
}
