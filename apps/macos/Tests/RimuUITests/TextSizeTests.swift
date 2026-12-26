import AppKit
import XCTest

@testable import RimuUI

/// Settings › Appearance › Text size: the sizes, the store, the window
/// model, the scaled type and the layout calculators at each size.
@MainActor
final class TextSizeTests: XCTestCase {
    /// Put the app back at Default and following the system.
    override func tearDown() async throws {
        TextScale.shared.apply(.default)
        ActiveTheme.shared.apply(BuiltInThemes.standard)
        NSApp?.appearance = nil
    }

    /// The factor and title every size is expected to have.
    ///
    /// - Parameter size: The size.
    /// - Returns: Its factor and segment label.
    private func expected(_ size: TextSize) -> (scale: CGFloat, title: String) {
        switch size {
        case .small: return (0.92, "Small")
        case .default: return (1, "Default")
        case .large: return (1.15, "Large")
        case .larger: return (1.30, "Larger")
        }
    }

    /// Every size has its factor and title, in segment order.
    func testEverySizeHasItsScaleAndTitle() {
        XCTAssertEqual(TextSize.allCases, [.small, .default, .large, .larger])
        for size in TextSize.allCases {
            XCTAssertEqual(size.scale, expected(size).scale, "\(size)")
            XCTAssertEqual(size.title, expected(size).title, "\(size)")
        }
        XCTAssertEqual(TextSize.allCases.map(\.title), ["Small", "Default", "Large", "Larger"])
    }

    /// Default is exactly 1, and at 1 every length, half-point or not, comes back bit for bit.
    func testDefaultIsIdentity() {
        XCTAssertEqual(TextSize.default.scale, 1.0)
        for value: CGFloat in [0.5, 6.2, 8.25, 11, 12.5, 13, 18.5, 34.5, 228] {
            XCTAssertEqual(TextScale.scaled(value, by: 1), value)
            XCTAssertEqual(Typography.size(value, factor: 1), value)
        }
        XCTAssertEqual(TextScale.shared.size, .default)
        XCTAssertEqual(Metrics.scaled(18), 18)
        XCTAssertEqual(Typography.size(13), 13)
        XCTAssertEqual(Typography.captionTracking, 0.06)
        XCTAssertEqual(Typography.messageEditorLineHeight, 22)
        XCTAssertEqual(Typography.messageEditorFont().pointSize, 14)
    }

    /// The text styles at each size, rounded to half a point.
    func testTypographySizesAtEachScale() {
        let bases: [CGFloat] = [17, 13, 12, 11, 14]
        let wanted: [TextSize: [CGFloat]] = [
            .small: [15.5, 12, 11, 10, 13],
            .default: [17, 13, 12, 11, 14],
            .large: [19.5, 15, 14, 12.5, 16],
            .larger: [22, 17, 15.5, 14.5, 18],
        ]
        for size in TextSize.allCases {
            XCTAssertEqual(bases.map { Typography.size($0, factor: size.scale) }, wanted[size], "\(size)")
        }
    }

