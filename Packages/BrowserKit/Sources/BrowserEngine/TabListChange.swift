import BrowserCore
import Foundation

/// One change to the tab list that can be undone: what to put back, never a page's contents.
/// Kept in memory only.
public struct TabListChange: Equatable, Sendable {
    struct Opened: Equatable, Sendable {
        let id: UUID
        /// A start page. Once the person has used it, undo leaves it open.
        let isBlank: Bool
    }

    /// As shown after "Undo" in the Edit menu.
    public let name: String
    var order: [UUID]
    var closed: [TabRecord] = []
    var opened: [Opened] = []
    var pins: [UUID: Bool] = [:]
    var endedSplits: [TabSplit] = []
    var startedSplits: [TabSplit] = []
    /// The tab to return to, when the change moved to another one.
    var selection: UUID?

    init(name: String, order: [UUID]) {
        self.name = name
        self.order = order
    }
}
