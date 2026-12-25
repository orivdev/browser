import BrowserCore
import Foundation
import Observation
import WebKit

/// Lets the person choose part of a page and hide it. The page never notices: a clear layer over
/// it takes the clicks and draws the outline, and only the finished rule is given to the page.
@MainActor @Observable
public final class PageItemPicker {
    public struct Item: Equatable {
        /// Where the item is, in the layer's own coordinates.
        public internal(set) var frame: CGRect
        /// What the item is, for the bar and for VoiceOver: "Image", "Panel".
        public let kind: String
        public let canGrow: Bool
        public let canShrink: Bool
        /// How it would be hidden. Nil while it's only under the pointer.
        public let rule: HiddenItem?
    }

    /// The item outlined on the page.
    public private(set) var item: Item?
    /// Items hidden since the picker opened, newest last.
    public private(set) var hidden: [HiddenItem] = []
    /// A click found nothing that can be hidden, such as the page's own background.
    public private(set) var foundNothing = false
    /// The item was clicked, so the outline stays on it.
    public var isChosen: Bool { item?.rule != nil }

    @ObservationIgnored private weak var tab: BrowserTab?
    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var layer: PageItemPickerLayer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var pendingPoint: CGPoint?
    @ObservationIgnored private var generation = 0
    #if os(macOS)
    private static let space = "view"
    #else
    private static let space = "document"
    #endif

    init(tab: BrowserTab, webView: WKWebView) {
        self.tab = tab
        self.webView = webView
        let layer = PageItemPickerLayer(picker: self, webView: webView)
        self.layer = layer
        layer.attach()
    }

    /// The layer's points for one of the page's own.
    private var scale: CGFloat {
        guard let webView else { return 1 }
        #if os(macOS)
        return webView.pageZoom * webView.magnification
        #else
        return webView.pageZoom * webView.scrollView.zoomScale
        #endif
    }
    private var origin: CGPoint {
        #if os(macOS)
        CGPoint(x: webView?.obscuredContentInsets.left ?? 0, y: webView?.obscuredContentInsets.top ?? 0)
        #else
        .zero
        #endif
    }

    // MARK: Choosing

    /// Outlines what is under the pointer. Moves that arrive while the page is answering are
    /// merged, so a fast pointer never queues up work.
    func hover(_ point: CGPoint) {
        guard !isChosen else { return }
        pendingPoint = point
        guard !running else { return }
        running = true
        Task { @MainActor [weak self] in
            while let self, let next = self.pendingPoint, !self.isChosen {
                self.pendingPoint = nil
                await self.run("at", at: next)
            }
            self?.running = false
        }
    }

    /// Chooses the item at a point. Choosing another place moves the choice there.
    @discardableResult public func choose(at point: CGPoint) async -> Bool {
        pendingPoint = nil
        await run("choose", at: point)
        foundNothing = item == nil
        return item != nil
    }
    public func grow() async { await run("grow") }
    public func shrink() async { await run("shrink") }
    /// Lets go of the chosen item, so the outline follows the pointer again.
    public func unchoose() async { await run("clear") }
    /// The page moved under the outline.
    func remeasure() async { if item != nil { await run("measure") } }

    /// Hides the chosen item, here and whenever its site or page is opened again.
    public func hide() {
        guard let tab, let rule = item?.rule else { return }
        tab.settings?.hide(rule, for: tab.url, isPrivate: tab.isPrivate)
        hidden.append(rule)
        show(nil)
    }
    /// Brings back the item hidden last.
    public func undo() {
        guard let tab, let rule = hidden.popLast() else { return }
        tab.settings?.unhide(rule, for: tab.url, isPrivate: tab.isPrivate)
        show(nil)
    }
    public func finish() { tab?.stopHidingItems() }

    func detach() {
        generation += 1
        pendingPoint = nil
        // The old bar can still deliver Undo or Done as it disappears.
        tab = nil
        show(nil)
        layer?.detach()
        layer = nil
    }

    private func show(_ next: Item?) {
        if item != next { item = next }
        layer?.outline(next?.frame, chosen: next?.rule != nil)
    }

    private func run(_ action: String, at point: CGPoint? = nil) async {
        guard let webView, layer != nil else { return }
        generation += 1
        let mine = generation, scale = scale, origin = origin
        let result = try? await webView.callAsyncJavaScript(Self.script, arguments: [
            "action": action, "space": Self.space,
            "x": point.map { ($0.x - origin.x) / scale } ?? 0, "y": point.map { ($0.y - origin.y) / scale } ?? 0
        ], in: nil, contentWorld: HiddenItems.world)
        guard mine == generation, layer != nil else { return }
        guard let found = result as? [String: Any], let box = found["box"] as? [Double], box.count == 4 else { show(nil); return }
        var rule: HiddenItem?
        if let selector = found["selector"] as? String, !selector.isEmpty, selector.count <= 2_000 {
            rule = HiddenItem(selector: selector, path: found["path"] as? String, unlocksScrolling: found["unlocks"] as? Bool ?? false)
        }
        if point != nil { foundNothing = false }
        show(Item(frame: CGRect(x: box[0] * scale + origin.x, y: box[1] * scale + origin.y, width: box[2] * scale, height: box[3] * scale),
                  kind: found["kind"] as? String ?? "Section", canGrow: found["grow"] as? Bool ?? false,
                  canShrink: found["shrink"] as? Bool ?? false, rule: rule))
    }

