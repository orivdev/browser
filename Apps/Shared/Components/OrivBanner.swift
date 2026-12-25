import SwiftUI

enum OrivBannerTone: CaseIterable {
    case info, success
    /// Needs a look or a decision, such as an update to review. A failure is `danger`.
    case warning
    /// Something failed.
    case danger
    case privateBrowsing

    var symbol: String {
        switch self {
        case .info: "info.circle"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .danger: "exclamationmark.octagon"
        case .privateBrowsing: "eyeglasses"
        }
    }

    func ink(in theme: Theme) -> Color {
        switch self {
        case .info: theme.textSecondary
        case .success: theme.success
        case .warning: theme.warning
        case .danger: theme.danger
        case .privateBrowsing: theme.private
        }
    }
}

/// When a banner leaves on its own. A new `id` is a new notice, and starts the time again.
struct OrivBannerTiming {
    let id: AnyHashable
    let lifetime: Duration
    let expired: () -> Void

    static func undo(_ id: some Hashable, expired: @escaping () -> Void) -> Self {
        Self(id: AnyHashable(id), lifetime: OrivNoticeLifetime.undo, expired: expired)
    }
}

enum OrivBannerStyle {
    /// Across the edge of a page, list or sheet.
    case docked
    /// A pill over the page, for short confirmations.
    case floating
}

struct OrivBanner<Actions: View>: View {
    private enum Part: Hashable { case message, actions, dismiss }

    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @AccessibilityFocusState private var spoken: Part?
    @State private var hovered = false
    @State private var timer = OrivNoticeTimer(clock: ContinuousClock())
    let message: String
    var tone: OrivBannerTone = .info
    var symbol: String? = nil
    var style = OrivBannerStyle.docked
    var timing: OrivBannerTiming? = nil
    var dismiss: (() -> Void)? = nil
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        surface
            .onHover { hovered = $0 }
            .onAppear { restart() }
            .onChange(of: timing?.id) { _, _ in restart() }
            // Someone reading it, by pointer or by VoiceOver, keeps it.
            .onChange(of: hovered || spoken != nil) { _, reading in timer.setPaused(reading) }
            // Out of sight, it must not fire late.
            .onDisappear {
                timer.stop()
                timer.setPaused(false)
                hovered = false
            }
    }

    private func restart() {
        guard let timing else { return timer.stop() }
        timer.start(for: timing.lifetime, then: timing.expired)
    }

    @ViewBuilder private var surface: some View {
        let increased = (captureContrast ?? systemContrast) == .increased
        let fill = tone == .privateBrowsing ? theme.privateWash : theme.surface
        switch style {
        case .docked:
            content.background(fill)
                .overlay {
                    if increased { Rectangle().strokeBorder(theme.separatorStrong, lineWidth: OrivOutline.enhanced) }
                }
        case .floating:
            content.modifier(OrivMaterial.overlay(fill: fill))
                // oriv:raw-metric The widest a confirmation gets before it wraps.
                .frame(maxWidth: 360)
        }
    }

    @ViewBuilder private var content: some View {
        Group {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    HStack(alignment: .top, spacing: OrivSpacing.small) { label(fills: true); dismissButton }
                    if Actions.self != EmptyView.self {
                        VStack(spacing: OrivSpacing.small) { spokenActions }
                            .buttonSizing(.flexible).controlSize(.large)
                            .environment(\.orivStacksActions, true)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, OrivSpacing.small)
            } else {
                HStack(spacing: OrivSpacing.small) {
                    label(fills: style == .docked)
                    spokenActions
                    dismissButton
                }
            }
        }
        .font(OrivType.detail)
        .padding(.horizontal, OrivSpacing.large)
        .frame(minHeight: height)
    }

    private func label(fills: Bool) -> some View {
        OrivBannerLabel(message: message, tone: tone, symbol: symbol ?? tone.symbol)
            .accessibilityFocused($spoken, equals: .message)
            .frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
    }

    private var spokenActions: some View {
        Group { actions() }.accessibilityFocused($spoken, equals: .actions)
    }

    @ViewBuilder private var dismissButton: some View {
        if let dismiss {
            Button(action: dismiss) {
                Image(systemName: "xmark").accessibilityHidden(true)
                    .frame(minWidth: actionTarget, minHeight: actionTarget)
                    .contentShape(Rectangle())
            }
            .orivButton(.quiet).foregroundStyle(theme.textSecondary)
            .accessibilityLabel(OrivStrings.dismiss).help(OrivStrings.dismiss)
            .accessibilityFocused($spoken, equals: .dismiss)
        }
    }

    private var height: CGFloat {
        #if os(macOS)
        OrivLayout.controlHeight
        #else
        OrivTarget.touch.height
        #endif
    }

    private var actionTarget: CGFloat {
        #if os(macOS)
        OrivTarget.macCompact.height
        #else
        OrivTarget.touch.height
        #endif
    }
}

extension OrivBanner where Actions == EmptyView {
    init(_ message: String, tone: OrivBannerTone = .info, symbol: String? = nil, style: OrivBannerStyle = .docked,
         timing: OrivBannerTiming? = nil, dismiss: (() -> Void)? = nil) {
        self.init(message: message, tone: tone, symbol: symbol, style: style, timing: timing, dismiss: dismiss) { EmptyView() }
    }
}

struct OrivBannerLabel: View {
    @Environment(\.browserTheme) private var theme
    let message: String
    let tone: OrivBannerTone
    let symbol: String

    var body: some View {
        Label {
            Text(message).foregroundStyle(tone == .privateBrowsing ? theme.private : theme.text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tone.ink(in: theme)).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

extension EnvironmentValues {
    /// A banner's actions at large text sizes: links become full-width buttons.
    @Entry var orivStacksActions = false
}
