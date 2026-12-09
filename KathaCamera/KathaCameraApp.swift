import SwiftUI
import UIKit

@main
struct KathaCameraApp: App {
    @UIApplicationDelegateAdaptor(KathaOrientation.self) private var orientation

    var body: some Scene {
        WindowGroup {
            CameraScreen()
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
final class KathaOrientation: NSObject, UIApplicationDelegate {
    private static var lockedSide = CameraSettings.load().rotation

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.lockedSide.mask
    }

    static func request(_ side: LandscapeSide, onFailure: @escaping @MainActor () -> Void) -> UIWindowScene? {
        lockedSide = side
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return nil }
        let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController
        var controller = root
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: side.mask)) { _ in
            Task { @MainActor in onFailure() }
        }
        return scene
    }
}
