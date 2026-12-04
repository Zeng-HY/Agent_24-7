import Foundation
import XCTest
import MacCore

final class LocalAssetTests: XCTestCase {
    func testOnlyKnownBundleAssets() throws {
        XCTAssertEqual(LocalAsset.resolve(try XCTUnwrap(URL(string: "teleply://desktop/status.js")))?.mime, "text/javascript")
        for input in ["https://desktop/status.html", "teleply://elsewhere/status.js", "teleply://desktop/../backend/mode",
                      "teleply://desktop/%2e%2e/python", "teleply://desktop/status.js?path=other", "teleply://user@desktop/status.js"] {
            XCTAssertNil(LocalAsset.resolve(try XCTUnwrap(URL(string: input))), input)
        }
    }
}
