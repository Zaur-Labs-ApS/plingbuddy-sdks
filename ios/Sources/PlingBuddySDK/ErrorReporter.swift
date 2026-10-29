import Foundation
import os

/// Reports errors to the system log and the app's error listener instead of
/// throwing. Messages are written by the SDK itself: a platform error's own
/// message usually holds the URL, which names the installation, so only its
/// type is ever mentioned.
final class ErrorReporter {
  private let lock = NSLock()
  private var storedListener: ((PlingBuddyError) -> Void)?
  private let post: (@escaping () -> Void) -> Void
  private let log = Logger(subsystem: "dk.zaur.plingbuddy", category: "sdk")

  /// - Parameter post: Runs the listener call; the main queue in production.
  init(post: @escaping (@escaping () -> Void) -> Void) {
    self.post = post
  }

  var listener: ((PlingBuddyError) -> Void)? {
    get { lock.lock(); defer { lock.unlock() }; return storedListener }
    set { lock.lock(); storedListener = newValue; lock.unlock() }
  }

  func report(_ code: ErrorCode, _ message: String, field: String? = nil) {
    let error = PlingBuddyError(code: code.rawValue, message: message, field: field, transient: code.isTransient)
    // Info, not an error, for what passes by itself: being offline is normal.
    if code.isTransient {
      log.info("\(code.rawValue, privacy: .public): \(message, privacy: .public)")
    } else {
      log.error("\(code.rawValue, privacy: .public): \(message, privacy: .public)")
    }
    guard let current = listener else { return }
    post { current(error) }
  }

  func report(_ invalid: InvalidArgument) {
    report(.invalidArgument, invalid.message, field: invalid.field)
  }
}
