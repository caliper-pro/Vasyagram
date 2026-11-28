import UIKit

protocol SGSimulatorSceneHost: AnyObject {
    func connect(to scene: UIWindowScene)
}

/// Both standalone test apps use the scene lifecycle required by iOS 27.
@objc(SGSimulatorTestSceneDelegate)
final class SGSimulatorTestSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene,
              let host = UIApplication.shared.delegate as? SGSimulatorSceneHost else { return }
        host.connect(to: scene)
    }
}
