import AppKit
import CoreAudio
import CoreAudioTypes
import Foundation

/// CoreAudio diagnostics, reachable with `make probe`.
///
/// This is the trimmed survivor of the spikes that established the design (see FINDINGS.md).
/// The exploratory flags are gone now that their questions are answered; what remains is what
/// stays useful for debugging a real machine: what devices and audio processes exist, whether we
/// may read taps, and a single measured redirect.
enum Probe {
    @MainActor
    static func run(arguments: [String]) -> Never {
        var destinationUID: String?
        var bundleIDs: [String] = []
        var seconds = 6.0
        var measureMute = false
        var listenSeconds = 0.0

        var remaining = Array(arguments.dropFirst())
        while let argument = remaining.first {
            remaining.removeFirst()
            func value() -> String? {
                guard let next = remaining.first, !next.hasPrefix("--") else { return nil }
                remaining.removeFirst()
                return next
            }
            switch argument {
            case "--dest": destinationUID = value()
            case "--app": while let next = value() { bundleIDs.append(next) }
            case "--seconds": seconds = value().flatMap(Double.init) ?? seconds
            case "--measure-mute": measureMute = true
            case "--listen": listenSeconds = value().flatMap(Double.init) ?? 4
            default: break  // --probe itself, and anything else
            }
        }

        // Measure the room without touching the audio graph. Used to verify that the *running
        // app* actually mutes a source, independently of anything this probe does.
        if listenSeconds > 0 {
            let mic = MicMonitor()
            guard (try? mic.start()) != nil else {
                print("microphone unavailable")
                exit(1)
            }
            Thread.sleep(forTimeInterval: 0.5)
            _ = mic.read()
            Thread.sleep(forTimeInterval: listenSeconds)
            let reading = mic.read()
            mic.stop()
            print(String(
                format: "tone @660Hz: %.1f dBFS   broadband: %.1f dBFS",
                reading.narrowband, reading.broadband))
            exit(0)
        }

        let system = AudioHardwareSystem.shared

        heading("Permission")
        print("  tap reads authorized: \(TapPermission.isAuthorized)")
        let conflicts = TapPermission.conflictingRunningApps()
        if !conflicts.isEmpty {
            print("  conflicting apps running: \(conflicts.joined(separator: ", "))")
            print("  → tap mute is silently ignored while these run (audio duplicates)")
        }

        heading("Devices")
        for device in (try? system.devices) ?? [] {
            let inputs = ((try? device.inputStreamConfiguration) ?? [])
                .reduce(0) { $0 + Int($1.mNumberChannels) }
            let outputs = ((try? device.outputStreamConfiguration) ?? [])
                .reduce(0) { $0 + Int($1.mNumberChannels) }
            print("  \((try? device.name) ?? "?")")
            print(
                "      uid=\((try? device.uid) ?? "?")  in=\(inputs) out=\(outputs)"
                    + "  rate=\(Int((try? device.nominalSampleRate) ?? 0))")
        }

        heading("System defaults")
        print("  Output       : \((try? system.defaultOutputDevice?.name) ?? "?")")
        print("  Input        : \((try? system.defaultInputDevice?.name) ?? "?")")
        print("  Sound Effects: \((try? system.defaultSoundEffectsDevice?.name) ?? "?")")

        heading("Applications producing audio")
        let repository = ProcessRepository()
        if repository.playingBundleIDs.isEmpty {
            print("  (nothing playing)")
        }
        for bundleID in repository.playingBundleIDs.sorted() {
            print("  \(bundleID)  \(repository.discoveredNames[bundleID] ?? "")")
        }

        guard !bundleIDs.isEmpty else {
            print("\nPass --app <bundle-id> [--dest <device-uid>] to measure a redirect.\n")
            exit(0)
        }

        heading("Redirect")
        guard
            let destination = destinationUID.flatMap({ try? system.device(forUID: $0) })
                ?? (try? system.defaultOutputDevice)
        else {
            print("  no destination device")
            exit(1)
        }
        print("  \(bundleIDs.joined(separator: ", ")) → \((try? destination.name) ?? "?")")

        do {
            let route = try Route(
                destination: destination,
                tapDescription: RouteEngine.tapDescription(bundleIDs: Set(bundleIDs)))
            print("  tap \(route.tapChannels) ch, aggregate inputs \(route.aggregateInputLayout),"
                + " reading at channel \(route.tapChannelOffset)")

            // Narrowband microphone measurement is the only way to confirm the source really was
            // silenced on its own device; broadband RMS is defeated by input AGC drift.
            var monitor: MicMonitor?
            var before: Double?
            if measureMute {
                let mic = MicMonitor()
                if (try? mic.start()) != nil {
                    monitor = mic
                    Thread.sleep(forTimeInterval: 0.5)
                    _ = mic.read()
                    Thread.sleep(forTimeInterval: 3)
                    before = mic.read().narrowband
                    print(String(format: "  source level before: %.1f dBFS @660Hz", before ?? 0))
                }
            }

            try route.start()
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                Thread.sleep(forTimeInterval: 1)
                let telemetry = route.telemetry
                print(String(
                    format: "  frames=%llu peak=%.4f", telemetry.frames, telemetry.peak))
            }
            let during = monitor?.read().narrowband
            route.stop()
            monitor?.stop()

            let telemetry = route.telemetry
            heading("Result")
            print("  frames delivered: \(telemetry.frames)")
            print(String(format: "  peak level      : %.4f", telemetry.peak))
            if telemetry.frames == 0 {
                print("  FAIL — the IOProc never ran")
            } else if telemetry.peak == 0 {
                print("  DENIED — audio was pulled but every sample was silence.")
                print("  Enable Soundbender under Privacy & Security → Screen & System Audio Recording.")
            } else {
                print("  CAPTURE OK")
            }
            if let before, let during {
                print(String(format: "  source level during: %.1f dBFS (was %.1f)", during, before))
                print(before - during > 6
                    ? "  MUTE OK — the source was silenced on its own device"
                    : "  MUTE FAILED — the source kept playing, so audio is duplicated")
            }
        } catch {
            print("  FAILED: \(error.localizedDescription)")
            exit(1)
        }

        print("")
        exit(0)
    }

    private static func heading(_ title: String) {
        print("\n\u{001B}[1m\(title)\u{001B}[0m")
    }
}
