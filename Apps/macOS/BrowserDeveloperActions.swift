import AppKit
import BrowserEngine

extension BrowserController {
    /// Develop → Show Page Source: the selected page's current markup, read on this Mac and kept in memory.
    @discardableResult func showPageSource() -> Task<Void, Never>? {
        guard let tab = session.frontTab, !isPreparingSource else { return nil }
        isPreparingSource = true
        let address = tab.url, revision = tab.documentRevision
        // A hidden profile, another tab or another page must not show this page's source or error later.
        func isStillShown() -> Bool {
            session.isProfileActive && session.frontTab === tab && tab.url == address && tab.documentRevision == revision
        }
        return Task {
            defer { isPreparingSource = false }
            do {
                let source = try await PageSourceService.source(of: tab)
                guard isStillShown() else { return }
                pageSource = source
            } catch {
                guard isStillShown() else { return }
                browserError = BrowserActionError(title: "Couldn’t show page source", message: error.localizedDescription)
            }
        }
    }

    /// Develop → Empty Caches: removes this profile's cached website files, keeping cookies and other data.
    @discardableResult func emptyCaches() -> Task<Void, Never> {
        Task {
            await session.websiteData.clear(since: .distantPast, cacheOnly: true)
            guard session.isProfileActive else { return }
            browserNotice = "Emptied cached website files for this profile."
        }
    }
}
