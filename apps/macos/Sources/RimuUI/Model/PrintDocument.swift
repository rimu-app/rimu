import Foundation
import RimuCore

/// What a print covers.
public enum PrintScope: Equatable, Sendable {
    /// One message.
    case message
    /// Every message of a conversation, oldest first.
    case conversation
}

/// One message as it goes on paper: its header rows and its rendered body.
public struct PrintedMessage: Equatable, Sendable {
    /// The message, whose inline images the body may reference.
    public var id: UInt64
    /// The senders.
    public var from: [Person]
    /// The To recipients.
    public var to: [Person]
    /// The Cc recipients.
    public var cc: [Person]
    /// The `Date` header as Unix seconds, if any.
    public var date: Int64?
    /// The attachments, named in the header.
    public var attachments: [AttachmentInfo]
    /// The core's rendered document for the body (never with search highlights).
    public var document: String
    /// Whether the document may stand on a page that allows remote images:
    /// it was rendered with them, or surely loads nothing.
    public var remoteLoaded: Bool

    /// Create a message.
    ///
    /// - Parameters:
    ///   - id: The message id.
    ///   - from: The senders.
    ///   - to: The To recipients.
    ///   - cc: The Cc recipients.
    ///   - date: The date as Unix seconds, if any.
    ///   - attachments: The attachments.
    ///   - document: The core's rendered document.
    ///   - remoteLoaded: Whether the document may stand on a page that allows remote images.
    public init(
        id: UInt64, from: [Person], to: [Person], cc: [Person], date: Int64?, attachments: [AttachmentInfo],
        document: String, remoteLoaded: Bool
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.cc = cc
        self.date = date
        self.attachments = attachments
        self.document = document
        self.remoteLoaded = remoteLoaded
    }
}

/// A page ready for the printer.
public struct PrintJob: Equatable, Sendable {
    /// The job's name, which the system offers as the PDF's file name.
    public var title: String
    /// The whole HTML document.
    public var html: String
    /// The printed messages, oldest first: their inline images are served to the page.
    public var messageIDs: [UInt64]

    /// Create a job.
    ///
    /// - Parameters:
    ///   - title: The job's name.
    ///   - html: The HTML document.
    ///   - messageIDs: The printed messages, oldest first.
    public init(title: String, html: String, messageIDs: [UInt64]) {
        self.title = title
        self.html = html
        self.messageIDs = messageIDs
    }
}

/// The parts of a document the core rendered (`rimu-render`'s `wrap_document`).
struct CoreDocumentParts: Equatable {
    /// The Content-Security-Policy text.
    var csp: String
    /// The core's base stylesheet (the text inside `<style id="rimu-base">`).
    var baseStyle: String
    /// Whether the app themes the body text (`<body class="rimu-text">`:
    /// plain text and Markdown), else the mail's own styles decide.
    var isThemed: Bool
    /// Whether the body is the simplified one (`rimu-simple` beside `rimu-text`).
    var isSimplified: Bool
    /// The classes the printed body carries, or `nil` for a mail with its own styles.
    var bodyClass: String? {
        guard isThemed else {
            return nil
        }
        return isSimplified ? "rimu-text rimu-simple" : "rimu-text"
    }
    /// The sanitized body fragment.
    var fragment: String

    /// Take a core document apart.
    ///
    /// - Parameter document: A document from `renderMessage`.
    /// - Returns: Its parts, or `nil` when it is not shaped like the core's documents.
    static func split(_ document: String) -> CoreDocumentParts? {
        let cspOpen: String = "<meta http-equiv=\"Content-Security-Policy\" content=\""
        let styleOpen: String = "<style id=\"rimu-base\">"
        guard let cspStart = document.range(of: cspOpen),
            let cspEnd = document.range(of: "\">", range: cspStart.upperBound..<document.endIndex),
            let styleStart = document.range(of: styleOpen, range: cspEnd.upperBound..<document.endIndex),
            let styleEnd = document.range(of: "</style>", range: styleStart.upperBound..<document.endIndex),
            let headEnd = document.range(of: "</head>", range: styleEnd.upperBound..<document.endIndex),
            let bodyOpen = document.range(of: "<body", range: headEnd.upperBound..<document.endIndex),
            let bodyTagEnd = document.range(of: ">", range: bodyOpen.upperBound..<document.endIndex),
            let bodyClose = document.range(of: "</body>", options: .backwards),
            bodyTagEnd.upperBound <= bodyClose.lowerBound
        else {
            return nil
        }
        let bodyTag: Substring = document[bodyOpen.lowerBound..<bodyTagEnd.upperBound]
        return CoreDocumentParts(
            csp: String(document[cspStart.upperBound..<cspEnd.lowerBound]),
            baseStyle: String(document[styleStart.upperBound..<styleEnd.lowerBound]),
            isThemed: bodyTag.contains("rimu-text"),
            isSimplified: bodyTag.contains("rimu-simple"),
            fragment: String(document[bodyTagEnd.upperBound..<bodyClose.lowerBound])
        )
    }
}

