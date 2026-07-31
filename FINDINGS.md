# Spike findings — CoreAudio process taps on macOS 26.5

Empirical results from the Spike 1–3 driver in `Sources/Soundbender/main.swift`. Everything
here was measured on this machine (macOS 26.5.2, Xcode 26.6, Swift 6.3.3), not inferred.
Verification is numeric: the IOProc reports frame counts and peak sample values, and a
microphone monitor (`Diagnostics/MicMonitor.swift`) measures what the speakers are really
doing, because there is no API to observe a device's output.

## Toolchain

`swift` on `PATH` may be a swiftly-managed standalone toolchain. Swift 6.1.3 **cannot** read
the Xcode 26 SDK's `.swiftinterface` files and fails deep inside the CoreAudio module map
with a misleading `_c_standard_library_obsolete` error. The Makefile pins Xcode's toolchain
via `TOOLCHAINS=default xcrun swift`.

## The modern Swift CoreAudio API is real and worth using

`MacOSX26.5.sdk/usr/lib/swift/CoreAudio.swiftmodule` ships an object-oriented overlay
(macOS 15+): `AudioHardwareSystem.shared`, `AudioHardwareDevice`, `AudioHardwareProcess`,
`AudioHardwareTap`, `AudioHardwareAggregateDevice`, `AudioHardwareControl`. It replaces
essentially all raw `AudioObjectGetPropertyData` plumbing. Every property getter `throws`.

Confirmed working: device enumeration with UID/transport/stream config, `defaultOutputDevice`
/ `defaultInputDevice` / `defaultSoundEffectsDevice` (the three System rows), process
enumeration with `bundleID` and `isRunningOutput`, and device volume/mute via `controls`
(`class=vlme volume=0.562`, `class=mute bool=false`).

## Permission: solved, with public API only

This was the project's biggest risk, and the answer was not what the plan assumed.

| Step | Result |
| --- | --- |
| `AudioHardwareCreateProcessTap` | Succeeds with **no prompt** — creating a tap is ungated |
| Starting an aggregate containing the tap | Succeeds; IOProc runs at 48128 frames/s with correctly sized buffers |
| Reading the tap without permission | **Silent denial** — properly sized buffers full of zeros, never an error |
| Microphone permission (`AVCaptureDevice .audio`) | Already `authorized`, and **irrelevant** — a different TCC service |
| `AVCaptureDevice.requestAccess(for: .audio)` | Does not help |
| Waiting 40s, foreground app, private/public tap and aggregate | No prompt in any configuration |
| **`CGRequestScreenCaptureAccess()`** | **Surfaces the app in the right pane; once granted, taps deliver real audio** |

The required service is `kTCCServiceAudioCapture`. System Settings presents it under
**Privacy & Security → Screen & System Audio Recording** (pane anchor `Privacy_AudioCapture`,
group `SCREENANDAUDIOCAPTURE` — verified in `SecurityPrivacyExtension.appex`), *not* under
Microphone. `CGPreflightScreenCaptureAccess()` reads the state; both are public CoreGraphics
API, so **no private TCC call is needed** — which is what SoundSource's own
`requestAccessForAudioCapture:` wrapper does internally.

Two consequences for the app:
1. Because denial is silent, the only way to detect it at runtime is "we pulled audio for a
   while and every sample was exactly zero". There is no error to react to.
2. `Info.plist` needs `NSAudioCaptureUsageDescription`. `NSMicrophoneUsageDescription` is
   also required if `AVCaptureDevice.requestAccess` is ever called — it traps without it.

## Capture: working and exact

With permission granted, a route captures a pristine copy — a 0.5-amplitude source is
captured at `peak = 0.5000` exactly.

Verified working in the engine (`Engine/Route.swift`):
- private aggregate = destination as main sub-device + the tap, with sub-tap drift
  compensation, so the IOProc is a plain copy: no resampler, no ring buffer
- **tap channel offset must be computed, not assumed.** With `Microsoft Teams Audio`
  (1 input channel) as destination, the aggregate's input layout is `[1, 2]`: buffer 0 is the
  device's own input, buffer 1 is the tap. Runtime buffer sizes confirmed this
  (`bytes/buffer (2048, 4096)` = 512 frames).
