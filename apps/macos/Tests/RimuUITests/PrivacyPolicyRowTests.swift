import XCTest

@testable import RimuUI

/// The link to the privacy policy.
@MainActor
final class PrivacyPolicyRowTests: XCTestCase {
    /// The address is a page of Rimu's own website, over HTTPS.
    func testTheAddressIsOnRimusWebsite() throws {
        let url: URL = try XCTUnwrap(URL(string: PrivacyPolicyRow.address))
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host(), "rimu.email")
        XCTAssertEqual(url.path(), "/privacy/")
    }
}
