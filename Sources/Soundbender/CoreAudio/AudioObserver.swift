import CoreAudio
import Foundation

/// Bridges CoreAudio property-change notifications to a main-actor callback.
///
/// `AudioHardwareObject.addListener(forProperties:dispatchQueue:)` delivers changes through a
/// `PropertyListenerDelegate` on an arbitrary queue. Everything downstream of this
/// (repositories, view models, the route engine) lives on the main actor, so this is the one
/// place that hops threads.
final class AudioObserver: NSObject, PropertyListenerDelegate {
    private let object: AudioHardwareObject
    private let addresses: [AudioObjectPropertyAddress]
    private let queue = DispatchQueue(label: "no.soundbender.audio-observer")
    private let onChange: @MainActor () -> Void

    /// - Parameters:
    ///   - object: the object to watch. Use `AudioHardwareSystem.shared` for system-wide lists.
    ///   - selectors: property selectors to watch, in the global scope.
    ///   - onChange: called on the main actor, coalesced by CoreAudio's own delivery.
    init(
        object: AudioHardwareObject,
        selectors: [AudioObjectPropertySelector],
        onChange: @escaping @MainActor () -> Void
    ) {
        self.object = object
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
