import CoreAudio
import Foundation
import Observation

/// Owns every live audio route. All mutation of the audio graph goes through `reconcile`, so
/// there is exactly one place where taps and aggregate devices are created or destroyed.
///
/// Routes are grouped **by destination**: because there is no per-app volume or per-app
/// processing, every app pointed at the same device can share one tap and one aggregate. N apps
/// redirected to one device therefore cost one tap, one aggregate, and one IOProc. Apps set to
/// `.noRedirect` cost nothing at all — no tap is created, and their audio is never intercepted.
@MainActor
@Observable
final class RouteEngine {
    nonisolated static let aggregateUIDPrefix = "no.soundbender.route."

    /// Human-readable state of each live route, for the UI and for diagnostics.
    struct Status: Identifiable, Sendable {
        let destinationUID: String
        let bundleIDs: Set<String>
        var framesDelivered: UInt64
        var peak: Float
        /// True when we have pulled a meaningful amount of audio and all of it was silence,
        /// which is what a missing audio-capture grant looks like — there is no error to catch.
        var looksDenied: Bool

        var id: String { destinationUID }
    }

    private(set) var statuses: [Status] = []
    private(set) var lastError: String?

    private var live: [String: (route: Route, bundleIDs: Set<String>)] = [:]
    private var lastFrames: [String: UInt64] = [:]
    private var stalls: [String: Int] = [:]
    private let devices: DeviceRepository

    /// Which apps should share a route, keyed by destination device UID.
    ///
    /// Pure and hardware-free so the grouping rules can be tested. Redirects pointing at a device
    /// that is not currently connected are dropped rather than failed: the configuration keeps
    /// them, so the route reappears when the device comes back.
    nonisolated static func group(
        desired: [String: Destination],
        availableDeviceUIDs: Set<String>
    ) -> [String: Set<String>] {
        var grouped: [String: Set<String>] = [:]
        for (bundleID, destination) in desired {
            guard case .device(let uid) = destination, availableDeviceUIDs.contains(uid) else {
                continue
            }
            grouped[uid, default: []].insert(bundleID)
        }
        return grouped
    }

    init(devices: DeviceRepository) {
        self.devices = devices
    }

    /// Brings the audio graph in line with `desired`, creating, destroying and rebuilding
    /// routes as needed. Safe to call often; it is a no-op when nothing has changed.
    ///
    /// - Parameter desired: redirect target per application bundle ID.
    func reconcile(desired: [String: Destination]) {
        let grouped = Self.group(
            desired: desired, availableDeviceUIDs: Set(devices.devices.map(\.uid)))

        // Drop routes that have died — after sleep/wake or a device glitch the aggregate can stop
        // running while our bookkeeping still lists it. The IOProc pulls continuously whether or
        // not the app is playing, so frames failing to advance is a reliable liveness signal
        // (silence would still advance the frame count).
        for (uid, entry) in live {
            let frames = entry.route.telemetry.frames
            if frames == lastFrames[uid] {
                stalls[uid, default: 0] += 1
                if stalls[uid, default: 0] >= 2 {
                    entry.route.stop()
                    live[uid] = nil
                    stalls[uid] = nil
                    lastFrames[uid] = nil
                    continue
                }
            } else {
                stalls[uid] = 0
            }
            lastFrames[uid] = frames
        }

        // Tear down routes that are no longer wanted, or whose app set changed. A live tap's
        // description cannot be amended (setDescription returns '!hog'), so a changed app set
        // means a rebuild rather than an update.
        for (uid, entry) in live where grouped[uid] != entry.bundleIDs {
            entry.route.stop()
            live[uid] = nil
        }

        // Create whatever is missing.
        for (uid, bundleIDs) in grouped where live[uid] == nil {
            guard let destination = devices.liveDevice(uid: uid) else { continue }
            do {
                let route = try Route(
                    destination: destination,
                    tapDescription: Self.tapDescription(bundleIDs: bundleIDs))
                try route.start()
                live[uid] = (route, bundleIDs)
            } catch let error as AudioHardwareError {
                lastError = "Could not start route to \(uid): \(error.localizedDescription)"
            } catch {
                lastError = "Could not start route to \(uid): \(error.localizedDescription)"
            }
        }

        refreshStatuses()
    }

    /// Stops everything. Ordered so audio is never left silenced — each route stops its IOProc
    /// before its tap is destroyed, and destroying the tap restores the app's normal output.
    func stopAll() {
        for entry in live.values { entry.route.stop() }
        live.removeAll()
        refreshStatuses()
    }

    func refreshStatuses() {
        statuses = live.map { uid, entry in
            let telemetry = entry.route.telemetry
            // One second of audio at 48 kHz is plenty to distinguish "not started yet" from
            // "reading, but everything is zero".
            let pulledEnough = telemetry.frames > 48_000
            return Status(
                destinationUID: uid,
                bundleIDs: entry.bundleIDs,
                framesDelivered: telemetry.frames,
                peak: telemetry.peak,
                looksDenied: pulledEnough && telemetry.peak == 0)
        }
        .sorted { $0.destinationUID < $1.destinationUID }
    }

    /// A tap covering the given apps.
    ///
    /// Uses `bundleIDs` rather than process object IDs: verified to capture a real app's audio,
    /// and it means we never have to track transient `AudioObjectID`s. Paired with
    /// `isProcessRestoreEnabled`, CoreAudio re-attaches the tap when an app quits and relaunches,
    /// so a redirect set for Spotify survives quitting Spotify.
    ///
    /// `.mutedWhenTapped` is deliberate: it silences the app on its original device only while we
    /// are reading, so if this process dies the user's audio returns to normal by itself instead
    /// of staying muted.
    nonisolated static func tapDescription(bundleIDs: Set<String>) -> CATapDescription {
        let description = CATapDescription(stereoMixdownOfProcesses: [])
        description.bundleIDs = Array(bundleIDs).sorted()
        description.isProcessRestoreEnabled = true
        description.name = "Soundbender (\(bundleIDs.sorted().joined(separator: ", ")))"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        return description
    }
}
