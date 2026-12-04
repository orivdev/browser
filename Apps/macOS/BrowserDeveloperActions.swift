import AppKit
import BrowserEngine

extension BrowserController {
    /// Develop → Show Page Source: the selected page's current markup, read on this Mac and kept in memory.
    func showPageSource() {
        guard let tab = session.selectedTab, !isPreparingSource else { return }
        isPreparingSource = true
        Task {
            defer { isPreparingSource = false }
            do {
                let source = try await PageSourceService.source(of: tab)
                guard session.selectedTabID == tab.id else { return }
                pageSource = source
            } catch {
                browserError = BrowserActionError(title: "Couldn’t show page source", message: error.localizedDescription)
            }
        }
    }

    /// Develop → Empty Caches: removes this profile's cached website files, keeping cookies and other data.
    func emptyCaches() {
        Task {
            await session.websiteData.clear(since: .distantPast, cacheOnly: true)
            browserNotice = "Emptied cached website files for this profile."
        }
    }
}
