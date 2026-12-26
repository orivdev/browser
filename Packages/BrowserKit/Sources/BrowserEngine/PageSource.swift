import BrowserCore
import Foundation
import WebKit

/// The markup of a page as it is now, for Develop → Show Page Source. Kept in memory only.
public struct PageSource: Identifiable, Sendable {
    public let id = UUID()
    public let url: URL
    public let title: String
    public let markup: String
    /// True when the page was longer than `PageSourceService.limit` characters and the end was left out.
    public let isTruncated: Bool
    /// The tab it was read from, so it can go when that tab closes.
    public var tab: UUID? = nil
}

public enum PageSourceService {
    /// About 4 MB of UTF-16, enough for nearly every page while keeping the viewer responsive.
    public static let limit = 2_000_000

    /// Serializes the current document, including changes made by its scripts, in Oriv's own
    /// isolated script world, so the page can neither see the request nor change the result.
    @MainActor public static func source(of tab: BrowserTab) async throws -> PageSource {
        guard let url = tab.url, AddressResolver.isWebURL(url), !tab.isLoading else {
            throw ReaderError.unavailable("Wait for the page to finish loading, then show its source again.")
        }
        let revision = tab.documentRevision
        let result = try await tab.webView.callAsyncJavaScript(script, arguments: ["limit": limit], in: nil,
                                                               contentWorld: .defaultClient) as? [String: Any] ?? [:]
        guard tab.url == url, tab.documentRevision == revision, result["url"] as? String == url.absoluteString,
              let markup = result["markup"] as? String else {
            throw ReaderError.unavailable("The page changed while Oriv read its source. Try again.")
        }
        return PageSource(url: url, title: tab.displayTitle, markup: markup, isTruncated: result["truncated"] as? Bool ?? false, tab: tab.id)
    }

    static let script = #"""
    const type = document.doctype;
    let doctype = '';
    if (type) {
        doctype = '<!DOCTYPE ' + type.name
            + (type.publicId ? ' PUBLIC "' + type.publicId + '"' : '')
            + (!type.publicId && type.systemId ? ' SYSTEM' : '')
            + (type.systemId ? ' "' + type.systemId + '"' : '') + '>\n';
    }
    const markup = doctype + (document.documentElement ? document.documentElement.outerHTML : '');
    return {url: location.href, markup: markup.slice(0, limit), truncated: markup.length > limit};
    """#
}
