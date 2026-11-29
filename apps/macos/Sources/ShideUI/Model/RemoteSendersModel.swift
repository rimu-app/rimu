import Foundation
import Observation

/// The senders whose remote content always loads, for Settings › Remote
/// content, read from the core (`remoteSenders`).
@MainActor
@Observable
public final class RemoteSendersModel {
    /// The senders' lower-cased addresses, sorted.
    public private(set) var addresses: [String] = []
    /// The sender whose removal failed, shown as a banner until a removal works.
    public internal(set) var removalFailure: String?

    /// The Danger banner for a failed removal: "Couldn't remove <address>",
    /// "Nothing was changed.", "Retry".
    public var removalFailureBanner: BannerContent? {
        removalFailure.map {
            BannerContent(kind: .danger, title: "Couldn't remove \($0)", detail: "Nothing was changed.", action: "Retry")
        }
    }

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the list off the main thread; a failure keeps the old list.
    public func load() async {
        let service: MailService = self.service
        if let loaded = try? await Background.run({ try service.remoteSenders() }) {
            addresses = loaded
        }
    }
}
