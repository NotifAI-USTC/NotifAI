import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let item = connectionOptions.shortcutItem {
      DesktopBridge.shared.enqueue(item.type)
    }
    for activity in connectionOptions.userActivities {
      DesktopBridge.shared.handleSearch(activity)
    }
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if !DesktopBridge.shared.handleSearch(userActivity) {
      super.scene(scene, continue: userActivity)
    }
  }

  override func windowScene(_ windowScene: UIWindowScene,
                            performActionFor shortcutItem: UIApplicationShortcutItem,
                            completionHandler: @escaping (Bool) -> Void) {
    completionHandler(DesktopBridge.shared.enqueue(shortcutItem.type))
  }
}
