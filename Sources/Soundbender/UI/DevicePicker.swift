import AppKit
import SwiftUI

/// The pill-shaped device selector used by every row.
///
/// Deliberately a `Menu` rather than a `Picker`: inside a `MenuBarExtra(.window)` panel a
/// `Picker` renders its own inconsistent chrome, and we need the
/// icon-plus-name-plus-chevron layout from the reference design.
struct DevicePicker: View {
    let devices: [AudioDevice]
    let selection: Destination
    /// System rows must always point at a real device; application rows can opt out entirely.
    let allowsNoRedirect: Bool
    let onSelect: (Destination) -> Void

    @State private var isHovering = false

    private var selectedDevice: AudioDevice? {
        guard case .device(let uid) = selection else { return nil }
        return devices.first { $0.uid == uid }
    }

    /// A redirect can point at a device that has since been unplugged. The configuration keeps
    /// it so it returns on reconnect, so the picker has to be able to show it as missing.
    private var missingUID: String? {
        guard case .device(let uid) = selection, selectedDevice == nil else { return nil }
        return uid
    }

    var body: some View {
        Menu {
            if allowsNoRedirect {
                Button {
                    onSelect(.noRedirect)
                } label: {
                    Label("No Redirect", systemImage: "arrow.up")
                }
            }
            ForEach(devices) { device in
                Button {
                    onSelect(.device(uid: device.uid))
                } label: {
                    Label(device.name, systemImage: device.symbolName)
                }
            }
        } label: {
            label
        }
        // `.button` + `.plain`, not `.borderlessButton`: under `.borderlessButton` SwiftUI
        // discards the label's background *and* its trailing chevron, rendering the control as
        // bare text with no dropdown affordance. Verified side by side with `make preview`.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { isHovering = $0 }
    }

    private var label: some View {
        HStack(spacing: 7) {
            icon
                .frame(width: 17, height: 17)
            Text(labelText)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Capsule(style: .continuous)
                .fill(isHovering ? Theme.pillBackgroundHover : Theme.pillBackground))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(emphasis.borderColor, lineWidth: 1))
        .clipShape(Capsule(style: .continuous))
        .contentShape(Capsule(style: .continuous))
        .help(helpText)
    }

    /// The driver-supplied device icon when there is one, so the picker shows the same artwork as
    /// Sound settings; otherwise an SF Symbol chosen from the transport type.
    @ViewBuilder private var icon: some View {
        if let url = selectedDevice?.iconURL, let image = DeviceIconCache.image(for: url) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: labelSymbol)
                .font(.system(size: 11.5))
                .foregroundStyle(emphasis.iconColor)
        }
    }

    /// How much the control should call attention to itself.
    ///
    /// A System row always has a device selected, so "has a device" is not the same thing as
    /// "is doing something unusual" — only an application row pointed away from its default is
    /// worth highlighting.
    private enum Emphasis {
        case neutral
        case active
        case warning

        var borderColor: Color {
            switch self {
            case .neutral: Theme.pillBorder
            case .active: Theme.accent.opacity(0.55)
            case .warning: Color.orange.opacity(0.65)
            }
        }

        var iconColor: Color {
            switch self {
            case .neutral: .secondary
            case .active: Theme.accent
            case .warning: .orange
            }
        }
    }

    private var emphasis: Emphasis {
        if missingUID != nil { return .warning }
        // Only application rows can be "redirecting"; a System row picking a device is normal.
        if allowsNoRedirect, case .device = selection { return .active }
        return .neutral
    }

    private var labelSymbol: String {
        if let selectedDevice { return selectedDevice.symbolName }
        if missingUID != nil { return "exclamationmark.triangle.fill" }
        return "arrow.up"
    }

    private var labelText: String {
        if let selectedDevice { return selectedDevice.name }
        if missingUID != nil { return "Unavailable" }
        return "No Redirect"
    }

    private var helpText: String {
        if let uid = missingUID {
            return "This device is not connected (\(uid)). The redirect resumes when it returns."
        }
        return labelText
    }
}

/// Device icons come from files on disk, so they are loaded once and kept.
@MainActor
enum DeviceIconCache {
    private static var cache: [URL: NSImage?] = [:]

    static func image(for url: URL) -> NSImage? {
        if let cached = cache[url] { return cached }
        let image = NSImage(contentsOf: url)
        cache[url] = image
        return image
    }
}
