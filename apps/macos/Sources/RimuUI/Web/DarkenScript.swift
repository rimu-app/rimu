import WebKit

/// Darkens a light-only HTML mail once it has loaded: the app runs this
/// script in a message web view that shows such mail while the active colour
/// set is a dark one (`BodyPaper.treatment` answers `.darkened`).
///
/// Like `LinkHoverScript` it is the app's own script. The message's
/// JavaScript stays off (`allowsContentJavaScript` is false; a script the
/// app evaluates is not page content) and the document's
/// Content-Security-Policy is untouched (the script sets properties through
/// the CSSOM, which the policy does not govern, and inline styles are allowed
/// anyway). It runs in an isolated content world of its own, in the main
/// frame: the page cannot see `rimuDarken` or anything else of it. It loads
/// nothing and posts nothing.
///
/// What it does, in one pass over the document:
///
/// - It reads every element's computed colours first, under the light colour
///   scheme the mail was written for, and only then writes inline
///   `!important` overrides, so no write changes what is read.
/// - Backgrounds: white and light greys go onto a short dark ramp that starts
///   at the pane's colour (white becomes the pane's colour itself, so the
///   pane seems to show through); pale tints become dark tints of the same
///   hue; saturated, mid-tone and dark fills are kept. A small near-black
///   fill on a surface that turned dark (a black button) is raised a little.
/// - Text on a surface that changed: greys flip, colours are lifted only as
///   far as contrast needs, the hue is kept. An element that keeps its own
///   fill, or sits over a background picture or gradient, gets the text
///   colour it had written on it, so text flipped around it cannot leak in.
/// - Borders: light grey lines follow the ramp, dark grey lines on a changed
///   surface become light.
/// - Pictures: transparent artwork with dark grey ink (a black logo) is
///   lifted to light. WebKit lets the script read the pixels of `data:`
///   pictures only, so it lifts those itself on a canvas. `rimu-cid:` and
///   remote pictures taint a canvas: the script only names them as
///   candidates (`Summary.candidates`), the app lifts them natively
///   (`ImageLifter`, `ImageLift`) and puts the result in with `setLifted`.
/// - The app's own elements (blocked-image placeholders, search matches)
///   are left alone: they follow the theme already.
/// - Last, the page gets the pane's colour under its own background
///   (`PageBackground`) and the root is switched to `color-scheme: dark`.
@MainActor
public enum DarkenScript {
    /// The isolated content world the script runs in.
    public static let world: WKContentWorld = WKContentWorld.world(name: "app.rimu.darken")

    /// What one run changed.
    public struct Summary: Equatable, Sendable {
        /// Backgrounds remapped.
        public let backgrounds: Int
        /// Text colours remapped.
        public let texts: Int
        /// Border sides remapped.
        public let borders: Int
        /// `data:` pictures the script lifted itself.
        public let images: Int
        /// Pictures the app may lift natively (at most `ImageLifter.maxCandidates`).
        public let candidates: [Candidate]
        /// Elements whose own text colour was written on them to keep it.
        public let pinned: Int

        /// Read the summary object the script returns.
        ///
        /// - Parameter value: The evaluation's result.
        /// - Returns: The summary, or `nil` when the value is not one.
        public init?(value: Any) {
            guard let fields = value as? [String: Any],
                let backgrounds = fields["backgrounds"] as? Int, let texts = fields["texts"] as? Int,
                let borders = fields["borders"] as? Int, let images = fields["images"] as? Int,
                let pinned = fields["pinned"] as? Int
            else { return nil }
            self.backgrounds = backgrounds
            self.texts = texts
            self.borders = borders
            self.images = images
            self.pinned = pinned
            let listed: [Any] = fields["candidates"] as? [Any] ?? []
            self.candidates = listed.compactMap { item in
                guard let fields = item as? [String: Any], let index = fields["index"] as? Int,
                    let source = fields["src"] as? String
                else { return nil }
                return Candidate(index: index, source: source)
            }
        }
    }

    /// A picture the script found on a darkened surface and could not read
    /// itself: loaded, drawn at least 24 × 24 CSS px, at most 4 megapixels,
    /// not a `data:` picture and not a `.jpg`/`.jpeg` address.
    public struct Candidate: Equatable, Sendable {
        /// Its place in the script's list (what `setLifted` takes).
        public let index: Int
        /// Its address as the page has it.
        public let source: String

        /// Make a candidate.
        ///
        /// - Parameters:
        ///   - index: Its place in the script's list.
        ///   - source: Its address.
        public init(index: Int, source: String) {
            self.index = index
            self.source = source
        }
    }

