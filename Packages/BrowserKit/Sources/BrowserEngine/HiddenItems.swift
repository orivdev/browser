import BrowserCore
import Foundation
import WebKit

/// Part of a page the person chose to hide. It holds how to find that part again, never its text.
public struct HiddenItem: Codable, Equatable, Hashable, Sendable {
    /// Finds the item on the page.
    public var selector: String
    /// The one page it's hidden on. Nil hides it on the whole site.
    public var path: String?
    /// The item had stopped the page behind it from scrolling, as sign-up panels do.
    public var unlocksScrolling = false

    public var isWholeSite: Bool { path == nil }
}

/// The items hidden on one site, and when they last changed.
struct SiteHiddenItems: Codable, Equatable, Sendable {
    static let limit = 100
    var items: [HiddenItem]
    var changed = Date()
}

/// Hides the chosen items with a style sheet that is in place before the page first draws.
/// A site with nothing hidden gets no script at all.
@MainActor enum HiddenItems {
    static let world = WKContentWorld.world(name: "OrivHiddenItems")
    private static let prefix = "// Oriv hidden items\n"

    /// An item hidden on a whole site never takes a page's main content with it, in case
    /// another page uses the same name for something bigger.
    private static let runtime = """
        const guard = ':not(main,[role=main],:has(main,[role=main]))';
        const css = items.filter(i => !i.path || i.path === location.pathname).map(i => {
            const hide = `${i.selector}${i.path ? '' : guard}{display:none!important}`;
            return i.unlocksScrolling
                ? `${hide}\\nhtml:has(${i.selector}),html:has(${i.selector})>body{overflow:visible!important}` : hide;
        }).join('\\n');
        const sheet = globalThis.orivHiddenSheet ??= new CSSStyleSheet();
        sheet.replaceSync(css);
        const keep = () => {
            const used = document.adoptedStyleSheets.includes(sheet);
            if (sheet.cssRules.length && !used) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
            else if (!sheet.cssRules.length && used) document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== sheet);
        };
        keep();
        """

    private static func source(_ items: [HiddenItem]) -> String? {
        guard !items.isEmpty, let data = try? JSONEncoder().encode(items) else { return nil }
        // A page that sets its own style sheets while loading drops this one, so it's put back.
        return prefix + """
        (() => {
        const items = \(String(decoding: data, as: UTF8.self));
        \(runtime)
        document.addEventListener('readystatechange', keep);
        addEventListener('load', keep, { once: true });
        })();
        """
    }

    /// Prepares the next page to load in this view.
    static func install(_ items: [HiddenItem], on controller: WKUserContentController) {
        let source = source(items)
        let existing = controller.userScripts.filter { $0.source.hasPrefix(prefix) }
        guard existing.map(\.source) != [source].compactMap(\.self) else { return }
        if !existing.isEmpty { controller.removeUserScripts { $0.source.hasPrefix(prefix) } }
        if let source {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
    }

    /// Changes what is hidden on the page that is already open.
    static func apply(_ items: [HiddenItem], to view: WKWebView) async {
        let list: [[String: Any]] = items.map { item in
            var values: [String: Any] = ["selector": item.selector, "unlocksScrolling": item.unlocksScrolling]
            values["path"] = item.path
            return values
        }
        _ = try? await view.callAsyncJavaScript(runtime, arguments: ["items": list], in: nil, contentWorld: world)
    }
}
