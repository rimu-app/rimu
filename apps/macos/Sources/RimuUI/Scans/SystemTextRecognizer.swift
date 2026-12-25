import Foundation
import RimuCore
import Vision

/// Reads the text in scans with the Mac's own text recognition. Everything
/// happens on this Mac.
///
/// The core calls it on the background thread that asked for the step, one
/// file at a time. Between two pages it looks whether the Mac should save
/// power, and `stop()` ends the page it is on.
final class SystemTextRecognizer: TextRecognizer, @unchecked Sendable {
    /// Whether recognizing should wait.
    private let power: PowerConditions
    /// Guards `isStopped`, `isPrepared` and `running`.
    private let lock: NSLock = NSLock()
    /// Whether `stop()` was called.
    private var isStopped: Bool = false
    /// Whether `prepare()` is done.
    private var isPrepared: Bool = false
    /// The recognition under way.
    private var running: VNRequest?

    /// Create it.
    ///
    /// - Parameter power: Whether recognizing should wait.
    init(power: PowerConditions) {
        self.power = power
    }

    /// Stop for good: the app quits. The page under way is broken off and
    /// every file from now on is answered with `tryAgain`.
    func stop() {
        lock.withLock {
            isStopped = true
            running?.cancel()
        }
    }

    /// Load the recognition, by reading an empty picture, once.
    ///
    /// The first time on a Mac the system takes up to a minute for it. A
    /// file must not wait for that: a quit meanwhile would count against it.
    func prepare() {
        guard !lock.withLock({ isPrepared }) else {
            return
        }
        let context: CGContext? = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        // Whatever it answers: a recognition that does not work fails on the files too.
        _ = context?.makeImage().flatMap(read)
        lock.withLock { isPrepared = true }
    }

    /// See `TextRecognizer.recognizeText(file:)`.
    ///
    /// - Parameter file: The file.
    /// - Returns: The text of all pages; `failed` when the file does not open
    ///   or a page could not be read and no other has text; `tryAgain` when
    ///   the app quits or the Mac should save power.
    func recognizeText(file: ScannedFile) -> RimuCore.RecognizedText {
        guard !shouldPause else {
            return .tryAgain
        }
        guard let pages = ScanPages(file: file) else {
            return .failed
        }
        var text: String = ""
        var characters: Int = 0
        var hasUnreadPage: Bool = false
        for index in 0..<pages.count where characters < Int(file.maxCharacters) {
            guard !shouldPause else {
                return .tryAgain
            }
            let page: String? = autoreleasepool { pages.image(at: index).flatMap(read) }
            guard let page else {
                hasUnreadPage = true
                continue
            }
            if !page.isEmpty {
                text += text.isEmpty ? page : "\n" + page
                characters += page.count
            }
        }
        // A page broken off by `stop()` is not the file's fault.
        if lock.withLock({ isStopped }) {
            return .tryAgain
        }
        if text.isEmpty {
            return hasUnreadPage ? .failed : .nothingFound
        }
        return .text(text: text)
    }

    /// Whether to leave the file for later.
    private var shouldPause: Bool {
        lock.withLock { isStopped } || power.hold() != nil
    }

    /// Read one page.
    ///
    /// - Parameter page: Its picture.
    /// - Returns: Its lines, or `nil` when the recognition failed.
    private func read(_ page: CGImage) -> String? {
        let request: VNRecognizeTextRequest = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let mayRun: Bool = lock.withLock {
            running = isStopped ? nil : request
            return !isStopped
        }
        guard mayRun else {
            return nil
        }
        defer { lock.withLock { running = nil } }
        do {
            try VNImageRequestHandler(cgImage: page).perform([request])
        } catch {
            return nil
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
