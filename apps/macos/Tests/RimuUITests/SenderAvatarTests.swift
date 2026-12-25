import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Sender avatars: the initials and colour rules, the setting, logo decoding
/// and the in-memory logo store over the fake service (no network).
@MainActor
final class SenderAvatarTests: XCTestCase {
    // MARK: Initials

    /// First and last word of the name; one word gives one letter; non-Latin names work.
    func testInitialsFromTheName() {
        XCTAssertEqual(AvatarInitials.of(name: "Anna Petrova", email: "anna@petrova.studio"), "AP")
        XCTAssertEqual(AvatarInitials.of(name: "Anna Maria Petrova", email: nil), "AP")
        XCTAssertEqual(AvatarInitials.of(name: "GitHub", email: "noreply@github.com"), "G")
        XCTAssertEqual(AvatarInitials.of(name: "Ольга Иванова", email: nil), "ОИ")
        XCTAssertEqual(AvatarInitials.of(name: "tomás ruiz", email: nil), "TR")
        XCTAssertEqual(AvatarInitials.of(name: "\"Mira Chen\"", email: nil), "MC", "quotes are not letters")
        XCTAssertEqual(AvatarInitials.of(name: "🎉 Party Team", email: nil), "PT", "words without letters are skipped")
    }

    /// Without a usable name: the first letter of the address, else "?".
    func testInitialsFromTheAddress() {
        XCTAssertEqual(AvatarInitials.of(name: nil, email: "kag.so@example.org"), "K")
        XCTAssertEqual(AvatarInitials.of(name: "", email: "z@example.org"), "Z")
        XCTAssertEqual(AvatarInitials.of(name: "anna@x.org", email: "anna@x.org"), "A", "a name that is an address")
        XCTAssertEqual(AvatarInitials.of(name: "  ", email: nil), "?")
        XCTAssertEqual(AvatarInitials.of(name: nil, email: nil), "?")
    }

    /// The plain avatars keep the rule from before sender avatars.
    func testPlainInitialsAreUnchanged() {
        XCTAssertEqual(AvatarInitials.plain(of: "Anna Petrova"), "AP")
        XCTAssertEqual(AvatarInitials.plain(of: "anna.p@x.org"), "AP")
        XCTAssertEqual(AvatarInitials.plain(of: "Anna Maria Petrova"), "AM")
        XCTAssertEqual(AvatarInitials.plain(of: ""), "?")
        XCTAssertEqual(AvatarInitials.plain(of: "'Amazon Web Services' via AWS Accounts Owners"), "AW", "quotes are not letters")
        XCTAssertEqual(AvatarInitials.plain(of: "\"Mira Chen\""), "MC")
        XCTAssertEqual(AvatarInitials.plain(of: "- Party Team"), "PT", "words without letters are skipped")
        XCTAssertEqual(AvatarInitials.plain(of: "' -"), "?")
        XCTAssertEqual(MessageFromRow.initials(of: "Mira Chen"), "MC")
    }

    // MARK: Colour

    /// The colour depends only on the address (case and spaces aside) and is stable.
    func testColourIsPickedFromTheAddress() {
        XCTAssertEqual(AvatarColor.picked(for: "Anna@Petrova.Studio "), AvatarColor.picked(for: "anna@petrova.studio"))
        // FNV-1a 32 of the empty string is 0x811C9DC5; modulo 8 that is 5 (pink).
        XCTAssertEqual(AvatarColor.picked(for: ""), .pink)
        // FNV-1a 32 of "a" is 0xE40C292C; modulo 8 that is 4 (coral).
        XCTAssertEqual(AvatarColor.picked(for: "a"), .coral)
        let sender: AvatarSender = AvatarSender(name: "Anna Petrova", email: "anna@petrova.studio")
        XCTAssertEqual(sender.color, AvatarColor.picked(for: "anna@petrova.studio"))
        XCTAssertEqual(AvatarSender(name: "Anna", email: nil).color, AvatarColor.picked(for: "Anna"), "the name without an address")
    }

