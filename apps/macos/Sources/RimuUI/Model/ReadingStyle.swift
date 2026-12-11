import Foundation
import Observation

/// The reader's font and text size for mail (Settings › Reading), as the
/// style prelude that reaches the core's documents: a `<style>` defining
/// `--rimu-font` and `--rimu-font-size`, which the core's base stylesheet
/// reads for the body text (see `crates/rimu-render/src/document.rs`). It is
/// inserted right before the document's `</head>`, like `ThemeStyle`, after
/// the core's base style and before the mail's own styles, so mail that
/// sets a font of its own keeps it; `pre` and `code` stay monospaced.
public struct ReadingStyle: Equatable, Hashable, Sendable {
    /// The system font at 15 px: what the core's stylesheet does by itself.
    public static let standard: ReadingStyle = ReadingStyle(fontFamily: nil, textSize: ReadingSettings.defaultTextSize)

    /// The font family; `nil` is the system font.
    public let fontFamily: String?
    /// The text size in CSS pixels (points on screen).
    public let textSize: Int

    /// Make a style.
    ///
    /// - Parameters:
    ///   - fontFamily: The font family; `nil` is the system font.
    ///   - textSize: The text size in CSS pixels.
    public init(fontFamily: String?, textSize: Int) {
        self.fontFamily = fontFamily
        self.textSize = textSize
    }

    /// The CSS `font-family` list for the chosen family, ending in the
    /// system font so a family the page cannot use still gives readable
    /// text; `nil` for the system font.
    ///
    /// "New York" is the system's serif, which pages reach as `ui-serif`.
    /// Characters that could end the declaration or the style element are
    /// left out of the name.
    public var fontStack: String? {
        guard let fontFamily else {
            return nil
        }
        if fontFamily == ReadingSettings.serifFamily {
            return "ui-serif,\"New York\",serif"
        }
        let unsafe: Set<Character> = ["\"", "\\", "<", ">", ";", "{", "}", "\n", "\r"]
        let name: String = String(fontFamily.filter { !unsafe.contains($0) })
        return name.isEmpty ? nil : "\"\(name)\",-apple-system,system-ui,sans-serif"
    }

    /// The prelude: `<style id="rimu-reading">:root{…}</style>`, or nothing
    /// for the standard style, so a document is then exactly the core's.
    public var style: String {
        var declarations: String = ""
        if let fontStack {
            declarations += "--rimu-font:\(fontStack);"
        }
        if textSize != ReadingSettings.defaultTextSize {
            declarations += "--rimu-font-size:\(textSize)px;"
        }
        return declarations.isEmpty ? "" : "<style id=\"rimu-reading\">:root{\(declarations)}</style>"
    }
}

/// The reading style every message body is drawn with, like `ActiveTheme`
/// for colours: `ReadingSettings` applies its font and size here, and each
/// `MessageWebView` reads it when it is built, so a change reloads the
/// bodies on screen.
@Observable
public final class ActiveReadingStyle: @unchecked Sendable {
    /// The app's instance. Changed on the main thread only.
    public static let shared: ActiveReadingStyle = ActiveReadingStyle()

    /// The style in use.
    public private(set) var style: ReadingStyle = .standard

    /// Start with the standard style.
    init() {}

    /// Make a style the one in use; does nothing when it already is.
    ///
    /// - Parameter newStyle: The style.
    @MainActor
    public func apply(_ newStyle: ReadingStyle) {
        guard newStyle != style else { return }
        style = newStyle
    }
}
