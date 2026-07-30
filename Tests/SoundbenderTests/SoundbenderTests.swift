import CoreAudio
import Foundation
import Testing

@testable import Soundbender

// What is testable without audio hardware: the configuration model, the persistence keys, the
// route-grouping rules, helper-process grouping, and how a tap description is built. The audio
// path itself is verified with `make probe` (see FINDINGS.md), which measures real frames, real
// peak levels, and whether the source was actually muted.

@Suite("Configuration")
struct ConfigurationTests {
    @Test("Round-trips through JSON, including the destination enum")
    func roundTrip() throws {
        var configuration = Configuration()
        configuration.redirects["com.spotify.client"] = .device(uid: "BuiltInSpeakerDevice")
        configuration.favourites = ["com.apple.Safari"]
        configuration.systemSectionExpanded = false

        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(Configuration.self, from: data)

        #expect(decoded == configuration)
        #expect(decoded.destination(for: "com.spotify.client") == .device(uid: "BuiltInSpeakerDevice"))
    }

    @Test("An app with no entry is not redirected")
    func defaultsToNoRedirect() {
        #expect(Configuration().destination(for: "com.example.unknown") == .noRedirect)
    }

    @Test("Persists by device UID, never by name or object ID")
    func persistsByUID() throws {
        var configuration = Configuration()
        configuration.redirects["a"] = .device(uid: "AppleUSBAudioEngine:Focusrite")
        let json = String(decoding: try JSONEncoder().encode(configuration), as: UTF8.self)
        #expect(json.contains("AppleUSBAudioEngine:Focusrite"))
    }

    @Test("Store writes and reloads from disk")
    @MainActor
    func storeRoundTrip() throws {
        let url = URL.temporaryDirectory.appending(path: "soundbender-test-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = ConfigurationStore(url: url)
        store.update { $0.redirects["com.apple.Music"] = .device(uid: "X") }
        store.saveNow()

        let reloaded = ConfigurationStore(url: url)
        #expect(reloaded.configuration.destination(for: "com.apple.Music") == .device(uid: "X"))
    }
}

@Suite("Route grouping")
struct RouteGroupingTests {
    @Test("Apps sharing a destination share one route")
    func groupsByDestination() {
        let grouped = RouteEngine.group(
            desired: [
                "com.apple.Music": .device(uid: "A"),
                "com.spotify.client": .device(uid: "A"),
                "com.apple.Safari": .device(uid: "B"),
            ],
            availableDeviceUIDs: ["A", "B"])

        #expect(grouped.count == 2)
        #expect(grouped["A"] == ["com.apple.Music", "com.spotify.client"])
        #expect(grouped["B"] == ["com.apple.Safari"])
    }

    @Test("No-redirect entries produce no route")
    func ignoresNoRedirect() {
        let grouped = RouteEngine.group(
            desired: ["com.apple.Music": .noRedirect], availableDeviceUIDs: ["A"])
        #expect(grouped.isEmpty)
    }

    @Test("A redirect to a disconnected device is skipped, not failed")
    func skipsMissingDevices() {
        let grouped = RouteEngine.group(
            desired: ["com.apple.Music": .device(uid: "unplugged")],
            availableDeviceUIDs: ["A"])
        #expect(grouped.isEmpty)
    }
}

@Suite("Tap description")
struct TapDescriptionTests {
    @Test("Built for redirect: bundle IDs, process restore, and a fail-safe mute")
    func tapDescriptionShape() {
        let description = RouteEngine.tapDescription(
            bundleIDs: ["com.apple.Music", "com.spotify.client"])

        #expect(description.bundleIDs.sorted() == ["com.apple.Music", "com.spotify.client"])
        // Re-attaches the tap when a tapped app quits and relaunches.
        #expect(description.isProcessRestoreEnabled)
        // .mutedWhenTapped, not .muted: if this process dies the user's audio must come back
        // by itself rather than staying silenced.
        #expect(description.muteBehavior == .mutedWhenTapped)
        #expect(description.isPrivate)
    }
}

@Suite("Helper-process grouping")
struct HelperGroupingTests {
    @Test(
        "Helper bundle IDs are recognised",
        arguments: [
            "com.spotify.client.helper",
            "com.tinyspeck.slackmacgap.helper",
            "com.apple.WebKit.GPU",
        ])
    func detectsHelpers(bundleID: String) {
        #expect(ProcessRepository.isHelper(bundleID: bundleID))
    }

    @Test("A plain app bundle ID is not treated as a helper")
    func plainAppIsNotHelper() {
        #expect(!ProcessRepository.isHelper(bundleID: "com.apple.Music"))
        #expect(!ProcessRepository.isHelper(bundleID: "com.google.Chrome"))
    }

    @Test("Helper suffixes are stripped back to the owning app")
    func stripsSuffix() {
        #expect(
            ProcessRepository.strippingHelperSuffix("com.spotify.client.helper")
                == "com.spotify.client")
        #expect(ProcessRepository.strippingHelperSuffix("com.apple.Music") == nil)
    }
}

@Suite("Device presentation")
struct DeviceTests {
    private func device(transport: UInt32, outputs: Int = 2) -> AudioDevice {
        AudioDevice(
            uid: "uid", name: "Test", inputChannels: 0, outputChannels: outputs,
            transportType: transport, objectID: 0)
    }

    @Test("Transport type picks a matching symbol")
    func symbolPerTransport() {
        #expect(device(transport: kAudioDeviceTransportTypeBluetooth).symbolName == "airpodspro")
        #expect(device(transport: kAudioDeviceTransportTypeUSB).symbolName == "cable.connector")
        #expect(device(transport: kAudioDeviceTransportTypeHDMI).symbolName == "tv")
        #expect(device(transport: kAudioDeviceTransportTypeVirtual).symbolName == "waveform.circle")
    }

    @Test("Input-only and output-only devices are classified correctly")
    func direction() {
        let microphone = AudioDevice(
            uid: "m", name: "Mic", inputChannels: 1, outputChannels: 0,
            transportType: kAudioDeviceTransportTypeBuiltIn, objectID: 0)
        #expect(microphone.isInput)
        #expect(!microphone.isOutput)
        #expect(device(transport: kAudioDeviceTransportTypeBuiltIn).isOutput)
    }
}

@Suite("Application list membership")
struct ListMembershipTests {
    // A live redirect makes Soundbender itself produce output, so CoreAudio reports it as a
    // playing app. It must never be listed: redirecting it into itself is a feedback loop.
    @Test("Soundbender excludes itself")
    func excludesSelf() {
        #expect(
            !ProcessRepository.shouldList(
                bundleID: "com.jorgenwilhelmsen.soundbender",
                ownBundleID: "com.jorgenwilhelmsen.soundbender"))
    }

    @Test("Other apps are listed")
    func includesOthers() {
        #expect(
            ProcessRepository.shouldList(
                bundleID: "com.spotify.client", ownBundleID: "com.jorgenwilhelmsen.soundbender"))
    }
}
