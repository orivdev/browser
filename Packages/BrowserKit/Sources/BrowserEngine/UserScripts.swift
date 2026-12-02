import WebKit

extension WKUserContentController {
    /// Removes the user scripts that match and keeps the rest, in order. Returns how many it removed.
    ///
    /// `userScripts` can be a live view of WebKit's own list, which `removeAllUserScripts()` empties.
    /// Reading the old list after that reads past its end and crashes; Oriv 0.30.4 and 0.30.5 did this
    /// while deciding a navigation, for example when a link downloaded a PDF. So the scripts to keep
    /// are copied into a Swift array before anything changes.
    @discardableResult
    public func removeUserScripts(where shouldRemove: (WKUserScript) -> Bool) -> Int {
        let all = userScripts.map { $0 }
        let kept = all.filter { !shouldRemove($0) }
        guard kept.count < all.count else { return 0 }
        removeAllUserScripts()
        kept.forEach(addUserScript)
        return all.count - kept.count
    }
}