    /// The script's source: defines `rimuDarken(options)` in the world's
    /// global scope. `options.pane` is the pane's colour as `[r, g, b]`
    /// (0...255). It returns the summary and
    /// keeps the candidate pictures in the world's `rimuLiftTargets`;
    /// `rimuSetLifted(index, url)` then replaces one, if it still shows the
    /// address it had, keeping the density a `srcset` gave it.
    static let source: String = #"""
        (function (global) {
          'use strict';

          // ---- colour maths -------------------------------------------------------
          function toLinear(c) { c /= 255; return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); }
          function fromLinear(c) { return c <= 0.0031308 ? 12.92 * c : 1.055 * Math.pow(c, 1 / 2.4) - 0.055; }
          function rgbToOklch(rgb) {
            var r = toLinear(rgb[0]), g = toLinear(rgb[1]), b = toLinear(rgb[2]);
            var l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
            var m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
            var s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
            var L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
            var A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
            var B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
            return [L, Math.sqrt(A * A + B * B), Math.atan2(B, A)];
          }
          function oklchToLinear(lch) {
            var A = lch[1] * Math.cos(lch[2]), B = lch[1] * Math.sin(lch[2]);
            var l = Math.pow(lch[0] + 0.3963377774 * A + 0.2158037573 * B, 3);
            var m = Math.pow(lch[0] - 0.1055613458 * A - 0.0638541728 * B, 3);
            var s = Math.pow(lch[0] - 0.0894841775 * A - 1.2914855480 * B, 3);
            return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s];
          }
          // OKLCH -> sRGB bytes; chroma is reduced until the colour fits the gamut.
          function oklchToRgb(lch) {
            var c = lch[1], lin;
            for (var i = 0; i < 24; i++) {
              lin = oklchToLinear([lch[0], c, lch[2]]);
              if (lin[0] >= -0.0005 && lin[0] <= 1.0005 && lin[1] >= -0.0005 && lin[1] <= 1.0005 && lin[2] >= -0.0005 && lin[2] <= 1.0005) break;
              c *= 0.9;
            }
            return lin.map(function (v) { return Math.round(255 * Math.min(1, Math.max(0, fromLinear(Math.min(1, Math.max(0, v)))))); });
          }
          function luminance(rgb) { return 0.2126 * toLinear(rgb[0]) + 0.7152 * toLinear(rgb[1]) + 0.0722 * toLinear(rgb[2]); }
          function contrast(a, b) { var x = luminance(a), y = luminance(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); }
          var pixel = \#(PageBackground.pixelFunction);
          // Computed colour string -> [r, g, b, alpha] or null.
          function parse(value) {
            if (!value) return null;
            var m = /^rgba?\(([^)]+)\)$/.exec(value);
            if (m) {
              var p = m[1].split(/[\s,\/]+/).filter(Boolean).map(parseFloat);
              return [p[0], p[1], p[2], p.length > 3 ? p[3] : 1];
            }
            // Any other form (`oklch(…)`, `color(…)`): as WebKit paints it.
            var q = pixel(value);
            return [q[0], q[1], q[2], q[3] / 255];
          }
          function css(rgb, alpha) {
            return alpha < 1 ? 'rgba(' + rgb[0] + ',' + rgb[1] + ',' + rgb[2] + ',' + alpha + ')' : 'rgb(' + rgb[0] + ',' + rgb[1] + ',' + rgb[2] + ')';
          }

          // ---- the mapping --------------------------------------------------------
          var NEUTRAL = 0.05;          // chroma below this is "grey" for text and lines
          var TINT = 0.012;            // a pale fill with at least this chroma is a tinted box, not a grey
          // Background: light greys run onto a short dark ramp that starts at the
          // pane's colour and keeps its tint (white becomes the pane's colour);
          // a pale tint (a light green "paid" note, a pale yellow notice) becomes a
          // dark tint of its own hue that stands 0.08 to 0.12 of lightness above the
          // dark surface it lies on (`underL`), with enough chroma to read as its
          // colour; saturated, mid-tone and dark fills are kept.
          function mapBackground(rgb, pane, raiseBlack, underL) {
            var lch = rgbToOklch(rgb), paneL = pane[0];
            if (lch[0] >= 0.82 && lch[1] >= TINT && lch[1] < 0.12) {
              var base = underL < 0.5 ? underL : paneL;
              return oklchToRgb([base + 0.08 + Math.min(0.04, (1 - lch[0]) * 0.4), Math.min(0.08, Math.max(0.04, lch[1] * 2)), lch[2]]);
            }
            // Greys: white is the pane's colour; a light grey panel (#f4f4f4 beside
            // white) keeps a visible step above it; mid greys end at most 0.2 above.
            if (lch[0] >= 0.55 && lch[1] < NEUTRAL) {
              var step = lch[0] >= 0.86 ? 1 - lch[0] : 0.14 + (0.86 - lch[0]) * 0.19;
              return oklchToRgb([paneL + step, pane[1], pane[2]]);
            }
            // A small near-black fill on a surface that turned dark (a black button) is
            // raised a little so its edge stays visible.
            if (raiseBlack && lch[1] < NEUTRAL && lch[0] < paneL + 0.08) return oklchToRgb([paneL + 0.13, lch[1], lch[2]]);
            return null;
          }
          // Text on a background that changed: greys flip, colours are lifted only as
          // far as contrast needs. Hue is kept.
          function mapText(rgb, oldBg, newBg) {
            var was = contrast(rgb, oldBg), target = Math.min(was, Math.max(4.5, was * 0.6));
            var lch = rgbToOklch(rgb), bgL = rgbToOklch(newBg)[0], up = bgL < 0.5;
            var candidate = rgb;
            if (lch[1] < NEUTRAL && up && lch[0] < 0.6) {
              lch = [0.93 - lch[0] * 0.5, lch[1], lch[2]];
              candidate = oklchToRgb(lch);
            }
            if (contrast(candidate, newBg) >= target) return candidate === rgb ? null : candidate;
            for (var i = 0; i < 50; i++) {
              lch = [lch[0] + (up ? 0.02 : -0.02), lch[1], lch[2]];
              if (lch[0] > 1 || lch[0] < 0) break;
              candidate = oklchToRgb(lch);
              if (contrast(candidate, newBg) >= target) break;
            }
            return candidate;
          }
          function mapBorder(rgb, paneL, onChanged) {
            var lch = rgbToOklch(rgb);
            if (lch[1] >= NEUTRAL) return null;
            if (lch[0] >= 0.55) return oklchToRgb([paneL + 0.1 + (1 - lch[0]) * 0.45, lch[1], lch[2]]);
            if (onChanged && lch[0] < 0.45) return oklchToRgb([0.78 - lch[0] * 0.4, lch[1], lch[2]]);
            return null;
          }

          // ---- images: lift dark greys of transparent artwork ---------------------
          function liftImage(img) {
            try {
              var w = img.naturalWidth, h = img.naturalHeight;
              if (!w || !h || w * h > 4e6) return false;
              var canvas = document.createElement('canvas'); canvas.width = w; canvas.height = h;
              var ctx = canvas.getContext('2d'); ctx.drawImage(img, 0, 0);
              var data = ctx.getImageData(0, 0, w, h), d = data.data, n = w * h, clear = 0, opaque = 0, dark = 0, i;
              var step = Math.max(1, Math.floor(n / 20000)) * 4;
              for (i = 0; i < d.length; i += step) {
                if (d[i + 3] < 128) { clear++; continue; }
                opaque++;
                var mx = Math.max(d[i], d[i + 1], d[i + 2]), mn = Math.min(d[i], d[i + 1], d[i + 2]);
                if ((mx + mn) / 2 < 90 && mx - mn < 60) dark++;
              }
              if (!opaque || clear / (clear + opaque) <= 0.05 || dark / opaque < 0.05) return false;
              for (i = 0; i < d.length; i += 4) {
                if (!d[i + 3]) continue;
                var hi = Math.max(d[i], d[i + 1], d[i + 2]), lo = Math.min(d[i], d[i + 1], d[i + 2]);
                var weight = Math.min(1, Math.max(0, (110 - (hi + lo) / 2) / 40)) * Math.min(1, Math.max(0, (70 - (hi - lo)) / 30));
                if (!weight) continue;
                var shift = weight * (255 - (hi + lo)) * 0.92;
                d[i] = Math.min(255, d[i] + shift); d[i + 1] = Math.min(255, d[i + 1] + shift); d[i + 2] = Math.min(255, d[i + 2] + shift);
              }
              ctx.putImageData(data, 0, 0);
              img.removeAttribute('srcset');
              img.src = canvas.toDataURL('image/png');
              return true;
            } catch (error) { return false; }      // cross-origin pixels are not readable
          }

          // ---- the pass -----------------------------------------------------------
          // The app's own elements follow the theme already.
          var APP_OWNED = '.rimu-blocked, mark.rimu-match, details[data-rimu-level] > summary';
          var MAX_CANDIDATES = \#(ImageLifter.maxCandidates);
          // A picture the app may lift natively: one the canvas cannot read.
          function isCandidate(img, src) {
            try {
              if (!img.naturalWidth || !img.naturalHeight || img.naturalWidth * img.naturalHeight > 4e6) return false;
              var box = img.getBoundingClientRect();
              if (box.width < 24 || box.height < 24) return false;
              return !/\.jpe?g$/i.test(new URL(src, document.baseURI).pathname);
            } catch (error) { return false; }
          }
          function hasPicture(style) { return style.backgroundImage && style.backgroundImage !== 'none'; }
          function hasOwnText(el) {
            for (var n = el.firstChild; n; n = n.nextSibling) {
              if (n.nodeType === 3 && /\S/.test(n.nodeValue)) return true;
              // A search match takes its text colour from here.
              if (n.nodeType === 1 && n.matches('mark.rimu-match')) return true;
            }
            return false;
          }
          function rimuDarken(options) {
            var pane = (options && options.pane) || [30, 30, 30];
            var paneLch = rgbToOklch(pane), paneL = paneLch[0];
            var root = document.documentElement;
            var all = [root].concat(Array.prototype.slice.call(document.body ? document.body.querySelectorAll('*') : []));
            if (document.body && all.indexOf(document.body) < 0) all.splice(1, 0, document.body);
            var info = new Map(), writes = [], targets = [];
            var summary = { backgrounds: 0, texts: 0, borders: 0, images: 0, pinned: 0, candidates: [] };
            // The mail was written for a light page: read its colours under that
            // scheme, whatever the window's appearance makes the defaults.
            root.style.setProperty('color-scheme', 'light', 'important');
            // Read everything first: later writes must not change what is read.
            all.forEach(function (el) {
              var parent = el.parentElement ? info.get(el.parentElement) : null;
              if (parent && el.closest(APP_OWNED)) { info.set(el, parent); return; }
              var style = getComputedStyle(el);
              var bg = parse(style.backgroundColor), picture = hasPicture(style);
              var own = bg && bg[3] > 0.5 ? bg.slice(0, 3) : null;
              var small = false;
              if (own && parent && parent.changed) {
                var box = el.getBoundingClientRect();
                small = box.height <= 120 && box.width <= 0.6 * root.clientWidth;   // button-sized, not a page section
              }
              var underL = parent ? rgbToOklch(parent.newBg)[0] : paneL;
              var mapped = own && !picture ? mapBackground(own, paneLch, small, underL) : null;
              var entry = {
                // Colours of the surface behind this element's content, before and after.
                oldBg: own || (parent ? parent.oldBg : [255, 255, 255]),
                newBg: own ? (mapped || own) : (parent ? parent.newBg : pane),
                // Text over a picture or gradient was designed for it: leave it.
                frozen: picture || (!own && parent ? parent.frozen : false)
              };
              if (!own && !parent) entry.changed = true; else entry.changed = own ? !!mapped : parent.changed;
              if (own && mapped) entry.oldBg = own;
              info.set(el, entry);
              if (mapped) { writes.push([el, 'background-color', css(mapped, bg[3])]); summary.backgrounds++; }
              // Where the surface stops changing, the text colour is written down, so
              // a colour flipped further up (or the dark scheme's default) is not inherited.
              if (parent && ((!entry.changed && parent.changed) || (entry.frozen && !parent.frozen))) {
                writes.push([el, 'color', style.color]); summary.pinned++;
              }
              if (entry.frozen) return;
              if (entry.changed && (hasOwnText(el) || el.tagName === 'INPUT' || el.tagName === 'LI')) {
                var color = parse(style.color);
                if (color) {
                  var text = mapText(color.slice(0, 3), entry.oldBg, entry.newBg);
                  if (text) { writes.push([el, 'color', css(text, color[3])]); summary.texts++; }
                }
              }
              ['Top', 'Right', 'Bottom', 'Left'].forEach(function (side) {
                if (style['border' + side + 'Style'] === 'none' || parseFloat(style['border' + side + 'Width']) === 0) return;
                var border = parse(style['border' + side + 'Color']);
                if (!border || border[3] === 0) return;
                var around = parent || entry;
                var line = mapBorder(border.slice(0, 3), paneL, around.changed);
                if (line) { writes.push([el, 'border-' + side.toLowerCase() + '-color', css(line, border[3])]); summary.borders++; }
              });
              if (el.tagName === 'IMG' && entry.changed && el.complete) {
                var src = el.currentSrc || el.src || '';
                if (/^data:/i.test(src)) { if (liftImage(el)) summary.images++; }
                else if (targets.length < MAX_CANDIDATES && isCandidate(el, src)) targets.push({ el: el, src: src });
              }
            });
            // A mail's own `transition: color 0.2s` would fade every override in from
            // the light colours (and never finish in a view that is not drawn yet).
            writes.forEach(function (w) { w[0].style.setProperty('transition', 'none', 'important'); });
            writes.forEach(function (w) { w[0].style.setProperty(w[1], w[2], 'important'); });
            (\#(PageBackground.paintFunction))(css(pane, 1), root, document.body);
            root.style.setProperty('color-scheme', 'dark', 'important');
            global.rimuLiftTargets = targets;
            summary.candidates = targets.map(function (t, index) { return { index: index, src: t.src }; });
            return summary;
          }
          // Put a natively lifted picture in place of a candidate that still shows
          // the address it had. The new picture has the same pixels; where the old
          // one came from a srcset with a density (a 2x logo), the new one is given
          // the same density, so it is drawn at the same size.
          function rimuSetLifted(index, url) {
            var target = (global.rimuLiftTargets || [])[index];
            if (!target || (target.el.currentSrc || target.el.src) !== target.src) return false;
            var el = target.el, width = el.naturalWidth, probe = new Image();
            probe.onload = function () {
              if ((el.currentSrc || el.src) !== target.src) return;
              var density = width ? probe.naturalWidth / width : 1;
              if (Math.abs(density - 1) < 0.01) el.removeAttribute('srcset'); else el.srcset = url + ' ' + density + 'x';
              el.removeAttribute('sizes');
              el.src = url;
            };
            probe.src = url;
            return true;
          }
          global.rimuDarken = rimuDarken;
          global.rimuSetLifted = rimuSetLifted;
        })(globalThis);
        """#

    /// The call that darkens the loaded document onto a pane colour.
    ///
    /// - Parameter pane: The colour of the surface the body is drawn on.
    /// - Returns: The JavaScript expression, for example
    ///   `rimuDarken({pane:[15,23,32]})`.
    static func call(pane: ThemeColor) -> String {
        "rimuDarken({pane:[\(pane.red),\(pane.green),\(pane.blue)]})"
    }

    /// Put a natively lifted picture in place of a candidate of the last run.
    ///
    /// - Parameters:
    ///   - index: The candidate's index.
    ///   - dataURL: The lifted picture as a `data:image/png;base64,…` URL.
    ///   - webView: The web view the candidates came from.
    /// - Returns: Whether the picture is being replaced (`false` when the
    ///   document or the picture changed meanwhile, or the URL is not such a
    ///   `data:` URL). The new picture shows once the page has decoded it.
    @discardableResult
    public static func setLifted(index: Int, dataURL: String, in webView: WKWebView) async -> Bool {
        let prefix: String = "data:image/png;base64,"
        guard dataURL.hasPrefix(prefix),
            dataURL.dropFirst(prefix.count).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) })
        else { return false }
        let script: String = "typeof rimuSetLifted === 'function' && rimuSetLifted(\(index), \"\(dataURL)\")"
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            webView.evaluateJavaScript(script, in: nil, in: world) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value as? Bool ?? false)
                case .failure:
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// Darken the document a web view has finished loading.
    ///
    /// - Parameters:
    ///   - webView: A message web view whose document finished loading.
    ///   - pane: The colour of the surface the body is drawn on.
    /// - Returns: What changed, or `nil` when the script could not run (the
    ///   document then stays as it was).
    @discardableResult
    public static func run(in webView: WKWebView, pane: ThemeColor) async -> Summary? {
        await evaluate(source + "\n" + call(pane: pane), in: webView)
    }

    /// Darken the document a web view shows, unless the script ran in it
    /// before: each document has a world of its own, so one that came after
    /// the script ran does not have it.
    ///
    /// - Parameters:
    ///   - webView: A message web view whose document finished loading.
    ///   - pane: The colour of the surface the body is drawn on.
    /// - Returns: What changed, or `nil` when the script had run or could not.
    static func runIfMissing(in webView: WKWebView, pane: ThemeColor) async -> Summary? {
        await evaluate("if (typeof rimuDarken !== 'function') {\n" + source + "\n" + call(pane: pane) + "\n}", in: webView)
    }

    /// Evaluate a script that ends in a run's summary.
    ///
    /// - Parameters:
    ///   - script: The script.
    ///   - webView: The web view to run it in.
    /// - Returns: The summary, or `nil` when the script gave none or failed.
    private static func evaluate(_ script: String, in webView: WKWebView) async -> Summary? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Summary?, Never>) in
            webView.evaluateJavaScript(script, in: nil, in: world) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: Summary(value: value))
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
