/// Finds a page's main text, for the reading view and for summaries. Runs apart from the page's own
/// scripts, in one go, so the page can't change halfway, and it changes nothing in the page.
enum PageText {
    /// `collectText()` gives the blocks of the main text in order, each as `[element, text]`. Words in links and
    /// emphasis stay in their paragraph. A note beside the text of an article, such as a warning, is part of it. Line breaks are newlines, and only preformatted text keeps its own spaces.
    static let script = #"""
    const excluded = 'script,style,noscript,template,input,textarea,select,button,form,[contenteditable]:not([contenteditable="false"]),[hidden],[aria-hidden="true"],iframe,nav,aside:not(article aside),footer,header:not(main header,article header),svg,canvas,rt,rp,[role="navigation"],[role="dialog"],[role="alertdialog"]';
    const styles = new Map();
    const style = element => {
        let known = styles.get(element);
        if (!known) { const s = getComputedStyle(element); known = [s.display, s.visibility, s.whiteSpace, s.position, s.cssFloat]; styles.set(element, known); }
        return known;
    };
    const leadsElsewhere = link => !!link && /^https?:$/.test(link.protocol) && link.href.split('#')[0] !== location.href.split('#')[0];
    const mainArticle = () => {
        const articles = [...document.querySelectorAll('article')].filter(e => e.getClientRects().length).map(e => [e, e.textContent.length]);
        const [longest, length] = articles.reduce((a, b) => b[1] > a[1] ? b : a, [null, 0]);
        // A page with many short articles is a list, and its first item isn't the page.
        if (length <= articles.reduce((sum, a) => sum + a[1], 0) / 2) return null;
        if (length > 1200) return longest;
        // A short one counts when its heading doesn't lead to the real story.
        const heading = longest.querySelector('h1,h2,h3,h4');
        return length > 400 && heading && !leadsElsewhere(heading.closest('a[href]') ?? heading.querySelector('a[href]')) ? longest : null;
    };
    const collectText = () => {
        const article = mainArticle(), root = article ?? document.querySelector('main') ?? document.body;
        const found = [];
        if (!root) return {root, article, found, partial: false};
        const isAway = element => /^(absolute|fixed)$/.test(style(element)[3]);
        // A first letter that floats, or a hidden word in a link, is still part of its sentence.
        const isInline = element => /^(inline|contents|ruby)/.test(style(element)[0])
            || /^(A|ABBR|B|EM|I|MARK|SMALL|SPAN|STRONG|SUB|SUP)$/.test(element.tagName) && (isAway(element) || style(element)[4] !== 'none');
        // Words meant only for screen readers are squeezed into a single point.
        const isSqueezed = element => { if (!isAway(element)) return false; const r = element.getBoundingClientRect(); return r.width <= 1 || r.height <= 1; };
        const blockOf = element => {
            while (element !== root && element.parentElement && isInline(element)) element = element.parentElement;
            return element;
        };
        // Inline pieces with a shape of their own, such as a label, are set apart by their look.
        const pieceOf = element => {
            while (element !== root && element.parentElement && /^(inline|contents|ruby.*)$/.test(style(element)[0])) element = element.parentElement;
            return element;
        };
        const isKept = element => /^(pre|pre-wrap|break-spaces)\b/.test(style(element)[2]);
        const unspaced = /[\p{sc=Han}\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Thai}\p{sc=Lao}\p{sc=Khmer}\p{sc=Myanmar}]/u;
        const wordEnd = /[\p{L}\p{M}\p{N}]$/u, wordStart = /^[\p{L}\p{N}]/u, firstLetter = /^\P{L}*\p{L}$/u;
        let visited = 0, partial = false, block = null, line = null, piece = null, text = '';
        const finish = () => {
            if (text.trim()) found.push([block, text]);
            text = '';
        };
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
        let node;
        while ((node = walker.nextNode())) {
            if (node.nodeType === 1) {
                if (!text || node.closest(excluded)) continue;
                if (node.nodeName === 'BR') { if (style(node)[0] !== 'none') text += '\n'; }
                // Something of its own in the middle, such as a picture or a line, ends the paragraph.
                else if (style(node)[0] !== 'none' && !isInline(node) && !node.closest('pre')) finish();
                continue;
            }
            if (++visited > 18000) { partial = true; break; }
            const parent = node.parentElement;
            if (!parent || !node.data.trim() && !text && !isKept(parent) || parent.closest(excluded)) continue;
            if (style(parent)[1] === 'hidden' || !parent.getClientRects().length || isSqueezed(parent)) continue;
            const nearest = blockOf(parent), own = parent.closest('pre') ?? nearest;
            if (own !== block) { if (block) finish(); block = own; }
            // Each line of code can be a block inside its listing.
            else if (nearest !== line && text && !text.endsWith('\n')) text += '\n';
            line = nearest;
            const words = isKept(parent) ? node.data : node.data.replace(/[ \t\r\n\f]+/g, style(parent)[2] === 'pre-line' ? run => run.includes('\n') ? '\n' : ' ' : ' ');
            const now = pieceOf(parent);
            if (now !== piece && wordEnd.test(text) && wordStart.test(words) && !unspaced.test(text.slice(-1) + words[0]) && !firstLetter.test(text)) text += ' ';
            piece = now;
            text += words;
        }
        if (block) finish();
        return {root, article, found, partial};
    };
    """#
}
