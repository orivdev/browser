import AppKit
import BrowserCore

/// Asks where a link from another app opens, as a sheet on the main window.
@MainActor enum LinkQuestionSheet {
    static func openTitle(_ profile: BrowserProfile) -> String { "Open in \(profile.name)" }

    /// Return opens the link in the chosen profile, which starts as the current one. ⌘P is Private Tab and
    /// ⌘1 to ⌘9 choose a profile.
    static func alert(_ question: LinkQuestion, profiles: [BrowserProfile], current: BrowserProfile) -> (alert: NSAlert, choice: ProfileChoice) {
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.detail
        let open = alert.addButton(withTitle: openTitle(current))
        open.keyEquivalent = "\r"
        let privately = alert.addButton(withTitle: OrivStrings.privateTab)
        privately.keyEquivalent = "p"; privately.keyEquivalentModifierMask = .command
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let choice = ProfileChoice(profiles, current: current, button: open)
        if profiles.count > 1 { alert.accessoryView = choice.row }
        // Quitting drops the question instead of being refused because of it.
        alert.window.preventsApplicationTerminationWhenModal = false
        return (alert, choice)
    }

    static func ask(_ question: LinkQuestion, profiles: [BrowserProfile], current: BrowserProfile, in window: NSWindow?) async -> LinkQuestions.Answer? {
        guard let window, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil, NSApp.modalWindow == nil,
              !Task.isCancelled else { return nil }
        let (alert, choice) = alert(question, profiles: profiles, current: current)
        let response = await withTaskCancellationHandler {
            await withCheckedContinuation { done in alert.beginSheetModal(for: window) { done.resume(returning: $0) } }
        } onCancel: {
            Task { @MainActor in if alert.window.sheetParent != nil { window.endSheet(alert.window, returnCode: .abort) } }
        }
        // The profile can't change while a sheet is attached, and this one takes a moment to go.
        for _ in 0..<20 where window.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(50)) }
        return switch response {
        case .alertFirstButtonReturn: .profile(choice.selected.id)
        case .alertSecondButtonReturn: .privately
        case .alertThirdButtonReturn: .cancelled
        default: nil
        }
    }

    /// The menu of profiles, which also names the button that opens the link.
    @MainActor final class ProfileChoice: NSObject {
        let row: NSStackView
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        private let profiles: [BrowserProfile]
        private weak var button: NSButton?
        var selected: BrowserProfile { profiles[max(0, menu.indexOfSelectedItem)] }

        init(_ profiles: [BrowserProfile], current: BrowserProfile, button: NSButton) {
            // The current profile is always there, even if it's being deleted right now.
            let profiles = profiles.contains { $0.id == current.id } ? profiles : [current] + profiles
            self.profiles = profiles
            self.button = button
            let label = NSTextField(labelWithString: "Profile")
            label.setAccessibilityElement(false)
            row = NSStackView(views: [label, menu])
            super.init()
            for (index, profile) in profiles.enumerated() {
                // Two profiles can't share a name, but adding by title would also drop one that differs only in case.
                let item = NSMenuItem(title: profile.name, action: nil, keyEquivalent: index < 9 ? "\(index + 1)" : "")
                item.keyEquivalentModifierMask = .command
                menu.menu?.addItem(item)
            }
            menu.selectItem(at: profiles.firstIndex { $0.id == current.id } ?? 0)
            menu.target = self; menu.action = #selector(choose)
            menu.setAccessibilityLabel("Profile")
            row.spacing = OrivSpacing.small
            // oriv:raw-metric The width of a system alert's text and buttons.
            let width: CGFloat = 228
            menu.widthAnchor.constraint(equalToConstant: width - label.fittingSize.width - row.spacing).isActive = true
            row.frame = NSRect(x: 0, y: 0, width: width, height: menu.fittingSize.height)
        }
        @objc func choose() { button?.title = LinkQuestionSheet.openTitle(selected) }
    }
}
