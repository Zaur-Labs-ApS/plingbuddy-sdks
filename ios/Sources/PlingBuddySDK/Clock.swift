import Foundation

/// The time and waiting the brain uses, so tests can move time themselves.
protocol Clock: AnyObject {
  var now: Date { get }
  /// Waits `milliseconds`; throws `CancellationError` when the waiting task is cancelled.
  func sleep(milliseconds: Int64) async throws
}

final class SystemClock: Clock {
  var now: Date { Date() }

  func sleep(milliseconds: Int64) async throws {
    try await Task.sleep(nanoseconds: UInt64(max(0, milliseconds)) * 1_000_000)
  }
}

/// Runs `operation` on the main actor and answers its value, or nil when it
/// takes longer than `milliseconds` on `clock`. Unlike a task group, it never
/// waits for a slow operation to notice its cancellation: an app's callback
/// may not.
@MainActor
func withTimeout<Value>(milliseconds: Int64, clock: Clock, _ operation: @escaping @MainActor () async -> Value) async -> Value? {
  var finished = false
  var operationTask: Task<Void, Never>?
  var timerTask: Task<Void, Never>?
  return await withTaskCancellationHandler {
    await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
      operationTask = Task { @MainActor in
        let value = await operation()
        guard !finished else { return }
        finished = true
        timerTask?.cancel()
        continuation.resume(returning: value)
      }
      timerTask = Task { @MainActor in
        // A cancelled sleep is the caller's own cancellation (the operation's
        // success sets `finished` first): answer nil now rather than wait for it.
        try? await clock.sleep(milliseconds: milliseconds)
        guard !finished else { return }
        finished = true
        operationTask?.cancel()
        continuation.resume(returning: nil)
      }
    }
  } onCancel: {
    Task { @MainActor in
      operationTask?.cancel()
      timerTask?.cancel()
    }
  }
}
