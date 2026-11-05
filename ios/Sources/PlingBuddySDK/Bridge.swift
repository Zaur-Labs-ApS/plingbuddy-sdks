import Foundation
import PlingBuddyExtension

/// The operations the bridge forwards to; `PlingBuddy` in production, a fake in tests.
@MainActor
protocol BridgeTarget: AnyObject {
  func initialize(_ configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: [String: Any]?)
  func login(_ externalId: String, identityToken: String?)
  func logout()
  func setRecipientData(_ recipientData: RecipientData)
  func setNotificationPreference(_ preference: NotificationPreference)
  func setTags(_ tags: [String: Any])
  func removeTags(_ keys: [String])
  func setDeviceProperties(_ properties: [String: Any])
  /// Saves the deletion before it returns, so a command after it is held; the outcome is awaited.
  func deleteRecipient() -> DeletionWaiter
  func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> Bool
  func permissionStatus() async -> PermissionStatus
  func pushToken() async -> String?
  func setErrorListener(_ listener: ((PlingBuddyError) -> Void)?)
}

/// The framework-neutral command API of `spec/bridge.md`, so a framework SDK
/// (Flutter, React Native, ...) is only a translation layer. Arguments,
/// results and event payloads are JSON text, and results and events are
/// delivered on the main thread.
///
/// The bridge validates arguments and applies defaults, so wrappers don't
/// repeat the rules; the data rules are checked behind it and reported as
/// `error` events.
@MainActor
public final class Bridge {
  static let errorEvent = "error"
  static let identityTokenRequested = "identityTokenRequested"
  static let notImplemented = "not_implemented"
  static let malformedArguments = "malformed_arguments"
  static let maxBufferedEvents = 50
  static let identityTokenTimeout: Int64 = 10_000

  private struct OpenRequest {
    let id: String
    let externalId: String
    let continuation: CheckedContinuation<String?, Error>
  }

  private let target: BridgeTarget
  private let clock: Clock
  private var listener: ((String, String) -> Void)?
  private var buffered: [(String, String)] = []
  private var openRequest: OpenRequest?

  init(target: BridgeTarget, clock: Clock) {
    self.target = target
    self.clock = clock
    target.setErrorListener { [weak self] error in
      let payload: [String: Any] = ["code": error.code, "message": error.message, "field": error.field ?? NSNull(), "transient": error.transient]
      Task { @MainActor in self?.emit(Self.errorEvent, Json.objectText(payload)) }
    }
  }

  /// Runs `command` with `argumentsJson`, a JSON object, and answers through
  /// `completion`: the result as JSON text, or the error code `not_implemented`
  /// or `malformed_arguments`. An argument the command doesn't know is ignored.
  public func handle(_ command: String, argumentsJson: String, completion: @escaping (_ resultJson: String?, _ code: String?, _ message: String?) -> Void) {
    let text = argumentsJson.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let arguments = Json.object(from: text.isEmpty ? "{}" : text) else {
      completion(nil, Self.malformedArguments, "The arguments aren't a JSON object")
      return
    }
    do {
      try run(command, Arguments(arguments), completion)
    } catch let malformed as MalformedArgument {
      completion(nil, Self.malformedArguments, malformed.message)
    } catch {
      completion(nil, Self.malformedArguments, "The arguments couldn't be read")
    }
  }

  /// Attaches `listener`, or detaches it with nil. Events raised while none is
  /// attached are kept, at most 50 (oldest dropped), and delivered in order on
  /// attach; an open identity token request is delivered too while its 10 s run.
  public func setEventListener(_ listener: ((_ name: String, _ payloadJson: String) -> Void)?) {
    self.listener = listener
    guard let listener else { return }
    let delivered = buffered + (openRequest.map { [(Self.identityTokenRequested, requestPayload($0))] } ?? [])
    buffered.removeAll()
    for (name, payload) in delivered { listener(name, payload) }
  }

