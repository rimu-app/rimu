import Foundation

/// The style prelude that themes the core's documents: a `<style>` defining
/// the CSS custom properties the core's base stylesheet reads (plain-text and
/// Markdown text, blocked-image placeholders, the background of a search match, the links of a simplified mail), inserted right before the
/// document's `</head>`, after the core's CSP and base style. HTML mail's own
/// colours are untouched (the core only themes text in documents without
/// colours of their own). Inline styles are already allowed by the core's
/// CSP, so it stays as it is.
public enum ThemeStyle {
    /// The custom properties and their tokens (the core's contract, see
    /// `crates/rimu-render/src/document.rs`).
    public static let properties: [(name: String, token: ThemeToken)] = [
        ("--rimu-text-primary", .textPrimary),
        ("--rimu-text-secondary", .textSecondary),
        ("--rimu-text-tertiary", .textTertiary),
        ("--rimu-text-accent", .textAccent),
        ("--rimu-bg-inset", .bgInset),
        ("--rimu-border-strong", .borderStrong),
        ("--rimu-icon-facet", .iconFacet),
        ("--rimu-highlight-match", .highlightMatch),
        // Read by `FindScript` only: the outline of the current match.
        ("--rimu-accent", .accentDefault),
    ]

    /// The prelude for a body: the theme's light set, and its dark set under
    /// `prefers-color-scheme: dark`. A body on the paper card uses Arctic's
    /// light set (the Figma paper frame binds its content to Arctic Light).
    ///
    /// - Parameters:
    ///   - theme: The active theme.
    ///   - onPaper: Whether the body sits on the paper card.
    /// - Returns: The `<style>` element.
    public static func style(for theme: Theme, onPaper: Bool) -> String {
        onPaper
            ? style(light: BuiltInThemes.arctic.light, dark: BuiltInThemes.arctic.light)
            : style(light: theme.light, dark: theme.dark)
    }

    /// The prelude for two sets.
    ///
    /// - Parameters:
    ///   - light: The set for the light colour scheme.
    ///   - dark: The set for the dark colour scheme.
    /// - Returns: `<style id="rimu-theme">:root{…}@media (prefers-color-scheme:dark){:root{…}}</style>`.
    public static func style(light: ColorSet, dark: ColorSet) -> String {
        "<style id=\"rimu-theme\">:root{\(declarations(light))}"
            + "@media (prefers-color-scheme:dark){:root{\(declarations(dark))}}</style>"
    }

    /// Insert a prelude before the document's first `</head>` (the core's
    /// own head; the body comes after it). A document without one is returned
    /// unchanged.
    ///
    /// - Parameters:
    ///   - style: The prelude.
    ///   - document: The core's document.
    /// - Returns: The themed document.
    public static func inject(_ style: String, into document: String) -> String {
        guard let head = document.range(of: "</head>") else { return document }
        var themed: String = document
        themed.insert(contentsOf: style, at: head.lowerBound)
        return themed
    }

    /// The declarations of one set.
    ///
    /// - Parameter set: The set.
    /// - Returns: For example `--rimu-text-primary:#15212c;…`.
    private static func declarations(_ set: ColorSet) -> String {
        properties.map { "\($0.name):\(set[$0.token].css);" }.joined()
    }
}
