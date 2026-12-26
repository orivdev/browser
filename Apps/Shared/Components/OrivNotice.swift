import SwiftUI

/// A short confirmation for something with no button of its own to change, such as Copy Link in a menu.
/// Setting a new one replaces the last and starts its time again, even with the same words.
struct OrivNotice: Identifiable {
    struct Action {
        let title: String
        let perform: () -> Void
    }
    /// The page something happened on. Whoever closes that tab takes its notice away.
    struct Page: Equatable {
        let id: UUID
        let isPrivate: Bool
    }

    let id = UUID()
    /// Use `message(over:)` to show it: this can name something from a private page.
    let message: String
    var tone: OrivBannerTone = .success
    var symbol: String? = nil
    var action: Action? = nil
    var page: Page? = nil
    /// Said instead of `message` wherever a private page isn't the one on screen: what happened,
    /// without a file or site name.
    var messageElsewhere: String? = nil

    /// What to show and say over a page, or over a list or the tab grid, where `tab` is nil.
    func message(over tab: UUID?) -> String {
        guard let page, page.isPrivate, page.id != tab else { return message }
        return messageElsewhere ?? message
    }

    var lifetime: Duration { action == nil ? OrivNoticeLifetime.confirmation : OrivNoticeLifetime.withAction }
}

extension OrivNotice {
    /// A file's name can tell what a private page was about.
    static func downloading(_ name: String, from page: Page?, action: Action) -> OrivNotice {
        OrivNotice(message: "Downloading \(name)…", tone: .info, symbol: "arrow.down.circle", action: action, page: page,
                   messageElsewhere: OrivStrings.downloadingAFile)
    }
    static func downloaded(_ name: String, from page: Page?, action: Action) -> OrivNotice {
        OrivNotice(message: "Downloaded \(name)", action: action, page: page, messageElsewhere: OrivStrings.downloadedAFile)
    }
}

extension View {
    /// Shows the notice at the bottom of this view: a pill on Mac, a banner across the edge on iPhone.
    /// `page` is the tab this view shows. Leave it out for a list or anything else that isn't a page.
    func orivNotice(_ notice: Binding<OrivNotice?>, over page: UUID? = nil) -> some View {
        modifier(OrivNoticeHost(notice: notice, page: page))
    }
}

private struct OrivNoticeHost: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var notice: OrivNotice?
    let page: UUID?

    func body(content: Content) -> some View {
        placed(content)
            .animation(reduceMotion ? OrivMotion.fade : OrivMotion.standard, value: notice?.id)
            .modifier(OrivNoticeFeedback(notice: notice, page: page))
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
        OrivNoticeBanner(notice: $notice, style: style, page: page)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
    }
}

/// Says a new notice aloud, and on iPhone a success can be felt.
struct OrivNoticeFeedback: ViewModifier {
    let notice: OrivNotice?
    var page: UUID? = nil

    func body(content: Content) -> some View {
        content
            .onChange(of: notice?.id) { _, id in
                if id != nil, let notice { AccessibilityNotification.Announcement(notice.message(over: page)).post() }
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
    var page: UUID? = nil

    var body: some View {
        if let shown = notice {
            let message = shown.message(over: page)
            let timing = OrivBannerTiming(id: shown.id, lifetime: shown.lifetime) { clear(shown) }
            if let action = shown.action {
                OrivBanner(message: message, tone: shown.tone, symbol: shown.symbol, style: style, timing: timing) {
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
                OrivBanner(message, tone: shown.tone, symbol: shown.symbol, style: style, timing: timing)
            }
        }
    }

    private func clear(_ shown: OrivNotice) {
        if notice?.id == shown.id { notice = nil }
    }
}
