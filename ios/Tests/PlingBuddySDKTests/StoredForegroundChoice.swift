import Foundation

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

/// Points `ForegroundPresentation` at a throwaway state file, which is where
/// the app's foreground choice is read from.
@MainActor
enum StoredForegroundChoice {
  /// A state file in `directory` holding `show`, or no file for nil.
  static func use(_ show: Bool?, in directory: URL) {
    guard let show else {
      ForegroundPresentation.stateFile = { nil }
      return
    }
    let state = State(
      applicationId: "app-1", baseUrl: "https://example.com/", installationId: "installation-id",
      installationSecret: "installation-secret", anchor: "device-a")
    state.showNotificationsInForeground = show
    let file = directory.appendingPathComponent("foreground_state.json")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? JSONSerialization.data(withJSONObject: StateCodec.encode(state)).write(to: file)
    ForegroundPresentation.stateFile = { file }
  }

  static func restore() {
    ForegroundPresentation.stateFile = { StateLocation.current()?.stateFile }
  }
}