    /// Every colour is reachable from some address.
    func testEveryColourIsPicked() {
        var seen: Set<AvatarColor> = []
        for index: Int in 0..<200 where seen.count < AvatarColor.allCases.count {
            seen.insert(AvatarColor.picked(for: "person\(index)@example.org"))
        }
        XCTAssertEqual(seen, Set(AvatarColor.allCases))
    }

    /// Every colour has its Figma fill and initials colour, in the frame's order.
    func testEveryColourHasItsPaletteColours() {
        XCTAssertEqual(
            AvatarColor.allCases, [.blue, .teal, .green, .amber, .coral, .pink, .violet, .slate])
        for color: AvatarColor in AvatarColor.allCases {
            XCTAssertNotEqual(color.background, color.foreground, "\(color)")
        }
    }

    // MARK: Setting

    /// Sender avatars are on by default and the choice is kept.
    func testSenderAvatarsSetting() {
        let store: MemoryPreferences = MemoryPreferences()
        let first: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertTrue(first.showsSenderAvatars)
        first.showsSenderAvatars = false
        XCTAssertFalse(AppearanceSettings(store: store).showsSenderAvatars)
    }

    /// Company logos are on by default, a choice of their own that is kept.
    func testCompanyLogosSetting() {
        let store: MemoryPreferences = MemoryPreferences()
        let first: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertTrue(first.showsCompanyLogos)
        XCTAssertTrue(first.usesCompanyLogos)
        first.showsCompanyLogos = false
        XCTAssertTrue(first.showsSenderAvatars)
        XCTAssertFalse(first.usesCompanyLogos)
        let second: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertFalse(second.showsCompanyLogos)
        XCTAssertTrue(second.showsSenderAvatars)
    }

    /// Someone who had turned avatars (and with them logos) off keeps logos
    /// off, also after turning avatars on again.
    func testLogosStayOffForSomeoneWhoHadAvatarsOff() {
        let store: MemoryPreferences = MemoryPreferences()
        store.set(false, forKey: AppearanceSettings.Keys.showsSenderAvatars)
        let first: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertFalse(first.showsCompanyLogos)
        first.showsSenderAvatars = true
        XCTAssertFalse(first.usesCompanyLogos)
        XCTAssertFalse(AppearanceSettings(store: store).usesCompanyLogos)
    }

    /// Turning avatars off now hides logos without changing their own choice.
    func testTurningAvatarsOffKeepsTheLogosChoice() {
        let store: MemoryPreferences = MemoryPreferences()
        let first: AppearanceSettings = AppearanceSettings(store: store)
        first.showsSenderAvatars = false
        XCTAssertFalse(first.usesCompanyLogos)
        let second: AppearanceSettings = AppearanceSettings(store: store)
        XCTAssertTrue(second.showsCompanyLogos)
        second.showsSenderAvatars = true
        XCTAssertTrue(second.usesCompanyLogos)
    }