/// Builds the printed page (Figma "20 · Print" 346:43436): always light,
/// black on white, whatever the app's theme.
///
/// One message: the subject, the rows From, To, Cc, Date and Attachments, a
/// thin rule, then the mail as its sender designed it. A conversation: the
/// subject and "N messages" once, then each message under a rule with its own
/// rows.
///
/// The app's own parts sit in shadow roots (declarative, no JavaScript), so
/// the mail's styles cannot restyle them. In a conversation every body sits
/// in a shadow root of its own too, so one mail's styles cannot leak into the
/// next; a selector on `body` then matches nothing, which a single printed
/// message avoids by staying the document's real body.
public enum PrintDocument {
    /// The CSP when nothing remote may load (the core's Block policy).
    static let blockCSP: String = "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:"

    /// The rows' and titles' styles, inside each of the app's shadow roots.
    /// Sizes in points: 17/22 Semibold subject, 10/15 rows with 64-wide grey
    /// labels 8 from the values and 3 between rows, a 1 px #C8C8C8 rule.
    static let chromeStyle: String = """
        :host{all:initial;display:block;print-color-adjust:exact;-webkit-print-color-adjust:exact}\
        *{box-sizing:border-box}\
        .p{font:10pt/15pt -apple-system,system-ui,sans-serif;color:#000;overflow-wrap:anywhere}\
        .subject{font-size:17pt;line-height:22pt;font-weight:600;margin:0}\
        .count{color:#5c5c5c;margin-top:2pt}\
        .rows{margin-top:14pt}\
        .row{display:flex;gap:8pt;margin-top:3pt}\
        .row:first-child{margin-top:0}\
        .label{flex:none;width:64pt;color:#5c5c5c}\
        .value{flex:1;min-width:0}\
        .rule{height:1px;background:#c8c8c8;margin:14pt 0}\
        .rows.message{margin-top:0;padding-bottom:12pt;break-inside:avoid}
        """

    /// The page's own styles: no body margin (the paper's margins are the
    /// printer's), backgrounds printed as designed, plain-text and Markdown
    /// mail at 11 pt, and preformatted lines wrapped (one long line would
    /// otherwise make WebKit shrink the whole page to fit it).
    static let pageStyle: String = """
        html{print-color-adjust:exact;-webkit-print-color-adjust:exact}\
        html,body{margin:0!important}\
        body.rimu-text{font-size:11pt;line-height:17pt}\
        .rimu-simple{margin:0!important;max-width:none!important}\
        pre{white-space:pre-wrap!important;overflow-wrap:anywhere}\
        #rimu-print-header{margin-bottom:14pt}
        """

    /// The styles of a conversation body's shadow root, after the core's
    /// base stylesheet: the wrapper stands in for `body`.
    static let bodyHostStyle: String = """
        :host{all:initial;display:block;print-color-adjust:exact;-webkit-print-color-adjust:exact}\
        .rimu-print-body{font:15px/1.5 var(--rimu-font,-apple-system,system-ui,sans-serif);overflow-wrap:anywhere;color:#000}\
        .rimu-print-body.rimu-text{font-size:11pt;line-height:17pt}\
        .rimu-simple{margin:0!important;max-width:none!important}\
        pre{white-space:pre-wrap!important;overflow-wrap:anywhere}
        """

    /// The print's custom properties for the core's stylesheet: Arctic's
    /// light set in both colour schemes, with black text, and the reading
    /// font (its family only: sizes on paper are the print's own).
    static var themeStyle: String {
        let light: ColorSet = BuiltInThemes.arctic.light
        let font: ReadingStyle = ReadingStyle(
            fontFamily: ActiveReadingStyle.shared.style.fontFamily, textSize: ReadingStyle.standard.textSize)
        return ThemeStyle.style(light: light, dark: light) + "<style>:root{--rimu-text-primary:#000000}</style>"
            + font.style
    }

