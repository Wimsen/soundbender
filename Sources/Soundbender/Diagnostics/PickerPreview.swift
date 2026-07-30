import AppKit
import CoreAudio
import SwiftUI

/// A harness for looking at the real UI components, reachable with `make preview`.
///
/// It exists because the app lives in a `MenuBarExtra` panel, which cannot be screenshotted
/// without clicking the menu bar item — so chrome could otherwise only be checked by asking the
/// user. A plain window renders the same views and can be captured directly.
///
/// It renders the shipping `DevicePicker`, not a copy of it, so what is verified here is what
/// actually ships.
@MainActor
enum PickerPreview {
    /// Renders the whole control panel against a throwaway configuration, and flips a redirect
    /// after a delay. That verifies the observation wiring end to end: if the picker does not
    /// visibly follow the mutation, the UI is not observing the configuration.
    static func runPanel(mutateAfter delay: TimeInterval, bundleID: String, deviceUID: String)
        -> Never
    {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)

        let url = URL.temporaryDirectory.appending(path: "soundbender-preview-\(UUID()).json")
        let model = AppModel(configurationURL: url)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
        window.title = "Soundbender"
        window.contentView = NSHostingView(rootView: ControlPanelView(model: model))
        window.center()
        window.makeKeyAndOrderFront(nil)
        application.activate(ignoringOtherApps: true)
        print("window-number: \(window.windowNumber)")
        fflush(stdout)

        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            Task { @MainActor in
                model.setDestination(.device(uid: deviceUID), for: bundleID)
                print("mutated: \(bundleID) → \(deviceUID)")
            }
        }

        application.run()
        exit(0)
    }

    static func run() -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
        window.title = "Picker chrome"
        window.contentView = NSHostingView(rootView: PreviewContent())
        window.center()
        window.makeKeyAndOrderFront(nil)
        application.activate(ignoringOtherApps: true)
        application.run()
        exit(0)
    }
}

private struct PreviewContent: View {
    private let devices = [
        AudioDevice(
            uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", inputChannels: 0,
            outputChannels: 2, transportType: kAudioDeviceTransportTypeBuiltIn, objectID: 0),
        AudioDevice(
            uid: "Virtual", name: "Microsoft Teams Audio", inputChannels: 1,
            outputChannels: 1, transportType: kAudioDeviceTransportTypeVirtual, objectID: 0),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("System row — a device selected") {
                DevicePicker(
                    devices: devices, selection: .device(uid: "BuiltInSpeakerDevice"),
                    allowsNoRedirect: false) { _ in }
            }
            row("Application row — not redirected") {
                DevicePicker(
                    devices: devices, selection: .noRedirect, allowsNoRedirect: true) { _ in }
            }
            row("Application row — actively redirecting") {
                DevicePicker(
                    devices: devices, selection: .device(uid: "Virtual"),
                    allowsNoRedirect: true) { _ in }
            }
            row("Redirect target currently disconnected") {
                DevicePicker(
                    devices: devices, selection: .device(uid: "UnpluggedInterface"),
                    allowsNoRedirect: true) { _ in }
            }
        }
        .padding(20)
        .frame(width: 560, alignment: .leading)
        .background(Theme.panelBackground)
    }

    private func row<Content: View>(
        _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            content().frame(width: 240)
        }
    }
}
