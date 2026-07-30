import Foundation
import Observation

/// User configuration, persisted as JSON in Application Support.
///
/// Everything is keyed by *stable* identifiers — application bundle IDs and
/// `kAudioDevicePropertyDeviceUID` — never by `AudioObjectID` or device name, so redirects
/// survive reboots, reconnects and renames.
struct Configuration: Codable, Equatable, Sendable {
    /// Redirect target per application bundle ID. Absent means `.noRedirect`.
    var redirects: [String: Destination] = [:]
    /// Apps the user has pinned so their row is always shown.
    var favourites: Set<String> = []
    var systemSectionExpanded = true
    var applicationsSectionExpanded = true

    /// Apps shown by default when the user has not pinned anything yet, so the list is useful
    /// on first launch. Only those actually installed are displayed.
    static let seededBundleIDs = [
        "com.apple.Music",
        "com.spotify.client",
        "org.mozilla.firefox",
        "com.google.Chrome",
        "com.apple.Safari",
        "org.videolan.vlc",
    ]

    func destination(for bundleID: String) -> Destination {
        redirects[bundleID] ?? .noRedirect
    }
}

/// Loads and saves `Configuration`, debouncing writes so repeated changes do not hammer the disk.
///
/// `@Observable` is load-bearing, not decoration. The views read the configuration through
/// `AppModel.configuration`, which forwards to this object; Observation tracks changes per
/// *object*, so without it a mutation here notifies nobody and the pickers keep showing the old
/// selection even though the redirect has actually changed.
@MainActor
@Observable
final class ConfigurationStore {
    private(set) var configuration: Configuration
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(url: URL? = nil) {
        self.url = url ?? Self.defaultURL()
        self.configuration =
            (try? JSONDecoder().decode(Configuration.self, from: Data(contentsOf: self.url)))
            ?? Configuration()
    }

    static func defaultURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL.temporaryDirectory
        let directory = support.appending(path: "Soundbender", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "configuration.json")
    }

    func update(_ mutate: (inout Configuration) -> Void) {
        var copy = configuration
        mutate(&copy)
        guard copy != configuration else { return }
        configuration = copy
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = configuration
        let destination = url
        saveTask = Task { [snapshot, destination] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    /// Flushes any pending write immediately — used on quit, where the debounce would lose it.
    func saveNow() {
        saveTask?.cancel()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(configuration) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
