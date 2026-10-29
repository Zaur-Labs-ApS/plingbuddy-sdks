import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

/// Answers every request with `answer` instead of the network, and records them.
/// With `holdsRequests`, it records them but never answers, like a backend
/// that doesn't respond.
final class StubURLProtocol: URLProtocol {
  static var answer: Result<Int, URLError> = .success(204)
  static var holdsRequests = false
  /// Answers a 307 redirecting there instead of `answer`, when set.
  static var redirectsTo: URL?
  static var requests: [(url: URL, body: [String: Any])] = []

  /// A session whose requests this protocol answers.
  static func session() -> URLSession {
    URLSession(configuration: configuration())
  }

  static func configuration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return configuration
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    // URLSession hands the body over as a stream.
    var body = Data()
    if let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(buffer, count: count)
      }
      stream.close()
    }
    let decoded = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    Self.requests.append((url: request.url!, body: decoded))
    if Self.holdsRequests { return }
    if let target = Self.redirectsTo, request.url?.host != target.host {
      let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
      var redirected = request
      redirected.url = target
      client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    switch Self.answer {
    case .success(let status):
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case .failure(let error):
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}
