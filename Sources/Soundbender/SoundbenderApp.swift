import SwiftUI

@main
struct SoundbenderApp: App {
    @State private var model: AppModel

    init() {
        // `--probe` runs the CoreAudio diagnostics and exits without showing any UI. Keeping it
        // in the app binary means it runs under the same bundle identity and code signature,
        // which is what TCC keys the audio-capture grant to — a separate CLI target would be a
        // different subject and would report different permission state.
        if CommandLine.arguments.contains("--probe") {
            Probe.run(arguments: CommandLine.arguments)
        }
        if CommandLine.arguments.contains("--preview-panel") {
            let arguments = CommandLine.arguments
            func value(_ flag: String) -> String? {
                guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count
                else { return nil }
                return arguments[index + 1]
            }
            PickerPreview.runPanel(
                mutateAfter: 4,
                bundleID: value("--preview-app") ?? "com.apple.Safari",
                deviceUID: value("--preview-dest") ?? "MSLoopbackDriverDevice_UID")
        }
        if CommandLine.arguments.contains("--preview") {
            PickerPreview.run()
        }
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        MenuBarExtra {
            ControlPanelView(model: model)
        } label: {
            Image(systemName: "speaker.wave.2.circle.fill")
        }
        .menuBarExtraStyle(.window)
    }
}
