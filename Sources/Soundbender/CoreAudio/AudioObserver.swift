import CoreAudio
import Foundation

/// Bridges CoreAudio property-change notifications to a main-actor callback.
///
/// `AudioHardwareObject.addListener(forProperties:dispatchQueue:)` delivers changes through a
/// `PropertyListenerDelegate` on an arbitrary queue. Everything downstream of this
/// (repositories, view models, the route engine) lives on the main actor, so this is the one
/// place that hops threads.
///
/// Each observer wraps the audio object in its **own** `AudioHardwareObject` instance rather than
/// sharing `AudioHardwareSystem.shared`. That matters: `delegates` is a property of the wrapper,
/// and assigning it replaces whatever was there. Two observers on the shared singleton meant the
/// second silently destroyed the first, so device hot-plug notifications stopped arriving while
/// process notifications kept working. The wrapper is just a box around an `AudioObjectID`, so a
/// private one per observer costs nothing and keeps the registrations independent.
final class AudioObserver: NSObject, PropertyListenerDelegate {
    private let object: AudioHardwareObject
    private let addresses: [AudioObjectPropertyAddress]
    private let queue = DispatchQueue(label: "no.soundbender.audio-observer")
    private let onChange: @MainActor () -> Void

    /// - Parameters:
    ///   - objectID: the audio object to watch. Defaults to the system object, which owns the
    ///     device, process and default-device lists.
    ///   - selectors: property selectors to watch, in the global scope.
    ///   - onChange: called on the main actor.
    init(
        objectID: AudioObjectID = AudioObjectID(kAudioObjectSystemObject),
        selectors: [AudioObjectPropertySelector],
        onChange: @escaping @MainActor () -> Void
    ) {
        self.object = AudioHardwareObject(id: objectID)
        self.addresses = selectors.map { PropertyAddress($0) }
        self.onChange = onChange
        super.init()
        object.delegates = [self]
        try? object.addListener(forProperties: addresses, dispatchQueue: queue)
    }

    func propertiesChanged(properties: [AudioObjectPropertyAddress]) {
        let callback = onChange
        Task { @MainActor in callback() }
    }

    func stop() {
        try? object.removeListener(forProperties: addresses, dispatchQueue: queue)
        object.delegates = []
    }
}