  private func run(_ command: String, _ arguments: Arguments, _ completion: @escaping (String?, String?, String?) -> Void) throws {
    let done: (Any?) -> Void = { completion(Json.text($0), nil, nil) }
    switch command {
    case "initialize":
      let provider: IdentityTokenProvider? = try arguments.bool("hasIdentityTokenProvider") == true
        ? { [weak self] externalId in try await self?.requestIdentityToken(externalId) ?? nil } : nil
      let configuration = Configuration(
        applicationId: try arguments.requiredString("applicationId"),
        baseUrl: try arguments.string("baseUrl") ?? PlingBuddy.productionUrl,
        showNotificationsInForeground: try arguments.bool("showNotificationsInForeground"),
        fetchLocaleAndTimezone: try arguments.bool("fetchLocaleAndTimezone") ?? false,
        identityTokenProvider: provider)
      let recipientData = try arguments.object("recipientData").map { try Self.recipientData(Arguments($0)) }
      target.initialize(configuration, externalId: try arguments.string("externalId"), recipientData: recipientData, deviceProperties: try arguments.object("deviceProperties"))
      done(nil)
    case "login":
      target.login(try arguments.requiredString("externalId"), identityToken: try arguments.string("identityToken"))
      done(nil)
    case "logout":
      target.logout()
      done(nil)
    case "setRecipientData":
      target.setRecipientData(try Self.recipientData(arguments))
      done(nil)
    case "setNotificationPreference":
      target.setNotificationPreference(try Self.notificationPreference("preference", try arguments.requiredString("preference")))
      done(nil)
    case "setTags":
      target.setTags(try arguments.requiredObject("tags"))
      done(nil)
    case "removeTags":
      target.removeTags(try arguments.requiredStrings("keys"))
      done(nil)
    case "setDeviceProperties":
      target.setDeviceProperties(try arguments.requiredObject("properties"))
      done(nil)
    case "askForPermission":
      let prompt = try arguments.object("settingsPrompt").map { json -> SettingsPrompt in
        let promptArguments = Arguments(json)
        return SettingsPrompt(
          title: try promptArguments.string("title"), message: try promptArguments.string("message"),
          openButton: try promptArguments.string("openButton"), cancelButton: try promptArguments.string("cancelButton"))
      }
      let target = target
      Task { @MainActor in done(await target.askForPermission(prompt)) }
    case "deleteRecipient":
      let waiter = target.deleteRecipient()
      Task { @MainActor in done(await waiter.value.rawValue) }
    case "permissionStatus":
      let target = target
      Task { @MainActor in done(await target.permissionStatus().rawValue) }
    case "pushToken":
      let target = target
      Task { @MainActor in done(await target.pushToken()) }
    case "provideIdentityToken":
      let requestId = try arguments.requiredString("requestId")
      let token = try arguments.string("token")
      let failed = try arguments.bool("failed") ?? false
      if let request = openRequest, request.id == requestId {
        openRequest = nil
        if failed {
          request.continuation.resume(throwing: IdentityTokenRequestFailed())
        } else {
          request.continuation.resume(returning: token)
        }
      }
      done(nil)
    default:
      completion(nil, Self.notImplemented, "Unknown command \(command)")
    }
  }

  /// The provider behind `hasIdentityTokenProvider`: raises
  /// `identityTokenRequested` and waits up to 10 s for the matching
  /// `provideIdentityToken`. A reply with `failed`, no answer in time and a
  /// request replaced by a newer one throw `IdentityTokenRequestFailed`, so
  /// the SDK asks again later.
  private func requestIdentityToken(_ externalId: String) async throws -> String? {
    let id = UUID().uuidString.lowercased()
    let clock = clock
    let timer = Task { @MainActor [weak self] in
      do { try await clock.sleep(milliseconds: Self.identityTokenTimeout) } catch { return }
      guard let self, let request = self.openRequest, request.id == id else { return }
      self.openRequest = nil
      request.continuation.resume(throwing: IdentityTokenRequestFailed())
    }
    defer { timer.cancel() }
    return try await withCheckedThrowingContinuation { continuation in
      if let earlier = openRequest { earlier.continuation.resume(throwing: IdentityTokenRequestFailed()) }
      let request = OpenRequest(id: id, externalId: externalId, continuation: continuation)
      openRequest = request
      listener?(Self.identityTokenRequested, requestPayload(request))
    }
  }

  private func requestPayload(_ request: OpenRequest) -> String {
    Json.objectText(["requestId": request.id, "externalId": request.externalId])
  }

  private func emit(_ name: String, _ payload: String) {
    guard let listener else {
      if buffered.count == Self.maxBufferedEvents { buffered.removeFirst() }
      buffered.append((name, payload))
      return
    }
    listener(name, payload)
  }

  private static func recipientData(_ arguments: Arguments) throws -> RecipientData {
    RecipientData(
      email: try arguments.string("email"), country: try arguments.string("country"), language: try arguments.string("language"),
      timezone: try arguments.string("timezone"), metadata: try arguments.object("metadata"),
      notificationPreference: try arguments.string("notificationPreference").map { try notificationPreference("notificationPreference", $0) })
  }

  /// A wrapper maps its own enum to the raw value, so any other value is its bug, like a wrong JSON type.
  private static func notificationPreference(_ name: String, _ value: String) throws -> NotificationPreference {
    guard let preference = NotificationPreference(rawValue: value) else {
      throw MalformedArgument(message: "\(name) must be \"all\" or \"required\"")
    }
    return preference
  }

  private struct MalformedArgument: Error {
    let message: String
  }

  /// A command's arguments, read with the types `spec/bridge.md` gives them.
  private struct Arguments {
    let json: [String: Any]
    init(_ json: [String: Any]) { self.json = json }

    func string(_ name: String) throws -> String? {
      switch json[name] {
      case nil, is NSNull: return nil
      case let value as String: return value
      default: throw MalformedArgument(message: "\(name) must be a string")
      }
    }

    func requiredString(_ name: String) throws -> String {
      guard let value = try string(name) else { throw MalformedArgument(message: "\(name) is required") }
      return value
    }

    func bool(_ name: String) throws -> Bool? {
      switch json[name] {
      case nil, is NSNull: return nil
      case let value as NSNumber where Json.isBool(value): return value.boolValue
      default: throw MalformedArgument(message: "\(name) must be true or false")
      }
    }

    func object(_ name: String) throws -> [String: Any]? {
      switch json[name] {
      case nil, is NSNull: return nil
      case let value as [String: Any]: return value
      default: throw MalformedArgument(message: "\(name) must be an object")
      }
    }

    func requiredObject(_ name: String) throws -> [String: Any] {
      guard let value = try object(name) else { throw MalformedArgument(message: "\(name) is required") }
      return value
    }

    func requiredStrings(_ name: String) throws -> [String] {
      guard let values = json[name] as? [Any], values.allSatisfy({ $0 is String }) else {
        throw MalformedArgument(message: "\(name) must be an array of strings")
      }
      return values.compactMap { $0 as? String }
    }
  }
}
