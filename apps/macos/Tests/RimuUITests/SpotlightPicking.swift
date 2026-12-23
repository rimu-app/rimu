import RimuCore
import XCTest

@testable import RimuUI

/// Tests that pick messages in Spotlight and then answer what is in front.
@MainActor
protocol SpotlightPicking {}

extension SpotlightPicking {
    /// Pick a message in Spotlight.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - model: The model.
    func pick(_ id: UInt64, in model: AppModel) async {
        await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: id))
    }

    /// Answer the message a new reply goes to, and send it.
    ///
    /// - Parameters:
    ///   - sender: The message whose sender has to get it, with its quote.
    ///   - model: The model.
    ///   - service: The fake.
    ///   - name: What the failure names.
    func assertReplyGoes(to sender: UInt64, from model: AppModel, _ service: FakeMailService, _ name: String) async throws {
        await model.openQuickReply(nil, in: model.quickReplyPlace())
        let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply, name)
        quick.setUserText("An answer")
        await model.sendQuickReply(quick.press)
        XCTAssertEqual(service.sentDrafts.map(\.to), [["sender\(sender)@example.com"]], name)
        XCTAssertEqual(service.sentDrafts.first?.markdown.contains("> quoted \(sender)"), true, name)
    }
}