    /// Build the job for a print.
    ///
    /// - Parameters:
    ///   - subject: The subject as the thread header shows it.
    ///   - messages: The messages, oldest first; one for `PrintScope.message`.
    ///   - scope: One message or the whole conversation.
    ///   - dateText: Formats a date for the Date row.
    /// - Returns: The job, or `nil` when there is no message or a body is
    ///   not one of the core's documents.
    public static func job(
        subject: String, messages: [PrintedMessage], scope: PrintScope,
        dateText: (Int64) -> String = PrintDocument.dateText
    ) -> PrintJob? {
        guard let first = messages.first else {
            return nil
        }
        let html: String?
        switch scope {
        case .message:
            html = messageHTML(subject: subject, message: first, dateText: dateText)
        case .conversation:
            html = conversationHTML(subject: subject, messages: messages, dateText: dateText)
        }
        guard let html else {
            return nil
        }
        let printed: [PrintedMessage]
        switch scope {
        case .message:
            printed = [first]
        case .conversation:
            printed = messages
        }
        return PrintJob(title: jobTitle(subject: subject), html: html, messageIDs: printed.map(\.id))
    }

    /// The document for one message: the header in a shadow root, then the
    /// mail's body as the document's own body, under the mail's own CSP.
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - message: The message.
    ///   - dateText: Formats the date.
    /// - Returns: The HTML, or `nil` when the body is not a core document.
    static func messageHTML(subject: String, message: PrintedMessage, dateText: (Int64) -> String) -> String? {
        guard let parts = CoreDocumentParts.split(message.document) else {
            return nil
        }
        let header: String =
            "<div class=\"p subject\">\(escape(subject))</div>"
            + "<div class=\"p rows\">\(rows(of: message, dateText: dateText))</div>"
            + "<div class=\"rule\" style=\"margin-bottom:0\"></div>"
        let body: String =
            "<div id=\"rimu-print-header\">\(shadow(style: chromeStyle, content: header))</div>\n\(parts.fragment)"
        return page(csp: parts.csp, baseStyle: parts.baseStyle, bodyClass: parts.bodyClass, body: body)
    }

    /// The document for a conversation: the subject and count, then per
    /// message a rule, its rows and its body, each body in its own shadow root.
    ///
    /// Remote images load only when every message that was rendered allows
    /// them (one CSP covers the page, and a blocked message must stay blocked).
    ///
    /// - Parameters:
    ///   - subject: The subject.
    ///   - messages: The messages, oldest first.
    ///   - dateText: Formats the dates.
    /// - Returns: The HTML, or `nil` when a body is not a core document.
    static func conversationHTML(subject: String, messages: [PrintedMessage], dateText: (Int64) -> String) -> String? {
        var split: [(message: PrintedMessage, parts: CoreDocumentParts)] = []
        for message in messages {
            guard let parts = CoreDocumentParts.split(message.document) else {
                return nil
            }
            split.append((message, parts))
        }
        guard let first = split.first else {
            return nil
        }
        let title: String =
            "<div class=\"p subject\">\(escape(subject))</div>"
            + "<div class=\"p count\">\(escape(countText(messages.count)))</div>"
        var body: String = "<div>\(shadow(style: chromeStyle, content: title))</div>\n"
        for (message, parts) in split {
            let chrome: String =
                "<div class=\"rule\"></div>"
                + "<div class=\"p rows message\">\(rows(of: message, dateText: dateText))</div>"
            let wrapperClass: String = parts.bodyClass.map { "rimu-print-body \($0)" } ?? "rimu-print-body"
            let mail: String = "<div class=\"\(wrapperClass)\">\(parts.fragment)</div>"
            body += "<div>\(shadow(style: chromeStyle, content: chrome))</div>\n"
            body += "<div>\(shadow(style: parts.baseStyle + bodyHostStyle, content: mail))</div>\n"
        }
        // The mails that load nothing carry the blocking policy themselves; one that loads images opens the page.
        let opening: String? = split.map(\.parts.csp).first { $0 != blockCSP }
        let csp: String = messages.allSatisfy(\.remoteLoaded) ? opening ?? blockCSP : blockCSP
        return page(csp: csp, baseStyle: first.parts.baseStyle, bodyClass: nil, body: body)
    }

