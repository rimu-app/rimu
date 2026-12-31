// Generated from scripts/icons.json, the geometry of the Figma components
// `icon/<name>` (Facet and Lines vectors). Do not edit by hand; regenerate with
// `python3 scripts/gen_icons.py` in apps/macos (see docs/macos-development.md).

/// Rimu's icon set: 16x16 folded-paper icons from the Figma "Components" page.
public enum Icon: String, CaseIterable, Sendable {
    /// `icon/search`.
    case search = "search"
    /// `icon/inbox`.
    case inbox = "inbox"
    /// `icon/star`.
    case star = "star"
    /// `icon/draft`.
    case draft = "draft"
    /// `icon/send`.
    case send = "send"
    /// `icon/archive`.
    case archive = "archive"
    /// `icon/trash`.
    case trash = "trash"
    /// `icon/spam`.
    case spam = "spam"
    /// `icon/tag`.
    case tag = "tag"
    /// `icon/chevron-down`.
    case chevronDown = "chevron-down"
    /// `icon/chevron-right`.
    case chevronRight = "chevron-right"
    /// `icon/compose`.
    case compose = "compose"
    /// `icon/paperclip`.
    case paperclip = "paperclip"
    /// `icon/shield`.
    case shield = "shield"
    /// `icon/reply`.
    case reply = "reply"
    /// `icon/reply-all`.
    case replyAll = "reply-all"
    /// `icon/forward`.
    case forward = "forward"
    /// `icon/more`.
    case more = "more"
    /// `icon/command`.
    case command = "command"
    /// `icon/settings`.
    case settings = "settings"
    /// `icon/cloud-off`.
    case cloudOff = "cloud-off"
    /// `icon/check`.
    case check = "check"
    /// `icon/x`.
    case x = "x"
    /// `icon/refresh`.
    case refresh = "refresh"
    /// `icon/clock`.
    case clock = "clock"
    /// `icon/eye`.
    case eye = "eye"
    /// `icon/zen`.
    case zen = "zen"
    /// `icon/split`.
    case split = "split"
    /// `icon/user`.
    case user = "user"
    /// `icon/mail`.
    case mail = "mail"
    /// `icon/key`.
    case key = "key"
    /// `icon/alert`.
    case alert = "alert"
    /// `icon/bell`.
    case bell = "bell"
    /// `icon/undo`.
    case undo = "undo"
    /// `icon/sidebar`.
    case sidebar = "sidebar"
    /// `icon/outbox`.
    case outbox = "outbox"
    /// `icon/sparkles`.
    case sparkles = "sparkles"
    /// `icon/folder`.
    case folder = "folder"
    /// `icon/sun`.
    case sun = "sun"
    /// `icon/keyboard`.
    case keyboard = "keyboard"
    /// `icon/plus`.
    case plus = "plus"
    /// `icon/image`.
    case image = "image"
    /// `icon/markdown`.
    case markdown = "markdown"
    /// `icon/arrow-left`.
    case arrowLeft = "arrow-left"
    /// `icon/briefcase`.
    case briefcase = "briefcase"
    /// `icon/home`.
    case home = "home"
    /// `icon/building`.
    case building = "building"
    /// `icon/cap`.
    case cap = "cap"
    /// `icon/code`.
    case code = "code"
    /// `icon/book`.
    case book = "book"
    /// `icon/heart`.
    case heart = "heart"
    /// `icon/globe`.
    case globe = "globe"
    /// `icon/cart`.
    case cart = "cart"
    /// `icon/bank`.
    case bank = "bank"
    /// `icon/flag`.
    case flag = "flag"
    /// `icon/bolt`.
    case bolt = "bolt"
    /// `icon/info`.
    case info = "info"
    /// `icon/contrast`.
    case contrast = "contrast"
    /// `icon/bold`.
    case bold = "bold"
    /// `icon/italic`.
    case italic = "italic"
    /// `icon/strikethrough`.
    case strikethrough = "strikethrough"
    /// `icon/heading`.
    case heading = "heading"
    /// `icon/link`.
    case link = "link"
    /// `icon/quote`.
    case quote = "quote"
    /// `icon/list-bulleted`.
    case listBulleted = "list-bulleted"
    /// `icon/list-numbered`.
    case listNumbered = "list-numbered"
    /// `icon/table`.
    case table = "table"
    /// `icon/reader`.
    case reader = "reader"
    /// `icon/seal-check`.
    case sealCheck = "seal-check"
    /// `icon/seal`.
    case seal = "seal"
    /// `icon/lock`.
    case lock = "lock"
    /// `icon/lock-open`.
    case lockOpen = "lock-open"
    /// `icon/lock-alert`.
    case lockAlert = "lock-alert"

