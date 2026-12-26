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
        case .secondary:
            #if os(macOS)
            // The window's tint would color these labels blue, and only the main action should stand out.
            content.buttonStyle(.bordered).foregroundStyle(theme.text)
            #else
            content.buttonStyle(.bordered)
            #endif
        case .quiet:
            #if os(macOS)
            DrawnSize { content.buttonStyle(OrivQuietButtonStyle()) }
            #else
            content.buttonStyle(OrivQuietButtonStyle())
            #endif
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
/// Gives a button drawn smaller than 28 × 28 pt that much room to press. SwiftUI only presses a
/// button inside its own frame, so a larger `contentShape` alone does nothing: the button itself
/// has to be larger. Use it at the end of a button style, with the button inside `DrawnSize`.
struct MinimumTarget: ViewModifier {
    func body(content: Content) -> some View {
        content
            .alignmentGuide(DrawnSize.left) { _ in 0 }.alignmentGuide(DrawnSize.right) { $0.width }
            .alignmentGuide(DrawnSize.top) { _ in 0 }.alignmentGuide(DrawnSize.bottom) { $0.height }
            .frame(minWidth: OrivTarget.macMinimum.width, minHeight: OrivTarget.macMinimum.height)
            .contentShape(Rectangle())
    }
}

/// Lays a button out by what it draws, so the room `MinimumTarget` adds never makes its row or
/// bar grow. The extra room lies over what is beside it.
struct DrawnSize: Layout {
    private enum Left: AlignmentID { static func defaultValue(in button: ViewDimensions) -> CGFloat { 0 } }
    private enum Right: AlignmentID { static func defaultValue(in button: ViewDimensions) -> CGFloat { button.width } }
    private enum Top: AlignmentID { static func defaultValue(in button: ViewDimensions) -> CGFloat { 0 } }
    private enum Bottom: AlignmentID { static func defaultValue(in button: ViewDimensions) -> CGFloat { button.height } }
    static let left = HorizontalAlignment(Left.self), right = HorizontalAlignment(Right.self)
    static let top = VerticalAlignment(Top.self), bottom = VerticalAlignment(Bottom.self)

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let button = subviews.first?.dimensions(in: proposal) else { return .zero }
        let width = button[Self.right] - button[Self.left], height = button[Self.bottom] - button[Self.top]
        // A row asks how wide a button could get by offering it endless room. Edges taken from an
        // endless width are not numbers, and the row would then give the button only a share of its room.
        return CGSize(width: width.isFinite ? width : button.width, height: height.isFinite ? height : button.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let button = view.dimensions(in: proposal)
        view.place(at: CGPoint(x: bounds.minX - button[Self.left], y: bounds.minY - button[Self.top]), proposal: proposal)
    }

    /// Keeps text baselines lined up with the rest of the row.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide != Self.top, guide != Self.bottom, let button = subviews.first?.dimensions(in: proposal),
              let value = button[explicit: guide] else { return nil }
        return bounds.minY + value - button[Self.top]
    }
}
#endif

#if os(macOS)
/// Looks like a plain button, and answers to at least 28 × 28 pt.
private struct PlainTargetStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1).modifier(MinimumTarget())
    }
}

extension View {
    /// For a button that draws all of itself and is smaller than 28 pt. Its place in the layout doesn't change.
    func plainTarget() -> some View { DrawnSize { buttonStyle(PlainTargetStyle()) } }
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
                .modifier(MinimumTarget())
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
