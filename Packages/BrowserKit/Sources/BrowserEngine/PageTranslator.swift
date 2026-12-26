import BrowserCore
import Foundation
import NaturalLanguage
import Observation
import Translation
import WebKit

/// A sentence or paragraph from a page, in the pieces its links and emphasis split it into.
struct TranslationBlock: Equatable, Sendable {
    let id: Int
    let parts: [String]
}
/// Some translated text, and the piece of the original it belongs to.
struct TranslatedRun: Equatable, Sendable {
    let part: Int
    let text: String
}

/// Translates a page in place, on this device. What's on screen comes first and the rest follows as
/// it's scrolled to. The original text stays with the page, so going back needs no reload.
@MainActor @Observable
public final class PageTranslator {
    public enum State: Equatable, Sendable {
        /// Finding out what the page is written in and whether that can be translated.
        case checking
        /// Apple has the language, but it isn't on this device yet.
        case needsDownload
        case downloading
        case translating
        /// Everything on screen is translated.
        case translated
        case failed(String)
    }
    /// One answer for each block, in the same order.
    typealias Translate = @Sendable ([TranslationBlock]) async throws -> [[TranslatedRun]]
    typealias MakeTranslate = @MainActor (Locale.Language, Locale.Language) async -> Translate?

    public private(set) var state = State.checking
    public private(set) var source: Locale.Language?
    public let target: Locale.Language
    /// The person can put the controls away and go on reading.
    public var showsBar: Bool

    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var known: [[String]: [TranslatedRun]] = [:]
    @ObservationIgnored private let makeTranslate: MakeTranslate?
    @ObservationIgnored private var restoresFirst: Bool
    /// Set for a page that is translated only because the last one on its site was.
    @ObservationIgnored var onSkip: (() -> Void)?
    static let world = WKContentWorld.world(name: "OrivTranslation")

    init(webView: WKWebView, target: Locale.Language = PageTranslator.preferredTarget(),
         showsBar: Bool = true, restoresFirst: Bool = false, translate: MakeTranslate? = nil) {
        self.webView = webView
        self.target = target
        self.showsBar = showsBar
        self.restoresFirst = restoresFirst
        makeTranslate = translate
        work = Task { @MainActor [weak self] in await self?.run() }
    }

    /// The first language the person reads.
    public static func preferredTarget(_ languages: [String] = Locale.preferredLanguages) -> Locale.Language {
        Locale.Language(identifier: languages.first ?? "en")
    }
    /// Its everyday name. Only Chinese needs its writing system too.
    public static func name(of language: Locale.Language) -> String {
        guard let code = language.languageCode?.identifier else { return language.minimalIdentifier }
        let script = code == "zh" ? Locale.Language(identifier: language.maximalIdentifier).script.map { "-" + $0.identifier } ?? "" : ""
        return Locale.current.localizedString(forIdentifier: code + script) ?? language.minimalIdentifier
    }
    @concurrent private nonisolated static func supported() async -> [Locale.Language] { await LanguageAvailability().supportedLanguages }
    /// Every language a page can be translated into, by name, one of each.
    public static func targets() async -> [Locale.Language] {
        var seen: Set<String> = []
        return await supported().filter { seen.insert(name(of: $0)).inserted }
            .sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
    }
    /// The language of a page the person may not read, when it can be translated into one they do.
    static func foreignLanguage(in webView: WKWebView, target: Locale.Language, preferred: [String] = Locale.preferredLanguages) async -> Locale.Language? {
        guard var sample = try? await call("sample", [:], in: webView) as? [String: Any] else { return nil }
        if sample["source"] is String {
            // Back to a page that was left translated.
            do {
                _ = try await call("stop", ["restore": true], in: webView)
                guard let original = try await call("sample", [:], in: webView) as? [String: Any],
                      original["source"] == nil else { return nil }
                sample = original
            } catch { return nil }
        }
        let text = sample["text"] as? String ?? "", declared = sample["lang"] as? String
        guard let language = await Task.detached(priority: .utility, operation: { Self.language(of: text, declared: declared) }).value,
              !preferred.contains(where: { Locale.Language(identifier: $0).languageCode == language.languageCode }),
              language.languageCode != target.languageCode, await status(from: language, to: target) != .unsupported else { return nil }
        return language
    }

