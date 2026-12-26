import AppKit
import WebKit

/// The surface a message body or preview is drawn on.
public enum PageSurface: Equatable, Sendable, CaseIterable {
    /// The reading pane, the Outbox and the compose window's cards (bg/surface).
    case pane
    /// The light paper card, white in every theme (`BodyPaperCard`).
    case paper
    /// The compose preview (bg/window).
    case window

    /// The surface's colour in a colour set.
    ///
    /// - Parameter set: The colour set the surface is drawn with.
    /// - Returns: The colour behind the page.
    public func color(in set: ColorSet) -> ThemeColor {
        switch self {
        case .pane:
            return BodyPaper.paneColor(in: set)
        case .paper:
            return ThemeColor(rgba: 0xFFFF_FFFF)
        case .window:
            return set[.bgWindow]
        }
    }
}

/// The colour of a page in the light and in the dark appearance.
struct PageColor: Equatable {
    /// The colour in the light appearance.
    let light: ThemeColor
    /// The colour in the dark appearance.
    let dark: ThemeColor

    /// The colour as Core Graphics takes it.
    ///
    /// - Parameter appearance: The appearance the page is drawn in.
    /// - Returns: The sRGB colour.
    func cgColor(in appearance: NSAppearance) -> CGColor {
        let color: ThemeColor = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return CGColor(
            srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255,
            alpha: CGFloat(color.alpha) / 255)
    }
}

/// Gives a page the colour of the surface it is drawn on, so that a mail
/// without a background of its own seems to lie on that surface.
///
/// A web view always paints a background, and WebKit has no public way to
/// turn that off in a `WKWebView`. The app names the surface's colour in the
/// document (`style`), and a script of the app, run like `LinkHoverScript` in
/// an isolated world, puts it under the page's own background once the
/// document is parsed. A mail that sets an opaque background keeps it.
@MainActor
public enum PageBackground {
    /// The custom property that holds the surface's colour.
    nonisolated static let property: String = "--rimu-bg-page"

    /// The isolated content world the script runs in.
    public static let world: WKContentWorld = WKContentWorld.world(name: "app.rimu.pageBackground")

    /// A JavaScript function `(...colors) => [r, g, b, a]`: what one pixel is
    /// (0...255) once the CSS colours are painted on it, the first one first.
    /// WebKit reads and paints them, so every form of a colour works.
    nonisolated static let pixelFunction: String = """
        (() => {
          let context = null;
          return (...colors) => {
            context ||= document.createElement("canvas").getContext("2d", { willReadFrequently: true });
            context.clearRect(0, 0, 1, 1);
            for (const color of colors) {
              context.fillStyle = "transparent";
              context.fillStyle = color;
              context.fillRect(0, 0, 1, 1);
            }
            return Array.from(context.getImageData(0, 0, 1, 1).data);
          };
        })()
        """

    /// A JavaScript function `(page, root, body) => void` that puts the CSS
    /// colour `page` under the background of the element whose background
    /// fills the view: the root if it has one, else the body. An opaque
    /// background stays and pictures stay on top. A translucent colour becomes
    /// the opaque one it makes with `page`, still as the background colour:
    /// another layer would need a place in each list of the pictures'
    /// properties. The lowest picture blends with that colour, as WebKit has
    /// it, but not with `page` alone.
    nonisolated static let paintFunction: String = #"""
        (page, root, body) => {
          const pixel = \#(pixelFunction);
          const clear = "rgba(0, 0, 0, 0)";
          const look = (element) => {
            const style = getComputedStyle(element);
            const color = style.backgroundColor;
            // Most pages have no colour: that is told without a canvas.
            const alpha = color === clear ? 0 : pixel(color)[3];
            return { color, alpha, images: style.backgroundImage, blending: style.backgroundBlendMode.split(", ") };
          };
          const count = (images) => {
            let commas = 0, depth = 0, quoted = false;
            for (let at = 0; at < images.length; at++) {
              const sign = images[at];
              if (sign === "\\") { at++; }
              else if (sign === '"') { quoted = !quoted; }
              else if (quoted) { continue; }
              else if (sign === "(") { depth++; }
              else if (sign === ")") { depth--; }
              else if (sign === "," && depth === 0) { commas++; }
            }
            return commas + 1;
          };
          const own = look(root);
          const usesRoot = !body || own.images !== "none" || own.alpha > 0;
          const element = usesRoot ? root : body;
          const { color, alpha, images, blending } = usesRoot ? own : look(body);
          if (!usesRoot && own.color !== clear) {
            // A colour too faint to see would still keep the body's from filling the view.
            root.style.setProperty("background-color", "transparent", "important");
          }
          if (alpha === 255) { return; }
          if (alpha > 0) {
            page = `rgb(${pixel(page, color).slice(0, 3)})`;
          } else if (images !== "none" && blending.some((mode) => mode !== "normal")) {
            const modes = Array.from({ length: count(images) }, (_, at) => blending[at % blending.length]);
            modes[modes.length - 1] = "normal";
            element.style.setProperty("background-blend-mode", modes.join(", "), "important");
          }
          element.style.setProperty("transition", "none", "important");
          element.style.setProperty("background-color", page, "important");
        }
        """#

    /// The script's source. It does nothing in a document that names no
    /// surface colour (one that is darkened: `DarkenScript` paints it), and
    /// looks again when the appearance changes, since a mail may set its
    /// background for one of them only.
    static let source: String = """
        (() => {
          "use strict";
          const paint = \(paintFunction);
          const update = () => {
            const root = document.documentElement;
            const body = document.body;
            const page = getComputedStyle(root).getPropertyValue("\(property)").trim();
            if (!page) { return; }
            for (const element of [root, body]) {
              if (!element) { continue; }
              // Else the page's own colour, read next, would only fade in.
              element.style.setProperty("transition", "none", "important");
              for (const name of ["background-color", "background-blend-mode"]) { element.style.removeProperty(name); }
            }
            paint(page, root, body);
          };
          update();
          matchMedia("(prefers-color-scheme: dark)").addEventListener("change", update);
        })();
        """

    /// Add the script to a configuration's content controller.
    ///
    /// - Parameter configuration: The message web view's configuration, before the web view is made.
    public static func install(into configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
    }

    /// The style element that names the surface's colour for both appearances.
    ///
    /// - Parameters:
    ///   - surface: The surface the page is drawn on.
    ///   - theme: The active theme.
    /// - Returns: The `<style>` element, for the document's head.
    nonisolated public static func style(for surface: PageSurface, theme: Theme) -> String {
        "<style>:root{\(property):\(surface.color(in: theme.light).css)}"
            + "@media (prefers-color-scheme:dark){:root{\(property):\(surface.color(in: theme.dark).css)}}</style>"
    }
}
