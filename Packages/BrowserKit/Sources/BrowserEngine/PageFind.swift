#if os(macOS)
import WebKit

/// Find in Page on Mac, as in Safari: every match on the page is highlighted, the current one
/// stands out, and Oriv learns how many there are and which one is current ("3 of 12").
///
/// WebKit's public `find(_:configuration:)` selects one match at a time and reports nothing
/// else, so this uses the private find calls Safari uses. Each one is looked up first: when a
/// macOS update removes one, `isAvailable` is false and BrowserTab uses the public call instead.
@MainActor public enum PageFind {
    /// More matches than this show as "1000+", as WebKit stops counting there.
    public nonisolated static let maxCount = 1000
    private static let findSelector = NSSelectorFromString("_findString:options:maxCount:")
    private static let hideSelector = NSSelectorFromString("_hideFindUI")
    private static let delegateSelector = NSSelectorFromString("_setFindDelegate:")
    public static let isAvailable = [findSelector, hideSelector, delegateSelector].allSatisfy { WKWebView.instancesRespond(to: $0) }

    /// `_WKFindOptions`, from WebKit's `_WKFindOptions.h`.
    struct Options: OptionSet {
        let rawValue: UInt
        static let caseInsensitive = Options(rawValue: 1 << 0)
        static let backwards = Options(rawValue: 1 << 3)
        static let wrapAround = Options(rawValue: 1 << 4)
        static let showFindIndicator = Options(rawValue: 1 << 6)
        static let showHighlight = Options(rawValue: 1 << 7)
        static let determineMatchIndex = Options(rawValue: 1 << 9)
    }

    /// Moves to the next (or previous) match of `text` and highlights them all. A new or longer
    /// query keeps the current match when it still matches, as typing does in other browsers.
    static func find(_ text: String, backwards: Bool, caseSensitive: Bool, in view: WKWebView, reporting delegate: Delegate) {
        guard isAvailable else { return }
        typealias SetDelegate = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(view.method(for: delegateSelector), to: SetDelegate.self)(view, delegateSelector, delegate)
        var options: Options = [.wrapAround, .showFindIndicator, .showHighlight, .determineMatchIndex]
        if !caseSensitive { options.insert(.caseInsensitive) }
        if backwards { options.insert(.backwards) }
        typealias Find = @convention(c) (AnyObject, Selector, NSString, UInt, UInt) -> Void
        unsafeBitCast(view.method(for: findSelector), to: Find.self)(view, findSelector, text as NSString, options.rawValue, UInt(maxCount))
    }

    /// Removes the highlights and the current-match indicator.
    static func hide(in view: WKWebView) {
        guard isAvailable else { return }
        typealias Hide = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(view.method(for: hideSelector), to: Hide.self)(view, hideSelector)
    }

    /// Returns `[matches before the selected match, all matches]` in the page's visible text,
    /// or null without a selection. Text in different blocks never joins into one match, as in
    /// WebKit. Frames and form fields aren't read; their matches make the totals disagree.
    static let matchPositionScript = """
        const fold = value => {
            const spaced = value.replace(/[ \\t\\n\\r\\f]+/g, ' ');
            return caseSensitive ? spaced : spaced.toLocaleLowerCase().normalize('NFD').replace(/\\p{M}/gu, '');
        };
        const selection = getSelection();
        if (!selection || !selection.rangeCount || !document.body) return null;
        const range = selection.getRangeAt(0);
        const blocks = new Map();
        const blockOf = node => {
            for (let element = node.parentElement; element; element = element.parentElement) {
                if (!blocks.has(element)) {
                    const display = getComputedStyle(element).display;
                    blocks.set(element, !display.startsWith('inline') && display !== 'contents');
                }
                if (blocks.get(element)) return element;
            }
            return null;
        };
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        let all = '', start = -1, lastBlock;
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
            const parent = node.parentElement;
            if (!parent || parent.closest('script, style, noscript, template, textarea')) continue;
            if (parent.checkVisibility && !parent.checkVisibility({ visibilityProperty: true })) continue;
            const block = blockOf(node);
            if (lastBlock !== undefined && block !== lastBlock) all += '\\u0000';
            lastBlock = block;
            if (start < 0 && node === range.startContainer) start = all.length + range.startOffset;
            else if (start < 0 && range.comparePoint(node, 0) >= 0) start = all.length;
            all += node.data;
        }
        if (start < 0) start = all.length;
        const query = fold(text);
        const count = value => {
            let matches = 0;
            for (let at = value.indexOf(query); query && at !== -1; at = value.indexOf(query, at + query.length)) matches += 1;
            return matches;
        };
        return [count(fold(all.slice(0, start))), count(fold(all))];
        """

    /// Receives WebKit's `_WKFindDelegate` results, on the main thread. WebKit holds it
    /// weakly; its tab keeps it.
    @MainActor final class Delegate: NSObject {
        /// The query, the number of matches (0 when there are none, `maxCount + 1` for more than
        /// `maxCount`) and the current match's index from 0, when WebKit knows it.
        var onResult: ((String, Int, Int?) -> Void)?

        @objc(_webView:didFindMatches:forString:withMatchIndex:)
        func webView(_ webView: WKWebView, didFindMatches matches: UInt, forString string: String, withMatchIndex index: Int) {
            let count = matches > UInt(PageFind.maxCount) ? PageFind.maxCount + 1 : Int(matches)
            let current = index >= 0 && index < count ? index : nil
            report(string, max(count, 1), current)
        }

        @objc(_webView:didFailToFindString:)
        func webView(_ webView: WKWebView, didFailToFindString string: String) { report(string, 0, nil) }

        private func report(_ string: String, _ count: Int, _ index: Int?) { onResult?(string, count, index) }
    }
}
#endif