    /// Goes on once the language has arrived, which can be a while after the person agreed to it.
    public func downloadStarted() {
        guard webView != nil, state == .needsDownload, let source else { return }
        state = .downloading
        work = Task { @MainActor [weak self] in
            for _ in 0..<300 {
                guard let self, !Task.isCancelled else { return }
                if await self.isReady(from: source) { await self.run(); return }
                try? await Task.sleep(for: .seconds(2))
            }
            if !Task.isCancelled { self?.state = .needsDownload }
        }
    }
    private func isReady(from source: Locale.Language) async -> Bool {
        if let makeTranslate { return await makeTranslate(source, target) != nil }
        return await Self.status(from: source, to: target) == .installed
    }
    /// Stops here and leaves the page as it is.
    func detach() {
        work?.cancel(); work = nil; known = [:]
        // The page may be holding its answer until it's scrolled, and that would keep it alive.
        guard let webView else { return }
        self.webView = nil
        Task { @MainActor in _ = try? await Self.call("rest", [:], in: webView) }
    }
    /// Stops and brings back the original text.
    func restore() {
        let view = webView
        detach()
        guard let webView = view else { return }
        Task { @MainActor in _ = try? await Self.call("stop", ["restore": true], in: webView) }
    }

    /// Nothing to translate on a page the person didn't ask about is no error to show.
    private func fail(_ message: String) {
        if let onSkip { onSkip() } else { state = .failed(message) }
    }
    private func run() async {
        guard let webView else { return }
        if restoresFirst {
            _ = try? await Self.call("stop", ["restore": true], in: webView)
            guard !Task.isCancelled else { return }
            restoresFirst = false
        }
        if source == nil {
            let sample = try? await Self.call("sample", [:], in: webView) as? [String: Any]
            guard !Task.isCancelled else { return }
            // A page returned to may still be translated, and then its text says nothing about its own language.
            source = (sample?["source"] as? String).map(Locale.Language.init(identifier:))
                ?? Self.language(of: sample?["text"] as? String ?? "", declared: sample?["lang"] as? String)
        }
        guard let source else { fail("Oriv couldn’t tell what language this page is in."); return }
        guard Self.name(of: source) != Self.name(of: target) else {
            fail("This page is already in \(Self.name(of: target))."); return
        }
        let translate: Translate
        if let makeTranslate {
            guard let made = await makeTranslate(source, target) else { state = .needsDownload; return }
            translate = made
        } else {
            let status = await Self.status(from: source, to: target)
            guard !Task.isCancelled else { return }
            switch status {
            case .unsupported: fail("\(Self.name(of: source)) to \(Self.name(of: target)) isn’t available on this device."); return
            case .supported: state = .needsDownload; return
            default: translate = await Self.appleTranslate(from: source, to: target)
            }
        }
        guard !Task.isCancelled else { return }
        state = .translating
        var failures = 0, worked = false
        while !Task.isCancelled {
            // Ready work comes back at once. Otherwise the page answers when a scroll or a change brings more.
            let next = try? await Self.call("next", ["wait": state == .translated, "language": target.minimalIdentifier, "source": source.minimalIdentifier], in: webView) as? [String: Any]
            guard !Task.isCancelled else { return }
            guard let batch = next?["blocks"] as? [[String: Any]] else { state = .failed(Self.stopped); return }
            let blocks = batch.compactMap { block in
                (block["id"] as? Int).flatMap { id in (block["parts"] as? [String]).map { TranslationBlock(id: id, parts: $0) } }
            }
            guard !blocks.isEmpty else {
                if failures > 0, !worked { state = .failed(Self.stopped); return }
                if state != .translated { state = .translated }
                continue
            }
            if state != .translating { state = .translating }
            let new = blocks.filter { known[$0.parts] == nil }
            if known.count >= 2_000 { known = known.filter { entry in blocks.contains { $0.parts == entry.key } } }
            // When a group fails, each text gets its own try, so one odd paragraph doesn't cost the others.
            for group in new.count > 1 ? [new] + new.map({ [$0] }) : [new] where !group.isEmpty && group.contains(where: { known[$0.parts] == nil }) {
                do {
                    let answers = try await translate(group)
                    guard !Task.isCancelled else { return }
                    // An empty reply would replace the original paragraph with a blank one.
                    guard answers.count == group.count, answers.allSatisfy({ runs in
                        runs.contains { $0.text.contains { !$0.isWhitespace } }
                    }) else { throw PageTranslator.Failure.emptyAnswer }
                    for (block, runs) in zip(group, answers) { known[block.parts] = runs }
                    failures = 0; worked = true
                } catch { if group.count == 1 { failures += 1 } }
                guard !Task.isCancelled else { return }
                // Several in a row mean the translator itself has stopped.
                if failures >= 3 { state = .failed(Self.stopped); return }
            }
            let done = blocks.compactMap { block -> [String: Any]? in
                known[block.parts].map { ["id": block.id, "runs": $0.map { ["part": $0.part, "text": $0.text] as [String: Any] }] }
            }
            if !done.isEmpty {
                do { _ = try await Self.call("apply", ["done": done], in: webView) }
                catch {
                    if !Task.isCancelled { state = .failed(Self.stopped) }
                    return
                }
            }
        }
    }
    private enum Failure: Error { case emptyAnswer }
    private static let stopped = "Translation stopped. Try again in a moment."

