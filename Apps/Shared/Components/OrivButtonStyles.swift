import SwiftUI

enum OrivButtonRole {
    case primary, secondary, quiet, destructive, link
    #if os(iOS)
    case accentFill
    #endif
}

extension View {
    @ViewBuilder
    func orivButton(_ role: OrivButtonRole, busy: Bool = false) -> some View {
        if busy {
            HStack(spacing: OrivSpacing.xs) {
                modifier(OrivButtonAppearance(role: role))
                    .disabled(true)
                    .accessibilityValue("In progress")
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        } else {
            modifier(OrivButtonAppearance(role: role))
        }
    }
}

private struct OrivButtonAppearance: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.orivStacksActions) private var stacksActions
    let role: OrivButtonRole

    @ViewBuilder func body(content: Content) -> some View {
        switch role {
        case .primary: content.buttonStyle(.borderedProminent).tint(theme.accent)
        case .secondary: content.buttonStyle(.bordered)
        case .quiet: content.buttonStyle(OrivQuietButtonStyle())
        case .destructive: content.buttonStyle(.bordered).tint(theme.danger).foregroundStyle(theme.danger)
        case .link:
            if stacksActions {
                content.buttonStyle(.borderedProminent).tint(theme.accent)
            } else {
                content.buttonStyle(.borderless).tint(theme.accent).foregroundStyle(theme.accent)
            }
        #if os(iOS)
        case .accentFill: content.buttonStyle(OrivAccentFillStyle())
        #endif
        }
    }
}

#if os(macOS)
/// Where a small control answers to the pointer: what it draws, or 28 × 28 pt around it when that
/// is larger. The row or bar it sits in doesn't grow.
struct MinimumTarget: Shape {
    var size = OrivTarget.macMinimum

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: min(0, (rect.width - size.width) / 2), dy: min(0, (rect.height - size.height) / 2)))
    }
}
#endif

struct OrivQuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.browserTheme) private var theme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.chromeContrastOverride) private var captureContrast
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        let configuration: Configuration

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: OrivRadius.control)
            configuration.label
                .background {
                    if enabled && (configuration.isPressed || hovered) {
                        shape.fill(configuration.isPressed ? theme.fillSelected : theme.fillHover)
                    }
                }
                .overlay {
                    if enabled && hovered && (captureContrast ?? contrast) == .increased {
                        shape.strokeBorder(theme.separatorStrong)
                    }
                }
                #if os(macOS)
                .contentShape(MinimumTarget())
                #else
                .contentShape(shape)
                #endif
                .onHover { hovered = $0 }
        }
    }
}

#if os(iOS)
private struct OrivAccentFillStyle: ButtonStyle {
    @Environment(\.browserTheme) private var theme
    @Environment(\.self) private var environment
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(theme.onAccent(for: theme.accent.resolve(in: environment)))
            .background(theme.accent, in: .rect(cornerRadius: OrivRadius.control))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(enabled ? 1 : 0.5)
    }
}
#endif
