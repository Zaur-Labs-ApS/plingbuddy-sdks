import Foundation

/// The PlingBuddy SDK: registers this device with PlingBuddy and keeps it in sync.
public enum PlingBuddy {
  /// PlingBuddy's production service, the default base URL.
  public static let productionUrl = "https://app.plingbuddy.com/"

  /// PlingBuddy's staging service, for trying an app against test data.
  public static let stagingUrl = "https://staging.plingbuddy.com/"
}
