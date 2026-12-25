import Foundation

/// Snapshot aid: seeds sender logos into the core's cache from files, so a
/// snapshot run (which reads the cache but looks nothing up on the network,
/// see `AppEnvironment.startsServices`) can show logos. Each file is named
/// after the domain it stands for and typed by its extension:
/// `github.com.png`, `linear.app.svg`, `example.org.ico` (also `.gif`,
/// `.jpg`, `.jpeg`, `.webp`). Use it on a data copy only: the logos are
/// written into the data directory's store.
@MainActor
enum LogoSnapshotSample {
    /// Image types by file extension.
    static let mimeTypes: [String: String] = [
        "svg": "image/svg+xml",
        "png": "image/png",
        "ico": "image/x-icon",
        "gif": "image/gif",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "webp": "image/webp",
    ]

    /// The domain and type a file stands for.
    ///
    /// - Parameter url: The file.
    /// - Returns: The domain (the name without its extension, lower-cased)
    ///   and the image type, or `nil` for another extension.
    static func entry(for url: URL) -> (domain: String, mime: String)? {
        guard let mime = mimeTypes[url.pathExtension.lowercased()] else {
            return nil
        }
        let domain: String = url.deletingPathExtension().lastPathComponent.lowercased()
        return domain.isEmpty ? nil : (domain, mime)
    }

    /// Wait for the window model (at most 10 s), store every logo file of a
    /// directory in the core's cache, then make the avatars read them again.
    ///
    /// - Parameter directory: The directory of logo files.
    static func seed(from directory: String) async {
        var waited: Int = 0
        while DevSnapshot.model == nil && waited < 100 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        guard let model = DevSnapshot.model else {
            return
        }
        let service: MailService = model.service
        let files: [URL] =
            (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: directory, isDirectory: true), includingPropertiesForKeys: nil)) ?? []
        for file: URL in files {
            guard let entry = entry(for: file), let bytes = try? Data(contentsOf: file) else {
                continue
            }
            _ = try? await Background.run {
                try service.storeSenderLogo(domain: entry.domain, mime: entry.mime, bytes: bytes)
            }
        }
        model.logos.reset(trustingEverySender: true)
    }
}
