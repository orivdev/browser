import Foundation
import WebKit
#if os(macOS)
import AppKit
private typealias PlatformView = NSView

/// The page as it was, over the page while it scrolls. Clicks and scrolling stop here.
private final class StillPage: NSView {
    private let image: NSImage, top: CGFloat
    init(image: NSImage, top: CGFloat) { self.image = image; self.top = top; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        // A snapshot starts where the page does, below the toolbar.
        image.draw(in: NSRect(x: 0, y: top, width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
#else
import UIKit
private typealias PlatformView = UIView
#endif

/// Gets a whole page ready to be printed or captured. Pages load pictures and fade sections in as they're
/// scrolled to, and app-like pages scroll a panel instead of themselves, so without this much of a page is
/// blank or missing. The page scrolls while this happens, so a still picture covers it until `finish()` puts
/// it back as it was.
@MainActor public final class PageStaging {
    private weak var webView: WKWebView?
    private var finishTask: Task<Void, Never>?
    private var isFinished: Bool { finishTask != nil }
    // Print and capture use the same isolated script world and scroll position in a view.
    private static let active = NSMapTable<WKWebView, PageStaging>.weakToWeakObjects()
    private var cover: PlatformView?
    private static let world = WKContentWorld.world(name: "OrivPageStaging")
    /// A very long page, or one that keeps growing, is walked only this far.
    private static let patience = Duration.seconds(12)

    private init(_ webView: WKWebView) { self.webView = webView }

    /// A page that can't be fully prepared is used as it is; only cancelling throws.
    /// - Parameter wrapsCode: Paper can't scroll sideways, so long lines of code wrap.
    public static func prepare(_ webView: WKWebView, wrapsCode: Bool = false, progress: (Double) -> Void = { _ in }) async throws -> PageStaging {
        try Task.checkCancellation()
        if let previous = active.object(forKey: webView) { await previous.finish() }
        try Task.checkCancellation()
        // Another waiter may have taken this view while cleanup was running.
        guard active.object(forKey: webView) == nil else { throw CancellationError() }
        let staging = PageStaging(webView)
        active.setObject(staging, forKey: webView)
        await staging.hidePage()
        do { try await staging.walk(wrapsCode: wrapsCode, progress: progress) } catch let error as CancellationError {
            await staging.finish(); throw error
        } catch {}
        if Task.isCancelled || staging.isFinished {
            await staging.finish()
            throw CancellationError()
        }
        return staging
    }

    private func walk(wrapsCode: Bool, progress: (Double) -> Void) async throws {
        let clock = ContinuousClock(), deadline = clock.now + Self.patience
        _ = try await run(Self.script)
        guard let start = try await run("return orivStage.begin()") as? [Double], start.count == 2 else { return }
        let view = max(200, start[1]), furthest = start[0] * 1.5 + 2000
        var y = 0.0, height = start[0]
        while clock.now < deadline {
            try Task.checkCancellation()
            _ = try await run("orivStage.go(y)", ["y": y])
            try await arrive()
            height = min(try await run("return orivStage.note()") as? Double ?? height, furthest)
            progress(min(1, (y + view) / max(1, height)))
            if y + view >= height { break }
            y += view * 0.75
        }
        // Scripts that fade things in themselves, and pictures that just started loading, need a moment.
        for _ in 0..<40 where clock.now < deadline {
            guard try await run("return orivStage.isBusy()") as? Bool == true else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        _ = try await run("orivStage.noteGone(); orivStage.go(0)")
        try await arrive()
        _ = try await run("orivStage.reveal(wrapsCode)", ["wrapsCode": wrapsCode])
        if wrapsCode, let webView {
            // What the page looks like in print, not on screen, is what's kept.
            let media = webView.mediaType
            webView.mediaType = "print"
            defer { webView.mediaType = media }
            _ = try await run("await orivStage.keepSeeThrough()")
        }
        await frame()
    }

    public func finish() async {
        if let finishTask { await finishTask.value; return }
        // Every waiter needs the page restored and the view released, even on cancellation.
        let cleanup = Task {
            defer { cover?.removeFromSuperview(); cover = nil }
            guard let webView else { return }
            _ = try? await webView.callAsyncJavaScript("globalThis.orivStage?.finish()", arguments: [:], in: nil, contentWorld: Self.world)
            await frame()
            Self.active.removeObject(forKey: webView)
        }
        finishTask = cleanup
        await cleanup.value
    }

    private func hidePage() async {
        guard let webView, webView.window != nil, let image = try? await webView.takeSnapshot(configuration: nil), !isFinished else { return }
        #if os(macOS)
        let cover = StillPage(image: image, top: webView.obscuredContentInsets.top)
        cover.frame = webView.bounds
        cover.autoresizingMask = [.width, .height]
        webView.addSubview(cover)
        #else
        // A phone's snapshot includes the web view's own subviews, so this goes beside it.
        let cover = UIImageView(image: image)
        cover.frame = webView.frame
        cover.autoresizingMask = webView.autoresizingMask
        cover.isUserInteractionEnabled = true
        webView.superview?.insertSubview(cover, aboveSubview: webView)
        #endif
        self.cover = cover
    }

    /// Runs in Oriv's own space, where the page's scripts can't see or change it.
    @discardableResult func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        guard !isFinished, let webView else { throw CancellationError() }
        let result = try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: Self.world)
        guard !isFinished else { throw CancellationError() }
        return result
    }

    /// Waits until the page has seen where it is now and drawn itself there. A page's own timers can't be used
    /// for this: WebKit slows them down in a window that's covered.
    func arrive() async throws {
        let clock = ContinuousClock(), deadline = clock.now + .milliseconds(1500)
        while clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            if try await run("return orivStage.hasSeen()") as? Bool != false { break }
        }
        await frame()
    }
    private func frame() async {
        guard let webView else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = 8
        configuration.afterScreenUpdates = true
        _ = try? await webView.takeSnapshot(configuration: configuration)
    }

    private static let script = #"""
    globalThis.orivStage?.finish();
    globalThis.orivStage = (() => {
      const changed = [], tagged = [], places = [], hidden = new Map(), visible = new Map(), shown = new Map();
      const root = document.scrollingElement || document.documentElement;
      let sheet = null, panel = null, scroller = root, seen = true, watcher = null;
      // The page's own watchers for what's in view are told no later than this one, which is newest.
      const look = () => {
        seen = false; watcher?.disconnect();
        watcher = new IntersectionObserver(() => { seen = true; watcher.disconnect(); });
        watcher.observe(document.documentElement);
      };
      const set = (e, name, value) => {
        const old = e.style.getPropertyValue(name), priority = e.style.getPropertyPriority(name);
        e.style.setProperty(name, value, 'important');
        changed.push([e, name, old, priority, e.style.getPropertyValue(name)]);
      };
      const all = () => [...document.body?.querySelectorAll('*') ?? []].slice(0, 20000);
      const opacity = e => Number(getComputedStyle(e).opacity);

      // The panel an app-like page scrolls in place of itself.
      const mainPanel = () => {
        if (root.scrollHeight > innerHeight * 1.2) return null;
        let best = null, most = innerWidth * innerHeight * 0.3;
        for (const e of [document.body, ...all()]) {
          if (!e || e === root || e.scrollHeight - e.clientHeight < 40) continue;
          const area = e.clientWidth * e.clientHeight;
          if (area > most && /auto|scroll|overlay/.test(getComputedStyle(e).overflowY)) { best = e; most = area; }
        }
        return best;
      };
      // Runs animations that end to their end. Ones that go on for ever stay as they are.
      const settle = () => {
        for (const a of document.getAnimations()) {
          if (a.timeline !== document.timeline || a.playState === 'finished') continue;
          try { if (Number.isFinite(a.effect?.getComputedTiming().endTime)) a.finish(); } catch {}
        }
      };

      // Some pages hide a section again once it's scrolled away. The end of the page and its top show all of them.
      const gone = () => {
        settle();
        for (const [e, transform] of visible) if (opacity(e) < 0.95) { shown.set(e, transform); visible.delete(e); }
      };

      // The parts of a list, such as a background's layers, without splitting inside brackets or quotes.
      const parts = value => {
        const found = ['']; let depth = 0, quote = '';
        for (const c of value) {
          if (quote) { if (c === quote) quote = ''; } else if (c === '"' || c === "'") quote = c;
          else if (c === '(') depth++; else if (c === ')') depth--;
          else if (c === ',' && !depth) { found.push(''); continue; }
          found[found.length - 1] += c;
        }
        return found.map(p => p.trim());
      };
      const pictures = new Map();
      // A picture of an empty box with this style, or nothing when the site doesn't allow one.
      const picture = (width, height, detail, style) => {
        const key = `${width} ${height} ${style}`;
        if (!pictures.has(key)) pictures.set(key, (async () => {
          const scale = Math.min(detail, Math.sqrt(2e6 / (width * height)));
          const w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale));
          const safe = style.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/'/g, '&apos;');
          const image = new Image();
          image.src = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns='http://www.w3.org/2000/svg' width='${w}' height='${h}'><foreignObject width='${w}' height='${h}'><div xmlns='http://www.w3.org/1999/xhtml' style='zoom:${scale};width:${width}px;height:${height}px;${safe}'></div></foreignObject></svg>`);
          try {
            await image.decode();
            const canvas = document.createElement('canvas'); canvas.width = w; canvas.height = h;
            canvas.getContext('2d').drawImage(image, 0, 0);
            return `url("${canvas.toDataURL()}")`;
          } catch { return null; }
        })());
        return pictures.get(key);
      };
      const isSeeThrough = layer => /gradient\(/.test(layer) && /rgba\(|\/ [\d.]/.test(layer);

      return {
        begin() {
          // Changes happen at once. WebKit leaves out of a printout what was fading as it began, even when the
          // fade was run to its end, so none starts.
          try {
            sheet = new CSSStyleSheet();
            sheet.replaceSync('*, *::before, *::after { transition: none !important; }');
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
          } catch { sheet = null; }
          panel = mainPanel(); scroller = panel ?? root;
          places.push([root, root.scrollLeft, root.scrollTop]);
          if (panel) places.push([panel, panel.scrollLeft, panel.scrollTop]);
          for (const e of new Set([document.documentElement, document.body, scroller])) {
            if (e) { set(e, 'scroll-behavior', 'auto'); set(e, 'scroll-snap-type', 'none'); }
          }
          for (const e of document.querySelectorAll('img[loading=lazy], iframe[loading=lazy]')) e.loading = 'eager';
          settle();
          for (const e of all()) {
            const style = getComputedStyle(e);
            if (style.contentVisibility === 'auto') set(e, 'content-visibility', 'visible');
            if (Number(style.opacity) < 0.95) hidden.set(e, Number(style.opacity)); else visible.set(e, style.transform);
          }
          return [scroller.scrollHeight, scroller.clientHeight];
        },
        go(y) { scroller.scrollTop = y; look(); },
        hasSeen() { return seen; },
        // Remembers what appeared once it was scrolled to.
        note() {
          settle();
          for (const [e, before] of hidden) {
            const style = getComputedStyle(e);
            if (Number(style.opacity) > before + 0.05) { shown.set(e, style.transform); hidden.delete(e); }
          }
          return scroller.scrollHeight;
        },
        noteGone() { gone(); },
        isBusy() {
          settle();
          return [...document.images].some(i => !i.complete) || [...shown.keys()].some(e => { const o = opacity(e); return o > 0.05 && o < 0.95; });
        },
        reveal(wrapsCode) {
          root.scrollLeft = 0; root.scrollTop = 0;
          gone();
          // WebKit prints what was animated as it was before. The look at the end is set on the page itself instead.
          const ends = [];
          for (const a of document.getAnimations()) {
            const e = a.effect?.target;
            if (!e || a.effect.pseudoElement || a.timeline !== document.timeline || !Number.isFinite(a.effect.getComputedTiming().endTime)) continue;
            const names = new Set(a.effect.getKeyframes().flatMap(Object.keys)), style = getComputedStyle(e);
            for (const name of ['offset', 'computedOffset', 'easing', 'composite']) names.delete(name);
            ends.push([e, [...names].map(n => n === 'cssFloat' ? 'float' : n.replace(/[A-Z]/g, c => '-' + c.toLowerCase())).map(n => [n, style.getPropertyValue(n)])]);
          }
          for (const [e, values] of ends) { set(e, 'animation', 'none'); for (const [name, value] of values) if (value) set(e, name, value); }
          // What has appeared stays, where it appeared.
          for (const [e, transform] of shown) {
            set(e, 'opacity', '1'); set(e, 'transform', transform);
          }
          // Animations tied to scrolling have no end to run to, so the page shows without them.
          for (const a of document.getAnimations()) {
            if (a.timeline && a.timeline !== document.timeline && a.effect?.target && !a.effect.pseudoElement) set(a.effect.target, 'animation', 'none');
          }
          if (panel) for (let e = panel; e; e = e.parentElement) {
            if (/fixed|absolute/.test(getComputedStyle(e).position)) { set(e, 'position', 'relative'); set(e, 'inset', 'auto'); }
            for (const [name, value] of [['height', 'auto'], ['max-height', 'none'], ['overflow', 'visible'], ['contain', 'none'], ['flex-shrink', '0']]) set(e, name, value);
          }
          if (wrapsCode) for (const e of document.querySelectorAll('pre')) {
            if (e.scrollWidth > e.clientWidth + 1) for (const x of [e, ...e.querySelectorAll('code')]) { set(x, 'white-space', 'pre-wrap'); set(x, 'overflow-wrap', 'anywhere'); }
          }
        },
        // WebKit prints the see-through parts of a gradient as solid black, and paints a mask on top of what it
        // should cut out. Pictures print as they look, so each becomes a picture of itself.
        async keepSeeThrough() {
          const found = [];
          for (const e of [document.documentElement, document.body, ...all()]) {
            if (!(e instanceof HTMLElement)) continue;
            for (const pseudo of [null, '::before', '::after']) {
              const style = getComputedStyle(e, pseudo);
              if (pseudo && style.content === 'none' || style.display === 'none') continue;
              const mask = style.maskImage || 'none', images = parts(style.backgroundImage);
              if (mask === 'none' && !images.some(isSeeThrough)) continue;
              const px = name => parseFloat(style[name]) || 0, bordered = style.boxSizing === 'border-box' ? -1 : 0;
              const side = (length, a, b) => px(length) + (bordered ? -px(`border${a}Width`) - px(`border${b}Width`) : px(`padding${a}`) + px(`padding${b}`));
              const width = Math.round(pseudo ? side('width', 'Left', 'Right') : e.clientWidth || e.offsetWidth);
              const height = Math.round(pseudo ? side('height', 'Top', 'Bottom') : e.clientHeight || e.offsetHeight);
              if (!(width > 0 && height > 0)) continue;
              const list = name => parts(style[name]);
              found.push({ e, pseudo, width, height, mask, images, color: style.backgroundColor,
                isEmpty: pseudo ? /^(""|normal)$/.test(style.content) : !e.childNodes.length && !/^(IMG|VIDEO|CANVAS|IFRAME|INPUT|TEXTAREA|SELECT|OBJECT|EMBED)$/.test(e.tagName),
                sizes: list('backgroundSize'), places: list('backgroundPosition'), repeats: list('backgroundRepeat'), origins: list('backgroundOrigin'),
                maskSize: style.maskSize, maskPlace: style.maskPosition, maskRepeat: style.maskRepeat });
            }
          }
          const until = performance.now() + 5000;
          const draw = (...box) => performance.now() < until ? picture(...box) : null;
          await Promise.all(found.map(async f => {
            const values = {}, isOurs = value => !/url\((?!["']?data:)/.test(value);
            const each = (list, i) => list[i % list.length];
            if (f.mask !== 'none') {
              values['mask-image'] = 'none';
              if (f.isEmpty) {
                // An icon cut out of a color, usually.
                const background = f.images.map((image, i) => `${image} ${each(f.places, i)} / ${each(f.sizes, i)} ${each(f.repeats, i)}`).join(',');
                const whole = isOurs(f.mask) && isOurs(f.images.join()) && await draw(f.width, f.height, 4,
                  `background:${background};background-color:${f.color};mask:${f.mask};mask-size:${f.maskSize};mask-position:${f.maskPlace};mask-repeat:${f.maskRepeat}`);
                if (whole || /url\(/.test(f.mask)) {
                  Object.assign(values, { 'background-color': 'transparent', 'background-image': whole || f.mask, 'background-size': whole ? '100% 100%' : f.maskSize,
                    'background-position': whole ? '0% 0%' : f.maskPlace, 'background-repeat': whole ? 'no-repeat' : f.maskRepeat, 'print-color-adjust': 'exact' });
                }
              }
            }
            if (!values['background-image'] && f.images.some(isSeeThrough)) {
              const now = { images: [], sizes: [], places: [], repeats: [], origins: [] };
              for (const [i, image] of f.images.entries()) {
                const size = each(f.sizes, i), place = each(f.places, i), repeat = each(f.repeats, i), ours = isSeeThrough(image);
                now.images.push(ours ? await draw(f.width, f.height, 1, `background:${image} ${place} / ${size} ${repeat}`) || 'none' : image);
                now.sizes.push(ours ? '100% 100%' : size); now.places.push(ours ? '0% 0%' : place);
                now.repeats.push(ours ? 'no-repeat' : repeat); now.origins.push(ours ? 'padding-box' : each(f.origins, i));
              }
              Object.assign(values, { 'background-image': now.images.join(), 'background-size': now.sizes.join(), 'background-position': now.places.join(),
                'background-repeat': now.repeats.join(), 'background-origin': now.origins.join() });
            }
            f.values = Object.entries(values);
          }));
          for (const { e, pseudo, values } of found) {
            if (!pseudo) { for (const [name, value] of values) set(e, name, value); continue; }
            if (!sheet) continue;
            if (!e.dataset.orivPrint) { e.dataset.orivPrint = tagged.length + 1; tagged.push(e); }
            sheet.insertRule(`[data-oriv-print="${e.dataset.orivPrint}"]${pseudo} { ${values.map(([name, value]) => `${name}: ${value} !important`).join('; ')} }`);
          }
          // A new picture is drawn a moment later, even one that's part of the page.
          await Promise.all([...pictures.values()].map(async made => {
            const url = await made; if (!url) return;
            const image = new Image(); image.src = url.slice(5, -2); await image.decode().catch(() => {});
          }));
        },
        // Everything below is for a picture put together from one screen after another.
        size() {
          for (const e of all()) if (getComputedStyle(e).position === 'sticky') { set(e, 'position', 'relative'); set(e, 'inset', 'auto'); }
          return [root.scrollWidth, root.scrollHeight, document.documentElement.clientWidth || innerWidth, innerHeight];
        },
        // Moves to a screen, and shows bars that stay put only once: those at the bottom on the last screen, others on the first.
        place(x, y, first, last) {
          root.scrollLeft = x; root.scrollTop = y;
          for (const e of all()) {
            if (getComputedStyle(e).position !== 'fixed') continue;
            const r = e.getBoundingClientRect();
            if (!r.width || !r.height) continue;
            const full = r.width >= innerWidth * 0.9 && r.height >= innerHeight * 0.9;
            if (full && !e.contains(document.elementFromPoint(innerWidth / 2, innerHeight / 2))) continue; // a background
            const low = !full && r.top + r.height / 2 > innerHeight / 2;
            const show = low ? last : first;
            const ours = changed.findLast(c => c[0] === e && c[1] === 'visibility');
            if (!show && !ours) set(e, 'visibility', 'hidden');
            else if (show && ours) { e.style.setProperty('visibility', ours[2], ours[3]); changed.splice(changed.indexOf(ours), 1); }
          }
          look();
          return [root.scrollLeft, root.scrollTop];
        },
        // The page's words, line by line, and its links, so a picture of it can still be searched and followed.
        words() {
          const lines = [], links = [], range = document.createRange(), dx = root.scrollLeft, dy = root.scrollTop;
          const put = (text, r) => { if (r.width > 0 && r.height > 0 && text.trim() && lines.length < 60000) lines.push({ text: text.replace(/\s+/g, ' ').trim(), x: r.left + dx, y: r.top + dy, width: r.width, height: r.height }); };
          const read = top => {
            const walker = document.createTreeWalker(top, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
            for (let node = walker.nextNode(); node; node = walker.nextNode()) {
              if (node.nodeType === Node.ELEMENT_NODE) { if (node.shadowRoot) read(node.shadowRoot); continue; }
              if (!node.data.trim() || !node.parentElement?.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
              range.selectNodeContents(node);
              const rects = range.getClientRects();
              if (!rects.length) continue;
              if (rects.length === 1) { put(node.data, rects[0]); continue; }
              let text = '', box = null;
              for (const word of node.data.matchAll(/\S+\s*/g)) {
                range.setStart(node, word.index); range.setEnd(node, word.index + word[0].trimEnd().length);
                const r = range.getBoundingClientRect();
                if (box && Math.abs(r.top - box.top) < 3 && r.left >= box.left) { text += word[0]; box = { left: box.left, top: box.top, width: r.right - box.left, height: box.height }; }
                else { if (box) put(text, box); text = word[0]; box = { left: r.left, top: r.top, width: r.width, height: r.height }; }
              }
              if (box) put(text, box);
            }
          };
          if (document.body) read(document.body);
          for (const a of document.links) {
            if (links.length >= 4000) break;
            if (!/^(https?|mailto):$/.test(a.protocol)) continue;
            for (const r of [...a.getClientRects()].slice(0, 4)) if (r.width > 1 && r.height > 1) links.push({ url: a.href, x: r.left + dx, y: r.top + dy, width: r.width, height: r.height });
          }
          const images = [...document.images].map(i => i.getBoundingClientRect()).filter(r => r.width > 1 && r.height > 1).slice(0, 4000)
            .map(r => ({ x: r.left + dx, y: r.top + dy, width: r.width, height: r.height }));
          return JSON.stringify({ lines, links, images });
        },
        finish() {
          watcher?.disconnect();
          if (sheet) document.adoptedStyleSheets = [...document.adoptedStyleSheets].filter(s => s !== sheet);
          for (const e of tagged) delete e.dataset.orivPrint;
          // A value the page has changed since is the page's own.
          for (const [e, name, old, priority, ours] of changed.reverse()) {
            if (e.style.getPropertyValue(name) !== ours) continue;
            if (old) e.style.setProperty(name, old, priority); else e.style.removeProperty(name);
            if (!e.getAttribute('style')) e.removeAttribute('style');
          }
          for (const [e, x, y] of places.reverse()) e.scrollTo({ left: x, top: y, behavior: 'instant' });
          delete globalThis.orivStage;
        },
      };
    })();
    """#
}
