import SwiftUI
import UIKit

@MainActor final class ViewerAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        PlayerOrientation.mask
    }
}

@MainActor enum PlayerOrientation {
    static private(set) var mask: UIInterfaceOrientationMask = .portrait

    static func request(_ orientation: UIInterfaceOrientationMask, scene: UIWindowScene? = nil) {
        mask = orientation
        let target = scene ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
        guard let target else { return }
        // SwiftUI presents a hosting controller; invalidate the whole presented chain.
        for window in target.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        target.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { _ in
            // Stage Manager, an external screen, or a hosted simulator may deny a geometry request.
            // The player layout also works in portrait and offers an explicit rotate control.
        }
    }
}

struct PlayerOrientationAnchor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // Run after the full-screen presentation has attached to its actual window scene.
            if let scene = view.window?.windowScene {
                PlayerOrientation.request(PlayerOrientation.mask, scene: scene)
            }
        }
    }
}
