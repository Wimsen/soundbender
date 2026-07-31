import AppKit
import Foundation
import Observation

/// Coordinates the repositories, the persisted configuration and the route engine, and exposes
/// exactly what the UI needs.
@MainActor
@Observable
final class AppModel {
    let devices = DeviceRepository()
    let processes = ProcessRepository()
    let store: ConfigurationStore
    let engine: RouteEngine

    private(set) var permissionGranted: Bool
    private(set) var conflictingApps: [String]
    private var statusTimer: Timer?

    init(configurationURL: URL? = nil) {
        store = ConfigurationStore(url: configurationURL)
        engine = RouteEngine(devices: devices)
        permissionGranted = TapPermission.isAuthorized
        conflictingApps = TapPermission.conflictingRunningApps()
        reconcile()

        // Device hot-plug and app launches both change what is possible, so re-reconcile
        // whenever either list moves. Also refreshes route telemetry, which is how a silent
        // permission denial is detected.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.permissionGranted = TapPermission.isAuthorized
                self.conflictingApps = TapPermission.conflictingRunningApps()
                self.devices.refresh()
                self.processes.refresh()
                self.engine.refreshStatuses()
                self.reconcile()
            }
        }
    }

    var configuration: Configuration { store.configuration }

    // MARK: - Applications shown in the list

    /// Seeded defaults (if installed) plus anything the user pinned, plus anything currently
    /// playing. Sorted so the list is stable as apps start and stop making noise, rather than
    /// reordering under the pointer.
    var applications: [AudioApp] {
        var byBundleID: [String: AudioApp] = [:]

        func add(bundleID: String, name: String?) {
            guard ProcessRepository.shouldList(
                bundleID: bundleID, ownBundleID: ProcessRepository.ownBundleID)
            else { return }
            let resolved =
                name
                ?? processes.discoveredNames[bundleID]
                ?? ProcessRepository.installedAppName(bundleID: bundleID)
                ?? bundleID
            byBundleID[bundleID] = AudioApp(
                bundleID: bundleID,
                name: resolved,
                isPlaying: processes.playingBundleIDs.contains(bundleID),
                processIDs: [])
        }

        for bundleID in Configuration.seededBundleIDs {
            guard ProcessRepository.installedAppName(bundleID: bundleID) != nil else { continue }
            add(bundleID: bundleID, name: nil)
        }
        for bundleID in configuration.favourites { add(bundleID: bundleID, name: nil) }
        for bundleID in processes.playingBundleIDs {
            add(bundleID: bundleID, name: processes.discoveredNames[bundleID])
        }
        // Anything with a configured redirect must stay visible even if not installed or playing,
        // otherwise the user cannot see or undo it.
        for bundleID in configuration.redirects.keys { add(bundleID: bundleID, name: nil) }

        return byBundleID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func icon(for bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // MARK: - Mutations

    func setDestination(_ destination: Destination, for bundleID: String) {
        store.update { configuration in
            if case .noRedirect = destination {
                configuration.redirects[bundleID] = nil
            } else {
                configuration.redirects[bundleID] = destination
            }
        }
        reconcile()
    }

    func toggleFavourite(_ bundleID: String) {
        store.update { configuration in
            if configuration.favourites.contains(bundleID) {
                configuration.favourites.remove(bundleID)
            } else {
                configuration.favourites.insert(bundleID)
            }
        }
    }

    func setSectionExpanded(system: Bool? = nil, applications: Bool? = nil) {
        store.update { configuration in
            if let system { configuration.systemSectionExpanded = system }
            if let applications { configuration.applicationsSectionExpanded = applications }
        }
    }

    func reconcile() {
        engine.reconcile(desired: configuration.redirects)
    }

    func requestPermission() {
        TapPermission.request()
        permissionGranted = TapPermission.isAuthorized
        if !permissionGranted { TapPermission.openSystemSettings() }
    }

    /// True when at least one route is pulling audio but every sample is silence — the visible
    /// symptom of a missing audio-capture grant, which produces no error.
    var routesLookDenied: Bool { engine.statuses.contains { $0.looksDenied } }

    func quit() {
        engine.stopAll()
        store.saveNow()
        NSApplication.shared.terminate(nil)
    }
}
