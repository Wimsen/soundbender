<h1 align="center">Soundbender</h1>

<p align="center">
  Send any Mac app's audio to any output device — without installing a driver.
</p>

<p align="center">
  <a href="https://github.com/Wimsen/soundbender/actions/workflows/ci.yml">
    <img src="https://github.com/Wimsen/soundbender/actions/workflows/ci.yml/badge.svg" alt="CI">
  </a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Swift-6-orange?logo=swift" alt="Swift 6">
</p>

<p align="center">
  <img src="docs/panel.png" alt="The Soundbender panel: System output, input and sound effects device pickers, and a redirect target per application." width="620">
</p>

Soundbender is a menu-bar app that does two things:

- **Pick the system Output, Input and Sound Effects devices** without opening Sound settings.
- **Redirect an individual app's audio to a different output device** — send Spotify to your
  speakers while everything else stays in your headphones.

It uses only public API: CoreAudio process taps plus the object-oriented Swift CoreAudio
overlay. There is **no virtual audio driver**, no privileged installer, no admin password, and
no private API — so nothing is added to `/Library/Audio/Plug-Ins/HAL` and nothing survives
deleting the app.

## Install

Download the latest build from [Releases](https://github.com/Wimsen/soundbender/releases) and
drag it to `/Applications`.

Release builds are **ad-hoc signed**, not notarized, because signing happens on a GitHub runner
with no Developer ID. macOS will refuse to open it on first launch; right-click the app and
choose **Open**, or clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/Soundbender.app
```

Building it yourself with your own signing identity avoids all of that — see
[Building](#building).

## Permission

Reading application audio needs the `kTCCServiceAudioCapture` grant. macOS presents it under
**System Settings → Privacy & Security → Screen & System Audio Recording** — *not* under
Microphone, which is a different permission entirely. Soundbender asks on first launch and shows
a banner with a shortcut to the pane if the grant is missing.

Denial is **silent**: CoreAudio hands back correctly sized buffers full of zeros instead of
returning an error, so redirected audio is simply quiet with nothing logged. Soundbender detects
that condition — a second of audio in which every sample was zero — and tells you in the panel
rather than leaving you guessing.

## Known limitation: other audio routers

While **SoundSource, Loopback, Audio Hijack or Background Music is running**, a tap's mute is
silently ignored. Capture still works, so audio is *duplicated* to the destination instead of
moved and you hear it from both devices. Quit the other app and redirects behave correctly.
Soundbender warns when it detects one running.

Having such an app merely *installed* is fine — it is the running process that interposes.

Two further limits worth knowing:

- **Browsers route as a whole.** All Chromium tabs share one audio process, so a redirect
  applies to the entire browser rather than a single tab.
- **Multi-output interfaces attenuate.** Tap output is quieter by roughly
  20·log₁₀(N stereo pairs) dB, so on an 8-output interface a redirect is about 12 dB down.
  Two-channel devices measure at unity. There is no gain stage to compensate yet.

## How it works

| Section | Mechanism | Audio routed through Soundbender? |
| --- | --- | --- |
| System Output / Input / Sound Effects | Sets the system default device — one property write | No |
| Application redirect | Process tap → private aggregate device → passthrough IOProc | Yes, a buffer copy |
| Application set to "No Redirect" | Nothing at all — no tap is created | No |

Applications pointed at the same destination **share one tap, one aggregate device and one
IOProc**. The destination is the aggregate's main sub-device, so it owns the clock, and drift
compensation on the sub-tap absorbs rate differences — which is what allows the render callback
to be a plain copy with no resampler and no ring buffer.

Taps use `CATapDescription.bundleIDs` with `isProcessRestoreEnabled`, so a redirect follows an
app across quitting and relaunching and no transient `AudioObjectID` is ever tracked. Mute
behaviour is `.mutedWhenTapped`, which fails safe: if Soundbender stops reading, audio returns
to the normal output by itself instead of staying silenced.

Everything persists by application bundle ID and `kAudioDevicePropertyDeviceUID`, so redirects
survive reboots and devices being unplugged and reconnected.

[`FINDINGS.md`](FINDINGS.md) documents the measurements behind these decisions, including the
several conclusions that turned out to be measurement artefacts.

## Building

Requires macOS 26 and Xcode 26.

```bash
make run      # build, bundle, sign and launch
make test     # run the test suite
make dist     # zipped bundle in dist/
```

`make` signs with the first Apple Development or Developer ID identity in your keychain, falling
back to ad-hoc if there is none. Keeping a stable identity matters during development: TCC keys
the audio-capture grant to the code signature, so re-signing with a different identity means
granting permission again.

**The toolchain matters.** A `swiftly`-managed standalone Swift cannot read the Xcode 26 SDK's
`.swiftinterface` files and fails inside the CoreAudio module map with a misleading
`_c_standard_library_obsolete` error. The Makefile pins Xcode's toolchain via
`TOOLCHAINS=default xcrun swift`.

### Diagnostics

The app doubles as its own CoreAudio diagnostic tool:

```bash
make probe                                    # devices, defaults, playing apps, permission state
make probe ARGS="--listen 5"                  # measure the room at 660 Hz
make probe ARGS="--app com.apple.Music --dest <device-uid> --measure-mute --seconds 6"
make probe ARGS="--watch-devices"        # assert device hot-plug notifications arrive
```

The redirect probe reports frame counts and peak sample values, and `--measure-mute` uses the
microphone with a Goertzel filter at the tone frequency to confirm the source really was
silenced on its own device. Broadband RMS is not good enough — input AGC drift swamps the signal
and produced several false conclusions during development.

Because the real UI lives in a `MenuBarExtra` panel, which cannot be screenshotted without
clicking the menu-bar item, the same binary can render the UI in a plain window:

```bash
make preview        # device-picker chrome in every state
make preview-panel  # the whole panel, flipping a redirect after 4s to check reactivity
```

## Layout

```
Sources/Soundbender/
  SoundbenderApp.swift    @main — MenuBarExtra, or a diagnostic mode via --probe/--preview
  CoreAudio/              device + process repositories, models, property-change bridge
  Engine/                 Route (one tap + aggregate + IOProc), RouteEngine, TapPermission
  Model/                  Configuration, ConfigurationStore, AppModel
  UI/                     panel, rows, device picker
  Diagnostics/            Probe, MicMonitor, ToneGenerator, PickerPreview
  Support/                Info.plist, entitlements
```

## Licence

MIT — see [LICENSE](LICENSE).
