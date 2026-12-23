import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit

/// Where the link under the pointer goes, at the foot of the page. It keeps out of the pointer's
/// way: when the pointer is in its corner it moves to the other one.
///
/// Reading the hovered link here, not in the window, means moving over links redraws only this.
struct LinkAddressView: View {
    static let showDelay = Duration.milliseconds(120)
    static let hideDelay = Duration.milliseconds(180)

    let tab: BrowserTab
    let mode: OrivMacV3.AppearanceMode
    var increasedContrast = false
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.browserReduceMotion) private var reduceMotion
    @State private var shown: BrowserTab.HoveredLink?

    var body: some View {
        GeometryReader { proxy in
            let ownEdge: BrowserTab.HoveredLink.Edge = layoutDirection == .rightToLeft ? .right : .left
            let alignment: Alignment = shown?.occupied == ownEdge ? .bottomTrailing : .bottomLeading
            ZStack {
                if let shown {
                    pill(shown.text)
                        .frame(maxWidth: Self.maxWidth(page: proxy.size.width), alignment: alignment)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .padding(OrivSpacing.small)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: tab.hoveredLink) {
            let next = tab.hoveredLink
            // From one link to the next the address just changes. A pause keeps it from flashing
            // as the pointer crosses links on its way somewhere else.
            if next != nil, shown != nil { shown = next; return }
            guard next != shown else { return }
            try? await Task.sleep(for: next == nil ? Self.hideDelay : Self.showDelay)
            guard !Task.isCancelled else { return }
            withAnimation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion)) { shown = next }
        }
    }

    static func maxWidth(page: CGFloat) -> CGFloat { min(560, max(120, page * 0.66)) }

    private func pill(_ text: URLDisplay.LinkText) -> some View {
        let quiet = OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast)
        return Text("\(Text(text.prefix).foregroundStyle(quiet))\(Text(text.host).foregroundStyle(OrivMacV3.Ink.primary(mode)))\(Text(text.rest).foregroundStyle(quiet))")
            .font(OrivMacV3.Typography.detail)
            .lineLimit(1)
            // The end is cut, never the host, which is the part worth checking.
            .truncationMode(.tail)
            // An address reads left to right in every language.
            .environment(\.layoutDirection, .leftToRight)
            .padding(.horizontal, OrivSpacing.small)
            .padding(.vertical, OrivSpacing.xs)
            // Solid, so it reads over any page.
            .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: Capsule(), forceSolid: true)
            .orivV3Shadow(OrivMacV3.Address.restShadow(mode))
            .browserGeometryMarker("pageLinkAddressGeometry")
    }
}

/// What went wrong with an address typed into the address field, under the field. It replaces an
/// alert, so the text stays put and can be corrected at once.
struct AddressProblemView: View {
    let problem: AddressProblem
    let mode: OrivMacV3.AppearanceMode
    let increasedContrast: Bool
    let search: () -> Void

    var body: some View {
        HStack(spacing: OrivSpacing.small) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(OrivIcon.toolbarFont)
                .foregroundStyle(OrivMacV3.Semantic.warning(mode))
                .accessibilityHidden(true)
            Text(problem.message)
                .font(OrivMacV3.Typography.detail)
                .foregroundStyle(OrivMacV3.Ink.primary(mode))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if problem.canSearch {
                Button("Search Instead", action: search)
                    .orivButton(.link)
                    .fixedSize()
                    .accessibilityIdentifier("addressSearchInstead")
            }
        }
        .padding(.horizontal, OrivSpacing.medium)
        .padding(.vertical, OrivSpacing.small)
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode),
                     in: RoundedRectangle(cornerRadius: OrivMacV3.Radius.sidebar, style: .continuous))
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("addressProblem")
        .onAppear { AccessibilityNotification.Announcement(problem.message).post() }
        .onChange(of: problem) { _, next in AccessibilityNotification.Announcement(next.message).post() }
    }
}

/// Says which site has taken over the screen and how to leave. A page that fills the screen can
/// look like anything, so this comes from Oriv and always reads the same.
@MainActor final class FullscreenNotice {
    static let duration = Duration.seconds(3)
    private(set) var view: NSView?
    private var hiding: Task<Void, Never>?

    func show(site: String?, in webView: WKWebView, for duration: Duration = FullscreenNotice.duration) {
        remove()
        let host = PassthroughHost(rootView: FullscreenNoticeView(site: site))
        host.sizingOptions = [.intrinsicContentSize]
        let size = host.fittingSize
        let top = webView.safeAreaInsets.top + OrivSpacing.xl
        host.frame = NSRect(x: ((webView.bounds.width - size.width) / 2).rounded(),
                            y: webView.isFlipped ? top : webView.bounds.height - top - size.height,
                            width: size.width, height: size.height)
        host.autoresizingMask = [.minXMargin, .maxXMargin, webView.isFlipped ? .maxYMargin : .minYMargin]
        webView.addSubview(host)
        view = host
        AccessibilityNotification.Announcement(FullscreenNoticeView.spoken(site: site)).post()
        hiding = Task { [weak self, weak host] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let host else { return }
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = OrivMacV3.Motion.standardDuration
                host.animator().alphaValue = 0
            }
            guard !Task.isCancelled else { return }
            self?.remove()
        }
    }

    func remove() {
        hiding?.cancel(); hiding = nil
        view?.removeFromSuperview(); view = nil
    }

    private final class PassthroughHost: NSHostingView<FullscreenNoticeView> {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct FullscreenNoticeView: View {
    let site: String?

    static func spoken(site: String?) -> String { "\(site ?? "This page") is full screen. Press Escape to exit." }

    var body: some View {
        // Dark in every appearance: it sits on video and games, never on Oriv's own window.
        let mode = OrivMacV3.AppearanceMode.black
        HStack(spacing: OrivSpacing.medium) {
            Text("\(Text(site ?? "This page").fontWeight(.semibold)) is full screen")
                .font(OrivMacV3.Typography.detail)
                .foregroundStyle(OrivMacV3.Ink.primary(mode))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: true, vertical: false)
            PanelFooterHint(key: "esc", label: "Exit", mode: mode, solid: true, increasedContrast: false)
        }
        .padding(.horizontal, OrivSpacing.large)
        .padding(.vertical, OrivSpacing.small)
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: Capsule(), forceSolid: true)
        .environment(\.colorScheme, .dark)
        .fixedSize()
        .accessibilityHidden(true)
    }
}
