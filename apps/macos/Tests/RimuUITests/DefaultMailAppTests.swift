import XCTest

@testable import RimuUI

/// A registry held in memory.
@MainActor
final class FakeMailHandlerRegistry: MailHandlerRegistry {
    /// The app that opens `mailto:` links.
    var current: URL?
    /// Whether the user refuses the system's confirmation.
    var refuses: Bool = false
    /// The apps that asked to become the default.
    var requests: [URL] = []

    /// The current app.
    func defaultMailApp() -> URL? {
        current
    }

    /// Record the request and apply it unless refused.
    func makeDefaultMailApp(_ app: URL) async throws {
        requests.append(app)
        if refuses {
            throw CocoaError(.userCancelled)
        }
        current = app
    }
}

/// Whether Rimu is the Mac's mail app, and making it so.
@MainActor
final class DefaultMailAppTests: XCTestCase {
    /// Rimu's bundle.
    private let rimu: URL = URL(fileURLWithPath: "/Applications/Rimu.app")
    /// Another mail app.
    private let other: URL = URL(fileURLWithPath: "/System/Applications/Mail.app")

    /// Another app is the default until Rimu asks and the system agrees.
    func testMakingRimuTheDefault() async {
        let registry: FakeMailHandlerRegistry = FakeMailHandlerRegistry()
        registry.current = other
        let model: DefaultMailApp = DefaultMailApp(registry: registry, bundleURL: rimu)
        XCTAssertFalse(model.isDefault)
        XCTAssertTrue(model.canMakeDefault)

        await model.makeDefault()
        XCTAssertEqual(registry.requests, [rimu])
        XCTAssertTrue(model.isDefault)
        XCTAssertFalse(model.canMakeDefault)

        await model.makeDefault()
        XCTAssertEqual(registry.requests.count, 1, "nothing is asked once it is the default")
    }

    /// A refused confirmation leaves things as they were.
    func testARefusalChangesNothing() async {
        let registry: FakeMailHandlerRegistry = FakeMailHandlerRegistry()
        registry.current = other
        registry.refuses = true
        let model: DefaultMailApp = DefaultMailApp(registry: registry, bundleURL: rimu)
        await model.makeDefault()
        XCTAssertFalse(model.isDefault)
        XCTAssertTrue(model.canMakeDefault)
        XCTAssertFalse(model.isChanging)
    }

    /// The record is read again on request, and the same bundle under another spelling counts.
    func testRefreshFollowsTheSystem() {
        let registry: FakeMailHandlerRegistry = FakeMailHandlerRegistry()
        let model: DefaultMailApp = DefaultMailApp(registry: registry, bundleURL: rimu)
        XCTAssertFalse(model.isDefault, "no app registered")
        registry.current = URL(fileURLWithPath: "/Applications/../Applications/Rimu.app/")
        model.refresh()
        XCTAssertTrue(model.isDefault)
        registry.current = other
        model.refresh()
        XCTAssertFalse(model.isDefault)
    }

    /// A run without a bundle is never the default and cannot ask.
    func testADevelopmentRunCannotBeTheDefault() async {
        let registry: FakeMailHandlerRegistry = FakeMailHandlerRegistry()
        let debug: URL = URL(fileURLWithPath: "/Users/me/rimu/.build/debug")
        registry.current = debug
        let model: DefaultMailApp = DefaultMailApp(registry: registry, bundleURL: debug)
        XCTAssertFalse(model.isDefault)
        XCTAssertFalse(model.canMakeDefault)
        await model.makeDefault()
        XCTAssertTrue(registry.requests.isEmpty)
    }

    /// The test run itself has no bundle: its shared model can ask for nothing.
    func testTheSharedModelOfATestRunCannotAsk() {
        XCTAssertFalse(DefaultMailApp.shared.isPackaged)
        XCTAssertFalse(DefaultMailApp.shared.canMakeDefault)
    }

    /// The sample registry of a snapshot run keeps its change in memory.
    func testTheSampleRegistryStaysInMemory() async {
        let registry: SampleMailHandlerRegistry = SampleMailHandlerRegistry()
        let model: DefaultMailApp = DefaultMailApp(registry: registry, bundleURL: rimu)
        XCTAssertFalse(model.isDefault)
        await model.makeDefault()
        XCTAssertTrue(model.isDefault)
        XCTAssertEqual(registry.current, rimu)
    }
}
