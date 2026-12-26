import SwiftUI

/// A short confirmation for something with no button of its own to change, such as Copy Link in a menu.
/// Setting a new one replaces the last and starts its time again, even with the same words.
struct OrivNotice: Identifiable {
    struct Action {
        let title: String
        let perform: () -> Void
    }

    let id = UUID()
    let message: String
    var tone: OrivBannerTone = .success
    var symbol: String? = nil
    var action: Action? = nil

    var lifetime: Duration { action == nil ? OrivNoticeLifetime.confirmation : OrivNoticeLifetime.withAction }
}

extension View {
    /// Shows the notice at the bottom of this view: a pill on Mac, a banner across the edge on iPhone.
    func orivNotice(_ notice: Binding<OrivNotice?>) -> some View { modifier(OrivNoticeHost(notice: notice)) }
}

private struct OrivNoticeHost: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var notice: OrivNotice?

    func body(content: Content) -> some View {
        placed(content)
            .animation(reduceMotion ? OrivMotion.fade : OrivMotion.standard, value: notice?.id)
            .modifier(OrivNoticeFeedback(notice: notice))
    }

    private func placed(_ content: Content) -> some View {
        #if os(macOS)
        content.overlay(alignment: .bottom) { banner(.floating).padding(OrivSpacing.large) }
        #else
        content.safeAreaInset(edge: .bottom, spacing: .zero) {
            banner(.docked).overlay(alignment: .top) { if notice != nil { Divider() } }
        }
        #endif
    }

    private func banner(_ style: OrivBannerStyle) -> some View {
        OrivNoticeBanner(notice: $notice, style: style)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
    }
}

/// Says a new notice aloud, and on iPhone a success can be felt.
struct OrivNoticeFeedback: ViewModifier {
    let notice: OrivNotice?

    func body(content: Content) -> some View {
        content
            .onChange(of: notice?.id) { _, id in
                if id != nil, let notice { AccessibilityNotification.Announcement(notice.message).post() }
            }
            #if os(iOS)
            .sensoryFeedback(trigger: notice?.id) { _, id in
                id != nil && notice?.tone == .success ? .impact(weight: .light) : nil
            }
            #endif
    }
}

/// The banner of a notice, for a screen that places it itself. Everywhere else is `orivNotice`.
struct OrivNoticeBanner: View {
    @Binding var notice: OrivNotice?
    let style: OrivBannerStyle

    var body: some View {
        if let shown = notice {
            let timing = OrivBannerTiming(id: shown.id, lifetime: shown.lifetime) { clear(shown) }
            if let action = shown.action {
                OrivBanner(message: shown.message, tone: shown.tone, symbol: shown.symbol, style: style, timing: timing) {
                    Button(action.title) {
                        clear(shown)
                        action.perform()
                    }
                    .orivButton(.link)
                    #if os(iOS)
                    .frame(minHeight: OrivTarget.touch.height)
                    #endif
                }
            } else {
                OrivBanner(shown.message, tone: shown.tone, symbol: shown.symbol, style: style, timing: timing)
            }
        }
    }

    private func clear(_ shown: OrivNotice) {
        if notice?.id == shown.id { notice = nil }
    }
}
