import BrowserEngine
import SwiftUI

struct AssistantLayout: Equatable {
    static let preferred: CGFloat = 376
    static let range: ClosedRange<CGFloat> = 320...600
    let width: CGFloat
    let maximum: CGFloat
    let reservation: CGFloat

    init(available: CGFloat, requested: CGFloat, split: Bool) {
        let gap = MacBrowserLayout.sidebarCardGap
        let room = available - gap - (split ? 2 * OrivMacV3.SplitView.minPaneWidth : 570)
        let overlay = room < Self.range.lowerBound
        maximum = min(Self.range.upperBound, max(0, overlay ? available : room))
        width = min(maximum, max(Self.range.lowerBound, requested))
        reservation = overlay ? 0 : width + gap
    }
}

extension BrowserController {
    var canAsk: Bool {
        profile != nil && !session.isExternalPrivate && session.isProfileActive &&
        session.selectedTab?.isPrivate == false && session.visiblePreview == nil
    }

    var assistantVisible: Bool { assistantOpen && canAsk && assistantPreferences.enabled && !sidebar.webpageFullscreen }

    func toggleAssistant(openSettings: () -> Void) {
        guard canAsk else { return }
        if assistantVisible { closeAssistant(); return }
        guard assistantPreferences.enabled else {
            SettingsNavigation.main.show(.assistant)
            openSettings()
            return
        }
        assistantOpen = true
    }

    func closeAssistant() {
        assistantOpen = false
        for conversation in conversations.values { conversation.stop() }
    }

    func conversation(for tab: BrowserTab) -> AssistantConversation? {
        guard canAsk, tab === session.selectedTab else { return nil }
        if let existing = conversations[tab.id] { return existing }
        let conversation = AssistantConversation(tab: tab, session: session, preferences: assistantPreferences)
        conversations[tab.id] = conversation
        return conversation
    }

    func stopAssistant() -> Bool {
        guard assistantVisible, let id = session.selectedTabID, let current = conversations[id], current.state.busy else { return false }
        current.stop()
        return true
    }
}
