import Foundation

@testable import PlingBuddySDK

/// Counts what the fakes do, so the runner can tell when the brain has settled.
final class Activity {
  private(set) var count = 0
  func bump() { count += 1 }
}

/// A clock only the scenario moves. Sleepers wake when the clock reaches their
/// deadline exactly; a relaunch drops the ended process's sleepers unwoken.
final class FakeClock: Clock {
  private struct Sleeper {
    let id: Int
    let deadline: Int64
    let continuation: CheckedContinuation<Void, Error>
  }

  let start: Date
  private let activity: Activity
  private let lock = NSLock()
  private var milliseconds: Int64 = 0
  private var sleepers: [Sleeper] = []
  private var cancelledIds: Set<Int> = []
  private var nextId = 0

  init(start: Date, activity: Activity) {
    self.start = start
    self.activity = activity
  }

  nonisolated var now: Date {
    lock.lock()
    defer { lock.unlock() }
    return start.addingTimeInterval(Double(milliseconds) / 1000)
  }

  @MainActor
  func sleep(milliseconds duration: Int64) async throws {
    let (id, deadline) = register(duration)
    activity.bump()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        lock.lock()
        if cancelledIds.contains(id) {
          lock.unlock()
          continuation.resume(throwing: CancellationError())
          return
        }
        sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
        lock.unlock()
      }
    } onCancel: {
      lock.lock()
      cancelledIds.insert(id)
      let index = sleepers.firstIndex { $0.id == id }
      let sleeper = index.map { sleepers.remove(at: $0) }
      lock.unlock()
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  private func register(_ duration: Int64) -> (Int, Int64) {
    lock.lock()
    defer { lock.unlock() }
    nextId += 1
    return (nextId, milliseconds + max(0, duration))
  }

  /// Wakes the earliest sleeper due at the current time; answers whether there was one.
  func wakeDue() -> Bool { wakeEarliest(atOrBefore: currentMilliseconds()) }

  /// The earliest deadline at or before `limit`, if any sleeper has one.
  func earliestDeadline(atOrBefore limit: Int64) -> Int64? {
    lock.lock()
    defer { lock.unlock() }
    return sleepers.map(\.deadline).filter { $0 <= limit }.min()
  }

  func currentMilliseconds() -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    return milliseconds
  }

  func set(milliseconds value: Int64) {
    lock.lock()
    milliseconds = value
    lock.unlock()
    activity.bump()
  }

  /// A relaunch: the ended process's sleepers never wake.
  func dropSleepers() {
    lock.lock()
    sleepers.removeAll()
    lock.unlock()
  }

  private func wakeEarliest(atOrBefore limit: Int64) -> Bool {
    lock.lock()
    guard let index = sleepers.indices.filter({ sleepers[$0].deadline <= limit }).min(by: { sleepers[$0].deadline < sleepers[$1].deadline || (sleepers[$0].deadline == sleepers[$1].deadline && sleepers[$0].id < sleepers[$1].id) }) else {
      lock.unlock()
      return false
    }
    let sleeper = sleepers.remove(at: index)
    lock.unlock()
    activity.bump()
    sleeper.continuation.resume()
    return true
  }
}
