import SwiftUI

struct ToolbarButton: View {
    let label: String
    let symbol: String
    var help: String? = nil
    var active = false
    /// The same in every language, for UI tests and assistive tools.
    var identifier = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(OrivIcon.toolbarFont)
                .frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
        }
        .buttonStyle(ToolbarButtonStyle(active: active))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .help(help ?? label)
    }
}

struct ToolbarDownloadsButton: View {
    let indicator: DownloadIndicator
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DownloadStatusIcon(indicator: indicator, idleSymbol: "arrow.down.circle.fill", size: OrivIcon.toolbar)
                .frame(width: OrivTarget.macToolbar.width, height: OrivTarget.macToolbar.height)
        }
        .buttonStyle(ToolbarButtonStyle(active: true))
        .accessibilityLabel(indicator.accessibilityLabel ?? "Downloads")
        .accessibilityIdentifier("downloadsButton")
        .help(indicator == .completed ? "View downloads" : "View downloads in progress")
        .browserGeometryMarker("toolbarDownloads")
    }
}

/// Works on normal buttons, native menus and system share controls.
struct ToolbarButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, active: active)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.browserTheme) private var theme
        @Environment(\.v3AppearanceMode) private var v3Mode
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.chromeContrastOverride) private var captureContrast
        @Environment(\.browserReduceMotion) private var reduceMotion
        @State private var hovered = false
        let configuration: Configuration
        let active: Bool

        var body: some View {
            let increased = (captureContrast ?? contrast) == .increased
            let highlighted = enabled && (active || configuration.isPressed || hovered)
            configuration.label.contentShape(MinimumTarget())
                .background(.primary.opacity(highlighted ? (configuration.isPressed ? 0.12 : active ? 0.16 : 0.07) : 0),
                            in: Capsule())
                .overlay {
                    if highlighted && increased {
                        OrivMacV3.CapsuleBorder(color: OrivMacV3.Card.rimIncreasedContrast(v3Mode), lineWidth: OrivOutline.hairline)
                    }
                }
                .opacity(enabled ? 1 : OrivMacV3.Toolbar.disabledOpacity(v3Mode, increasedContrast: increased))
                .animation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion), value: highlighted)
                .onHover { hovered = $0 }
        }
    }
}
