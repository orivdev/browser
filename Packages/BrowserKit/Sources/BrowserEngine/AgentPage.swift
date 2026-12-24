#if os(macOS)
import AppKit
import BrowserCore
import WebKit

/// The site an agent may read: one host, with or without `www.`, on one port. An address approved
/// as `http` also covers `https`, never the reverse. Other hosts on the same domain are other sites.
public struct AgentSite: Hashable, Sendable {
    public let host: String
    public let port: Int?
    public let isSecure: Bool

    public init?(_ url: URL) {
        guard let origin = SiteOrigin(url) else { return nil }
        isSecure = origin.scheme == "https"
        port = origin.port == (isSecure ? 443 : 80) ? nil : origin.port
        let bare = origin.host.hasPrefix("www.") ? String(origin.host.dropFirst(4)) : origin.host
        host = bare.contains(".") ? bare : origin.host
    }

    public func covers(_ other: AgentSite) -> Bool {
        host == other.host && port == other.port && (isSecure == other.isSecure || !isSecure)
    }
    public func covers(_ url: URL?) -> Bool { url.flatMap(AgentSite.init).map(covers) ?? false }

    /// The site as people read it.
    public var name: String { host + (port.map { ":\($0)" } ?? "") }
}

/// A page as an agent reads it: visible text a line at a time, with a number on each control.
///
/// A number belongs to one element for as long as its document lives, and a tab never uses it
/// again, so an old number can only fail, not point at something else.
public struct AgentPage: Sendable, Equatable {
    /// The origin of the document that was read, from WebKit, not from the page's scripts.
    public let origin: String
    public let url: URL?
    public let title: String
    public let lines: [String]
    /// The page was too long to read all of it.
    public let isPartial: Bool
    let nextNumber: Int

    /// Whether the document belongs to a site the agent may read.
    public func isOn(_ allowed: (URL) -> Bool) -> Bool { URL(string: origin).map(allowed) ?? false }

    @MainActor static let world = WKContentWorld.world(name: "OrivAgent")

    @MainActor static func read(_ view: WKWebView, firstNumber: Int, forAssistant: Bool = false) async -> AgentPage? {
        guard let found = try? await view.callAsyncJavaScript(script + "return read(firstNumber, forAssistant);",
                                                              arguments: ["firstNumber": firstNumber, "forAssistant": forAssistant],
                                                              in: nil, contentWorld: world) as? [String: Any],
              let origin = found["origin"] as? String, let next = found["next"] as? Int else { return nil }
        return AgentPage(origin: origin, url: (found["url"] as? String).flatMap(URL.init(string:)), title: found["title"] as? String ?? "",
                         lines: found["lines"] as? [String] ?? [], isPartial: found["partial"] as? Bool ?? false, nextNumber: next)
    }

    /// The page's origin, address and title, without its text.
    @MainActor static func place(_ view: WKWebView) async -> AgentPage? {
        guard let found = try? await view.callAsyncJavaScript(script + "return {origin: self.origin, url: location.href, title: titleOf()};",
                                                              arguments: [:], in: nil, contentWorld: world) as? [String: Any],
              let origin = found["origin"] as? String else { return nil }
        return AgentPage(origin: origin, url: (found["url"] as? String).flatMap(URL.init(string:)), title: found["title"] as? String ?? "",
                         lines: [], isPartial: false, nextNumber: 0)
    }

    /// Where a numbered link leads, and the origin of the document it's on.
    @MainActor static func link(_ number: Int, in view: WKWebView) async -> (origin: String, url: URL?)? {
        guard let found = try? await view.callAsyncJavaScript(script + "return link(number);", arguments: ["number": number],
                                                              in: nil, contentWorld: world) as? [String: Any],
              let origin = found["origin"] as? String else { return nil }
        return (origin, (found["url"] as? String).flatMap(URL.init(string:)))
    }

