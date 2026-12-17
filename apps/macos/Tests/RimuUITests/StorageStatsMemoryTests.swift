import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The Activity footer's statistics are shown at once: remembered from the
/// last measurement, and measured again in the background.
@MainActor
final class StorageStatsMemoryTests: XCTestCase {
    /// A model on a fake service.
    ///
    /// - Parameter memory: Where the last statistics are remembered.
    /// - Returns: The fake and the model.
    private func makeApp(memory: StorageStatsMemory) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            storageStatsMemory: memory
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// How often the size on disk was measured.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The number of `storageStats` calls.
    private func walks(_ service: FakeMailService) -> Int {
        service.calls.filter { $0 == "storageStats" }.count
    }

    /// The remembered statistics are shown without measuring anything.
    func testRememberedStatsAreShownWithoutMeasuring() async {
        let remembered: StorageStats = StorageStats(messages: 237_276, unindexed: 0, bytes: 17_300_000_000)
        let (service, model) = await makeApp(memory: MemoryStorageStatsMemory(stats: remembered))
        let before: Int = service.mainThreadCalls
        await model.restoreStorageStats()
        XCTAssertEqual(model.activity.storage, remembered)
        XCTAssertEqual(walks(service), 0)
        XCTAssertEqual(service.mainThreadCalls, before)
    }

    /// Statistics measured meanwhile are not replaced by the remembered ones.
    func testRememberedStatsDoNotReplaceMeasuredOnes() async {
        let remembered: StorageStats = StorageStats(messages: 1, unindexed: 0, bytes: 1)
        let (service, model) = await makeApp(memory: MemoryStorageStatsMemory(stats: remembered))
        service.setStorageStats(StorageStats(messages: 9, unindexed: 0, bytes: 90))
        await model.refreshStorageStats()
        await model.restoreStorageStats()
        XCTAssertEqual(model.activity.storage?.messages, 9)
    }

    /// Each measurement is remembered for the next launch.
    func testMeasuredStatsAreRemembered() async {
        let memory: MemoryStorageStatsMemory = MemoryStorageStatsMemory()
        let (service, model) = await makeApp(memory: memory)
        let measured: StorageStats = StorageStats(messages: 12, unindexed: 3, bytes: 4_096)
        service.setStorageStats(measured)
        await model.refreshStorageStats()
        XCTAssertEqual(memory.load(), measured)
    }

    /// With nothing remembered, the message count is read first (no walk of
    /// the store) and stands alone until the size is measured.
    func testMessageCountIsShownBeforeTheSize() async {
        let (service, model) = await makeApp(memory: MemoryStorageStatsMemory())
        service.setStorageStats(StorageStats(messages: 5, unindexed: 0, bytes: 77))
        let before: Int = service.mainThreadCalls
        await model.refreshMessageCount()
        XCTAssertNil(model.activity.storage)
        XCTAssertEqual(model.activity.messageCount, 5)
        XCTAssertEqual(walks(service), 0)
        XCTAssertEqual(service.mainThreadCalls, before)
    }

    /// With remembered statistics, the fresh count replaces the remembered
    /// one and the remembered size stays until it is measured again.
    func testMessageCountUpdatesRememberedStats() async {
        let remembered: StorageStats = StorageStats(messages: 4, unindexed: 0, bytes: 70)
        let (service, model) = await makeApp(memory: MemoryStorageStatsMemory(stats: remembered))
        await model.restoreStorageStats()
        service.setStorageStats(StorageStats(messages: 6, unindexed: 1, bytes: 99))
        await model.refreshMessageCount()
        XCTAssertEqual(model.activity.storage, StorageStats(messages: 6, unindexed: 1, bytes: 70))
    }

    /// Asking again while a measurement runs joins it instead of walking
    /// the store a second time.
    func testConcurrentRefreshesMeasureOnce() async {
        let (service, model) = await makeApp(memory: MemoryStorageStatsMemory())
        service.setStorageStats(StorageStats(messages: 2, unindexed: 0, bytes: 8))
        async let first: Void = model.refreshStorageStats()
        async let second: Void = model.refreshStorageStats()
        _ = await (first, second)
        XCTAssertEqual(walks(service), 1)
        XCTAssertEqual(model.activity.storage?.bytes, 8)
        await model.refreshStorageStats()
        XCTAssertEqual(walks(service), 2, "a later refresh measures again")
    }

    /// The footer's text: the whole line, the count alone, or nothing.
    func testFooterLine() {
        let locale: Locale = Locale(identifier: "en_US")
        let stats: StorageStats = StorageStats(messages: 237_276, unindexed: 0, bytes: 17_300_000_000)
        XCTAssertEqual(
            ActivityFormat.footerLine(storage: stats, messageCount: 3, locale: locale),
            "237,276 messages · 17.3 GB on this Mac")
        XCTAssertEqual(ActivityFormat.footerLine(storage: nil, messageCount: 237_276, locale: locale), "237,276 messages")
        XCTAssertEqual(ActivityFormat.footerLine(storage: nil, messageCount: nil, locale: locale), "")
    }

    /// The file keeps the statistics between launches and reads nothing
    /// from a missing or damaged file.
    func testFileMemoryRoundTrip() throws {
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rimu-stats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let memory: FileStorageStatsMemory = FileStorageStatsMemory(directory: directory)
        XCTAssertNil(memory.load())
        let stats: StorageStats = StorageStats(messages: 237_276, unindexed: 4, bytes: 17_300_000_000)
        memory.save(stats)
        XCTAssertEqual(FileStorageStatsMemory(directory: directory).load(), stats)
        let file: URL = directory.appendingPathComponent(FileStorageStatsMemory.fileName)
        try Data("not json".utf8).write(to: file)
        XCTAssertNil(memory.load())
    }
}