    private static func call(_ action: String, _ values: [String: Any], in webView: WKWebView) async throws -> Any? {
        var arguments: [String: Any] = ["action": action, "done": [Any](), "wait": false, "restore": false, "language": "", "source": ""]
        arguments.merge(values) { $1 }
        return try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: world)
    }

    // MARK: Languages

    /// What the text itself says, or what the page says about itself when there's too little to go on.
    nonisolated static func language(of text: String, declared: String?) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let best = recognizer.languageHypotheses(withMaximum: 1).first, best.key != .undetermined, best.value > 0.6, text.count >= 20 {
            return Locale.Language(identifier: best.key.rawValue)
        }
        guard let declared = declared?.trimmingCharacters(in: .whitespaces), declared.count >= 2, declared.count <= 35 else { return nil }
        let language = Locale.Language(identifier: declared)
        return language.languageCode?.isISOLanguage == true ? language : nil
    }

    static func status(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status {
        let usual = await LanguageAvailability().status(from: source, to: target)
        guard usual != .installed, #available(macOS 26.4, iOS 26.4, *) else { return usual }
        let fast = await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: target)
        return fast == .installed || usual == .unsupported ? fast : usual
    }

    /// Uses the quicker translator where it's downloaded, because a page is a lot of text.
    private static func appleTranslate(from source: Locale.Language, to target: Locale.Language) async -> Translate {
        if #available(macOS 26.4, iOS 26.4, *) {
            let fast = await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: target) == .installed
            let translator = AppleTranslator(TranslationSession(installedSource: source, target: target, preferredStrategy: fast ? .lowLatency : .highFidelity))
            return { try await translator.answers($0) { try await translator.rich($0) } }
        }
        let translator = AppleTranslator(TranslationSession(installedSource: source, target: target))
        return { try await translator.answers($0) { try await translator.plain($0) } }
    }

    /// Each piece carries a private mark through the translation, so its link stays on the right words.
    @available(macOS 26.4, iOS 26.4, *)
    nonisolated static func marked(_ parts: [String]) -> AttributedString {
        parts.enumerated().reduce(into: AttributedString()) { text, part in
            var piece = AttributedString(part.element)
            piece.link = URL(string: "oriv-part:\(part.offset)")
            text += piece
        }
    }
    @available(macOS 26.4, iOS 26.4, *)
    nonisolated static func runs(in text: AttributedString, parts: Int) -> [TranslatedRun] {
        var runs: [TranslatedRun] = []
        for run in text.runs {
            let mark = run.link.flatMap { $0.scheme == "oriv-part" ? Int($0.absoluteString.dropFirst(10)) : nil }
            let part = mark.flatMap { (0..<parts).contains($0) ? $0 : nil } ?? runs.last?.part ?? 0
            let words = String(text[run.range].characters)
            if let last = runs.last, last.part == part { runs[runs.count - 1] = TranslatedRun(part: part, text: last.text + words) }
            else { runs.append(TranslatedRun(part: part, text: words)) }
        }
        return runs
    }

    // MARK: The page

    private static let script = #"""
    const state = globalThis.orivTranslation ??= { blocks: new Map(), seen: new WeakMap(), home: new WeakMap(), queue: [], next: 1, dirty: true, wake: null, watcher: null, lang: null, source: null, changed: false, asked: false, cost: 0 };
    const skipped = 'script,style,noscript,template,textarea,input,select,code,pre,kbd,samp,svg,math,iframe,[translate=no],.notranslate,[contenteditable]:not([contenteditable=false])';
    const wake = () => { const go = state.wake; state.wake = null; go?.(); };
    const inline = e => { const d = getComputedStyle(e).display; return d === 'inline' || d === 'contents'; };

    if (action === 'sample') {
        if (state.source) {
            // Whatever was asked for but never arrived is asked for again.
            state.queue = [...state.blocks].filter(([, b]) => !b.before).map(([id]) => id);
            return { source: state.source };
        }
        let text = '';
        const walker = document.createTreeWalker(document.querySelector('main,article') ?? document.body ?? document.documentElement, NodeFilter.SHOW_TEXT);
        for (let n, seen = 0; (n = walker.nextNode()) && text.length < 1500 && seen < 4000; seen++) {
            const words = n.data.trim();
            if (words.length > 3 && !n.parentElement?.closest(skipped)) text += words + ' ';
        }
        return { text: text.slice(0, 1500), lang: document.documentElement.lang || document.querySelector('meta[http-equiv=content-language i]')?.content || null };
    }

    // A translated block is kept while its text or ours is on the page. What a site took away holds its own
    // block, through `home`, so it can still go back if the site shows it again, and leaves memory with it.
    // A block still waiting goes as soon as any of its text changes or moves elsewhere, and is then looked at afresh.
    const isCurrent = b => b.before
        ? b.nodes.some(n => n.isConnected && state.home.get(n) === b) || b.added?.some(n => n.isConnected)
        : b.nodes.every(n => b.holder.isConnected && b.holder.contains(n) && state.seen.get(n) === n.data);
    const tidy = () => {
        for (const [id, b] of state.blocks) {
            if (isCurrent(b)) continue;
            state.blocks.delete(id);
            if (b.before) state.away = true;
            if (!b.before) b.nodes.forEach(n => state.seen.delete(n));
        }
    };

    // Text that belongs together: everything in one paragraph, up to a line break or a block inside it.
    const scan = () => {
        state.dirty = false;
        tidy();
        let group = null, holder = null;
        const finish = () => {
            if (group && /\p{L}/u.test(group.map(n => n.data).join(''))) {
                const id = state.next++, b = { id, holder, nodes: group };
                state.blocks.set(id, b);
                state.queue.push(id);
                for (const n of group) { state.seen.set(n, n.data); state.home.set(n, b); }
            }
            group = null; holder = null;
        };
        const holders = new Map();
        const holderOf = e => {
            if (!holders.has(e)) holders.set(e, inline(e) && e.parentElement ? holderOf(e.parentElement) : e);
            return holders.get(e);
        };
        const walker = document.createTreeWalker(document.body ?? document.documentElement, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, {
            acceptNode: n => n.nodeType === 1 && n.matches(skipped) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT });
        for (let n; (n = walker.nextNode());) {
            if (n.nodeType === 1) { if (n.localName === 'br' || (group && !inline(n))) finish(); continue; }
            if (state.seen.get(n) === n.data) {
                const b = state.home.get(n);
                if (b) state.blocks.set(b.id, b);
                finish(); continue;
            }
            const h = holderOf(n.parentElement);
            if (h !== holder) finish();
            if (!group && !n.data.trim()) continue;
            holder = h; (group ??= []).push(n);
        }
        finish();
    };
    const box = b => { const r = document.createRange(); r.setStartBefore(b.nodes[0]); r.setEndAfter(b.nodes.at(-1)); return r.getBoundingClientRect(); };

    if (action === 'next') {
        if (!state.watcher) {
            state.source = source;
            state.lang ??= document.documentElement.getAttribute('lang') ?? '';
            document.documentElement.lang = language;
            state.watcher = new MutationObserver(() => { state.dirty = true; state.changed = true; wake(); });
            state.watcher.observe(document.documentElement, { childList: true, characterData: true, subtree: true });
            state.scroll = () => wake();
            addEventListener('scroll', state.scroll, { passive: true, capture: true });
            addEventListener('resize', state.scroll, { passive: true });
        }
        const find = () => {
            if (state.dirty) { const start = performance.now(); scan(); state.cost = performance.now() - start; }
            const near = [];
            state.queue = state.queue.filter(id => state.blocks.has(id));
            for (const id of state.queue) {
                const r = box(state.blocks.get(id));
                if (!r.width && !r.height) continue;
                // On screen first, then up to one screen further so scrolling meets translated text.
                const away = r.bottom < 0 ? -r.bottom : r.top > innerHeight ? r.top - innerHeight : 0;
                if (away > innerHeight) continue;
                // What the page is about comes before its menus.
                const aside = b => b.aside ??= b.holder.closest('nav,footer,aside,header,[role=navigation]') ? 1 : 0;
                near.push([id, (away ? 1e6 + away : Math.max(0, r.top)) + aside(state.blocks.get(id)) * 5e5]);
            }
            near.sort((a, b) => a[1] - b[1]);
            // Each request takes a while however short it is, so plain texts share one. Text in pieces goes alone.
            const chosen = [];
            for (let i = 0, length = 0; i < near.length && chosen.length < 10; i++) {
                const nodes = state.blocks.get(near[i][0]).nodes;
                if (!i) chosen.push(near[i][0]);
                if (nodes.length > 1) { if (!i) break; continue; }
                length += nodes[0].data.length;
                if (i && length > (state.asked ? 500 : 150)) break;
                if (i) chosen.push(near[i][0]);
            }
            // The first group is small, so something changes soon.
            state.asked ||= chosen.length > 0;
            return chosen;
        };
        let ids = find();
        if (!ids.length && wait) {
            await new Promise(done => { state.wake = done; });
            // Several changes or scroll steps arrive together; look once. A page that keeps changing is looked at less.
            await new Promise(done => setTimeout(done, state.changed ? Math.max(200, state.cost * 20) : 60));
            state.changed = false;
            ids = find();
        }
        state.queue = state.queue.filter(q => !ids.includes(q));
        return { blocks: ids.map(id => ({ id, parts: state.blocks.get(id).nodes.map(n => n.data.replace(/\s+/g, ' ')) })) };
    }

    const quietly = change => {
        change();
        // Our own changes aren't new text.
        state.watcher?.takeRecords();
    };

    const apply = ({ id, runs }) => {
        const b = state.blocks.get(id);
        if (!b || b.before || !isCurrent(b)) { state.dirty = true; return; }
        const texts = b.nodes.map(() => '');
        const inOrder = runs.every((r, i) => !i || r.part >= runs[i - 1].part);
        for (const r of runs) texts[r.part] += r.text;
        const top = n => { while (n.parentNode !== b.holder) n = n.parentNode; return n; };
        const tops = b.nodes.map(top);
        // Words that moved past a link or a bold word take it along. That needs every child to be plain
        // text or to hold one piece; anything richer keeps its order.
        const movable = !inOrder && new Set(tops).size === tops.length;
        const first = b.nodes[0].data.match(/^\s*/)[0], last = b.nodes.at(-1).data.match(/\s*$/)[0];
        b.before = b.nodes.map(n => n.data);
        quietly(() => {
            const set = (n, text) => { n.data = text; state.seen.set(n, text); };
            if (!movable) {
                texts[0] = first + texts[0].trimStart(); texts[texts.length - 1] = texts.at(-1).trimEnd() + last;
                b.nodes.forEach((n, i) => set(n, texts[i]));
                return;
            }
            b.order = [...b.holder.childNodes]; b.added = [];
            const end = document.createTextNode(last);
            tops.at(-1).after(end); b.added.push(end); state.seen.set(end, last);
            const used = new Set();
            b.nodes.forEach(n => set(n, ''));
            runs.forEach((r, i) => {
                const text = i ? r.text : first + r.text.trimStart(), part = tops[r.part];
                let piece;
                if (part.nodeType === 3) piece = document.createTextNode(text);
                else if (!used.has(r.part)) { set(b.nodes[r.part], text); piece = part; }
                else {
                    // A link's words can end up in two places. The second is a plain copy of the link.
                    piece = part.cloneNode(true); piece.removeAttribute('id');
                    const inside = document.createTreeWalker(piece, NodeFilter.SHOW_TEXT).nextNode();
                    if (inside) inside.data = text;
                }
                used.add(r.part);
                if (piece !== part) b.added.push(piece);
                const w = document.createTreeWalker(piece, NodeFilter.SHOW_TEXT);
                for (let n = piece.nodeType === 3 ? piece : w.nextNode(); n; n = w.nextNode()) state.seen.set(n, n.data);
                b.holder.insertBefore(piece, end);
            });
        });
    };
    if (action === 'apply') done.forEach(apply);

    if (action === 'rest') wake();
    if (action === 'stop') {
        state.watcher?.disconnect();
        if (state.scroll) { removeEventListener('scroll', state.scroll, { capture: true }); removeEventListener('resize', state.scroll); }
        wake();
        if (restore) {
            // Something translated may have come back since the last look.
            if (state.source && state.dirty && document.documentElement) scan();
            const undo = b => {
                if (!b.before) return;
                b.added?.forEach(n => n.remove());
                // Text the site has changed since belongs to a later block.
                b.nodes.forEach((n, i) => { if (state.home.get(n) === b && state.seen.get(n) === n.data) n.data = b.before[i]; });
                b.order?.forEach(n => { if (n.parentNode === b.holder) b.holder.appendChild(n); });
                b.before = null;
            };
            [...state.blocks.values()].sort((a, b) => b.id - a.id).forEach(undo);
            // What the site holds on to right now goes back when it's shown again.
            if (state.away) new MutationObserver(records => {
                for (const record of records) for (const added of record.addedNodes) {
                    const w = document.createTreeWalker(added, NodeFilter.SHOW_TEXT);
                    for (let n = added.nodeType === 3 ? added : w.nextNode(); n; n = w.nextNode()) if (state.home.has(n)) undo(state.home.get(n));
                }
            }).observe(document.documentElement, { childList: true, subtree: true });
            if (state.lang !== null) { if (state.lang) document.documentElement.lang = state.lang; else document.documentElement.removeAttribute('lang'); }
        }
        delete globalThis.orivTranslation;
    }
    return null;
    """#
}

/// Apple's translator, asked for one block at a time.
private final class AppleTranslator: @unchecked Sendable {
    private let session: TranslationSession
    init(_ session: sending TranslationSession) { self.session = session }

    /// Plain texts go together as lines. When they don't come back as the same number of lines, each goes alone.
    func answers(_ blocks: [TranslationBlock], one: (TranslationBlock) async throws -> [TranslatedRun]) async throws -> [[TranslatedRun]] {
        if blocks.count > 1, blocks.allSatisfy({ $0.parts.count == 1 }) {
            let answer = try await session.translate(blocks.map { $0.parts[0].trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
            let lines = answer.targetText.split(whereSeparator: \.isNewline).filter { $0.contains { !$0.isWhitespace } }
            if lines.count == blocks.count { return lines.map { [TranslatedRun(part: 0, text: String($0))] } }
        }
        var answers: [[TranslatedRun]] = []
        for block in blocks { answers.append(try await one(block)) }
        return answers
    }

    @available(macOS 26.4, iOS 26.4, *)
    func rich(_ block: TranslationBlock) async throws -> [TranslatedRun] {
        guard block.parts.count > 1 else { return try await plain(block) }
        let answer = try await session.translate(PageTranslator.marked(block.parts))
        return answer.attributedTargetText.map { PageTranslator.runs(in: $0, parts: block.parts.count) } ?? [TranslatedRun(part: 0, text: answer.targetText)]
    }
    /// Without marks, each piece is translated by itself so links keep their own words.
    func plain(_ block: TranslationBlock) async throws -> [TranslatedRun] {
        var runs: [TranslatedRun] = []
        for (index, part) in block.parts.enumerated() {
            guard part.contains(where: \.isLetter) else { runs.append(TranslatedRun(part: index, text: part)); continue }
            let answer = try await session.translate(part.trimmingCharacters(in: .whitespaces))
            runs.append(TranslatedRun(part: index, text: (part.first == " " ? " " : "") + answer.targetText + (part.last == " " ? " " : "")))
        }
        return runs
    }
}