    /// The lines that contain `text`, each with the lines around it.
    public func matches(_ text: String, limit: Int = 20) -> (found: Int, excerpts: [String]) {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let hits = lines.indices.filter { lines[$0].range(of: text, options: options) != nil }
        var excerpts: [Range<Int>] = []
        for hit in hits.prefix(limit) {
            let around = max(0, hit - 1)..<min(lines.count, hit + 2)
            if let last = excerpts.last, last.upperBound >= around.lowerBound {
                excerpts[excerpts.count - 1] = last.lowerBound..<max(last.upperBound, around.upperBound)
            } else { excerpts.append(around) }
        }
        return (hits.count, excerpts.map { lines[$0].joined(separator: "\n") })
    }

    /// The page in parts small enough for one reply. A line is never split unless it's longer than a part.
    public func parts(of size: Int = 24_000) -> [String] {
        var parts: [String] = [], part = "", length = 0
        for line in lines {
            var rest = Substring(line)
            repeat {
                let piece = rest.prefix(size)
                rest = rest.dropFirst(size)
                if length > 0, length + piece.count > size { parts.append(part); part = ""; length = 0 }
                part += (length == 0 ? "" : "\n") + piece
                length += piece.count + 1
            } while !rest.isEmpty
        }
        if length > 0 || parts.isEmpty { parts.append(part) }
        return parts
    }

    // MARK: Pictures

    public enum PictureProblem: Error, Equatable { case notThere, changed, failed }

