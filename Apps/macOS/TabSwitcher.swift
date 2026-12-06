import AppKit
import BrowserEngine
import Observation

/// How Ctrl-Tab moves between tabs on this Mac, for every profile.
enum ControlTabOrder: String, CaseIterable {
    static let key = "controlTabOrder"
    case recent = "Recently used"
    case sidebar = "Sidebar order"
}

/// The ⌃Tab switcher: holding Control and pressing Tab steps through the window's tabs, most recently
/// used first, and releasing Control switches. A quick ⌃Tab goes straight back to the previous tab
/// without showing anything; the panel appears only on a second Tab or after a short hold.
@MainActor @Observable
final class TabSwitcherModel {
    /// The tabs as they stood when ⌃Tab was pressed; the current tab is first.
    private(set) var tabIDs: [UUID] = []
    private(set) var index = 0
    /// Control is held and a switch is in progress.
    private(set) var isActive = false
    /// The panel is showing. A quick tap commits before this turns on.
    private(set) var isPresented = false
    @ObservationIgnored private var reveal: Task<Void, Never>?
    @ObservationIgnored var revealDelay: Duration = .milliseconds(150)

    var selectedID: UUID? { tabIDs.indices.contains(index) ? tabIDs[index] : nil }

    /// Starts a switch on the tab after the current one, or on the oldest when `backward`.
    /// Returns false, changing nothing, when the window has only one tab.
    @discardableResult func begin(in session: BrowserSession, backward: Bool) -> Bool {
        let ids = session.tabsInRecentOrder.map(\.id)
        guard ids.count > 1 else { return false }
        tabIDs = ids
        index = backward ? ids.count - 1 : 1
        isActive = true
        isPresented = false
        reveal?.cancel()
        reveal = Task { [weak self, revealDelay] in
            try? await Task.sleep(for: revealDelay)
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.isPresented = true
        }
        return true
    }

    /// Moves the highlight, wrapping, and shows the panel at once.
    func move(_ offset: Int) {
        guard isActive, !tabIDs.isEmpty else { return }
        index = ((index + offset) % tabIDs.count + tabIDs.count) % tabIDs.count
        reveal?.cancel()
        isPresented = true
    }

    func highlight(_ id: UUID) {
        guard isActive, let found = tabIDs.firstIndex(of: id) else { return }
        index = found
    }

    /// Switches to the highlighted tab, or to `id` when a row is clicked. A tab closed meanwhile is skipped.
    func commit(in session: BrowserSession, to id: UUID? = nil) {
        guard isActive else { return }
        let target = id ?? selectedID
        finish()
        if let target, session.tabs.contains(where: { $0.id == target }) { session.selectTab(target) }
    }

    func cancel() { if isActive { finish() } }

    /// The rows stay until the next switch so the panel fades out intact.
    private func finish() {
        reveal?.cancel(); reveal = nil
        isActive = false
        isPresented = false
    }
}
