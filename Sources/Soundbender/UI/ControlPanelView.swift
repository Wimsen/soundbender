import AppKit
import SwiftUI

/// The menu-bar panel: a System section with the three default-device rows, and an
/// Applications section with a redirect target per app.
struct ControlPanelView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            if !model.permissionGranted {
                PermissionBanner(model: model)
            } else if model.routesLookDenied {
                NoticeBanner(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: "Redirected audio is silent",
                    message:
                        "Soundbender is reading audio but every sample is silence. Enable it under "
                        + "Screen & System Audio Recording.",
                    actionTitle: "Open Settings"
                ) { TapPermission.openSystemSettings() }
            }

            if !model.conflictingApps.isEmpty {
                NoticeBanner(
                    symbol: "arrow.triangle.branch",
                    tint: .yellow,
                    title: "Another audio router is running",
                    message:
                        "\(model.conflictingApps.joined(separator: ", ")) intercepts application audio, "
                        + "which stops redirects from muting the original device — audio plays from "
                        + "both. Quit it for redirects to work properly.",
                    actionTitle: nil,
                    action: nil)
            }

            SectionCard {
                SectionHeader(
                    title: "System",
                    trailing: "Device",
                    isExpanded: model.configuration.systemSectionExpanded
                ) { model.setSectionExpanded(system: !model.configuration.systemSectionExpanded) }

                if model.configuration.systemSectionExpanded {
                    SystemRow(
                        symbol: "speaker.wave.2.fill", title: "Output",
                        devices: model.devices.outputDevices,
                        selectedUID: model.devices.defaultOutputUID
                    ) { model.devices.setDefaultOutput(uid: $0) }

                    SystemRow(
                        symbol: "microphone.fill", title: "Input",
                        devices: model.devices.inputDevices,
                        selectedUID: model.devices.defaultInputUID
                    ) { model.devices.setDefaultInput(uid: $0) }

                    SystemRow(
                        symbol: "bell.fill", title: "Sound Effects",
                        devices: model.devices.outputDevices,
                        selectedUID: model.devices.defaultSoundEffectsUID
                    ) { model.devices.setDefaultSoundEffects(uid: $0) }
                }
            }

            SectionCard {
                SectionHeader(
                    title: "Applications",
                    trailing: "Redirect Audio To",
                    isExpanded: model.configuration.applicationsSectionExpanded
                ) {
                    model.setSectionExpanded(
                        applications: !model.configuration.applicationsSectionExpanded)
                }

                if model.configuration.applicationsSectionExpanded {
                    if model.applications.isEmpty {
                        Text("No audio applications found.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    }
                    ForEach(model.applications) { app in
                        ApplicationRow(model: model, app: app)
                    }
                }
            }

            HStack {
                Button("Quit Soundbender") { model.quit() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 520)
        .background(Theme.panelBackground)
    }
}

// MARK: - Rows

/// A System row: sets one of the three system default devices.
private struct SystemRow: View {
    let symbol: String
    let title: String
    let devices: [AudioDevice]
    let selectedUID: String?
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 10) {
            RowIcon { Image(systemName: symbol).font(.system(size: 13)) }
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            DevicePicker(
                devices: devices,
                selection: selectedUID.map { Destination.device(uid: $0) } ?? .noRedirect,
                allowsNoRedirect: false
            ) { destination in
                if case .device(let uid) = destination { onSelect(uid) }
            }
            .frame(width: 220)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
    }
}

/// An Applications row: chooses where that app's audio goes.
private struct ApplicationRow: View {
    @Bindable var model: AppModel
    let app: AudioApp

    private var isFavourite: Bool { model.configuration.favourites.contains(app.bundleID) }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.toggleFavourite(app.bundleID)
            } label: {
                Image(systemName: isFavourite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(isFavourite ? Theme.accent : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(isFavourite ? "Unpin this app" : "Always show this app")

            // Left-edge activity indicator, matching the reference layout. Together with the
            // row tint this is the only signal that an app is currently making sound, so it
            // carries a tooltip — a colour alone is not discoverable.
            RoundedRectangle(cornerRadius: 2)
                .fill(app.isPlaying ? Theme.accent : Color.secondary.opacity(0.25))
                .frame(width: 4, height: 20)
                .help(app.isPlaying ? "Playing audio now" : "Not playing")

            RowIcon {
                if let icon = model.icon(for: app.bundleID) {
                    Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 13))
                }
            }

            Text(app.name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            DevicePicker(
                devices: model.devices.outputDevices,
                selection: model.configuration.destination(for: app.bundleID),
                allowsNoRedirect: true
            ) { model.setDestination($0, for: app.bundleID) }
            .frame(width: 220)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(app.isPlaying ? Theme.accent.opacity(0.14) : .clear))
        .help(app.isPlaying ? "\(app.name) is playing audio now" : app.name)
    }
}

// MARK: - Chrome

private struct SectionCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Theme.cardBackground))
    }
}

private struct SectionHeader: View {
    let title: String
    let trailing: String
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                Image(systemName: isExpanded ? "chevron.down.circle.fill" : "chevron.right.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Text(title)
                .font(.system(size: 14, weight: .bold))
            Spacer()
            Text(trailing)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 220, alignment: .center)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
    }
}

private struct RowIcon<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: 24, height: 24)
    }
}

private struct PermissionBanner: View {
    @Bindable var model: AppModel

    var body: some View {
        NoticeBanner(
            symbol: "lock.fill",
            tint: .accentColor,
            title: "Permission needed",
            message:
                "Soundbender needs permission to capture application audio. macOS lists this under "
                + "Screen & System Audio Recording.",
            actionTitle: "Grant Access"
        ) { model.requestPermission() }
    }
}

private struct NoticeBanner: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    let actionTitle: String?
    let action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.system(size: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.12)))
    }
}

enum Theme {
    static let accent = Color(red: 0.36, green: 0.76, blue: 0.55)
    static let panelBackground = Color(nsColor: .windowBackgroundColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor).opacity(0.6)

    /// The picker pill. Built from explicit light/dark values rather than a semantic fill such as
    /// `.quaternarySystemFill`, which is so faint on a dark panel that the control reads as plain
    /// text with no dropdown affordance at all.
    static let pillBackground = adaptive(dark: 0.13, light: 0.06)
    static let pillBackgroundHover = adaptive(dark: 0.20, light: 0.10)
    static let pillBorder = adaptive(dark: 0.09, light: 0.05)

    private static func adaptive(dark: CGFloat, light: CGFloat) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return isDark
                    ? NSColor(white: 1, alpha: dark)
                    : NSColor(white: 0, alpha: light)
            })
    }
}
