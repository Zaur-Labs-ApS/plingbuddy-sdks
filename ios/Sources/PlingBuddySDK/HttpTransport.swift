import Foundation

/// One HTTP request to the backend. The body is JSON text.
struct HttpRequest {
  let method: String
  let url: String
  let body: String
  var headers: [String: String] = [:]
}

/// The backend's answer. Header names are lower-case.
struct HttpResponse {
  let status: Int
  let body: String
  var headers: [String: String] = [:]
}

/// Sends one request; tests replace the network.
protocol HttpTransport: AnyObject {
  /// Sends `request` and answers the response, whatever its status; throws when the backend can't be reached.
  func execute(_ request: HttpRequest) async throws -> HttpResponse
}

/// Sends with a `URLSession` of its own that never follows redirects, so the
/// installation secret and identity tokens only ever go to the configured host.
final class URLSessionTransport: NSObject, HttpTransport, URLSessionTaskDelegate {
  private let configuration: URLSessionConfiguration
  private lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

  /// Sends with an ephemeral session by default; tests pass one whose requests a stub answers.
  init(configuration: URLSessionConfiguration = .ephemeral) {
    configuration.timeoutIntervalForRequest = 20
    self.configuration = configuration
  }

  func execute(_ request: HttpRequest) async throws -> HttpResponse {
    guard let url = URL(string: request.url) else { throw URLError(.badURL) }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = request.method
    urlRequest.httpBody = Data(request.body.utf8)
    urlRequest.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
    urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
    for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
    let (data, response) = try await session.data(for: urlRequest)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var headers: [String: String] = [:]
    for (name, value) in http.allHeaderFields {
      if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
    }
    return HttpResponse(status: http.statusCode, body: String(decoding: data, as: UTF8.self), headers: headers)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
