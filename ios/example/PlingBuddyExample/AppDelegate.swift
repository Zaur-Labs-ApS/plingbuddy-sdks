import PlingBuddySDK
import UIKit

/// Starts the SDK at launch, as apps should, and forwards the APNs callbacks.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?

  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    PlingBuddy.setErrorListener { error in NSLog("plingbuddy example: %@: %@", error.code, error.message) }
    PlingBuddy.initialize(
      Configuration(
        applicationId: Bundle.main.object(forInfoDictionaryKey: "PlingBuddyApplicationId") as? String ?? "",
        baseUrl: Bundle.main.object(forInfoDictionaryKey: "PlingBuddyBackendUrl") as? String ?? PlingBuddy.productionUrl,
        fetchLocaleAndTimezone: true))
    window = UIWindow(frame: UIScreen.main.bounds)
    window?.rootViewController = ExampleViewController()
    window?.makeKeyAndVisible()
    return true
  }

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PlingBuddy.didRegisterForRemoteNotifications(deviceToken: deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    PlingBuddy.didFailToRegisterForRemoteNotifications(error: error)
  }
}

/// Signs a user in and out and asks for notification permission. The SDK never
/// throws, so the screen shows what was asked for; failures are in the log.
final class ExampleViewController: UIViewController {
  private let status = UILabel()
  private let externalId = UITextField()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    status.numberOfLines = 0
    externalId.placeholder = "External id"
    externalId.borderStyle = .roundedRect
    externalId.autocapitalizationType = .none
    let stack = UIStackView(arrangedSubviews: [
      status, externalId,
      button("Sign in") { [unowned self] in
        PlingBuddy.login(externalId.text ?? "")
        show("Signed in as \(externalId.text ?? "")")
      },
      button("Log out") { [unowned self] in
        PlingBuddy.logout()
        show("Logged out")
      },
      button("Ask for permission") { [unowned self] in
        Task { @MainActor in show("Notifications allowed: \(await PlingBuddy.askForPermission())") }
      },
    ])
    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
    ])
    show("Anonymous until you sign in")
  }

  private func show(_ text: String) {
    Task { @MainActor in status.text = "\(text)\nPermission: \(await PlingBuddy.permissionStatus().rawValue)" }
  }

  private func button(_ title: String, action: @escaping () -> Void) -> UIButton {
    UIButton(type: .system, primaryAction: UIAction(title: title) { _ in action() })
  }
}
