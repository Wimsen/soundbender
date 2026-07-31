import AppKit
import CoreAudio
import Darwin
import Foundation
import Observation

/// Which applications are currently producing audio.
///
/// The hard part is grouping. Apps rarely emit audio from their main process: Chrome uses
/// `Google Chrome Helper`, Spotify uses `com.spotify.client.helper`, Safari uses
/// `com.apple.WebKit.GPU`. Each appears as its own audio process object with its own bundle ID,
/// so a naive list shows helpers instead of apps.
@MainActor
@Observable
final class ProcessRepository {
    /// Bundle IDs of apps currently producing output, after grouping helpers under their owner.
    private(set) var playingBundleIDs: Set<String> = []
    /// Display name per bundle ID, for apps we discovered live.
    private(set) var discoveredNames: [String: String] = [:]

    private let system = AudioHardwareSystem.shared
    private var observer: AudioObserver?

    init() {
        refresh()
        observer = AudioObserver(
            selectors: [kAudioHardwarePropertyProcessObjectList]
        ) { [weak self] in
            self?.refresh()
        }
    }

    func refresh() {
        var playing: Set<String> = []
        var names: [String: String] = [:]

        for process in (try? system.processes) ?? [] {
            guard (try? process.isRunningOutput) == true else { continue }
            guard let pid = try? process.pid else { continue }
            let rawBundleID = ((try? process.bundleID) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
            guard let owner = Self.owningApp(pid: pid, bundleID: rawBundleID) else { continue }
            guard Self.shouldList(bundleID: owner.bundleID, ownBundleID: Self.ownBundleID) else {
                continue
            }
            playing.insert(owner.bundleID)
            names[owner.bundleID] = owner.name
        }

        if playing != playingBundleIDs { playingBundleIDs = playing }
        if names != discoveredNames { discoveredNames = names }
    }

    // MARK: - Helper-process grouping

    struct Owner {
        let bundleID: String
        let name: String
    }

    /// Resolves the application a (possibly helper) audio process belongs to.
    ///
    /// Layered because no single mechanism covers every app model:
    ///  1. `NSRunningApplication` for the pid — works when the audio process *is* the app.
    ///  2. Walk up the parent chain — catches Chromium/Electron helpers, whose parent is the app.
    ///  3. Strip known helper suffixes from the bundle ID and match an installed app — catches
    ///     helpers reparented to launchd, where the chain walk dead-ends.
    ///  4. Give up and treat the process as its own app, so it is at least visible.
    nonisolated static func owningApp(pid: pid_t, bundleID: String?) -> Owner? {
        if let app = NSRunningApplication(processIdentifier: pid),
            let id = app.bundleIdentifier, !isHelper(bundleID: id)
        {
            return Owner(bundleID: id, name: app.localizedName ?? id)
        }

        var ancestor = parentPID(of: pid)
        var hops = 0
        while let candidate = ancestor, hops < 4 {
            if let app = NSRunningApplication(processIdentifier: candidate),
                let id = app.bundleIdentifier, !isHelper(bundleID: id)
            {
                return Owner(bundleID: id, name: app.localizedName ?? id)
            }
            ancestor = parentPID(of: candidate)
            hops += 1
        }

        if let bundleID, let trimmed = strippingHelperSuffix(bundleID) {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: trimmed)
                .first
            {
                return Owner(bundleID: trimmed, name: running.localizedName ?? trimmed)
            }
            if let name = installedAppName(bundleID: trimmed) {
                return Owner(bundleID: trimmed, name: name)
            }
        }

        guard let bundleID else { return nil }
        let fallbackName =
            NSRunningApplication(processIdentifier: pid)?.localizedName
            ?? installedAppName(bundleID: bundleID)
            ?? bundleID
        return Owner(bundleID: bundleID, name: fallbackName)
    }

    nonisolated private static let helperMarkers = [".helper", ".Helper", "-helper", ".WebKit.", ".GPU"]

    nonisolated static func isHelper(bundleID: String) -> Bool {
        helperMarkers.contains { bundleID.contains($0) }
    }

    /// `com.spotify.client.helper` → `com.spotify.client`
    nonisolated static func strippingHelperSuffix(_ bundleID: String) -> String? {
        for marker in [".helper", ".Helper", "-helper"] where bundleID.hasSuffix(marker) {
            return String(bundleID.dropLast(marker.count))
        }
        return nil
    }

    /// The app's own display name. Deliberately not `FileManager.displayName(atPath:)`, which
    /// returns "Firefox.app" when the user has file extensions shown.
    nonisolated static func installedAppName(bundleID: String) -> String? {
        guard
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        if let bundle = Bundle(url: url) {
            let keys = ["CFBundleDisplayName", "CFBundleName"]
            for key in keys {
                if let name = (bundle.localizedInfoDictionary?[key] as? String)
                    ?? (bundle.infoDictionary?[key] as? String), !name.isEmpty
                {
                    return name
                }
            }
        }
        return url.deletingPathExtension().lastPathComponent
    }

    nonisolated static var ownBundleID: String? { Bundle.main.bundleIdentifier }

    /// Whether an app belongs in the Applications list.
    ///
    /// Excludes ourselves. A live redirect means *we* are rendering to the destination device, so
    /// CoreAudio legitimately reports Soundbender as producing output — but listing it would let
    /// the user redirect Soundbender into itself, which is a feedback loop, and it is noise
    /// regardless since our output is an artefact of doing the redirect.
    nonisolated static func shouldList(bundleID: String, ownBundleID: String?) -> Bool {
        bundleID != ownBundleID
    }

    nonisolated static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        // 1 is launchd: the chain has dead-ended.
        return parent > 1 ? parent : nil
    }
}
