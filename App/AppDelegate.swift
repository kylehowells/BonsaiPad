import UIKit
import KHComponents

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
	lazy var models: ModelStore = ModelStore()
	func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
		AppPaths.prepare()
		KeyboardManager.shared.registerForKeyboard()
		return true
	}
	func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
		self.models.backgroundCompletion = completionHandler
	}
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?
	func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
		guard let scene: UIWindowScene = scene as? UIWindowScene else { return }
		let window: UIWindow = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		window.rootViewController = StackControllerViewController(rootViewController: WorkshopViewController())
		self.window = window
		window.makeKeyAndVisible()
	}
}