    /// The whole page around a body.
    ///
    /// - Parameters:
    ///   - csp: The Content-Security-Policy text.
    ///   - baseStyle: The core's base stylesheet.
    ///   - bodyClass: The body's class, if any.
    ///   - body: The body's content.
    /// - Returns: The HTML document.
    private static func page(csp: String, baseStyle: String, bodyClass: String?, body: String) -> String {
        let bodyTag: String = bodyClass.map { "<body class=\"\($0)\">" } ?? "<body>"
        return "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">\n"
            + "<style id=\"rimu-base\">\(baseStyle)</style>\n"
            + "\(themeStyle)\n<style id=\"rimu-print\">\(pageStyle)</style>\n</head>\n"
            + "\(bodyTag)\n\(body)\n</body>\n</html>\n"
    }

    /// A declarative shadow root.
    ///
    /// - Parameters:
    ///   - style: Its stylesheet.
    ///   - content: Its content.
    /// - Returns: The `<template>` element.
    private static func shadow(style: String, content: String) -> String {
        "<template shadowrootmode=\"open\"><style>\(style)</style>\(content)</template>"
    }

    /// The header rows of a message: From, To, Cc, Date, Attachments, each
    /// only when it has something to show.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - dateText: Formats the date.
    /// - Returns: The rows' HTML.
    static func rows(of message: PrintedMessage, dateText: (Int64) -> String) -> String {
        headerRows(of: message, dateText: dateText).map { row in
            "<div class=\"row\"><div class=\"label\">\(escape(row.label))</div>"
                + "<div class=\"value\">\(escape(row.value))</div></div>"
        }.joined()
    }

    /// The header rows as text.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - dateText: Formats the date.
    /// - Returns: Label and value of each row shown, in order.
    static func headerRows(of message: PrintedMessage, dateText: (Int64) -> String) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if !message.from.isEmpty {
            rows.append(("From", people(message.from)))
        }
        if !message.to.isEmpty {
            rows.append(("To", people(message.to)))
        }
        if !message.cc.isEmpty {
            rows.append(("Cc", people(message.cc)))
        }
        if let date = message.date {
            rows.append(("Date", dateText(date)))
        }
        if !message.attachments.isEmpty {
            rows.append(("Attachments", message.attachments.map(attachmentText).joined(separator: ", ")))
        }
        return rows
    }

    /// People as "Name <address>, address".
    ///
    /// - Parameter people: The people.
    /// - Returns: The text.
    static func people(_ people: [Person]) -> String {
        people.map { person in
            guard let name = person.name, !name.isEmpty, name != person.email else {
                return person.email
            }
            return "\(name) <\(person.email)>"
        }.joined(separator: ", ")
    }

    /// An attachment as "name (184 KB)"; "Attachment" stands in for a missing name.
    ///
    /// - Parameter attachment: The attachment.
    /// - Returns: The text.
    static func attachmentText(_ attachment: AttachmentInfo) -> String {
        let name: String = attachment.filename.isEmpty ? "Attachment" : attachment.filename
        return "\(name) (\(AttachmentFormatting.size(attachment.size)))"
    }

    /// "3 messages" under a conversation's subject.
    ///
    /// - Parameter count: The messages printed.
    /// - Returns: The text.
    static func countText(_ count: Int) -> String {
        count == 1 ? "1 message" : "\(count) messages"
    }

    /// The Date row's text: the full date and the short time, as the system
    /// writes them ("Friday, 4 December 2026 at 14:32").
    ///
    /// - Parameter unixSeconds: The date as Unix seconds.
    /// - Returns: The text.
    public static func dateText(_ unixSeconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(unixSeconds)).formatted(date: .complete, time: .shortened)
    }

    /// The job's name, which becomes the suggested PDF file name: the
    /// subject without the characters a file name cannot hold, at most 120
    /// characters; "Message" for an empty one.
    ///
    /// - Parameter subject: The subject.
    /// - Returns: The name.
    public static func jobTitle(subject: String) -> String {
        let forbidden: CharacterSet = CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters)
        let cleaned: String = subject.components(separatedBy: forbidden).joined(separator: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let trimmed: String = String(cleaned.prefix(120)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Message" : trimmed
    }

    /// Escape text for HTML.
    ///
    /// - Parameter text: Any text.
    /// - Returns: The text with `&`, `<`, `>`, `"` and `'` as character references.
    static func escape(_ text: String) -> String {
        var out: String = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            // Open-ended input: every other character is written as it is.
            default: out.append(character)
            }
        }
        return out
    }
}
