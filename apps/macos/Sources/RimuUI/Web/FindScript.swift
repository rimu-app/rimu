import WebKit

/// Finds words in the document a message web view shows and marks them.
///
/// Like `LinkHoverScript` and `DarkenScript` it runs in an isolated content
/// world of its own, in the main frame; the message's JavaScript stays off
/// and the Content-Security-Policy is untouched. Each match is wrapped in
/// `<mark class="rimu-match">`, the element the core marks a search's words
/// with, in the same highlight; the current one also has an outline. The
/// marks take no room (their padding is taken back by a margin), so the
/// text and the measured height stay where they were. While words are being
/// found the core's own marks are not drawn, so only what is counted is
/// marked. `end` takes everything back.
///
/// What counts as a match: letters whatever their case and accents, any run
/// of spaces and line breaks as one space, across elements inside a
/// paragraph but not from one paragraph to the next. Text nobody sees (a
/// hidden preheader) does not count; text in a folded quote does, and the
/// quote is opened when its match becomes the current one.
@MainActor
enum FindScript {
    /// The isolated content world the script runs in.
    static let world: WKContentWorld = WKContentWorld.world(name: "app.rimu.find")
    /// The most matches marked and counted in one document.
    static let maxMatches: Int = 5_000

    /// Where a match lies.
    struct Place: Equatable {
        /// Its rectangle in the document, in CSS pixels.
        let rect: CGRect
        /// Whether a folded quote was opened to show it.
        let openedQuote: Bool

        /// Make a place.
        ///
        /// - Parameters:
        ///   - rect: The match's rectangle.
        ///   - openedQuote: Whether a folded quote was opened.
        init(rect: CGRect, openedQuote: Bool) {
            self.rect = rect
            self.openedQuote = openedQuote
        }

        /// Read what the script returned.
        ///
        /// - Parameter value: `[x, y, width, height, opened]`, or anything else.
        /// - Returns: `nil` when it is not that, or not finite.
        init?(value: Any?) {
            guard let numbers = value as? [NSNumber], numbers.count == 5 else {
                return nil
            }
            let values: [Double] = numbers.map(\.doubleValue)
            guard values.allSatisfy(\.isFinite) else {
                return nil
            }
            self.init(
                rect: CGRect(x: values[0], y: values[1], width: values[2], height: values[3]), openedQuote: values[4] != 0)
        }
    }

    /// Mark every match of some words, in place of those marked before.
    ///
    /// - Parameters:
    ///   - query: The words; blank ones mark nothing.
    ///   - webView: A message web view whose document has loaded.
    /// - Returns: How many matches there are (at most `maxMatches`).
    static func search(for query: String, in webView: WKWebView) async -> Int {
        let value: Any? = await call("return rimuFind.search(query, limit)", ["query": query, "limit": maxMatches], in: webView)
        return max(0, (value as? NSNumber)?.intValue ?? 0)
    }

    /// Make one match the current one, opening the folded quote it is in.
    ///
    /// - Parameters:
    ///   - index: The match, counted from 0; `nil` leaves none current.
    ///   - webView: The web view.
    /// - Returns: Where it lies, or `nil` when there is no such match.
    static func show(_ index: Int?, in webView: WKWebView) async -> Place? {
        Place(value: await call("return rimuFind.show(index)", ["index": index ?? -1], in: webView))
    }

    /// Take the marks away and show the core's own again.
    ///
    /// - Parameter webView: The web view.
    static func end(in webView: WKWebView) async {
        _ = await call("rimuFind.end(); return 0", [:], in: webView)
    }