    /// The icon's vectors in the 16x16 box: the optional tinted facet and the stroked lines.
    public var geometry: IconGeometry {
        switch self {
        case .search:
            return IconGeometry(
                facet: IconLayer(x: 2, y: 2, paths: ["M 4.75 0 L 4.75 4.75 L 0 4.75 L 1.4 1.4 L 4.75 0 Z"]),
                lines: IconLayer(x: 2, y: 2, paths: ["M 8.25 8.25 L 12.5 12.5 M 9.5 4.75 C 9.5 7.37 7.37 9.5 4.75 9.5 C 2.13 9.5 0 7.37 0 4.75 C 0 2.13 2.13 0 4.75 0 C 7.37 0 9.5 2.13 9.5 4.75 Z"])
            )
        case .inbox:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 9, paths: ["M 0 0 L 4 0 L 5 2 L 8 2 L 9 0 L 13 0 L 13 4.5 L 0 4.5 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 2.5, paths: ["M 0 6.5 L 2.5 0 L 10.5 0 L 13 6.5 M 0 6.5 L 0 11 L 13 11 L 13 6.5 M 0 6.5 L 4 6.5 L 5 8.5 L 8 8.5 L 9 6.5 L 13 6.5"])
            )
        case .star:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.8, paths: ["M 0 6.6 L 0 0 L 1.59 4.42 L 6.28 4.56 L 0 6.6 Z"]),
                lines: IconLayer(x: 1.72, y: 1.8, paths: ["M 6.28 0 L 7.87 4.42 L 12.56 4.56 L 8.85 7.43 L 10.16 11.94 L 6.28 9.3 L 2.4 11.94 L 3.71 7.43 L 0 4.56 L 4.69 4.42 L 6.28 0 Z"])
            )
        case .draft:
            return IconGeometry(
                facet: IconLayer(x: 9.5, y: 1.5, paths: ["M 0 0 L 3.5 3.5 L 0 3.5 L 0 0 Z"]),
                lines: IconLayer(x: 3, y: 1.5, paths: ["M 6.5 0 L 0 0 L 0 13 L 10 13 L 10 3.5 M 6.5 0 L 10 3.5 M 6.5 0 L 6.5 3.5 L 10 3.5"])
            )
        case .send:
            return IconGeometry(
                facet: IconLayer(x: 6.5, y: 1.5, paths: ["M 8 0 L 0 8 L 3 13 L 8 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 13 0 L 0 5 L 5 8 M 13 0 L 8 13 L 5 8 M 13 0 L 5 8"])
            )
        case .archive:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 2.5, paths: ["M 0 0 L 13 0 L 13 3 L 0 3 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 2.5, paths: ["M 1 3 L 1 11 L 12 11 L 12 3 M 4.5 6 L 8.5 6 M 0 0 L 13 0 L 13 3 L 0 3 L 0 0 Z"])
            )
        case .trash:
            return IconGeometry(
                facet: IconLayer(x: 3, y: 4, paths: ["M 0 0 L 10 0 L 9 10.5 L 1 10.5 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 0 2.5 L 13 2.5 M 4.5 2.5 L 4.5 0 L 8.5 0 L 8.5 2.5 M 1.5 2.5 L 2.5 13 L 10.5 13 L 11.5 2.5 M 5 5.5 L 5 10 M 8 5.5 L 8 10"])
            )
        case .spam:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 1.5, paths: ["M 3.8 0 L 9.2 0 L 0 9.2 L 0 3.8 L 3.8 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 6.5 3 L 6.5 7 M 6.5 9 L 6.5 10 M 3.8 0 L 9.2 0 L 13 3.8 L 13 9.2 L 9.2 13 L 3.8 13 L 0 9.2 L 0 3.8 L 3.8 0 Z"])
            )
        case .tag:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.5, paths: ["M 0 0 L 6.5 6.5 L 0 13 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 0 0 L 6.5 0 L 13 6.5 L 6.5 13 L 0 6.5 L 0 0 Z M 2.5 2.5 L 4 2.5 L 4 4 L 2.5 4 L 2.5 2.5 Z"])
            )
        case .chevronDown:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 3.5, y: 6, paths: ["M 0 0 L 4.5 4.5 L 9 0"])
            )
        case .chevronRight:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 6, y: 3.5, paths: ["M 0 0 L 4.5 4.5 L 0 9"])
            )
        case .compose:
            return IconGeometry(
                facet: IconLayer(x: 5.5, y: 1.5, paths: ["M 6.5 0 L 9 2.5 L 2.5 9 L 0 9 L 0 6.5 L 6.5 0 Z"]),
                lines: IconLayer(x: 2.5, y: 1.5, paths: ["M 5 1 L 0 1 L 0 12 L 11 12 L 11 7 M 9.5 0 L 12 2.5 L 5.5 9 L 3 9 L 3 6.5 L 9.5 0 Z"])
            )
        case .paperclip:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 3, y: 2.5, paths: ["M 10 5 L 4.5 10.5 L 1.5 10.5 L 0 9 L 0 6 L 6 0 L 8.5 0 L 9.5 1 L 9.5 3.5 L 4.5 8.5 L 3 8.5 L 2 7.5 L 2 6.5 L 7 1.5"])
            )
        case .shield:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.5, paths: ["M 0 0 L 5.5 2 L 5.5 7 L 0 13 L 0 0 Z"]),
                lines: IconLayer(x: 2.5, y: 1.5, paths: ["M 5.5 0 L 11 2 L 11 7 L 5.5 13 M 5.5 0 L 0 2 L 0 7 L 5.5 13 M 5.5 0 L 5.5 13"])
            )
        case .reply:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2, y: 3.5, paths: ["M 4.5 0 L 0 4.5 M 0 4.5 L 4.5 9 M 0 4.5 L 8.5 4.5 L 12 8 L 12 10"])
            )
        case .replyAll:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1, y: 3.5, paths: ["M 4.5 0 L 0 4.5 L 4.5 9 M 8.5 0 L 4 4.5 M 4 4.5 L 8.5 9 M 4 4.5 L 10.5 4.5 L 14 8 L 14 10"])
            )
        case .forward:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2, y: 3.5, paths: ["M 7.5 0 L 12 4.5 M 12 4.5 L 7.5 9 M 12 4.5 L 3.5 4.5 L 0 8 L 0 10"])
            )
        case .more:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.8, y: 6.8, paths: ["M 1.2 0 L 2.4 1.2 L 1.2 2.4 L 0 1.2 L 1.2 0 Z M 6.2 0 L 7.4 1.2 L 6.2 2.4 L 5 1.2 L 6.2 0 Z M 11.2 0 L 12.4 1.2 L 11.2 2.4 L 10 1.2 L 11.2 0 Z"])
            )
        case .command:
            return IconGeometry(
                facet: IconLayer(x: 5.5, y: 5.5, paths: ["M 0 0 L 5 0 L 5 5 L 0 5 L 0 0 Z"]),
                lines: IconLayer(x: 2.5, y: 2.5, paths: ["M 3 3 L 8 3 M 3 3 L 3 8 M 3 3 L 0 3 L 0 0 L 3 0 L 3 3 Z M 8 3 L 8 8 M 8 3 L 8 0 L 11 0 L 11 3 L 8 3 Z M 8 8 L 3 8 M 8 8 L 11 8 L 11 11 L 8 11 L 8 8 Z M 3 8 L 3 11 L 0 11 L 0 8 L 3 8 Z"])
            )
        case .settings:
            return IconGeometry(
                facet: IconLayer(x: 2.5, y: 3.5, paths: ["M 0 2.5 L 3 2.5 L 3 6.5 L 0 6.5 L 0 2.5 Z M 4 0 L 7 0 L 7 4 L 4 4 L 4 0 Z M 8 4.5 L 11 4.5 L 11 8.5 L 8 8.5 L 8 4.5 Z"]),
                lines: IconLayer(x: 2.5, y: 1.5, paths: ["M 1.5 0 L 1.5 4.5 M 1.5 8.5 L 1.5 13 M 5.5 0 L 5.5 2 M 5.5 6 L 5.5 13 M 9.5 0 L 9.5 6.5 M 9.5 10.5 L 9.5 13 M 0 4.5 L 3 4.5 L 3 8.5 L 0 8.5 L 0 4.5 Z M 4 2 L 7 2 L 7 6 L 4 6 L 4 2 Z M 8 6.5 L 11 6.5 L 11 10.5 L 8 10.5 L 8 6.5 Z"])
            )
        case .cloudOff:
            return IconGeometry(
                facet: IconLayer(x: 2, y: 6, paths: ["M 2.5 6.5 L 0 4 L 0 2 L 2 0 L 3.5 0 L 10 6.5 L 2.5 6.5 Z"]),
                lines: IconLayer(x: 2, y: 2, paths: ["M 0 0 L 12 12 M 2.5 10.5 L 0 8 L 0 6 L 2 4 L 3.5 4 L 5 2 L 8 2 L 10 4.5 L 12 6 L 12 8.5 L 10 10.5 L 2.5 10.5 Z"])
            )
        case .check:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 4, paths: ["M 0 4.5 L 4 8.5 L 11 0"])
            )
        case .x:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 3.5, y: 3.5, paths: ["M 0 0 L 9 9 M 9 0 L 0 9"])
            )
        case .refresh:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 2.5, paths: ["M 11 4.5 L 8.5 1 L 2.5 1 L 0 5.5 L 2.5 10 L 8.5 10 L 10.5 7 M 11 4.5 L 11 0 M 11 4.5 L 6.5 4.5"])
            )
        case .clock:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.5, paths: ["M 0 0 L 0 6.5 L 4.6 11.1 L 6.5 6.5 L 4.6 1.9 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 6.5 3 L 6.5 6.5 L 9 8.5 M 13 6.5 C 13 10.09 10.09 13 6.5 13 C 2.91 13 0 10.09 0 6.5 C 0 2.91 2.91 0 6.5 0 C 10.09 0 13 2.91 13 6.5 Z"])
            )
        case .eye:
            return IconGeometry(
                facet: IconLayer(x: 6, y: 6, paths: ["M 2 0 L 4 2 L 2 4 L 0 2 L 2 0 Z"]),
                lines: IconLayer(x: 1, y: 4, paths: ["M 0 4 L 4 0 L 10 0 L 14 4 L 10 8 L 4 8 L 0 4 Z M 7 2 L 9 4 L 7 6 L 5 4 L 7 2 Z"])
            )
        case .zen:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 0 4 L 0 0 L 4 0 M 9 0 L 13 0 L 13 4 M 13 9 L 13 13 L 9 13 M 4 13 L 0 13 L 0 9"])
            )
        case .split:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 2.5, paths: ["M 0 0 L 6.5 0 L 6.5 11 L 0 11 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 2.5, paths: ["M 6.5 0 L 6.5 11 M 0 0 L 13 0 L 13 11 L 0 11 L 0 0 Z"])
            )
        case .user:
            return IconGeometry(
                facet: IconLayer(x: 5.5, y: 1.5, paths: ["M 2.5 0 L 5 2.5 L 5 4.5 L 2.5 7 L 0 4.5 L 0 2.5 L 2.5 0 Z"]),
                lines: IconLayer(x: 2.5, y: 1.5, paths: ["M 0 13 L 0 11 L 2.5 9 L 8.5 9 L 11 11 L 11 13 M 5.5 0 L 8 2.5 L 8 4.5 L 5.5 7 L 3 4.5 L 3 2.5 L 5.5 0 Z"])
            )
        case .mail:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 3, paths: ["M 0 0 L 13 0 L 6.5 5.5 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 3, paths: ["M 0 0 L 13 0 M 0 0 L 0 10 L 13 10 L 13 0 M 0 0 L 6.5 5.5 L 13 0"])
            )
        case .key:
            return IconGeometry(
                facet: IconLayer(x: 2, y: 7, paths: ["M 3 0 L 6 3 L 3 6 L 0 3 L 3 0 Z"]),
                lines: IconLayer(x: 2, y: 1.5, paths: ["M 4.5 7 L 11.5 0 M 9 2.5 L 11 4.5 M 7 4.5 L 8.5 6 M 3 5.5 L 6 8.5 L 3 11.5 L 0 8.5 L 3 5.5 Z"])
            )
        case .alert:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1, y: 1.5, paths: ["M 7 4.5 L 7 8.5 M 7 10 L 7 11 M 7 0 L 14 12.5 L 0 12.5 L 7 0 Z"])
            )
        case .bell:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.5, paths: ["M 0 0 L 3.5 2.5 L 3.5 7.5 L 5.5 10.5 L 0 10.5 L 0 0 Z"]),
                lines: IconLayer(x: 2.5, y: 1.5, paths: ["M 4 13 L 7 13 M 5.5 0 L 9 2.5 L 9 7.5 L 11 10.5 L 0 10.5 L 2 7.5 L 2 2.5 L 5.5 0 Z"])
            )
        case .undo:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2, y: 2.5, paths: ["M 4 0 L 0 4 M 0 4 L 4 8 M 0 4 L 9 4 L 12 7 L 12 8.5 L 9 11.5 L 5 11.5"])
            )
        case .sidebar:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 2.5, paths: ["M 0 0 L 4.5 0 L 4.5 11 L 0 11 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 2.5, paths: ["M 4.5 0 L 4.5 11 M 0 0 L 13 0 L 13 11 L 0 11 L 0 0 Z"])
            )
        case .outbox:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 0 8.5 L 0 13 L 13 13 L 13 8.5 M 6.5 9.5 L 6.5 0 M 6.5 0 L 2.5 4 M 6.5 0 L 10.5 4"])
            )
        case .sparkles:
            return IconGeometry(
                facet: IconLayer(x: 7, y: 2, paths: ["M 0 0 L 1.5 4.5 L 6 6 L 1.5 7.5 L 0 12 L 0 0 Z"]),
                lines: IconLayer(x: 1, y: 1.5, paths: ["M 6 0.5 L 7.5 5 L 12 6.5 L 7.5 8 L 6 12.5 L 4.5 8 L 0 6.5 L 4.5 5 L 6 0.5 Z M 11.5 0 L 12.2 1.8 L 14 2.5 L 12.2 3.2 L 11.5 5 L 10.8 3.2 L 9 2.5 L 10.8 1.8 L 11.5 0 Z"])
            )
        case .folder:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 3, paths: ["M 0 0 L 4.5 0 L 6 2 L 0 2 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 3, paths: ["M 6 2 L 4.5 0 L 0 0 L 0 10 L 13 10 L 13 2 L 6 2 Z M 6 2 L 0 2"])
            )
        case .sun:
            return IconGeometry(
                facet: IconLayer(x: 4.5, y: 4.5, paths: ["M 3.5 0 L 7 3.5 L 3.5 7 L 0 3.5 L 3.5 0 Z"]),
                lines: IconLayer(x: 0.5, y: 0.5, paths: ["M 7.5 0 L 7.5 2 M 7.5 13 L 7.5 15 M 0 7.5 L 2 7.5 M 13 7.5 L 15 7.5 M 2 2 L 3.5 3.5 M 11.5 11.5 L 13 13 M 2 13 L 3.5 11.5 M 11.5 3.5 L 13 2 M 7.5 4 L 11 7.5 L 7.5 11 L 4 7.5 L 7.5 4 Z"])
            )
        case .keyboard:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.5, y: 3.5, paths: ["M 2.5 3 L 3.5 3 M 6 3 L 7 3 M 9.5 3 L 10.5 3 M 3.5 6 L 9.5 6 M 0 0 L 13 0 L 13 9 L 0 9 L 0 0 Z"])
            )
        case .plus:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 2.5, paths: ["M 5.5 0 L 5.5 11 M 0 5.5 L 11 5.5"])
            )
        case .image:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 7.5, paths: ["M 0 4 L 4 0 L 7 3 L 9 1 L 13 4.5 L 13 6 L 0 6 L 0 4 Z"]),
                lines: IconLayer(x: 1.5, y: 2.5, paths: ["M 0 9 L 4 5 L 7 8 L 9 6 L 13 9.5 M 0 0 L 13 0 L 13 11 L 0 11 L 0 0 Z M 9 1.5 L 10.3 2.8 L 9 4.1 L 7.7 2.8 L 9 1.5 Z"])
            )
        case .markdown:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.5, y: 3.5, paths: ["M 2.5 7 L 2.5 2 L 4.5 4.5 L 6.5 2 L 6.5 7 M 10 2 L 10 7 M 10 7 L 8.3 5 M 10 7 L 11.7 5 M 0 0 L 13 0 L 13 9 L 0 9 L 0 0 Z"])
            )
        case .arrowLeft:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 3, paths: ["M 5 0 L 0 5 M 0 5 L 5 10 M 0 5 L 11 5"])
            )
        case .briefcase:
            return IconGeometry(
                facet: IconLayer(x: 2, y: 5.5, paths: ["M 0 0 L 12 0 L 12 3.5 L 0 3.5 L 0 0 Z"]),
                lines: IconLayer(x: 2, y: 3.5, paths: ["M 0 2 L 12 2 L 12 9.5 L 0 9.5 L 0 2 Z M 0 5.5 L 12 5.5", "M 4 2 L 4 0 L 8 0 L 8 2"])
            )
        case .home:
            return IconGeometry(
                facet: IconLayer(x: 2, y: 2.5, paths: ["M 0 5.5 L 6 0 L 12 5.5 L 0 5.5 Z"]),
                lines: IconLayer(x: 2, y: 2.5, paths: ["M 4.75 11 L 4.75 7.5 L 7.25 7.5 L 7.25 11", "M 0 5.5 L 6 0 L 12 5.5 M 1.5 4.5 L 1.5 11 L 10.5 11 L 10.5 4.5"])
            )
        case .building:
            return IconGeometry(
                facet: IconLayer(x: 9.5, y: 6.5, paths: ["M 0 0 L 3 0 L 3 7 L 0 7 L 0 0 Z"]),
                lines: IconLayer(x: 2, y: 2.5, paths: ["M 3.5 8.25 L 5.5 8.25", "M 1.5 11 L 1.5 0 L 7.5 0 L 7.5 11 M 7.5 4 L 10.5 4 L 10.5 11 M 0 11 L 12 11 M 3.5 2.75 L 5.5 2.75 M 3.5 5.5 L 5.5 5.5"])
            )
        case .cap:
            return IconGeometry(
                facet: IconLayer(x: 1.5, y: 3.5, paths: ["M 0 3 L 6.5 0 L 13 3 L 6.5 6 L 0 3 Z"]),
                lines: IconLayer(x: 1.5, y: 3.5, paths: ["M 0 3 L 6.5 0 L 13 3 L 6.5 6 L 0 3 Z M 13 3 L 13 6.5", "M 3 4.5 L 3 7.5 L 6.5 9 L 10 7.5 L 10 4.5"])
            )
        case .code:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2, y: 3.5, paths: ["M 7 0 L 5 9", "M 3.5 1 L 0 4.5 L 3.5 8 M 8.5 1 L 12 4.5 L 8.5 8"])
            )
        case .book:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 3, paths: ["M 0 1 L 1 0 L 5.5 0 L 5.5 9.5 L 1 9.5 L 0 10.5 L 0 1 Z"]),
                lines: IconLayer(x: 2.5, y: 3, paths: ["M 0 0 L 4.5 0 L 5.5 1 L 6.5 0 L 11 0 L 11 9.5 L 6.5 9.5 L 5.5 10.5 L 4.5 9.5 L 0 9.5 L 0 0 Z M 5.5 1 L 5.5 10.5"])
            )
        case .heart:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 2.5, paths: ["M 0 2 L 2 0 L 3.5 0 L 6 2.5 L 6 5 L 0 11 L 0 2 Z"]),
                lines: IconLayer(x: 2, y: 2.5, paths: ["M 6 11 L 0 5 L 0 2.5 L 2.5 0 L 4 0 L 6 2 L 8 0 L 9.5 0 L 12 2.5 L 12 5 L 6 11 Z"])
            )
        case .globe:
            return IconGeometry(
                facet: IconLayer(x: 5.5, y: 2, paths: ["M 2.5 0 L 5 3.5 L 5 8.5 L 2.5 12 L 0 8.5 L 0 3.5 L 2.5 0 Z"]),
                lines: IconLayer(x: 2, y: 2, paths: ["M 3.5 0 L 8.5 0 L 12 3.5 L 12 8.5 L 8.5 12 L 3.5 12 L 0 8.5 L 0 3.5 L 3.5 0 Z M 6 0 L 8.5 3.5 L 8.5 8.5 L 6 12 L 3.5 8.5 L 3.5 3.5 L 6 0 Z", "M 0 6 L 12 6"])
            )
        case .cart:
            return IconGeometry(
                facet: IconLayer(x: 4, y: 5, paths: ["M 0 0 L 10 0 L 8.5 5 L 1 5 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 3, paths: ["M 3.75 9.25 L 5.25 9.25 L 5.25 10.75 L 3.75 10.75 L 3.75 9.25 Z M 9.25 9.25 L 10.75 9.25 L 10.75 10.75 L 9.25 10.75 L 9.25 9.25 Z", "M 0 0 L 2 0 L 3.5 7 L 11 7 L 12.5 2 L 2.5 2"])
            )
        case .bank:
            return IconGeometry(
                facet: IconLayer(x: 2, y: 2.5, paths: ["M 0 3.5 L 6 0 L 12 3.5 L 0 3.5 Z"]),
                lines: IconLayer(x: 2, y: 2.5, paths: ["M 0 3.5 L 6 0 L 12 3.5 L 0 3.5 Z M 1 9 L 11 9", "M 2 3.5 L 2 9 M 6 3.5 L 6 9 M 10 3.5 L 10 9 M 0 11 L 12 11"])
            )
        case .flag:
            return IconGeometry(
                facet: IconLayer(x: 3.5, y: 3, paths: ["M 0 0 L 9 0 L 7 3 L 9 6 L 0 6 L 0 0 Z"]),
                lines: IconLayer(x: 3.5, y: 2.5, paths: ["M 0 0.5 L 9 0.5 L 7 3.5 L 9 6.5 L 0 6.5", "M 0 11.5 L 0 0"])
            )
        case .bolt:
            return IconGeometry(
                facet: IconLayer(x: 3.5, y: 1.5, paths: ["M 5.5 0 L 0 7.5 L 4 7.5 L 5 5.5 L 5.5 0 Z"]),
                lines: IconLayer(x: 3.5, y: 1.5, paths: ["M 5.5 0 L 0 7.5 L 4 7.5 L 3.5 13 L 9 5.5 L 5 5.5 L 5.5 0 Z"])
            )
        case .info:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 6.5 3.25 L 6.5 4.5 M 6.5 6 L 6.5 9.75 M 4 0 L 9 0 L 13 4 L 13 9 L 9 13 L 4 13 L 0 9 L 0 4 L 4 0 Z"])
            )
        case .contrast:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 2.5, paths: ["M 0 0 C 1.459 0 2.858 0.579 3.889 1.611 C 4.921 2.642 5.5 4.041 5.5 5.5 C 5.5 6.959 4.921 8.358 3.889 9.389 C 2.858 10.421 1.459 11 0 11 L 0 0 Z"]),
                lines: IconLayer(x: 2.5, y: 2.5, paths: ["M 5.5 0 C 4.041 0 2.642 0.579 1.611 1.611 C 0.579 2.642 0 4.041 0 5.5 C 0 6.959 0.579 8.358 1.611 9.389 C 2.642 10.421 4.041 11 5.5 11 M 5.5 0 C 6.959 0 8.358 0.579 9.389 1.611 C 10.421 2.642 11 4.041 11 5.5 C 11 6.959 10.421 8.358 9.389 9.389 C 8.358 10.421 6.959 11 5.5 11 M 5.5 0 L 5.5 11"])
            )
        case .bold:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 4.5, y: 2.5, paths: ["M 0 0 L 4.25 0 C 5.77 0 7 1.23 7 2.75 C 7 4.27 5.77 5.5 4.25 5.5 L 0 5.5 L 0 0 Z M 0 5.5 L 5 5.5 C 6.52 5.5 7.75 6.73 7.75 8.25 C 7.75 9.77 6.52 11 5 11 L 0 11 L 0 5.5 Z"])
            )
        case .italic:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 4, y: 2.5, paths: ["M 2.5 0 L 8 0 M 0 11 L 5.5 11 M 5.75 0 L 2.25 11"])
            )
        case .strikethrough:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2, y: 2.5, paths: ["M 0 5.5 L 12 5.5 M 9.25 2.75 C 9.25 1.1 7.9 0 6 0 C 4.1 0 2.75 1.1 2.75 2.75 C 2.75 3.6 3.1 4.2 3.75 4.6 M 2.75 8.25 C 2.75 9.9 4.1 11 6 11 C 7.9 11 9.25 9.9 9.25 8.25 C 9.25 7.8 9.15 7.4 8.95 7.1"])
            )
        case .heading:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 3.5, y: 2.5, paths: ["M 0 0 L 0 11 M 9 0 L 9 11 M 0 5.5 L 9 5.5"])
            )
        case .link:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 2.5, paths: ["M 4.4 6.6 C 5.4 7.6 7 7.6 8 6.6 L 10.25 4.35 C 11.25 3.35 11.25 1.75 10.25 0.75 C 9.25 -0.25 7.65 -0.25 6.65 0.75 L 5.75 1.65 M 6.6 4.4 C 5.6 3.4 4 3.4 3 4.4 L 0.75 6.65 C -0.25 7.65 -0.25 9.25 0.75 10.25 C 1.75 11.25 3.35 11.25 4.35 10.25 L 5.25 9.35"])
            )
        case .quote:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 3, y: 3, paths: ["M 0 0 L 0 10 M 3.5 1.5 L 10.5 1.5 M 3.5 5 L 10.5 5 M 3.5 8.5 L 8 8.5"])
            )
        case .listBulleted:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 4, paths: ["M 4 0 L 11.5 0 M 4 4 L 11.5 4 M 4 8 L 11.5 8 M 0 0 L 1.5 0 M 0 4 L 1.5 4 M 0 8 L 1.5 8"])
            )
        case .listNumbered:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.25, y: 2.5, paths: ["M 4.75 1.5 L 11.75 1.5 M 4.75 5.5 L 11.75 5.5 M 4.75 9.5 L 11.75 9.5 M 0.25 0.75 L 1.5 0 L 1.5 3.5 M 0 7.75 C 0 6.9 2.25 6.7 2.25 8 C 2.25 9 0 9.75 0 11 L 2.5 11"])
            )
        case .table:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 2.5, y: 3, paths: ["M 0 3.5 L 11 3.5 M 0 6.75 L 11 6.75 M 5.5 3.5 L 5.5 10 M 0 0 L 11 0 L 11 10 L 0 10 L 0 0 Z"])
            )
        case .reader:
            return IconGeometry(
                facet: IconLayer(x: 2.5, y: 2.5, paths: ["M 2 0 L 9 0 C 10.105 0 11 0.895 11 2 L 11 9 C 11 10.105 10.105 11 9 11 L 2 11 C 0.895 11 0 10.105 0 9 L 0 2 C 0 0.895 0.895 0 2 0 Z"]),
                lines: IconLayer(x: 2.5, y: 2.5, paths: ["M 3 3.5 L 8 3.5 M 3 5.5 L 8 5.5 M 3 7.5 L 6 7.5 M 2 0 L 9 0 C 9.53 0 10.039 0.211 10.414 0.586 C 10.789 0.961 11 1.47 11 2 L 11 9 C 11 9.53 10.789 10.039 10.414 10.414 C 10.039 10.789 9.53 11 9 11 L 2 11 C 1.47 11 0.961 10.789 0.586 10.414 C 0.211 10.039 0 9.53 0 9 L 0 2 C 0 1.47 0.211 0.961 0.586 0.586 C 0.961 0.211 1.47 0 2 0 Z"])
            )
        case .sealCheck:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.5, paths: ["M 0 0 L 2.5 0 L 6.5 4 L 6.5 9 L 2.5 13 L 0 13 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 3.75 6.75 L 5.75 8.75 L 9.5 4.5 M 4 0 L 9 0 L 13 4 L 13 9 L 9 13 L 4 13 L 0 9 L 0 4 L 4 0 Z"])
            )
        case .seal:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 1.5, paths: ["M 0 0 L 2.5 0 L 6.5 4 L 6.5 9 L 2.5 13 L 0 13 L 0 0 Z"]),
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 4 0 L 9 0 L 13 4 L 13 9 L 9 13 L 4 13 L 0 9 L 0 4 L 4 0 Z"])
            )
        case .lock:
            return IconGeometry(
                facet: IconLayer(x: 8, y: 7, paths: ["M 0 0 L 5 0 L 5 7.5 L 0 7.5 L 0 0 Z"]),
                lines: IconLayer(x: 3, y: 1.5, paths: ["M 2 5.5 L 2 2 L 4 0 L 6 0 L 8 2 L 8 5.5 M 0 5.5 L 10 5.5 L 10 13 L 0 13 L 0 5.5 Z"])
            )
        case .lockOpen:
            return IconGeometry(
                facet: nil,
                lines: IconLayer(x: 1.5, y: 1.5, paths: ["M 7 5.5 L 7 2 L 9 0 L 11 0 L 13 2 L 13 5 M 0 5.5 L 9 5.5 L 9 13 L 0 13 L 0 5.5 Z"])
            )
        case .lockAlert:
            return IconGeometry(
                facet: IconLayer(x: 2.375, y: 6.375, paths: ["M 0 0 L 11.25 0 L 11.25 8.75 L 0 8.75 L 0 0 Z M 5 2 L 5 5 L 6.25 5 L 6.25 2 L 5 2 Z M 5 5.8 L 5 7.1 L 6.25 7.1 L 6.25 5.8 L 5 5.8 Z"]),
                lines: IconLayer(x: 5, y: 1.5, paths: ["M 0 5.5 L 0 2 L 2 0 L 4 0 L 6 2 L 6 5.5"])
            )
        }
    }
}
