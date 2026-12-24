import AppKit
import BrowserEngine

/// Asks the person whether an agent may read a site or the tab in front, as a sheet on Oriv's window.
@MainActor enum AgentPrompt {
    static let choices: [(title: String, duration: TimeInterval)] = [
        ("For 15 minutes", 15 * 60), ("For 1 hour", 60 * 60), ("For 4 hours", 4 * 60 * 60),
    ]

    static func title(_ request: AgentPages.Request) -> String {
        request.tabTitle == nil ? "Let “\(request.agent)” read \(address(request.site))?" : "Let “\(request.agent)” read this tab?"
    }
    static func detail(_ request: AgentPages.Request) -> String {
        let place = request.profile.map { " in your \($0) profile" } ?? ""
        let what = if let tab = request.tabTitle {
            "“\(title(tab))” on \(address(request.site))\(place), including anything you’re signed in to there, until you leave the site."
        } else {
            "It opens pages on \(address(request.site)) in its own tab\(place) and reads them, including anything you’re signed in to there."
        }
        return """
            \(what) It can’t click, type or read password fields.

            Page text and pictures go to this agent and the AI service it uses.

            “\(request.agent)” is the name the program gave itself. Allow it only if you just asked an agent to do this.
            """
    }
    /// The page chose its title, so it can't close the quotes around it.
    private static func title(_ tab: String) -> String {
        let plain = tab.components(separatedBy: CharacterSet.newlines.union(.controlCharacters).union(CharacterSet(charactersIn: "“”\""))).joined(separator: " ")
        return plain.count > 80 ? plain.prefix(80) + "…" : plain
    }
    private static func address(_ site: AgentSite) -> String { (site.isSecure ? "" : "http://") + site.name }

    static func alert(_ request: AgentPages.Request) -> (alert: NSAlert, duration: NSPopUpButton) {
        let alert = NSAlert()
        alert.messageText = title(request)
        alert.informativeText = detail(request)
        let duration = NSPopUpButton(frame: .zero, pullsDown: false)
        duration.addItems(withTitles: choices.map(\.title))
        duration.selectItem(at: 1)
        duration.setAccessibilityLabel("How long")
        duration.sizeToFit()
        alert.accessoryView = duration
        // The question can appear while the person is typing, so no key answers yes.
        alert.addButton(withTitle: "Allow").keyEquivalent = ""
        alert.addButton(withTitle: "Don’t Allow").keyEquivalent = "\u{1b}"
        return (alert, duration)
    }

    /// Nil when the person says no, there's no window to ask in, or the agent is gone.
    static func ask(_ request: AgentPages.Request, in window: NSWindow?) async -> TimeInterval? {
        guard let window, window.attachedSheet == nil, !Task.isCancelled else { return nil }
        let (alert, duration) = alert(request)
        // A click meant for the page underneath can't land on Allow as the question slides in.
        alert.buttons[0].isEnabled = false
        Task { try? await Task.sleep(for: .milliseconds(800)); alert.buttons[0].isEnabled = true }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        let response = await withTaskCancellationHandler {
            await withCheckedContinuation { done in alert.beginSheetModal(for: window) { done.resume(returning: $0) } }
        } onCancel: {
            Task { @MainActor in if alert.window.sheetParent != nil { window.endSheet(alert.window, returnCode: .abort) } }
        }
        guard response == .alertFirstButtonReturn, !Task.isCancelled else { return nil }
        return choices[max(0, duration.indexOfSelectedItem)].duration
    }
}
