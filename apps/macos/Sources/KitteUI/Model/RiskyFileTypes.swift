import Foundation
import UniformTypeIdentifiers

/// Recognises attachments that can run code when opened, so the app only
/// offers to save them, never to open or preview them.
public enum RiskyFileTypes {
    /// Why such files only offer Save As (the tooltip).
    public static let explanation: String =
        "This kind of file can run code when opened, so Kitte only saves it. Check it before you open it."

    /// File extensions (lowercased) that run code or install things when opened:
    /// apps and bundles, scripts, shell and terminal launchers, installers,
    /// disk images, automation, configuration profiles, Windows executables,
    /// web pages (they run scripts in a browser) and link files.
    public static let extensions: Set<String> = [
        // macOS apps, bundles and plug-ins.
        "app", "bundle", "plugin", "kext", "prefpane", "saver", "qlgenerator", "appex", "xpc", "framework",
        "dylib", "so", "osax", "component", "widget", "mdimporter",
        // Scripts and launchers.
        "command", "tool", "terminal", "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "py", "pyc", "pl", "rb",
        "php", "js", "jse", "mjs", "lua", "tcl", "applescript", "scpt", "scptd", "jxa",
        // Automation.
        "workflow", "action", "shortcut", "automator",
        // Installers and disk images.
        "pkg", "mpkg", "dmg", "iso", "img", "sparseimage", "sparsebundle", "cdr", "toast",
        // Configuration that changes the system.
        "mobileconfig", "configprofile", "provisionprofile", "webloc", "inetloc", "fileloc", "url",
        "terminalprofile", "safariextz",
        // Windows and cross-platform executables.
        "exe", "msi", "bat", "cmd", "com", "scr", "ps1", "vbs", "vbe", "wsf", "wsh", "hta", "lnk", "jar", "jnlp",
        "reg", "cpl", "msc", "gadget",
        // Web documents (scripts run when opened in a browser).
        "html", "htm", "xhtml", "shtml", "svg", "svgz", "xht", "mht", "mhtml",
    ]

    /// MIME types that mark executables or scripts whatever the file name says.
    public static let mimeTypes: Set<String> = [
        "application/x-msdownload", "application/x-msdos-program", "application/x-executable",
        "application/x-mach-binary", "application/x-sh", "application/x-shellscript", "application/x-csh",
        "application/x-perl", "application/x-python", "application/x-ruby", "application/javascript",
        "text/javascript", "application/x-apple-diskimage", "application/vnd.apple.installer+xml",
        "application/x-ms-installer", "application/java-archive", "application/x-java-jnlp-file",
        "application/x-apple-aspen-config", "text/html", "application/xhtml+xml", "image/svg+xml",
        "application/hta",
    ]

    /// Whether an attachment may run code when opened.
    ///
    /// Judged by the last extension (so `invoice.pdf.app` is an app), the MIME
    /// type, and the system's type tree (executables, apps, scripts, disk images).
    /// Names are checked after trimming trailing dots and spaces, which
    /// Finder would ignore.
    ///
    /// - Parameters:
    ///   - filename: The attachment's file name.
    ///   - mime: Its MIME type.
    /// - Returns: `true` when it must only be saved.
    public static func isRisky(filename: String, mime: String) -> Bool {
        let trimmed: String = filename.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        let ext: String = (trimmed as NSString).pathExtension.lowercased()
        if extensions.contains(ext) {
            return true
        }
        let baseMIME: String = mime.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if mimeTypes.contains(baseMIME) {
            return true
        }
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            let executableKinds: [UTType] = [.executable, .application, .applicationBundle, .script, .diskImage, .unixExecutable]
            if executableKinds.contains(where: { type.conforms(to: $0) }) {
                return true
            }
        }
        return false
    }
}
