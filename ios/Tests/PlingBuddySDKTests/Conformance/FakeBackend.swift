import Foundation

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

/// The backend the conformance scenarios script: a model of the installations
/// API and the events endpoints, with scripted answers used first
/// (`spec/conformance/README.md`, *given.backend*).
@MainActor
final class FakeBackend: HttpTransport {
  /// A request the SDK sent; `kind` is `put`, `delete`, `notifications` or `devices`.
  struct Recorded {
    let url: String
    let body: [String: Any]
    let headers: [String: String]

    var path: String { URL(string: url)?.path ?? url }
    var kind: String {
      // URL.path drops the trailing slash.
      if path.hasSuffix("/delete-recipient/") || path.hasSuffix("/delete-recipient") { return "delete" }
      if path.contains("/sdk/v1/installations/") { return "put" }
      return path.hasSuffix("/sdk/v1/events/notifications/") || path.hasSuffix("/sdk/v1/events/notifications") ? "notifications" : "devices"
    }
    var installationId: String? {
      if kind == "put" || kind == "delete" {
        let rest = path.components(separatedBy: "/sdk/v1/installations/").last ?? ""
        return rest.split(separator: "/").first.map(String.init)
      }
      return body["installation_id"] as? String
    }
  }

  private final class Installation {
    let secret: String
    var revision: Int64
    let createdRevision: Int64
    init(secret: String, revision: Int64, createdRevision: Int64) {
      self.secret = secret
      self.revision = revision
      self.createdRevision = createdRevision
    }
  }

  private final class Answer {
    let request: String
    let status: Int?
    let error: String?
    let body: String
    let headers: [String: String]
    var times: Int
    let hold: Bool
    init(request: String, status: Int?, error: String?, body: String, headers: [String: String], times: Int, hold: Bool) {
      self.request = request
      self.status = status
      self.error = error
      self.body = body
      self.headers = headers
      self.times = times
      self.hold = hold
    }
    func matches(_ kind: String) -> Bool { times > 0 && (request == kind || (request == "events" && (kind == "notifications" || kind == "devices"))) }
  }

  private let activity: Activity
  private(set) var requests: [Recorded] = []
  private var installations: [String: Installation] = [:]
  private var answers: [Answer] = []
  private var held: [CheckedContinuation<Void, Error>] = []
  private var waiting: [Int: CheckedContinuation<Void, Error>] = [:]
  private var nextWaitId = 0

  init(activity: Activity) {
    self.activity = activity
  }

  func seed(id: String, secret: String, revision: Int64, createdRevision: Int64) {
    installations[id] = Installation(secret: secret, revision: revision, createdRevision: createdRevision)
  }

  func knows(_ id: String) -> Bool { installations[id] != nil }

  func addAnswers(_ json: [[String: Any]], placeholders: Placeholders) {
    for answer in json {
      let body: String
      switch answer["body"] {
      case let text as String: body = placeholders.given(text)
      case .some(let value): body = placeholders.given(Json.text(value))
      case nil: body = ""
      }
      let headers = (answer["headers"] as? [String: String] ?? [:]).reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
      answers.append(
        Answer(
          request: answer["request"] as? String ?? "", status: (answer["status"] as? NSNumber)?.intValue, error: answer["error"] as? String,
          body: body, headers: headers, times: (answer["times"] as? NSNumber)?.intValue ?? 1, hold: answer["hold"] as? Bool ?? false))
    }
  }

  /// Answers the oldest held request; false when none is held.
  func release() -> Bool {
    guard !held.isEmpty else { return false }
    activity.bump()
    held.removeFirst().resume()
    return true
  }

  /// A relaunch: held requests belong to the process that ended.
  func forgetHeld() { held.removeAll() }

  func execute(_ request: HttpRequest) async throws -> HttpResponse {
    activity.bump()
    let recorded = Recorded(url: request.url, body: Json.object(from: request.body) ?? [:], headers: request.headers)
    requests.append(recorded)
    if let answer = answers.first(where: { $0.matches(recorded.kind) }) {
      answer.times -= 1
      if answer.hold { try await wait { self.held.append($0) } }
      switch answer.error {
      case "network": throw URLError(.notConnectedToInternet)
      case "timeout": try await wait { _ in }
      case "committed_then_network":
        _ = model(recorded)
        throw URLError(.notConnectedToInternet)
      default: break
      }
      if let status = answer.status { return HttpResponse(status: status, body: answer.body, headers: answer.headers) }
    }
    activity.bump()
    return model(recorded)
  }

  private func model(_ recorded: Recorded) -> HttpResponse {
    switch recorded.kind {
    case "put": return installationModel(recorded)
    case "delete": return deleteModel(recorded)
    default: return eventsModel(recorded)
    }
  }

  private func deleteModel(_ request: Recorded) -> HttpResponse {
    let id = request.installationId ?? ""
    guard let installation = installations[id], installation.secret == request.body["installation_secret"] as? String else {
      return HttpResponse(status: 404, body: "{}")
    }
    installations[id] = nil
    return HttpResponse(status: 204, body: "")
  }

  /// Suspends until `register`'s continuation is resumed or the task is cancelled.
  private func wait(_ register: @escaping (CheckedContinuation<Void, Error>) -> Void) async throws {
    nextWaitId += 1
    let id = nextWaitId
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        waiting[id] = continuation
        register(continuation)
      }
    } onCancel: {
      Task { @MainActor in
        self.waiting.removeValue(forKey: id)?.resume(throwing: CancellationError())
      }
    }
    waiting[id] = nil
  }

  private func installationModel(_ request: Recorded) -> HttpResponse {
    let id = request.installationId ?? ""
    guard id.range(of: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$", options: .regularExpression) != nil else {
      return HttpResponse(status: 404, body: "{}")
    }
    let secret = request.body["installation_secret"] as? String ?? ""
    let revision = (request.body["revision"] as? NSNumber)?.int64Value ?? 0
    guard let installation = installations[id] else {
      installations[id] = Installation(secret: secret, revision: revision, createdRevision: revision)
      return HttpResponse(status: 201, body: "")
    }
    guard installation.secret == secret else { return HttpResponse(status: 404, body: "{}") }
    if revision < installation.revision { return HttpResponse(status: 409, body: #"{"revision": \#(installation.revision)}"#) }
    if revision == installation.revision && revision == installation.createdRevision { return HttpResponse(status: 201, body: "") }
    installation.revision = revision
    return HttpResponse(status: 204, body: "")
  }

  private func eventsModel(_ request: Recorded) -> HttpResponse {
    guard let installation = installations[request.installationId ?? ""], installation.secret == request.body["installation_secret"] as? String else {
      return HttpResponse(status: 400, body: #"{"installation_id": ["Installation not found."]}"#)
    }
    let count = (request.body["events"] as? [Any])?.count ?? 0
    guard (1...100).contains(count) else { return HttpResponse(status: 400, body: #"{"events": ["Invalid."]}"#) }
    return HttpResponse(status: 204, body: "")
  }
}
