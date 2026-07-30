import AppKit
import CoreGraphics
import Foundation

/// Permission to *read* a process tap.
///
/// Measured behaviour on macOS 26.5 (see FINDINGS.md):
///   * `AudioHardwareCreateProcessTap` succeeds with no prompt — creating a tap is ungated.
///   * Starting an aggregate device containing the tap also succeeds, and the IOProc runs at
///     the correct rate with correctly sized buffers.
///   * Without the grant, every sample is zero. The denial is **silent**: `coreaudiod` hands
///     over a properly sized buffer full of silence rather than returning an error. Proven by
///     a controlled A/B — identical code read 0.0000 before the grant and 0.9016 after, with a
///     verifiably audible source in both runs.
///
/// The service is `kTCCServiceAudioCapture`, which System Settings presents under
/// **Screen & System Audio Recording** (pane anchor `Privacy_AudioCapture`, group
/// `SCREENANDAUDIOCAPTURE`). It is *not* the microphone service: this app was already
/// `authorized` for `AVCaptureDevice`'s `.audio` media type while tap reads returned silence,
/// so requesting microphone access buys nothing and only lights the privacy indicator.
///
/// CoreGraphics' screen-capture request covers the same Settings group and is fully public, so
/// no private TCC call is needed.
enum TapPermission {
    /// Whether we may read tap audio. Cheap; safe to poll.
    static var isAuthorized: Bool { CGPreflightScreenCaptureAccess() }

    /// Raises the system prompt if the user has not decided yet.
    ///
    /// Returns false both when the user declines and when a prior decision means macOS will not
    /// prompt again — in that case the only route is `openSystemSettings()`.
    @discardableResult
    static func request() -> Bool { CGRequestScreenCaptureAccess() }

    static func openSystemSettings() {
        let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
        NSWorkspace.shared.open(url)
    }

    /// Audio utilities that interpose themselves between applications and the hardware break
    /// redirects in a way that produces no error: capture keeps working, but the tap's mute is
    /// silently ignored, so audio is duplicated to the destination instead of moved.
    ///
    /// Checks for such an app **running**, not merely installed. That distinction is load-bearing:
    /// with SoundSource running, every mute variant silently did nothing; with SoundSource quit,
    /// mute worked immediately — even though its `ARK` HAL driver was still installed the whole
    /// time. Warning on an installed driver would therefore be a false alarm.
    static func conflictingRunningApps() -> [String] {
        let bundleIDs: Set<String> = [
            "com.rogueamoeba.soundsource",
            "com.rogueamoeba.loopback",
            "com.rogueamoeba.audiohijack",
            "com.bearisdriving.BGM.App",
        ]
        return NSWorkspace.shared.runningApplications
            .filter { application in
                guard let id = application.bundleIdentifier?.lowercased() else { return false }
                return bundleIDs.contains(id)
            }
            .compactMap(\.localizedName)
            .sorted()
    }
}
