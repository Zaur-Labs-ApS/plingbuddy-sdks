import XCTest

@testable import PlingBuddySDK

final class DataRulesTests: XCTestCase {
  func testTheBaseUrlMustBeHttpsExceptForALocalDevelopmentBackend() {
    let allowed = [
      ("https://example.com/push", "https://example.com/push/"),
      ("http://localhost:8000", "http://localhost:8000/"),
      ("http://127.0.0.1:8000/", "http://127.0.0.1:8000/"),
      ("http://[::1]:8000", "http://[::1]:8000/"),
      ("http://192.168.1.20:8000", "http://192.168.1.20:8000/"),
      ("http://172.16.0.5", "http://172.16.0.5/"),
    ]
    for (url, normalized) in allowed { XCTAssertEqual(try DataRules.baseUrl(url), normalized, url) }

    for url in ["http://example.com/", "http://172.32.0.1/", "http://8.8.8.8/", "http://192.168.1.300/", "ftp://example.com/", "example.com", "https://example.com/?a=1"] {
      XCTAssertThrowsError(try DataRules.baseUrl(url), url) { error in XCTAssertEqual((error as? InvalidArgument)?.field, "baseUrl") }
    }
  }
}