- mono folding for a 1-channel destination
- clean teardown restoring normal playback

## Mute: works — but another audio utility silently breaks it

Redirect needs the source silenced on its original device. This works, and both mute modes
behave exactly as documented — **but only once SoundSource was quit.**

Measured with narrowband detection at the tone frequency:

| Mode | Phase 1 (route off) | Phase 2 (route running) | Phase 3 (torn down) |
| --- | --- | --- | --- |
| `.muted` | -78.1 dBFS | -78.1 dBFS | **-35.7 dBFS** |
| `.mutedWhenTapped` | -38.4 dBFS | **-64.4 dBFS** | -37.6 dBFS |

`.muted` is unconditional: the source is silenced from tap *creation*, which is why phase 1 is
already quiet — the tap exists before the route starts. `.mutedWhenTapped` mutes only while we
read, giving the clean 26 dB drop in phase 2 and full restoration afterwards.

**Use `.mutedWhenTapped`.** It fails safe: if our process dies or stops reading, audio returns
to the normal output by itself, instead of leaving the user with a silent app.

### The confound, which matters for the product

While SoundSource was running, **every** mute variant silently did nothing — `.muted`,
`.mutedWhenTapped`, global, device-scoped, `bundleIDs`, and pid forms, with `afplay`, our own
bundled app, and QuickTime Player as sources. Capture still worked perfectly throughout, so
the failure was invisible except as "the source is still audible".

SoundSource interposes its own `ARK` HAL driver (`arkaudiod` appears as an audio process
whenever a real app plays), and `setDescription(.muted)` on a live tap returned `'!hog'`
`kAudioDevicePermissionsError`, which is the exclusive-access error.

Two product consequences:
1. Soundbender should **detect other audio-routing software** (SoundSource, Loopback,
   Background Music, and similar HAL plug-ins in `/Library/Audio/Plug-Ins/HAL`) and warn,
   because redirects will half-work: audio is duplicated instead of moved, with no error.
2. Silent partial failure needs a runtime check — compare tap peak level against whether the
   source is still audible — rather than trusting return codes.

### Measurement note

Broadband RMS was not good enough to reach these conclusions. The input's automatic gain
control drifts between intervals, and one run showed phase 3 reading 7.5 dB *louder* than
phase 1 under identical conditions. Switching to a Goertzel filter at the tone frequency gave
39 dB of clean separation (-76.5 dBFS silent vs -37.5 dBFS playing) versus 9.6 dB broadband.
Several earlier "no mute" conclusions were measurement artefacts.

## macOS 26 additions

`CATapDescription.bundleIDs` and `isProcessRestoreEnabled` exist and are settable
(`Sources/.../main.swift --by-bundle-id`). Whether they actually capture an app's audio —
including audio from helper processes such as `com.apple.WebKit.GPU` or
`com.spotify.client.helper`, which appear as separate audio process objects — is not yet
verified.

## Trap: `delegates` on a shared audio object

`AudioHardwareSystem.shared` is a singleton, and property-change listeners are registered by
assigning `object.delegates`. Assigning **replaces** the array, so two observers on the shared
instance silently cancel each other: whichever registers last wins.

That produced a confusing symptom. `DeviceRepository` registered first and `ProcessRepository`
second, so process notifications worked while device notifications never arrived — Bluetooth
devices connected *after* launch never appeared in the UI, but devices present at launch did,
which made the bug look like a Bluetooth-specific filtering problem.

Fix: give each observer its own `AudioHardwareObject(id:)` wrapper. The wrapper is only a box
around an `AudioObjectID`, so a private one per observer costs nothing and keeps the
registrations independent. `AppModel` also re-reads the hardware on its existing tick as a
safety net, guarding the assignment on equality so an unchanged list does not churn the UI.

Regression check, which asserts the notification path rather than the outcome — it creates a real
publicly visible aggregate device and never calls `refresh()`:

```bash
make probe ARGS="--watch-devices"
```
