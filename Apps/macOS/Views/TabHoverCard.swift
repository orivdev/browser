import BrowserCore
import BrowserEngine
import SwiftUI

/// Which tab's card is showing. It opens when the pointer rests on a row, and stays while the
/// pointer is on the row or the card.
@MainActor @Observable final class TabHoverCardState {
    static let openDelay = Duration.milliseconds(600)
    /// With a card open, a row crossed on the way to the card must not replace it.
    static let switchDelay = Duration.milliseconds(200)
    /// Time to cross the gap between a row and its card.
    static let leaveDelay = Duration.milliseconds(250)

    private(set) var tabID: UUID?
    private(set) var pendingID: UUID?
    @ObservationIgnored private var leave: Task<Void, Never>?
    @ObservationIgnored private var dwell: Task<Void, Never>?

    func hover(id: UUID) {
        cancelTimers()
        guard id != tabID else { return }
        pendingID = id
        dwell = Task { [weak self, delay = tabID == nil ? Self.openDelay : Self.switchDelay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.tabID = id; self?.pendingID = nil; self?.dwell = nil
        }
    }

    func exit() {
        cancelTimers()
        guard tabID != nil else { return }
        leave = Task { [weak self] in
            do { try await Task.sleep(for: Self.leaveDelay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    /// The pointer moved onto the card, or off it.
    func hold(_ inside: Bool) {
        if inside { cancelTimers() } else { exit() }
    }

    func dismiss() {
        cancelTimers()
        if tabID != nil { tabID = nil }
    }

    private func cancelTimers() {
        dwell?.cancel(); dwell = nil
        leave?.cancel(); leave = nil
        if pendingID != nil { pendingID = nil }
    }
}

/// A tab's full title and address, what it's doing, and the actions people reach for most. Every
/// action is in the row's menu too, so nothing depends on hovering.
struct TabHoverCard: View {
    static let width: CGFloat = 300

    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let selected: Bool
    let perform: (SidebarTabCommand) -> Void
    @State private var copying = OrivCopyState(clock: ContinuousClock())

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(tab.displayTitle).font(OrivType.bodyEmphasized).lineLimit(3)
                if let address {
                    Text("\(Text(address.prefix))\(Text(address.host).foregroundStyle(theme.text))\(Text(address.rest))")
                        .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        .lineLimit(2).truncationMode(.tail)
                        // An address reads left to right in every language.
                        .environment(\.layoutDirection, .leftToRight)
                }
                let status = Self.status(tab, selected: selected)
                if !status.isEmpty {
                    Text(status.joined(separator: " · ")).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        .padding(.top, OrivSpacing.xxs)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: OrivSpacing.xs) {
                ForEach(Self.actions(for: tab), id: \.self) { action in button(action) }
            }
            // The glyphs line up with the text above; their hit areas reach past it.
            .padding(.leading, -OrivSpacing.small)
        }
        .foregroundStyle(theme.text)
        .padding(.horizontal, OrivSpacing.medium)
        .padding(.top, OrivSpacing.medium)
        .padding(.bottom, OrivSpacing.small)
        .frame(width: Self.width, alignment: .leading)
        .modifier(OrivMaterial.overlay(radius: OrivRadius.control))
        .background(SidebarHitTarget(kind: .tabCard))
        .accessibilityHidden(true)
        .onChange(of: tab.id) { _, _ in copying.reset() }
        .onDisappear { copying.reset() }
    }

    private var address: URLDisplay.LinkText? { tab.url.flatMap(URLDisplay.linkText) }

    /// What the row may show only as a small mark, in words.
    static func status(_ tab: BrowserTab, selected: Bool, now: Date = .now) -> [String] {
        var status: [String] = []
        if tab.isPrivate { status.append("Private") }
        if let agent = tab.agent { status.append(SidebarTabs.agentLabel(agent)) }
        if tab.mediaSuspended { status.append("Media paused") }
        else if tab.isAudioMuted { status.append("Muted") }
        else if tab.showsAudio { status.append("Playing audio") }
        if !selected, now.timeIntervalSince(tab.lastActiveAt) >= 60 {
            status.append("Last used \(tab.lastActiveAt.formatted(.relative(presentation: .numeric)))")
        }
        return status
    }

    static func actions(for tab: BrowserTab) -> [SidebarTabCommand] {
        var actions: [SidebarTabCommand] = []
        if tab.url != nil {
            if tab.showsAudio || tab.isAudioMuted { actions.append(.mute) }
            actions += [.reload, .copyLink]
        }
        actions.append(.pin)
        if !tab.isPinned { actions.append(.close) }
        return actions
    }

    private func button(_ action: SidebarTabCommand) -> some View {
        let (label, symbol) = face(action)
        return ToolbarButton(label: label, symbol: symbol, identifier: "tabCard-\(action)") {
            // The card says so itself, so it needs no notice over the page.
            guard action == .copyLink, let url = tab.url else { return perform(action) }
            Task {
                if await copying.run({ PrivacyPasteboard.copy(url) }) { AccessibilityNotification.Announcement(OrivStrings.linkCopied).post() }
            }
        }
        .browserGeometryMarker("tabCardAction-\(action)")
    }

    private func face(_ action: SidebarTabCommand) -> (label: String, symbol: String) {
        switch action {
        case .mute: (SidebarTabs.muteLabel(tab), tab.isAudioMuted ? "speaker.wave.2" : "speaker.slash")
        case .reload: (OrivStrings.reload, "arrow.clockwise")
        case .copyLink: (copying.isCopied ? OrivStrings.linkCopied : OrivStrings.copyLink, copying.isCopied ? "checkmark" : "link")
        case .pin: (tab.isPinned ? "Unpin Tab" : "Pin Tab", tab.isPinned ? "pin.slash" : "pin")
        case .close: (OrivStrings.closeTab, "xmark")
        default: ("", "")
        }
    }
}

/// Places the card beside its row, inside the window.
struct TabHoverCardOverlay: View {
    let controller: BrowserController
    let tabs: SidebarListHandle
    @State private var height: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            if let id = controller.tabHoverCard.tabID, !controller.tabSearchPanel, let row = tabs.frame(for: id),
               let tab = controller.session.tabs.first(where: { $0.id == id }) {
                let beside = MacBrowserLayout.windowInset + controller.sidebar.width + MacBrowserLayout.sidebarCardGap
                let furthest = geometry.size.width - TabHoverCard.width - MacBrowserLayout.windowInset
                let inset = MacBrowserLayout.windowInset
                TabHoverCard(tab: tab, selected: controller.session.selectedTabID == id) { command in
                    SidebarTabs.perform(command, tab: tab, controller: controller)
                    // The row moves or goes, so its card has nothing to point at.
                    if command == .close || command == .pin { controller.tabHoverCard.dismiss() }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .browserGeometryMarker("tabHoverCardGeometry")
                .onHover { inside in
                    controller.tabHoverCard.hold(inside)
                    controller.sidebar.cardInside = inside
                }
                .onDisappear { controller.sidebar.cardInside = false }
                .padding(.leading, max(inset, min(beside, furthest)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(y: max(inset, min(geometry.size.height - row.maxY, geometry.size.height - height - inset)))
            }
        }
    }
}
