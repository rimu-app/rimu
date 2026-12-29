import AppKit
import RimuCore
import XCTest

@testable import RimuUI

/// Scans made for the tests: text drawn into pictures and PDFs, with no
/// text of its own in either.
enum ScanSamples {
    /// Draw lines of black text on a white sheet.
    ///
    /// - Parameter lines: The lines.
    /// - Returns: A picture of 1200 × 800 pixels.
    static func sheet(_ lines: [String]) -> CGImage {
        let size: CGSize = CGSize(width: 1_200, height: 800)
        let context: CGContext = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in lines.enumerated() {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black,
            ]
            (line as NSString).draw(at: CGPoint(x: 80, y: 660 - 90 * index), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    /// Write pictures as one file.
    ///
    /// - Parameters:
    ///   - images: The pictures, several only for a type that holds them.
    ///   - type: The file's type.
    ///   - properties: Properties of each picture, such as its orientation.
    /// - Returns: The file.
    static func file(_ images: [CGImage], type: String, properties: [CFString: Any] = [:]) -> Data {
        let data: NSMutableData = NSMutableData()
        let destination: CGImageDestination = CGImageDestinationCreateWithData(data, type as CFString, images.count, nil)!
        for image in images {
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A PDF with one picture on each page.
    ///
    /// - Parameters:
    ///   - images: The pictures.
    ///   - password: What opens the file, or `nil`.
    /// - Returns: The file.
    static func pdf(_ images: [CGImage], password: String? = nil) -> Data {
        let data: NSMutableData = NSMutableData()
        var box: CGRect = CGRect(x: 0, y: 0, width: 600, height: 400)
        let details: [CFString: Any] = password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] } ?? [:]
        let context: CGContext = CGContext(
            consumer: CGDataConsumer(data: data)!, mediaBox: &box, details as CFDictionary)!
        for image in images {
            context.beginPDFPage(nil)
            context.draw(image, in: box)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// A file as the core hands it over.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - mime: The type.
    ///   - maxPages: The most pages to read.
    ///   - maxCharacters: The most characters kept.
    /// - Returns: The file.
    static func scanned(_ data: Data, _ mime: String, maxPages: UInt32 = 30, maxCharacters: UInt32 = 200_000) -> ScannedFile {
        ScannedFile(
            kind: mime == "application/pdf" ? .pdf : .picture, mime: mime, data: data, maxPages: maxPages,
            maxCharacters: maxCharacters)
    }
}

/// The Mac's text recognition on real files.
final class SystemTextRecognizerTests: XCTestCase {
    /// Read a file.
    ///
    /// - Parameter file: The file.
    /// - Returns: The answer.
    private func read(_ file: ScannedFile) -> RecognizedText {
        SystemTextRecognizer(power: NoPowerHold()).recognizeText(file: file)
    }

    /// Read a file that has text.
    ///
    /// - Parameter file: The file.
    /// - Returns: The text, empty after a failed assertion.
    private func text(_ file: ScannedFile) -> String {
        guard case .text(let text) = read(file) else {
            XCTFail("no text")
            return ""
        }
        return text
    }

    /// Lines come from top to bottom, in English and Russian.
    func testAPicture() {
        let image: CGImage = ScanSamples.sheet(["Invoice 4711 for the walrus", "Due on Monday"])
        XCTAssertEqual(
            text(ScanSamples.scanned(ScanSamples.file([image], type: "public.png"), "image/png")),
            "Invoice 4711 for the walrus\nDue on Monday")
        let russian: CGImage = ScanSamples.sheet(["Договор аренды квартиры", "Оплата до пятницы"])
        // macOS 26 reads some of the small letters as capitals.
        XCTAssertEqual(
            text(ScanSamples.scanned(ScanSamples.file([russian], type: "public.jpeg"), "image/jpeg")).lowercased(),
            "договор аренды квартиры\nоплата до пятницы")
    }

    /// A photo taken with the camera on its side is turned first.
    func testATurnedPhoto() {
        let image: CGImage = ScanSamples.sheet(["Boarding pass", "Gate seventeen"])
        let context: CGContext = CGContext(
            data: nil, width: 800, height: 1_200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 800, y: 0)
        context.rotate(by: .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1_200, height: 800))
        // 6: the first row of the file is the right side of the photo.
        let photo: Data = ScanSamples.file(
            [context.makeImage()!], type: "public.jpeg", properties: [kCGImagePropertyOrientation: 6])
        XCTAssertEqual(text(ScanSamples.scanned(photo, "image/jpeg")), "Boarding pass\nGate seventeen")
    }

    /// Every page of a PDF and of a TIFF is read, up to the limits.
    func testPages() {
        let pages: [CGImage] = ["First page", "Second page", "Third page"].map { ScanSamples.sheet([$0]) }
        let pdf: Data = ScanSamples.pdf(pages)
        XCTAssertEqual(text(ScanSamples.scanned(pdf, "application/pdf")), "First page\nSecond page\nThird page")
        XCTAssertEqual(text(ScanSamples.scanned(pdf, "application/pdf", maxPages: 2)), "First page\nSecond page")
        XCTAssertEqual(text(ScanSamples.scanned(pdf, "application/pdf", maxCharacters: 5)), "First page")
        let tiff: Data = ScanSamples.file(pages, type: "public.tiff")
        XCTAssertEqual(text(ScanSamples.scanned(tiff, "image/tiff")), "First page\nSecond page\nThird page")
    }

    /// A blank sheet has no text; a broken or locked file is a failure.
    func testNoText() {
        let blank: CGImage = ScanSamples.sheet([])
        XCTAssertEqual(read(ScanSamples.scanned(ScanSamples.file([blank], type: "public.png"), "image/png")), .nothingFound)
        XCTAssertEqual(read(ScanSamples.scanned(ScanSamples.pdf([blank]), "application/pdf")), .nothingFound)
        XCTAssertEqual(read(ScanSamples.scanned(Data("no picture".utf8), "image/png")), .failed)
        XCTAssertEqual(read(ScanSamples.scanned(Data("%PDF-1.4 cut".utf8), "application/pdf")), .failed)
        let cut: Data = ScanSamples.file([ScanSamples.sheet(["Hello"])], type: "public.png").prefix(60)
        XCTAssertEqual(read(ScanSamples.scanned(cut, "image/png")), .failed)
        XCTAssertEqual(read(ScanSamples.scanned(ScanSamples.pdf([blank], password: "secret"), "application/pdf")), .failed)
    }

    /// A page is never larger in memory than the limit.
    func testPagesAreBounded() throws {
        let huge: NSMutableData = NSMutableData()
        var box: CGRect = CGRect(x: 0, y: 0, width: 14_000, height: 7_000)
        let context: CGContext = CGContext(consumer: CGDataConsumer(data: huge)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let pages: ScanPages = try XCTUnwrap(ScanPages(file: ScanSamples.scanned(huge as Data, "application/pdf")))
        let page: CGImage = try XCTUnwrap(pages.image(at: 0))
        XCTAssertEqual([page.width, page.height], [3_500, 1_750])
    }

    /// Nothing is read on battery or after `stop()`, and the file is kept.
    func testWaiting() {
        let file: ScannedFile = ScanSamples.scanned(
            ScanSamples.file([ScanSamples.sheet(["Hello"])], type: "public.png"), "image/png")
        let power: ScriptedPower = ScriptedPower()
        let recognizer: SystemTextRecognizer = SystemTextRecognizer(power: power)
        power.set(.battery)
        XCTAssertEqual(recognizer.recognizeText(file: file), .tryAgain)
        power.set(nil)
        XCTAssertEqual(recognizer.recognizeText(file: file), .text(text: "Hello"))
        recognizer.stop()
        XCTAssertEqual(recognizer.recognizeText(file: file), .tryAgain)
    }
}

/// The background loop that reads scans.
@MainActor
final class ScanLoopTests: XCTestCase {
    /// A small file with text.
    private let file: ScannedFile = ScanSamples.scanned(
        ScanSamples.file([ScanSamples.sheet(["Hello"])], type: "public.png"), "image/png")

    /// A model over a fake with scripted power conditions.
    ///
    /// - Returns: The fake, the power script and the model.
    private func makeApp() -> (FakeMailService, ScriptedPower, AppModel) {
        let service: FakeMailService = FakeMailService()
        let power: ScriptedPower = ScriptedPower()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, power: power)
        )
        return (service, power, model)
    }

    /// One file a round, off the main thread, until none waits.
    func testRounds() async {
        let (service, power, model) = makeApp()
        service.setScans([file, file])
        power.set(.battery)
        let held: ScanRound = await model.scanRound()
        XCTAssertEqual(held, .held)
        XCTAssertEqual(service.answersToScans, [])
        power.set(nil)
        let rounds: [ScanRound] = [await model.scanRound(), await model.scanRound(), await model.scanRound()]
        XCTAssertEqual(rounds, [.worked, .worked, .idle])
        XCTAssertEqual(service.answersToScans, [.text(text: "Hello"), .text(text: "Hello")])
        XCTAssertEqual(service.mainThreadCalls, 0)
        service.setScans([file], error: RimuError.Storage(message: "disk"))
        let failed: ScanRound = await model.scanRound()
        XCTAssertEqual(failed, .failed)
        XCTAssertTrue(model.activity.entries.isEmpty)
    }

    /// The loop works through the files; after a quit was prepared it reads none.
    func testTheLoopAndTheQuit() async throws {
        let (service, _, model) = makeApp()
        service.setScans([file, file])
        model.startReadingScans(pauses: ScanPauses(worked: .zero, idle: .milliseconds(5), held: .zero, failed: .zero))
        let deadline: Date = Date().addingTimeInterval(20)
        while service.answersToScans.count < 2 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(service.answersToScans.count, 2)
        await model.stopForQuit()
        service.setScans([file])
        let round: ScanRound = await model.scanRound()
        XCTAssertEqual(round, .held)
        XCTAssertEqual(service.answersToScans.last, .tryAgain)
        XCTAssertEqual(model.scanTask?.isCancelled, true)
    }

    /// Every round outcome has a pause, and working is the shortest.
    func testPauses() {
        let pauses: ScanPauses = .standard
        for round: ScanRound in [.idle, .held, .failed] {
            XCTAssertGreaterThan(pauses.after(round), pauses.after(.worked))
        }
    }
}