    /// The window model's logo store follows both checkboxes: with logos off,
    /// or avatars off, no message is checked, nothing is read from the cache
    /// and nothing is looked up; the logo is asked for once both are on.
    func testModelLooksNothingUpWithLogosOff() async throws {
        let service: FakeMailService = FakeMailService()
        service.setFoundLogo(logo("github.com", try png(width: 32), .favicon), for: "github.com")
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}))
        model.logos.reset(trustingEverySender: true)
        let choices: [(avatars: Bool, logos: Bool)] = [(true, false), (false, true), (false, false)]
        for choice in choices {
            model.appearance.showsSenderAvatars = choice.avatars
            model.appearance.showsCompanyLogos = choice.logos
            await model.logos.load("github.com")
            await model.logos.load("github.com", provenBy: proof())
        }
        XCTAssertTrue(service.senderLogoFetches.isEmpty)
        for call: String in ["senderLogo", "fetchSenderLogo", "isSenderVerified"] {
            XCTAssertFalse(service.calls.contains(call), call)
        }
        model.appearance.showsSenderAvatars = true
        model.appearance.showsCompanyLogos = true
        await model.logos.load("github.com", provenBy: proof())
        XCTAssertEqual(service.senderLogoFetches.count, 1)
        XCTAssertNotNil(model.logos.image(for: "github.com", provenBy: proof()))
    }

    /// A drawn avatar shows a known logo only while logos are on, and asks
    /// for none while they are off.
    func testAvatarDrawsInitialsWithLogosOff() async throws {
        let service: FakeMailService = FakeMailService()
        service.setFoundLogo(logo("github.com", try png(width: 32), .favicon), for: "github.com")
        let store: MemoryPreferences = MemoryPreferences()
        let appearance: AppearanceSettings = AppearanceSettings(store: store)
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { appearance.usesCompanyLogos })
        logos.reset(trustingEverySender: true)
        let sender: AvatarSender = AvatarSender(name: "GitHub", email: "noreply@github.com", proof: proof())
        let initials: [UInt8] = try picture(SenderAvatar(sender: sender, size: 32))
        appearance.showsCompanyLogos = false
        XCTAssertLessThan(difference(try picture(SenderAvatar(sender: sender, size: 32, logos: logos)), initials), 0.02)
        XCTAssertTrue(service.senderLogoFetches.isEmpty)
        appearance.showsCompanyLogos = true
        await logos.load("github.com", provenBy: proof())
        let drawn: [UInt8] = try picture(SenderAvatar(sender: sender, size: 32, logos: logos))
        XCTAssertGreaterThan(difference(drawn, initials), 0.3, "the logo")
        appearance.showsCompanyLogos = false
        XCTAssertLessThan(
            difference(try picture(SenderAvatar(sender: sender, size: 32, logos: logos)), initials), 0.02,
            "the known logo is not drawn")
        XCTAssertEqual(service.senderLogoFetches.count, 1)
    }

    /// Draw an avatar in the light appearance at two pixels a point.
    ///
    /// - Parameter avatar: The avatar.
    /// - Returns: Its pixels, four bytes each.
    private func picture(_ avatar: SenderAvatar) throws -> [UInt8] {
        let renderer: ImageRenderer = ImageRenderer(content: avatar.environment(\.colorScheme, .light))
        renderer.scale = 2
        let image: CGImage = try XCTUnwrap(renderer.cgImage)
        var pixels: [UInt8] = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context: CGContext = try XCTUnwrap(
            CGContext(
                data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }

    /// How much two pictures differ. The smoothed edges of one picture vary
    /// a little from run to run, so pictures are not compared byte for byte.
    ///
    /// - Parameters:
    ///   - first: A picture's pixels.
    ///   - second: Another's.
    /// - Returns: The share of pixels that clearly differ; 1 for different sizes.
    private func difference(_ first: [UInt8], _ second: [UInt8]) -> Double {
        guard first.count == second.count, !first.isEmpty else {
            return 1
        }
        let differing: Int = stride(from: 0, to: first.count, by: 4).filter { start in
            (start..<start + 4).contains { abs(Int(first[$0]) - Int(second[$0])) > 12 }
        }.count
        return Double(differing) / Double(first.count / 4)
    }

    // MARK: Decoding

    /// PNG and SVG decode; anything else does not.
    func testDecoding() throws {
        XCTAssertNotNil(LogoDecoder.image(from: try png(width: 16)))
        let svg: Data = Data(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\" fill=\"#123\"/></svg>".utf8)
        XCTAssertNotNil(LogoDecoder.image(from: svg))
        XCTAssertNil(LogoDecoder.image(from: Data("<html>not an image</html>".utf8)))
        XCTAssertNil(LogoDecoder.image(from: Data()))
    }

    /// An image with several sizes keeps only the largest.
    func testDecodingKeepsTheLargestSize() throws {
        let image: NSImage = NSImage(size: NSSize(width: 16, height: 16))
        image.addRepresentation(try bitmap(width: 16))
        image.addRepresentation(try bitmap(width: 64))
        image.addRepresentation(try bitmap(width: 32))
        let data: Data = try XCTUnwrap(image.tiffRepresentation)
        let decoded: NSImage = try XCTUnwrap(LogoDecoder.image(from: data))
        XCTAssertEqual(decoded.representations.count, 1)
        XCTAssertEqual(decoded.representations.first?.pixelsWide, 64)
    }

    // MARK: Logo store

    /// While sender avatars are off nothing is read or looked up.
    func testNoLookupsWhenOff() async {
        let service: FakeMailService = FakeMailService()
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { false })
        await logos.load("example.org")
        XCTAssertNil(logos.entries["example.org"])
        XCTAssertTrue(service.senderLogoFetches.isEmpty)
        XCTAssertFalse(service.calls.contains("senderLogo"))
    }

    /// Personal providers have no lookup domain; the domain is remembered per address.
    func testDomains() {
        let service: FakeMailService = FakeMailService()
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        XCTAssertNil(logos.domain(forEmail: "mira@gmail.com"))
        XCTAssertEqual(logos.domain(forEmail: "noreply@GitHub.com"), "github.com")
        XCTAssertEqual(logos.domain(forEmail: "NOREPLY@github.com"), "github.com")
    }

    /// A fresh cached logo is shown without a network lookup.
    func testFreshCacheNeedsNoLookup() async throws {
        let service: FakeMailService = FakeMailService()
        service.setCachedLogo(
            SenderLogoState(logo: logo("github.com", try png(width: 32), .favicon), needsFetch: false), for: "github.com")
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        await logos.load("github.com")
        XCTAssertNotNil(logos.image(for: "github.com"))
        XCTAssertTrue(service.senderLogoFetches.isEmpty)
    }

    /// Nothing cached: one lookup; what it finds is shown, and a second load asks nothing.
    func testLookupWhenNothingIsCached() async throws {
        let service: FakeMailService = FakeMailService()
        service.setFoundLogo(logo("linear.app", try png(width: 32), .favicon), for: "linear.app")
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        await logos.load("linear.app")
        await logos.load("linear.app")
        XCTAssertNotNil(logos.image(for: "linear.app"))
        XCTAssertEqual(service.senderLogoFetches.map(\.domain), ["linear.app"])
        XCTAssertEqual(service.senderLogoFetches.map(\.skipBimi), [false])
    }

    /// No logo anywhere: initials (the entry says none).
    func testNoLogoFound() async {
        let service: FakeMailService = FakeMailService()
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        await logos.load("plain.example")
        XCTAssertEqual(logos.entries["plain.example"], SenderLogoStore.Entry.none)
        XCTAssertNil(logos.image(for: "plain.example"))
    }

    /// A stale cached logo shows at once and is refreshed by a lookup.
    func testStaleLogoShowsWhileRefreshing() async throws {
        let service: FakeMailService = FakeMailService()
        service.setCachedLogo(
            SenderLogoState(logo: logo("old.example", try png(width: 32), .favicon), needsFetch: true), for: "old.example")
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        await logos.load("old.example")
        XCTAssertNotNil(logos.image(for: "old.example"), "the old logo stays when the refresh finds nothing")
        XCTAssertEqual(service.senderLogoFetches.count, 1)
    }

    /// A BIMI SVG NSImage cannot draw (from the cache or the network) is replaced by the favicon.
    func testUndrawableBimiFallsBackToTheFavicon() async throws {
        let broken: SenderLogo = logo("brand.example", Data("<svg broken".utf8), .bimi)
        let service: FakeMailService = FakeMailService()
        service.setFoundLogo(broken, for: "brand.example")
        service.setFoundLogo(logo("brand.example", try png(width: 32), .favicon), for: "brand.example", skipBimi: true)
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        await logos.load("brand.example")
        XCTAssertNotNil(logos.image(for: "brand.example"))
        XCTAssertEqual(service.senderLogoFetches.map(\.skipBimi), [false, true])

        let cachedService: FakeMailService = FakeMailService()
        cachedService.setCachedLogo(SenderLogoState(logo: broken, needsFetch: false), for: "brand.example")
        let cachedLogos: SenderLogoStore = SenderLogoStore(service: cachedService, isEnabled: { true })
        await cachedLogos.load("brand.example")
        XCTAssertEqual(cachedService.senderLogoFetches.map(\.skipBimi), [true], "straight to the favicon")
        XCTAssertNil(cachedLogos.image(for: "brand.example"), "the fake finds no favicon: initials")
    }

    /// A sender the provider does not vouch for keeps initials, and nothing is looked up for it.
    func testAForgedSenderGetsNoLogo() async throws {
        let service: FakeMailService = FakeMailService()
        service.setFoundLogo(logo("bank.example", try png(width: 32), .favicon), for: "bank.example")
        service.setSenderUnverified(1)
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        let forged = SenderLogoStore.Proof(FakeMailService.row(id: 1, read: true))
        await logos.load("bank.example", provenBy: forged)
        XCTAssertNil(logos.image(for: "bank.example", provenBy: forged))
        XCTAssertTrue(service.senderLogoFetches.isEmpty)

        let real = SenderLogoStore.Proof(FakeMailService.row(id: 2, read: true))
        await logos.load("bank.example", provenBy: real)
        await logos.load("bank.example", provenBy: real)
        XCTAssertNotNil(logos.image(for: "bank.example", provenBy: real))
        XCTAssertNil(logos.image(for: "bank.example", provenBy: forged), "the logo is known by now")
        XCTAssertEqual(service.calls.filter { $0 == "isSenderVerified" }.count, 2, "each message is asked about once")
    }

    /// Reset forgets what is known so avatars read the cache again.
    func testReset() async throws {
        let service: FakeMailService = FakeMailService()
        let logos: SenderLogoStore = SenderLogoStore(service: service, isEnabled: { true })
        await logos.load("seeded.example")
        XCTAssertNil(logos.image(for: "seeded.example"))
        try service.storeSenderLogo(domain: "seeded.example", mime: "image/png", bytes: try png(width: 32))
        let generation: Int = logos.generation
        logos.reset()
        XCTAssertEqual(logos.generation, generation + 1)
        await logos.load("seeded.example")
        XCTAssertNotNil(logos.image(for: "seeded.example"))
    }

    /// Snapshot logo files are named after their domain and typed by extension.
    func testSnapshotFileNames() {
        let png: (domain: String, mime: String)? = LogoSnapshotSample.entry(for: URL(fileURLWithPath: "/x/GitHub.com.png"))
        XCTAssertEqual(png?.domain, "github.com")
        XCTAssertEqual(png?.mime, "image/png")
        XCTAssertEqual(LogoSnapshotSample.entry(for: URL(fileURLWithPath: "/x/linear.app.svg"))?.mime, "image/svg+xml")
        XCTAssertEqual(LogoSnapshotSample.entry(for: URL(fileURLWithPath: "/x/a.org.ico"))?.mime, "image/x-icon")
        XCTAssertNil(LogoSnapshotSample.entry(for: URL(fileURLWithPath: "/x/notes.txt")))
    }

    // MARK: Helpers

    /// The proof a message from a listed row gives.
    ///
    /// - Returns: The proof.
    private func proof() -> SenderLogoStore.Proof {
        SenderLogoStore.Proof(FakeMailService.row(id: 2, read: true))
    }

    /// A cached logo record.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - bytes: The image.
    ///   - source: Where it came from.
    /// - Returns: The record.
    private func logo(_ domain: String, _ bytes: Data, _ source: SenderLogoSource) -> SenderLogo {
        SenderLogo(domain: domain, mime: source == .bimi ? "image/svg+xml" : "image/png", bytes: bytes, source: source)
    }

    /// A square opaque bitmap.
    ///
    /// - Parameter width: The side in pixels.
    /// - Returns: The bitmap.
    private func bitmap(width: Int) throws -> NSBitmapImageRep {
        let rep: NSBitmapImageRep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: width, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: 16, height: 16)
        return rep
    }

    /// A square PNG file.
    ///
    /// - Parameter width: The side in pixels.
    /// - Returns: The PNG bytes.
    private func png(width: Int) throws -> Data {
        try XCTUnwrap(try bitmap(width: width).representation(using: .png, properties: [:]))
    }
}
