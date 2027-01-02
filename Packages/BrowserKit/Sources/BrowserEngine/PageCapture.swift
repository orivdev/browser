import Foundation
import WebKit

public enum CaptureKind: String, Codable, CaseIterable, Sendable {
    case readable = "Readable text", selection = "Selected passage", partial = "Partial capture", link = "Link only"
}

public struct PageCapture: Identifiable, Sendable {
    public let id: UUID
    public let url: URL
    public var title: String
    public var text: String
    public var selection: String
    public var kind: CaptureKind
    public var explanation: String
    /// False for a page without one main article, such as a front page. Its text is then all there is.
    public var hasMainText = true
    public let capturedAt: Date
    public init(url: URL, title: String, text: String = "", selection: String = "", kind: CaptureKind = .link,
                explanation: String = "", capturedAt: Date = .now) {
        id = UUID(); self.url = url; self.title = title; self.text = text; self.selection = selection
        self.kind = kind; self.explanation = explanation; self.capturedAt = capturedAt
    }
}

public enum ReaderError: LocalizedError {
    case unavailable(String)
    public var errorDescription: String? { if case .unavailable(let message) = self { return message }; return nil }
}

public enum PageCaptureService {
    /// Explicit, transient on-device reading. The result is never persisted or sent to a service.
    @MainActor public static func readerText(_ tab: BrowserTab) async throws -> PageCapture { try await extract(tab) }

    @MainActor private static func extract(_ tab: BrowserTab) async throws -> PageCapture {
        guard let url = tab.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !tab.isLoading else {
            throw ReaderError.unavailable("Wait for the page to finish loading, then open reading view.")
        }
        let revision = tab.documentRevision
        let result: [String: Any]
        do {
            result = try await tab.webView.callAsyncJavaScript(script, arguments: [:], in: nil,
                contentWorld: .defaultClient) as? [String: Any] ?? [:]
        } catch {
            guard tab.url == url, tab.documentRevision == revision, !tab.isLoading else {
                throw ReaderError.unavailable("The page changed during capture. Open reading view again.")
            }
            return PageCapture(url: url, title: tab.displayTitle, explanation: "Readable text wasn’t available. Try again after the page finishes loading.")
        }
        guard tab.url == url, tab.documentRevision == revision, !tab.isLoading,
              result["url"] as? String == url.absoluteString else {
            throw ReaderError.unavailable("The page changed during capture. Open reading view again.")
        }
        let text = result["text"] as? String ?? ""
        let selection = result["selection"] as? String ?? ""
        let partial = result["partial"] as? Bool ?? false
        var capture = PageCapture(url: url, title: tab.displayTitle, text: text, selection: selection,
            kind: text.isEmpty ? .link : partial ? .partial : .readable,
            explanation: text.isEmpty ? "No readable text was found. Try another page."
                : partial ? "Some content was omitted or the capture reached its size limit. Some text may be missing."
                : "Text from the loaded page. Images, side notes, embedded pages and form fields aren’t included.")
        capture.hasMainText = result["main"] as? Bool ?? false
        return capture
    }

    /// Plain text with a blank line between paragraphs. Lists, quotes and code keep what makes them readable.
    static let script = PageText.script + #"""
    const limit = 60000;
    let {root, article, found, partial} = collectText();
    if (!root) return {url: location.href, text: '', selection: '', partial: true, main: false};
    const numbers = new Map();
    const numberOf = item => {
        const list = item.parentElement;
        if (!numbers.has(item)) {
            const items = [...list.children].filter(e => e.localName === 'li'), step = list.reversed ? -1 : 1;
            let number = list.hasAttribute('start') || !list.reversed ? list.start : items.length;
            for (const e of items) { if (e.hasAttribute('value')) number = e.value; numbers.set(e, number); number += step; }
        }
        return numbers.get(item);
    };
    const depthOf = item => { let depth = 0; for (let e = item; (e = e.parentElement?.closest('li')) && root.contains(e);) depth++; return depth; };
    const marked = new Set();
    let text = '', last = null, prose = 0, leads = 0, size = 0, inArticles = 0;
    for (const [element, words] of found) {
        const pre = element.closest('pre');
        let line = pre ? words.replace(/^\s*\n|\s+$/g, '') : words.replace(/ *\n */g, '\n').replace(/ {2,}/g, ' ').replace(/\n{3,}/g, '\n\n').trim();
        // What the page is made of: writing, or lines that lead to other pages.
        size += line.length;
        if (element.closest('article')) inArticles += line.length;
        const link = element.closest('a[href]') ?? element.querySelector('a[href]');
        if (link && link.textContent.trim().length >= line.length * 0.8 && leadsElsewhere(link)) leads++;
        else if (pre || line.length >= (/[\u3040-\u30ff\u4e00-\u9fff]/.test(line) ? 40 : 80)) prose += line.length;

        const item = element.closest('li'), row = element.closest('tr');
        if (item && root.contains(item) && !pre) {
            let mark = '';
            if (!marked.has(item) && getComputedStyle(item).listStyleType !== 'none') mark = item.parentElement?.localName === 'ol' ? numberOf(item) + '. ' : '• ';
            marked.add(item);
            line = '    '.repeat(depthOf(item)) + mark + line;
        } else if (!pre && element.closest('blockquote') && root.contains(element.closest('blockquote'))) {
            line = '> ' + line.replace(/\n/g, '\n> ');
        }
        const cells = row && last?.row === row && /^T[DH]$/.test(element.tagName);
        const close = row && last?.row && last.row.closest('table') === row.closest('table') || item && last?.item && !pre && !last.pre;
        const added = (!text ? '' : cells ? '\t' : close ? '\n' : '\n\n') + line;
        if (text.length + added.length > limit) {
            partial = true;
            text = (text + added).slice(0, limit).replace(/[\ud800-\udbff]$/, '').trimEnd();
            break;
        }
        text += added;
        last = {row, item, pre};
    }
    // Without an article, mostly writing and few lines that lead away still make a page with one main text.
    const isList = document.querySelectorAll('article').length > 1 && inArticles > size / 2;
    const main = !!article || !isList && prose > size / 3 && prose > leads * 200;
    let selection = '';
    const selected = window.getSelection();
    if (selected && selected.rangeCount) {
        const range = selected.getRangeAt(0);
        const start = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
        const end = range.endContainer.nodeType === 1 ? range.endContainer : range.endContainer.parentElement;
        const fragment = range.cloneContents();
        if (start && end && !start.closest(excluded) && !end.closest(excluded) && !fragment.querySelector(excluded)) {
            selection = selected.toString().slice(0, limit);
        }
    }
    if (root.querySelector('iframe,canvas')) partial = true;
    return {url: location.href, text, selection, partial, main};
    """#
}