    /// A picture of what's on screen in the page, as a JPEG. Covered are fields with something in them,
    /// password, card and one-time-code fields, and parts of the page from other sites. `allowed` decides by the document's own origin,
    /// checked before and after, so a page that moves on in between isn't pictured.
    @MainActor static func picture(_ view: WKWebView, near number: Int?, allowed: (URL) -> Bool) async throws(PictureProblem) -> (data: Data, size: CGSize) {
        struct Covers { let id: String, origin: String, size: CGSize, rects: [CGRect] }
        func covers(scrollTo number: Int?) async throws(PictureProblem) -> Covers {
            guard let found = try? await view.callAsyncJavaScript(script + "return await covers(number);", arguments: ["number": number ?? NSNull()],
                                                                  in: nil, contentWorld: world) as? [String: Any],
                  let origin = found["origin"] as? String, let id = found["id"] as? String,
                  let width = found["width"] as? Double, let height = found["height"] as? Double, width > 0, height > 0,
                  let rects = found["rects"] as? [[Double]] else { throw .failed }
            guard URL(string: origin).map(allowed) == true else { throw .changed }
            if found["missing"] as? Bool == true { throw .notThere }
            return Covers(id: id, origin: origin, size: CGSize(width: width, height: height),
                          rects: rects.filter { $0.count == 4 }.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) })
        }
        let before = try await covers(scrollTo: number)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = view.bounds
        configuration.afterScreenUpdates = true
        guard let image = try? await view.takeSnapshot(configuration: configuration) else { throw .failed }
        let after = try await covers(scrollTo: nil)
        guard before.id == after.id, before.origin == after.origin else { throw .changed }
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil), source.width > 0 else { throw .failed }
        // Wide enough to read ordinary text; larger only costs the agent more.
        let width = min(1280, max(1, Int(view.bounds.width)))
        let height = max(1, Int((Double(source.height) * Double(width) / Double(source.width)).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw .failed }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0.35, alpha: 1)
        // The page's own size is in its points, whatever the zoom. The picture starts where the page does, below the toolbar.
        let scale = Double(width) / before.size.width
        for rect in before.rects + after.rects {
            let covered = CGRect(x: rect.minX * scale, y: Double(height) - rect.maxY * scale, width: rect.width * scale, height: rect.height * scale)
            context.fill(covered.insetBy(dx: -3, dy: -3))
        }
        guard let result = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: result).representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { throw .failed }
        return (data, CGSize(width: width, height: height))
    }

    // MARK: The page

    /// Runs apart from the page's own scripts. Keeps numbered elements in its world, never in the page.
    static let script = #"""
    const agent = globalThis.orivAgent ??= {id: crypto.randomUUID?.() ?? String(Math.random()), next: 0, numbers: new WeakMap(), items: new Map()};
    const secretWords = /pass.?(word|code|phrase|wd)|\bpwd|card.?(num|no\b)|\bcc.?(num|exp|csc|cvc)|\bcvv|\bcvc|\bcsc\b|security.?code|one.?time|\botp|\btotp|\bpin\b|verification.?code|auth.?code|\b2fa|\bmfa|\bssn\b|\biban\b/i;
    const clean = (text, limit) => {
        // Twenty times what's kept leaves room for the spaces a page is laid out with.
        const line = (text ?? '').slice(0, limit * 20).replace(/[\s\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]+/g, ' ').trim();
        return line.length > limit ? line.slice(0, limit) + '…' : line;
    };
    // Only Oriv writes ⟦ and ⟧ in what an agent reads, so a page's own words can't pass for a control.
    const plain = text => text.replace(/[⟦⟧]/g, '');
    const quoted = (text, limit) => '"' + plain(clean(text, limit)).replace(/"/g, "'") + '"';
    const titleOf = () => plain(clean(document.title, 300));
    // A label's own words. A field inside it holds what the person typed, not what it's called.
    const wordsOf = node => {
        if (!node) return '';
        if (node.nodeType === 3) return node.data;
        if (node.nodeType !== 1 || /^(textarea|input|select|script|style|template|noscript)$/.test(node.localName) || node.isContentEditable) return '';
        return [...node.childNodes].map(wordsOf).join('');
    };
    const labelOf = element => {
        const by = element.getAttribute('aria-labelledby');
        const named = by && by.split(/\s+/).map(id => wordsOf(element.getRootNode().getElementById?.(id))).join(' ');
        return clean(named, 120) || clean(element.getAttribute('aria-label'), 120) || clean([...(element.labels ?? [])].map(wordsOf).join(' '), 120)
            || clean(element.getAttribute('placeholder'), 120) || clean(element.getAttribute('title'), 120);
    };
    const isField = element => /^(input|textarea|select)$/.test(element.localName);
    const isSecret = element => {
        if (!isField(element)) return false;
        const type = (element.getAttribute('type') ?? '').toLowerCase();
        if (element.type === 'password' || type === 'password') return true;
        if (/^(checkbox|radio|submit|button|reset|image|file|range|color)$/.test(type)) return false;
        const fill = (element.getAttribute('autocomplete') ?? '').toLowerCase();
        if (/(^|\s)(cc-|one-time-code|current-password|new-password)/.test(fill)) return true;
        const words = [element.name, element.id, labelOf(element)].join(' ').replace(/([a-z])([A-Z])/g, '$1 $2').replace(/[_-]+/g, ' ');
        return secretWords.test(words);
    };
    const sameOrigin = frame => {
        try {
            // Until another site's page arrives, its frame holds an empty document of this one.
            const from = frame.src || frame.data;
            if (from && /^https?:/.test(from) && !frame.hasAttribute('srcdoc') && new URL(from).origin !== self.origin) return null;
            const inner = frame.contentDocument;
            return inner?.documentElement && inner.defaultView?.origin === self.origin ? inner : null;
        } catch { return null; }
    };

    function read(firstNumber, forAssistant) {
        agent.next = Math.max(agent.next, firstNumber);
        const started = performance.now(), limit = 200000;
        let lines = [], text = '', total = 0, visited = 0, partial = false, prefix = '';
        const flush = () => {
            const line = text.replace(/[ \t\n\r\f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]+/g, ' ').trim();
            text = '';
            if (!line) return;
            lines.push(prefix + line); total += line.length; prefix = '';
        };
        const number = element => {
            let known = agent.numbers.get(element);
            if (!known) { known = agent.next++; agent.numbers.set(element, known); }
            agent.items.set(known, new WeakRef(element));
            return known;
        };
        const mark = (element, words) => { if (forAssistant) { text += ` ${words} `; return; } text += ` ⟦${number(element)} ${words}⟧ `; };
        // Whether an element shows nothing at all, so neither does anything inside it.
        const isGone = (element, style) => {
            if (style.display === 'none' || style.contentVisibility === 'hidden' || Number(style.opacity) < 0.05) return true;
            if (/^inset\((4[5-9]|[5-9]\d|100)(\.\d+)?%/.test(style.clipPath)) return true;
            const floats = style.position === 'absolute' || style.position === 'fixed', clips = style.overflowX !== 'visible' || style.overflowY !== 'visible';
            if (!floats && !clips) return false;
            if (floats && /^rect\((0|1)px,? (0|1)px,? (0|1)px,? (0|1)px\)/.test(style.clip)) return true;
            const box = element.getBoundingClientRect();
            if (clips && style.display !== 'contents' && !/^(html|body)$/.test(element.localName) && (box.width <= 1 || box.height <= 1)) return true;
            const view = element.ownerDocument.defaultView;
            return floats && (box.right + view.scrollX <= 0 || box.bottom + view.scrollY <= 0);
        };
        const showsText = style => {
            if (style.visibility !== 'visible' || parseFloat(style.fontSize) < 2) return false;
            const ink = style.webkitTextFillColor || style.color, alpha = /rgba\(.*,\s*([\d.]+)\)$|\/\s*([\d.]+)\)$/.exec(ink);
            return !alpha || Number(alpha[1] ?? alpha[2]) >= 0.05 || /text/.test(style.webkitBackgroundClip ?? '');
        };
        const childrenOf = element => {
            if (element.shadowRoot) return element.shadowRoot.childNodes;
            if (element.localName === 'slot') { const given = element.assignedNodes({flatten: true}); if (given.length) return given; }
            if (element.localName === 'details' && !element.open) return [...element.children].filter(c => c.localName === 'summary').slice(0, 1);
            return element.childNodes;
        };
        // The words inside a control, on one line and without the controls nested in it.
        const wordsIn = (element, max) => {
            const kept = [lines, text, total, prefix];
            lines = []; text = ''; prefix = '';
            const holder = mark_;
            mark_ = () => {};
            for (const child of childrenOf(element)) visit(child, element);
            flush();
            const words = clean(lines.join(' '), max);
            mark_ = holder;
            [lines, text, total, prefix] = kept;
            return words;
        };
        let mark_ = mark;
        const control = (element, style) => {
            const tag = element.localName, role = (element.getAttribute('role') ?? '').toLowerCase();
            const off = element.disabled || element.getAttribute('aria-disabled') === 'true' ? ' (off)' : '';
            if (tag === 'input') {
                const type = element.type;
                if (type === 'hidden') return true;
                const label = labelOf(element);
                if (/^(submit|button|reset|image)$/.test(type)) mark_(element, `button ${quoted(element.value || element.alt || label || type, 120)}${off}`);
                else if (type === 'checkbox' || type === 'radio') mark_(element, `${type === 'radio' ? 'option' : 'checkbox'} ${quoted(label, 120)} (${element.checked ? 'on' : 'off'})`);
                else if (type === 'file') mark_(element, `file chooser ${quoted(label, 120)}`);
                else mark_(element, `${isSecret(element) ? 'secret field' : type === 'search' ? 'search field' : 'text field'} ${quoted(label, 120)} (${element.value ? 'filled in' : 'empty'})${off}`);
                return true;
            }
            if (tag === 'textarea') { mark_(element, `text field ${quoted(labelOf(element), 120)} (${element.value ? 'filled in' : 'empty'})${off}`); return true; }
            if (tag === 'select') {
                const chosen = isSecret(element) ? '' : [...element.selectedOptions].map(o => o.text).join(', ');
                mark_(element, `choice ${quoted(labelOf(element), 120)}${chosen ? ': ' + quoted(chosen, 80) : ''}${off}`);
                return true;
            }
            const isLink = (tag === 'a' || tag === 'area') && element.hasAttribute('href');
            if (!isLink && tag !== 'button' && tag !== 'summary' && !/^(button|link|tab|menuitem|menuitemcheckbox|menuitemradio|checkbox|radio|switch|option|combobox)$/.test(role)) return false;
            // A clickable card with its own links and buttons is read through to them.
            if (!isLink && !/^(button|summary)$/.test(tag) && element.querySelector('a[href],button,input,select,textarea')) return false;
            const words = wordsIn(element, isLink ? 300 : 120) || (forAssistant ? '' : labelOf(element)) || clean(element.querySelector('img[alt]')?.alt, 120);
            if (style.visibility !== 'visible' && !words) return true;
            if (isLink) {
                const to = destination(element);
                // A picture with no words and nowhere to go tells the agent nothing.
                if (words || to) mark_(element, `link ${quoted(words, 300)}${to ? ' → ' + to : ''}`);
                return true;
            }
            const state = element.getAttribute('aria-checked') ?? element.getAttribute('aria-pressed') ?? element.getAttribute('aria-selected');
            mark_(element, `${/^(tab|checkbox|radio|switch|option|link)$/.test(role) ? role : 'button'} ${quoted(words, 120)}${state === 'true' ? ' (on)' : ''}${off}`);
            return true;
        };
        const destination = element => {
            let to;
            try { to = new URL(element.href, element.baseURI); } catch { return ''; }
            if (to.protocol !== 'http:' && to.protocol !== 'https:') return /^(mailto|tel):$/.test(to.protocol) ? plain(clean(to.href, 100)) : '';
            const query = to.search.length > 80 ? '?…' : to.search;
            const path = (to.pathname.length > 160 ? to.pathname.slice(0, 160) + '…' : to.pathname) + query;
            return plain(clean((to.origin === self.origin ? '' : to.origin) + path + (path.length < 160 && to.hash.length < 40 ? to.hash : ''), 300));
        };
        const visit = (node, parent) => {
            if (partial) return;
            if (++visited > 80000 || total > limit || (visited & 255) === 0 && performance.now() - started > 1500) { partial = true; return; }
            if (node.nodeType === 3) {
                // One piece of text can be as long as a whole book.
                const room = Math.max(0, limit - total - text.length), data = plain(node.data.length > room ? node.data.slice(0, room) : node.data);
                if (!data) { partial ||= node.data.length > room; return; }
                const style = getComputedStyle(parent);
                if (!showsText(style)) return;
                if (/^(pre|break-spaces)/.test(style.whiteSpace) && data.includes('\n')) {
                    data.split('\n').forEach((line, i) => { if (i) flush(); text += line; });
                } else text += data;
                if (node.data.length > room) partial = true;
                return;
            }
            if (node.nodeType !== 1) return;
            const tag = node.localName;
            if (/^(script|style|noscript|template|head|meta|link|svg|canvas|object|embed|video|audio|map|datalist|option)$/.test(tag)) return;
            // A conversation needs neither field state nor text from editable regions.
            if (forAssistant && (isField(node) || node.isContentEditable || /^(textbox|searchbox|combobox|spinbutton)$/.test(node.getAttribute('role')))) return;
            if (tag === 'br') { flush(); return; }
            const style = getComputedStyle(node);
            if (isGone(node, style)) return;
            if (tag === 'img') { const alt = plain(clean(node.alt, 150)); if (alt && style.visibility === 'visible') text += ` (picture: ${alt}) `; return; }
            const isInline = /^(inline|contents|ruby)/.test(style.display);
            if (tag === 'iframe' || tag === 'frame') {
                const inner = sameOrigin(node);
                flush();
                if (inner?.body) visit(inner.body, node);
                else if (node.src) { let host = ''; try { host = new URL(node.src).host; } catch {} if (host) { text = `(part of the page from another site, ${host})`; flush(); } }
                flush();
                return;
            }
            if (!isInline) flush(); else if (style.display !== 'inline') text += ' ';
            if (control(node, style)) { if (!isInline) flush(); else text += ' '; return; }
            if (tag === 'tr' && row(node)) return;
            if (/^h[1-6]$/.test(tag)) prefix = '#'.repeat(Number(tag[1])) + ' ';
            else if (tag === 'li') prefix = '- ';
            if (node.isContentEditable && !node.parentElement?.isContentEditable) mark_(node, `editable text ${quoted(labelOf(node), 120)}`);
            for (const child of childrenOf(node)) visit(child, node);
            if (!isInline) { flush(); prefix = ''; } else if (style.display !== 'inline') text += ' ';
        };
        // A table's row on one line, unless its cells hold whole passages, as in a page laid out with tables.
        const row = element => {
            const cells = [...element.cells ?? []];
            if (!cells.length || element.querySelector('table')) return false;
            const kept = [lines, total];
            const found = cells.map(cell => {
                lines = []; prefix = '';
                visit(cell, element); flush();
                return lines;
            });
            [lines, total] = kept;
            const short = found.every(cell => cell.join(' ').length <= 300);
            const add = short ? [found.map(cell => cell.join(' ')).join(' | ')].filter(line => /[^\s|]/.test(line)) : found.flat();
            for (const line of add) { lines.push(line); total += line.length; }
            return true;
        };
        if (document.body) visit(document.body, document.documentElement);
        flush();
        for (const [known, held] of agent.items) if (!held.deref()?.isConnected) agent.items.delete(known);
        return {origin: self.origin, url: location.href, title: titleOf(), lines, partial, next: agent.next};
    }

    const item = number => { const found = agent.items.get(number)?.deref(); return found?.isConnected ? found : null; };

    function link(number) {
        const found = item(number);
        let url = null;
        try { if (found && /^(a|area)$/.test(found.localName)) url = new URL(found.href, found.baseURI).href; } catch {}
        return {origin: self.origin, url};
    }

    async function covers(number) {
        let missing = false;
        if (number !== null) {
            const found = item(number);
            if (found) {
                found.scrollIntoView({block: 'center', behavior: 'instant'});
                // Pictures below the fold often load only once they're near.
                await new Promise(done => setTimeout(done, 400));
            } else missing = true;
        }
        const rects = [];
        // Turned around or mirrored, which leaves its size the same.
        const isTurned = element => {
            for (let at = element; at; at = at.parentElement ?? at.getRootNode().host) {
                const style = getComputedStyle(at);
                if (style.rotate !== 'none' || style.scale !== 'none') return true;
                if (style.transform === 'none') continue;
                const to = new DOMMatrix(style.transform);
                if (to.a !== 1 || to.b !== 0 || to.c !== 0 || to.d !== 1) return true;
            }
            return false;
        };
        const look = (root, x, y) => {
            const walker = (root.ownerDocument ?? root).createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
            for (let element = walker.currentNode; element; element = walker.nextNode()) {
                if (element.shadowRoot) look(element.shadowRoot, x, y);
                const frame = /^(iframe|frame|object|embed)$/.test(element.localName);
                const typed = /^(input|textarea)$/.test(element.localName) && element.value && !/^(checkbox|radio|submit|button|reset|image|range|color|file)$/.test(element.type);
                if (!frame && !typed && !isSecret(element)) continue;
                const box = element.getBoundingClientRect();
                if (!box.width || !box.height) continue;
                const inner = frame ? sameOrigin(element) : null;
                // A frame drawn at another size or angle is covered whole, since places in it can't be added up.
                const isPlain = inner && !isTurned(element) && Math.abs(box.width - element.offsetWidth) < 1 && Math.abs(box.height - element.offsetHeight) < 1;
                if (isPlain) {
                    const style = getComputedStyle(element);
                    look(inner, x + box.left + element.clientLeft + parseFloat(style.paddingLeft), y + box.top + element.clientTop + parseFloat(style.paddingTop));
                } else rects.push([x + box.left, y + box.top, box.width, box.height]);
            }
        };
        look(document, 0, 0);
        return {id: agent.id, origin: self.origin, width: innerWidth, height: innerHeight, rects, missing};
    }
    """#
}
#endif
