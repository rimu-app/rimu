import SwiftUI
import XCTest

@testable import RimuUI

/// Account shapes: the picker's order, the stored names, the colour of a
/// first shape, the outlines, and choosing a shape in place of the icon.
@MainActor
final class AccountShapeTests: XCTestCase {
    /// A store over preferences, with accounts 4, 2 and 8 in sidebar order.
    ///
    /// - Parameter preferences: Where the choices are kept.
    /// - Returns: The store.
    private func makeStore(_ preferences: MemoryPreferences) -> AccountIconStore {
        let store: AccountIconStore = AccountIconStore()
        store.use(preferences: preferences)
        store.sync(accounts: [4, 2, 8])
        return store
    }

    /// The shapes stored in preferences.
    ///
    /// - Parameter preferences: The store.
    /// - Returns: Account id to stored name; `nil` when none were ever stored.
    private func stored(_ preferences: MemoryPreferences) -> [String: String]? {
        preferences.object(forKey: "accounts.shapes") as? [String: String]
    }

    // MARK: - Rules

    /// Six shapes and six colours in the designed order, named for VoiceOver.
    func testShapesAndColoursInPickerOrder() {
        XCTAssertEqual(AccountShapeKind.allCases.map(\.title), ["Circle", "Ring", "Square", "Diamond", "Triangle", "Cross"])
        XCTAssertEqual(AccountShapeColor.allCases.map(\.title), ["Blue", "Green", "Amber", "Coral", "Pink", "Violet"])
    }

    /// Every shape in every colour reads back from its stored name; nothing else reads.
    func testStoredNames() {
        XCTAssertEqual(AccountShape(kind: .circle, color: .blue).storedName, "circle.blue")
        for kind in AccountShapeKind.allCases {
            for color in AccountShapeColor.allCases {
                let shape: AccountShape = AccountShape(kind: kind, color: color)
                XCTAssertEqual(AccountShape(storedName: shape.storedName), shape)
            }
        }
        for bad in ["", "circle", "circle.", ".blue", "circle.teal", "star.blue", "circle.blue.", "Circle.Blue", "circle blue"] {
            XCTAssertNil(AccountShape(storedName: bad), bad)
        }
    }

    /// A first shape gets the first colour no other account uses; blue when all are taken.
    func testFirstUnusedColour() {
        XCTAssertEqual(AccountShapes.firstUnusedColor(taken: []), .blue)
        XCTAssertEqual(AccountShapes.firstUnusedColor(taken: [.blue, .amber]), .green)
        XCTAssertEqual(AccountShapes.firstUnusedColor(taken: Set(AccountShapeColor.allCases)), .blue)
    }

    /// Arrow keys move along the shapes and the colours and stop at the ends;
    /// a row without the choice starts at its first cell.
    func testNeighbourAlongEachRow() {
        let kinds: [AccountShapeKind] = AccountShapeKind.allCases
        XCTAssertEqual(AccountPickerRow.neighbour(of: .circle, in: kinds, step: 1), .ring)
        XCTAssertEqual(AccountPickerRow.neighbour(of: .circle, in: kinds, step: -1), .circle)
        XCTAssertEqual(AccountPickerRow.neighbour(of: .cross, in: kinds, step: 1), .cross)
        XCTAssertEqual(AccountPickerRow.neighbour(of: nil, in: kinds, step: 1), .circle)
        XCTAssertEqual(AccountPickerRow.neighbour(of: .violet, in: AccountShapeColor.allCases, step: -1), .pink)
        XCTAssertEqual(AccountIcons.neighbour(of: nil, step: 1), .mail)
    }

    /// Every shape's outline parses and is centred in the 16 pt box at the
    /// designed size: a 10 pt view box drawn at 12.
    func testOutlines() {
        let sizes: [AccountShapeKind: CGSize] = [
            .circle: CGSize(width: 10.8, height: 10.8), .ring: CGSize(width: 10.8, height: 10.8),
            .square: CGSize(width: 9.6, height: 9.6), .diamond: CGSize(width: 11.85, height: 11.85),
            .triangle: CGSize(width: 11.72, height: 10.63), .cross: CGSize(width: 10.8, height: 10.8),
        ]
        for kind in AccountShapeKind.allCases {
            let bounds: CGRect = kind.layer.path.cgPath.boundingBoxOfPath
            XCTAssertEqual(bounds.width, sizes[kind]?.width ?? 0, accuracy: 0.02, kind.rawValue)
            XCTAssertEqual(bounds.height, sizes[kind]?.height ?? 0, accuracy: 0.02, kind.rawValue)
            XCTAssertEqual(bounds.midX, 8, accuracy: 0.02, kind.rawValue)
            XCTAssertEqual(bounds.midY, 8, accuracy: 0.05, kind.rawValue)
        }
        // Beside the exact middle: level with a corner of the outline, macOS 26 counts a point inside as outside.
        let center: CGPoint = CGPoint(x: 8.1, y: 8.2)
        XCTAssertFalse(AccountShapeKind.ring.layer.path.contains(center, eoFill: true), "the ring has a hole")
        for kind in AccountShapeKind.allCases where kind != .ring {
            XCTAssertTrue(kind.layer.path.contains(center, eoFill: true), kind.rawValue)
        }
    }

