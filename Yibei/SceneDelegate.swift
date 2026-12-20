import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        // 1.45：窗口底色与夜航开机图一致，杜绝启动白屏/奶油底闪烁
        w.backgroundColor = UIColor(red: 0.047, green: 0.114, blue: 0.102, alpha: 1) // #0c1d1a
        w.rootViewController = WebViewController()
        w.makeKeyAndVisible()
        window = w
    }
}
