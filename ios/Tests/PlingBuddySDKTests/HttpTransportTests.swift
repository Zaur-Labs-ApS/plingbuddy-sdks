import XCTest

@testable import PlingBuddySDK

final class HttpTransportTests: XCTestCase {
  override func setUp() {
    StubURLProtocol.answer = .success(204)
    StubURLProtocol.holdsRequests = false
    StubURLProtocol.requests = []
    StubURLProtocol.redirectsTo = URL(string: "https://elsewhere.example.org/collect")
  }

  override func tearDown() {
    StubURLProtocol.redirectsTo = nil
  }

  func testARedirectIsNeverFollowed_soTheSecretAndIdentityTokenOnlyGoToTheConfiguredHost() async throws {
    let transport = URLSessionTransport(configuration: StubURLProtocol.configuration())

    let response = try await transport.execute(
      HttpRequest(method: "PUT", url: "https://example.com/sdk/v1/installations/id/", body: #"{"installation_secret": "secret"}"#))

    XCTAssertEqual(response.status, 307, "the redirect comes back as the answer, which the sync refuses")
    XCTAssertEqual(StubURLProtocol.requests.map(\.url.host), ["example.com"])
  }
}