    /// The active size drives `Typography`, `Metrics` and the AppKit fonts, and posts a change once.
    func testActiveSizeScalesFontsAndMetrics() {
        let posts: LockedBox<Int> = LockedBox(0)
        let token: NSObjectProtocol = NotificationCenter.default.addObserver(
            forName: TextScale.didChangeNotification, object: nil, queue: nil) { _ in posts.update { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }
        TextScale.shared.apply(.large)
        TextScale.shared.apply(.large)
        XCTAssertEqual(posts.value, 1)
        XCTAssertEqual(Metrics.factor, 1.15)
        XCTAssertEqual(Typography.size(13), 15)
        XCTAssertEqual(Metrics.scaled(18), 20.5)
        XCTAssertEqual(Typography.messageEditorFont().pointSize, 16)
        XCTAssertEqual(Typography.nsSystemFont(13).pointSize, 15)
        XCTAssertEqual(Typography.messageEditorLineHeight, 25.5)
        XCTAssertEqual(Typography.captionTracking, 0.06 * 1.15, accuracy: 0.0001)
    }

    /// The size is kept in the store (Default when unset or unknown); a
    /// snapshot run's in-memory size is not written.
    func testPersistence() {
        let store: MemoryPreferences = MemoryPreferences()
        XCTAssertEqual(AppearanceSettings(store: store).textSize, .default)
        let first: AppearanceSettings = AppearanceSettings(store: store)
        first.textSize = .larger
        XCTAssertEqual(AppearanceSettings(store: store).textSize, .larger)
        first.persistsTextSize = false
        first.textSize = .small
        XCTAssertEqual(AppearanceSettings(store: store).textSize, .larger)
        store.set("huge", forKey: "appearance.textSize")
        XCTAssertEqual(AppearanceSettings(store: store).textSize, .default)
        XCTAssertEqual(DevSnapshot.textSize(named: "Large"), .large)
        XCTAssertNil(DevSnapshot.textSize(named: "huge"))
        XCTAssertNil(DevSnapshot.textSize(named: nil))
    }

    /// Choosing a size in Settings stores it and applies it app-wide at once.
    func testWindowModelChangesTheSize() async {
        let rig: Rig = await Rig.make()
        for size in TextSize.allCases.reversed() {
            rig.model.setTextSize(size)
            XCTAssertEqual(rig.model.appearance.textSize, size)
            XCTAssertEqual(TextScale.shared.size, size)
        }
    }

    /// The calculators give the designed numbers at Default and grow at Large.
    func testLayoutCalculatorsScale() {
        let entries: [RowMenuEntry] = RowMenu.conversation(isRead: true, isStarred: false, usesLabels: false)
        XCTAssertEqual(RowMenu.size(of: entries, scale: 1), RowMenu.size(of: entries))
        XCTAssertEqual(RowMenu.width(scale: 1), 228)
        XCTAssertEqual(RowMenu.width(scale: 1.15), 262)
        XCTAssertEqual(RowMenu.rowHeight(scale: 1.15), 32)
        let items: Int = entries.filter { if case .item = $0 { return true } else { return false } }.count
        let separators: Int = entries.count - items
        XCTAssertEqual(
            RowMenu.size(of: entries, scale: 1.15).height,
            CGFloat(items) * 32 + CGFloat(separators) * RowMenu.separatorHeight + 2 * RowMenu.padding)

        XCTAssertEqual(TabsMenuLayout.height(rows: 3, scale: 1), TabsMenuLayout.height(rows: 3))
        XCTAssertEqual(TabsMenuLayout.rowHeight(scale: 1), 34.5)
        XCTAssertEqual(TabsMenuLayout.rowHeight(scale: 1.15), 37.5)
        XCTAssertEqual(TabsMenuLayout.height(rows: 3, scale: 1.15), 3 * 37.5 + 12)
        XCTAssertEqual(TabsMenuLayout.width(scale: 1.3), 442)

        XCTAssertEqual(TabBarLayout(available: 1184, count: 3, scale: 1), TabBarLayout(available: 1184, count: 3))
        let large: TabBarLayout = TabBarLayout(available: 1184, count: 3, scale: 1.15)
        XCTAssertEqual(large.tabWidth, 253)
        XCTAssertFalse(large.showsMenu)
        let crowded: TabBarLayout = TabBarLayout(available: 1184, count: 12, scale: 1.15)
        XCTAssertEqual(crowded.tabWidth, 142.5)
        XCTAssertEqual(crowded.menuButtonWidth, 32)
        XCTAssertFalse(crowded.showsKeys)

        XCTAssertEqual(MessageRowView.minimumHeight(showsSnippet: true, scale: 1), 76)
        XCTAssertEqual(MessageRowView.minimumHeight(showsSnippet: false, scale: 1), 58)
        XCTAssertEqual(MessageRowView.minimumHeight(showsSnippet: true, scale: 1.15), 87.5)
        XCTAssertEqual(MessageRowView.minimumHeight(showsSnippet: true, scale: 0.92), 70)

        let now: Date = Date(timeIntervalSince1970: 1_796_117_400)
        XCTAssertEqual(
            LaterPicker.size(of: .menu, purpose: .snooze, now: now, scale: 1),
            LaterPicker.size(of: .menu, purpose: .snooze, now: now))
        XCTAssertEqual(LaterPicker.size(of: .menu, purpose: .snooze, now: now, scale: 1.3).width, 296.5)
        XCTAssertEqual(LaterPicker.size(of: .pick, purpose: .snooze, now: now, scale: 1.15), CGSize(width: 345, height: 140.5))

        XCTAssertEqual(
            QuickReplyLayout.bodyHeight(textHeight: 10, paneHeight: 900, scale: 1),
            QuickReplyLayout.bodyHeight(textHeight: 10, paneHeight: 900))
        XCTAssertGreaterThan(
            QuickReplyLayout.bodyHeight(textHeight: 10, paneHeight: 900, scale: 1.3),
            QuickReplyLayout.bodyHeight(textHeight: 10, paneHeight: 900))
    }
}