    /// Finds an item and a dependable way to find it again. Names a site gives its parts are used
    /// for the whole site. When a part can only be found by its position, it's hidden on this page
    /// alone, because the same position on another page could be something else.
    private static let script = #"""
    const state = globalThis.orivPicker ??= { item: null, trail: [], chosen: false };
    const isRoot = e => !e || e === document.documentElement || e === document.body;
    const box = e => e.getBoundingClientRect();
    const same = (a, b) => ['left', 'top', 'right', 'bottom'].every(k => Math.abs(box(a)[k] - box(b)[k]) <= 2);
    const outer = e => { while (!isRoot(e.parentElement) && same(e, e.parentElement)) e = e.parentElement; return e; };
    const above = e => {
        let p = outer(e).parentElement;
        while (!isRoot(p) && (box(p).width < 1 || box(p).height < 1)) p = p.parentElement;
        return isRoot(p) ? null : outer(p);
    };
    const view = window.visualViewport;
    const shift = space === 'document' ? [view.offsetLeft - view.pageLeft, view.offsetTop - view.pageTop] : [view.offsetLeft, view.offsetTop];

    const matches = s => { try { return document.querySelectorAll(s).length; } catch { return 0; } };
    const random = /\d{3,}|(?=[a-f]*\d)[0-9a-f]{6,}|[a-z]\d+[a-z]+\d|^[a-z]{1,2}\d[a-z0-9]{4,}$|^(css|sc|jsx|jss|emotion|svelte|styled|ssrcss)-|__[a-z0-9+-]{5,}$|:/i;
    const passing = /^(is-|has-|js-)?(active|open|opened|hover|focus|focused|selected|visible|hidden|show|shown|in|loaded|loading|lazy.*|expanded|collapsed|animate|animated|fade.*|sticky|stuck|fixed|first|last|odd|even|current)$/i;
    const steady = v => v && v.length > 1 && v.length <= 64 && !random.test(v) && !passing.test(v);
    // Never a spoken label or other text: it could say something personal, and it's kept.
    const names = e => {
        const tag = CSS.escape(e.localName), found = [];
        if (steady(e.id)) found.push('#' + CSS.escape(e.id));
        for (const key of ['data-testid', 'data-test', 'data-qa', 'data-component', 'name']) {
            const value = e.getAttribute(key);
            if (steady(value)) found.push(`${tag}[${key}="${CSS.escape(value)}"]`);
        }
        const classes = [...e.classList].filter(steady);
        if (classes.length) found.push(tag + classes.map(c => '.' + CSS.escape(c)).join(''));
        if (['header', 'footer', 'nav', 'aside', 'dialog'].includes(e.localName)) found.push(tag);
        return found;
    };
    const finds = (s, e) => matches(s) === 1 && document.querySelector(s) === e;
    const named = e => names(e).find(s => finds(s, e));
    const step = e => {
        const alike = [...(e.parentElement?.children ?? [])].filter(c => c.localName === e.localName);
        return CSS.escape(e.localName) + (alike.length > 1 ? `:nth-of-type(${alike.indexOf(e) + 1})` : '');
    };
    const selector = e => {
        const own = named(e);
        if (own) return [own, true];
        for (let p = e.parentElement; !isRoot(p); p = p.parentElement) {
            const from = named(p);
            const within = from && names(e).map(n => `${from} ${n}`).find(s => finds(s, e));
            if (within) return [within, true];
        }
        const steps = [step(e)];
        for (let p = e.parentElement; p; p = p.parentElement) {
            const from = isRoot(p) ? p.localName : named(p);
            if (from && finds([from, ...steps].join(' > '), e)) return [[from, ...steps].join(' > '), false];
            steps.unshift(step(p));
        }
        return [steps.join(' > '), false];
    };
    const kinds = { img: 'Image', picture: 'Image', svg: 'Image', canvas: 'Image', video: 'Video', audio: 'Audio', iframe: 'Embedded page',
        header: 'Header', footer: 'Footer', nav: 'Navigation', aside: 'Sidebar', dialog: 'Panel', button: 'Button', a: 'Link', form: 'Form' };
    const floats = e => { for (; !isRoot(e); e = e.parentElement) if (getComputedStyle(e).position === 'fixed' || e.localName === 'dialog') return true; return false; };
    const kind = e => kinds[e.localName] ?? (e.getAttribute('role') === 'dialog' || floats(e) ? 'Panel' : 'Section');
    const locked = () => [document.documentElement, document.body].some(e => e && /hidden|clip/.test(getComputedStyle(e).overflowY)) &&
        Math.max(document.documentElement.scrollHeight, document.body?.scrollHeight ?? 0) > innerHeight * 1.2;

    if (state.item && !state.item.isConnected) { state.item = null; state.trail = []; state.chosen = false; }
    if (action === 'at' || action === 'choose') {
        let hit = document.elementFromPoint(x + shift[0], y + shift[1]);
        while (hit?.ownerSVGElement) hit = hit.ownerSVGElement;
        state.item = isRoot(hit) ? null : outer(hit);
        state.trail = [];
        state.chosen = action === 'choose' && !!state.item;
    } else if (action === 'grow' && state.item) {
        const next = above(state.item);
        if (next) { state.trail.push(state.item); state.item = next; }
    } else if (action === 'shrink' && state.trail.length) {
        state.item = state.trail.pop();
    } else if (action === 'clear') {
        state.item = null; state.trail = []; state.chosen = false;
    }
    const item = state.item;
    if (!item) return null;
    const area = box(item);
    const result = { box: [area.left - shift[0], area.top - shift[1], area.width, area.height], kind: kind(item),
        grow: !!above(item), shrink: state.trail.length > 0 };
    if (state.chosen) {
        const [found, wholeSite] = selector(item);
        const main = 'main,[role=main]';
        result.selector = found;
        if (!wholeSite || item.matches(main) || item.querySelector(main)) result.path = location.pathname;
        result.unlocks = floats(item) && locked();
    }
    return result;
    """#
}