    // MARK: - Store

    /// Accounts keep their icon until a shape is picked: none is given one,
    /// and nothing is stored.
    func testNoAccountGetsAShapeByItself() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let store: AccountIconStore = makeStore(preferences)
        XCTAssertEqual(store.mark(for: 4), .icon(.mail))
        XCTAssertEqual(store.mark(at: 1), .icon(.user))
        XCTAssertEqual(store.mark(at: 7), .icon(.mail), "no account there")
        XCTAssertTrue(store.shapes.isEmpty)
        XCTAssertNil(stored(preferences))
    }

    /// Each choice is saved at once; another shape keeps the colour, another
    /// account's first shape gets a free colour, and all is there after a relaunch.
    func testChoosingShapesAndColours() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let store: AccountIconStore = makeStore(preferences)
        store.choose(AccountShapeKind.triangle, for: 4)
        XCTAssertEqual(stored(preferences), ["4": "triangle.blue"])
        store.choose(AccountShapeColor.coral, for: 4)
        XCTAssertEqual(stored(preferences), ["4": "triangle.coral"])
        store.choose(AccountShapeKind.ring, for: 4)
        XCTAssertEqual(store.mark(at: 0), .shape(AccountShape(kind: .ring, color: .coral)), "the colour stays")
        store.choose(AccountShapeKind.ring, for: 2)
        store.choose(AccountShapeKind.cross, for: 8)
        XCTAssertEqual(stored(preferences), ["4": "ring.coral", "2": "ring.blue", "8": "cross.green"])

        let relaunched: AccountIconStore = makeStore(preferences)
        XCTAssertEqual(relaunched.shapes, store.shapes)
        XCTAssertEqual(relaunched.mark(for: 8), .shape(AccountShape(kind: .cross, color: .green)))
    }

    /// Choosing an icon, the account's old one or another, removes the shape;
    /// the icons stay stored as before all along, for a version without shapes.
    func testBackToTheIcon() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let store: AccountIconStore = makeStore(preferences)
        let icons: [String: String]? = preferences.object(forKey: "accounts.icons") as? [String: String]
        XCTAssertEqual(icons, ["4": "mail", "2": "user", "8": "briefcase"])
        store.choose(AccountShapeKind.square, for: 4)
        XCTAssertEqual(preferences.object(forKey: "accounts.icons") as? [String: String], icons)
        XCTAssertEqual(store.icon(for: 4), .mail)

        store.choose(Icon.mail, for: 4)
        XCTAssertEqual(store.mark(for: 4), .icon(.mail))
        XCTAssertEqual(stored(preferences), [:])

        store.choose(AccountShapeKind.square, for: 4)
        store.choose(Icon.heart, for: 4)
        XCTAssertEqual(store.mark(for: 4), .icon(.heart))
        XCTAssertEqual(makeStore(preferences).mark(for: 4), .icon(.heart))

        store.choose(AccountShapeColor.pink, for: 4)
        XCTAssertEqual(store.mark(for: 4), .icon(.heart), "a colour alone chooses no shape")
        store.choose(AccountShapeKind.square, for: 4)
        store.choose(Icon.search, for: 4)
        XCTAssertEqual(
            store.mark(for: 4), .shape(AccountShape(kind: .square, color: .blue)), "only the picker's icons can be chosen")
    }

    /// A colour of an account that is not in the sidebar any more is free.
    func testARemovedAccountDoesNotHoldItsColour() {
        let store: AccountIconStore = makeStore(MemoryPreferences())
        store.choose(AccountShapeKind.circle, for: 2)
        store.sync(accounts: [4, 8])
        store.choose(AccountShapeKind.circle, for: 4)
        XCTAssertEqual(store.shapes[4]?.color, .blue)
    }

    /// Stored values that are not a known shape and colour are skipped, one by one.
    func testUnreadableStoredValuesAreIgnored() {
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(
            ["4": "circle.teal", "2": "diamond.violet", "8": 3, "x": "ring.blue", "9": "star.blue"] as [String: Any],
            forKey: AccountIconStore.shapesKey)
        let store: AccountIconStore = makeStore(preferences)
        XCTAssertEqual(store.shapes, [2: AccountShape(kind: .diamond, color: .violet)])
        XCTAssertEqual(store.mark(for: 4), .icon(.mail))
        preferences.set("ring.blue", forKey: AccountIconStore.shapesKey)
        XCTAssertTrue(makeStore(preferences).shapes.isEmpty)
    }

    /// The snapshot hook shows shapes in sidebar order and writes nothing.
    func testSnapshotSampleStaysInMemory() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let store: AccountIconStore = makeStore(preferences)
        AccountShapeSnapshotSample.apply(environment: ["RIMU_SNAPSHOT_ACCOUNT_SHAPES": "ring.pink,-,cross.green"], to: store)
        XCTAssertEqual(store.mark(at: 0), .shape(AccountShape(kind: .ring, color: .pink)))
        XCTAssertEqual(store.mark(at: 1), .icon(.user))
        XCTAssertEqual(store.mark(at: 2), .shape(AccountShape(kind: .cross, color: .green)))
        store.choose(AccountShapeKind.square, for: 2)
        XCTAssertNil(stored(preferences))
    }

    // MARK: - Colours

    /// marker/<colour> is avatar/<colour>-fg in every built-in set, except
    /// for the three that needed more contrast.
    func testMarkerTokens() {
        let pairs: [(ThemeToken, ThemeToken)] = [
            (.markerBlue, .avatarBlueFg), (.markerGreen, .avatarGreenFg), (.markerAmber, .avatarAmberFg),
            (.markerCoral, .avatarCoralFg), (.markerPink, .avatarPinkFg), (.markerViolet, .avatarVioletFg),
        ]
        let exceptions: [String: String] = [
            "Catppuccin light marker/amber": "#9B6101", "Catppuccin light marker/pink": "#A9539B",
            "Solarized dark marker/pink": "#E06FA6",
        ]
        var found: Set<String> = []
        for theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                for (marker, avatar) in pairs {
                    let name: String = "\(theme.name) \(mode) \(marker.rawValue)"
                    XCTAssertEqual(set[marker].hex, exceptions[name] ?? set[avatar].hex, name)
                    if exceptions[name] != nil {
                        found.insert(name)
                    }
                }
            }
        }
        XCTAssertEqual(found, Set(exceptions.keys))
    }

    /// Of the built-in themes only Mono draws every shape in one colour. An
    /// imported theme does when its six colours are equal in light and dark.
    func testThemesWithOneShapeColour() throws {
        XCTAssertEqual(BuiltInThemes.all.filter(\.hasOneShapeColor).map(\.name), ["Mono"])

        /// A theme whose shapes are grey in light mode.
        ///
        /// - Parameter darkBlue: The blue shape in dark mode, where the others are #C4C4C4.
        /// - Returns: The theme, read from a file.
        func theme(darkBlue: String) throws -> Theme {
            let names: [String] = ["blue", "green", "amber", "coral", "pink", "violet"]
            let light: [String: String] = Dictionary(uniqueKeysWithValues: names.map { ("marker/\($0)", "#4F4F4F") })
            var dark: [String: String] = Dictionary(uniqueKeysWithValues: names.map { ("marker/\($0)", "#C4C4C4") })
            dark["marker/blue"] = darkBlue
            let file: [String: Any] = ["rimu_theme": 1, "name": "Grey", "light": light, "dark": dark]
            return try ThemeFile.parse(JSONSerialization.data(withJSONObject: file), origin: .builtIn)
        }
        XCTAssertTrue(try theme(darkBlue: "#C4C4C4").hasOneShapeColor)
        XCTAssertFalse(try theme(darkBlue: "#89B4FA").hasOneShapeColor, "the colours differ in dark mode")
    }

    /// The colours follow the shapes while a shape is chosen, but not in a
    /// theme that draws them all alike; they are back in the next theme.
    func testColoursAreOfferedOnlyWhereTheyDiffer() {
        defer { ActiveTheme.shared.apply(BuiltInThemes.standard) }

        /// The width of the shape row: 188 for six cells, 397 with the divider and six colours.
        ///
        /// - Parameter chosen: The chosen shape.
        /// - Returns: The width in points.
        func width(_ chosen: AccountShape?) -> CGFloat {
            NSHostingView(rootView: AccountShapePicker(chosen: chosen, onChooseKind: { _ in }, onChooseColor: { _ in }))
                .fittingSize.width
        }
        let shape: AccountShape = AccountShape(kind: .circle, color: .coral)
        ActiveTheme.shared.apply(BuiltInThemes.arctic)
        XCTAssertEqual(width(nil), 188)
        XCTAssertEqual(width(shape), 397)
        ActiveTheme.shared.apply(BuiltInThemes.mono)
        XCTAssertEqual(width(shape), 188)
        ActiveTheme.shared.apply(BuiltInThemes.rimu)
        XCTAssertEqual(width(shape), 397)
    }

    /// A shape stands at 3:1 or more on the fills of sidebar and list
    /// rows, hovered and selected too, in every built-in set.
    func testMarkersStandOutOnRows() {
        let markers: [ThemeToken] = [.markerBlue, .markerGreen, .markerAmber, .markerCoral, .markerPink, .markerViolet]
        for theme in BuiltInThemes.all {
            for (mode, set) in [("light", theme.light), ("dark", theme.dark)] {
                for marker in markers {
                    for fill in [ThemeToken.bgSidebar, .bgWindow, .bgSurface, .bgElevated, .bgHover, .bgSelected] {
                        XCTAssertGreaterThanOrEqual(
                            Contrast.ratio(set[marker], set[fill]), 3,
                            "\(theme.name) \(mode) \(marker.rawValue) on \(fill.rawValue)")
                    }
                }
            }
        }
    }
}