    /// Run a call with the script in place (it installs itself once per document).
    ///
    /// - Parameters:
    ///   - body: The call.
    ///   - arguments: Its arguments, passed as values and never as source.
    ///   - webView: The web view.
    /// - Returns: What it returned, or `nil` when it could not run.
    private static func call(_ body: String, _ arguments: [String: Any], in webView: WKWebView) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(source + "\n" + body, arguments: arguments, in: nil, contentWorld: world)
        } catch {
            // The document went away meanwhile, or the content process ended: nothing is marked.
            return nil
        }
    }

    /// The script's source.
    static let source: String = #"""
        if (!globalThis.rimuFind) {
          globalThis.rimuFind = (() => {
            "use strict";
            const OWN = "mark[data-rimu-find]";
            const SKIPPED = "script, style, noscript, template, textarea, select, title, svg, math, iframe, object, "
              + ".rimu-blocked, details[data-rimu-level] > summary";
            const QUOTE = "details[data-rimu-level]";
            // Soft hyphens and zero-width characters are not part of a word.
            const IGNORED = /[\u00ad\u200b-\u200d\u2060\ufeff]/;
            const SPACE = /\s/;
            let matches = [];
            let current = -1;

            // A character as it is compared: small, without its accents (й is a letter of its own).
            const fold = (character) => {
              if (SPACE.test(character)) { return " "; }
              if (IGNORED.test(character)) { return ""; }
              const small = character.toLowerCase();
              if (small <= "\u007f" || small === "й") { return small; }
              return small.normalize("NFD").replace(/[\u0300-\u036f]/g, "").normalize("NFC");
            };

            const foldedQuery = (query) => {
              let result = "";
              for (const character of query.normalize("NFC")) {
                const folded = fold(character);
                if (folded !== " " || !result.endsWith(" ")) { result += folded; }
              }
              return result;
            };

            // Whether an element and those around it are drawn.
            const makeIsShown = () => {
              const known = new Map();
              const drawn = (element, inFolded) => {
                const style = getComputedStyle(element);
                if (style.display === "none" || Number(style.opacity) === 0) { return false; }
                if (inFolded || style.display === "inline" || style.display === "contents") { return true; }
                const clips = style.overflowX !== "visible" || style.overflowY !== "visible";
                return !(clips && (element.clientHeight === 0 || element.clientWidth === 0));
              };
              const state = (element) => {
                if (!element || element === document.documentElement) { return { shown: true, folded: false }; }
                const before = known.get(element);
                if (before) { return before; }
                const outer = state(element.parentElement);
                const result = {
                  shown: outer.shown && drawn(element, outer.folded),
                  folded: outer.folded || (element.matches(QUOTE) && !element.open),
                };
                known.set(element, result);
                return result;
              };
              return (element) => {
                if (!state(element).shown) { return false; }
                const style = getComputedStyle(element);
                return style.visibility === "visible" && parseFloat(style.fontSize) >= 2;
              };
            };

            // The document's text as it is compared, with where each character comes from.
            const collect = () => {
              const isShown = makeIsShown();
              const nodes = [];
              const from = [];
              const start = [];
              const end = [];
              let text = "";
              const add = (string, node, first, last) => {
                text += string;
                for (let i = 0; i < string.length; i += 1) { from.push(node); start.push(first); end.push(last); }
              };
              const endParagraph = () => { if (text !== "" && !text.endsWith("\n")) { add("\n", -1, 0, 0); } };
              const takeText = (node) => {
                if (node.data === "" || !isShown(node.parentElement)) { return; }
                const index = nodes.push(node) - 1;
                let offset = 0;
                for (const character of node.data) {
                  const next = offset + character.length;
                  const folded = fold(character);
                  if (folded === " ") {
                    if (!text.endsWith(" ")) { add(" ", index, offset, next); }
                  } else if (folded !== "") {
                    add(folded, index, offset, next);
                  } else if (from.length > 0 && from[from.length - 1] === index && !text.endsWith(" ")) {
                    // An accent written after its letter belongs to it.
                    end[end.length - 1] = next;
                  }
                  offset = next;
                }
              };
              const walk = (parent) => {
                for (let node = parent.firstChild; node; node = node.nextSibling) {
                  if (node.nodeType === 3) { takeText(node); continue; }
                  if (node.nodeType !== 1 || node.matches(SKIPPED)) { continue; }
                  if (node.localName === "br") { if (!text.endsWith(" ")) { add(" ", -1, 0, 0); } continue; }
                  const display = getComputedStyle(node).display;
                  const inline = display.startsWith("inline") || display === "contents" || display.startsWith("ruby");
                  if (!inline) { endParagraph(); }
                  walk(node);
                  if (!inline) { endParagraph(); }
                }
              };
              if (document.body) { walk(document.body); }
              return { nodes, from, start, end, text };
            };

            const unwrap = (element) => {
              const parent = element.parentNode;
              if (!parent) { return null; }
              while (element.firstChild) { parent.insertBefore(element.firstChild, element); }
              parent.removeChild(element);
              return parent;
            };

            const clear = () => {
              const parents = new Set();
              for (const element of document.querySelectorAll(OWN + ", span[data-rimu-find-text]")) {
                const parent = unwrap(element);
                if (parent) { parents.add(parent); }
              }
              for (const parent of parents) { parent.normalize(); }
              matches = [];
              current = -1;
            };

            const set = (element, properties) => {
              for (const name of Object.keys(properties)) { element.style.setProperty(name, properties[name], "important"); }
            };

            const showCoreMarks = (shown) => {
              for (const mark of document.querySelectorAll("mark.rimu-match:not([data-rimu-find])")) {
                if (shown) { mark.style.removeProperty("background"); } else { set(mark, { background: "transparent" }); }
              }
            };

            const makeMark = () => {
              const mark = document.createElement("mark");
              mark.className = "rimu-match";
              mark.dataset.rimuFind = "";
              set(mark, {
                background: "var(--rimu-highlight-match, #c5ecdd)", color: "inherit", padding: "1px 2px", margin: "0 -2px",
                border: "0", "border-radius": "3px", font: "inherit",
              });
              return mark;
            };

            // Wrap parts of one text node, given from its first to its last.
            const wrap = (node, parts) => {
              const parent = node.parentElement;
              if (/flex|grid/.test(getComputedStyle(parent).display)) {
                // Each piece would become an item of its own: they stay one.
                const whole = document.createElement("span");
                whole.dataset.rimuFindText = "";
                parent.replaceChild(whole, node);
                whole.appendChild(node);
              }
              for (let i = parts.length - 1; i >= 0; i -= 1) {
                const part = parts[i];
                if (part.end < node.data.length) { node.splitText(part.end); }
                const piece = part.start > 0 ? node.splitText(part.start) : node;
                const mark = makeMark();
                piece.parentNode.insertBefore(mark, piece);
                mark.appendChild(piece);
                matches[part.match].unshift(mark);
              }
            };

            const search = (query, limit) => {
              clear();
              const wanted = foldedQuery(query);
              if (wanted.trim() === "") { showCoreMarks(true); return 0; }
              showCoreMarks(false);
              const { nodes, from, start, end, text } = collect();
              const parts = nodes.map(() => []);
              let at = text.indexOf(wanted);
              while (at !== -1 && matches.length < limit) {
                const match = matches.push([]) - 1;
                for (let i = at; i < at + wanted.length; i += 1) {
                  if (from[i] === -1) { continue; }
                  const known = parts[from[i]];
                  const last = known[known.length - 1];
                  if (last && last.match === match) {
                    last.end = end[i];
                  } else {
                    known.push({ match, start: last ? Math.max(start[i], last.end) : start[i], end: end[i] });
                  }
                }
                at = text.indexOf(wanted, at + wanted.length);
              }
              for (let i = nodes.length - 1; i >= 0; i -= 1) {
                if (parts[i].length > 0) { wrap(nodes[i], parts[i]); }
              }
              return matches.length;
            };

            const show = (index) => {
              if (matches[current]) {
                for (const mark of matches[current]) { mark.style.removeProperty("outline"); }
              }
              current = index;
              const marks = matches[index];
              if (!marks || marks.length === 0) { return null; }
              for (const mark of marks) { set(mark, { outline: "1.5px solid var(--rimu-accent, #1f7aa3)" }); }
              const folded = [];
              for (let node = marks[0].parentElement; node; node = node.parentElement) {
                if (node.matches(QUOTE) && !node.open) { folded.unshift(node); }
              }
              for (const quote of folded) {
                // Pressed like the reader would, so that the view takes its new height.
                const button = quote.querySelector(":scope > summary");
                if (button) { button.click(); }
              }
              marks[0].scrollIntoView({ block: "nearest", inline: "nearest" });
              // The view is as tall as its document: the pane scrolls, not the page.
              if (document.scrollingElement) { document.scrollingElement.scrollTop = 0; }
              const rect = marks[0].getBoundingClientRect();
              return [rect.left, rect.top, rect.width, rect.height, folded.length > 0 ? 1 : 0];
            };

            const end = () => { clear(); showCoreMarks(true); };

            return { search, show, end };
          })();
        }
        """#
}
