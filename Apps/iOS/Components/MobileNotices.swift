import BrowserEngine
import SwiftUI

/// Something just removed that can really be put back: the same item, in the same place.
struct MobileUndoOffer {
    /// New for each removal, so a second one starts the time again.
    let id: AnyHashable
    let message: String
    let undo: () -> Void
    /// The time ran out, or the person closed it.
    let end: () -> Void
}

/// The one Undo on iPhone, always at the bottom, where the thumb is.
struct MobileUndoBanner: View {
    let offer: MobileUndoOffer
    var style = OrivBannerStyle.docked

    var body: some View {
        OrivBanner(message: offer.message, symbol: "trash", style: style, timing: .undo(offer.id, expired: offer.end),
                   dismiss: offer.end) {
            Button(OrivStrings.undo, action: offer.undo)
                .orivButton(.link)
                .frame(minHeight: OrivTarget.touch.height)
                .accessibilityIdentifier("undoRemoval")
        }
    }
}

extension View {
    /// Offers Undo at the bottom of a list, above whatever else is docked there. Screens pushed over each
    /// other can share one offer: only the one the person sees shows it.
    func mobileUndo(_ offer: MobileUndoOffer?) -> some View { modifier(MobileUndoHost(offer: offer)) }
}

private struct MobileUndoHost: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let offer: MobileUndoOffer?
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        let offer = isOnScreen ? offer : nil
        content
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            .safeAreaInset(edge: .bottom, spacing: .zero) {
                if let offer {
                    MobileUndoBanner(offer: offer)
                        .overlay(alignment: .top) { Divider() }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(reduceMotion ? OrivMotion.fade : OrivMotion.standard, value: offer?.id)
            .modifier(MobileUndoAnnouncement(offer: offer))
    }
}

/// VoiceOver may be anywhere in the list, so it hears that Undo is there. The removal can also be felt.
struct MobileUndoAnnouncement: ViewModifier {
    let offer: MobileUndoOffer?

    func body(content: Content) -> some View {
        content
            .onChange(of: offer?.id) { _, id in
                if id != nil, let offer { AccessibilityNotification.Announcement("\(offer.message). \(OrivStrings.undo) is available.").post() }
            }
            .sensoryFeedback(trigger: offer?.id) { _, id in id == nil ? nil : .impact(weight: .light) }
    }
}

/// What floats just above the browser bar and the tab grid's controls. In a sheet the same
/// notices sit across its bottom edge.
struct MobileFloatingNotices: View {
    @Bindable var controller: MobileController

    var body: some View {
        VStack(spacing: OrivSpacing.small) {
            if let offer = controller.bookmarkUndo { MobileUndoBanner(offer: offer, style: .floating) }
            OrivNoticeBanner(notice: $controller.notice, style: .floating, page: controller.pageOnScreen)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, OrivSpacing.small)
    }
}

/// Why something didn't work, in an alert that names it.
struct MobileFailure {
    let title: String
    let message: String
    /// iOS Settings is where this can be fixed.
    var opensSettings = false
}

extension MobileController {
    /// The tab whose page can be seen. The grid, the Library and every other sheet hide it.
    var pageOnScreen: UUID? { sheet == nil ? session.selectedTabID : nil }
    var hasFloatingNotice: Bool { notice != nil || session.bookmarkUndoOffer != nil }

    /// iPhone has no Edit menu, so the offer is the only way back and takes the bookmark with it.
    var bookmarkUndo: MobileUndoOffer? {
        guard let id = session.bookmarkUndoOffer else { return nil }
        // A press or the end of its time can arrive after another bookmark was removed.
        func whileCurrent(_ act: @escaping (BrowserSession) -> Void) -> () -> Void {
            { [session] in if session.bookmarkUndoOffer == id { act(session) } }
        }
        return MobileUndoOffer(id: id, message: "Bookmark removed", undo: whileCurrent { $0.undoBookmarkRemoval() },
                               end: whileCurrent { $0.dismissBookmarkUndo() })
    }

    func copyLink(_ url: URL, original: Bool = false) {
        guard PrivacyPasteboard.copy(url, original: original) else { return }
        notice = OrivNotice(message: OrivStrings.linkCopied)
    }

    /// “Couldn’t open this address”, and why.
    func fail(_ action: String, _ error: any Error) { fail(action, error.localizedDescription) }
    func fail(_ action: String, _ message: String, opensSettings: Bool = false) {
        failure = MobileFailure(title: OrivStrings.couldNot(action), message: message, opensSettings: opensSettings)
    }
}
