import SwiftUI
import HapticEngineCore

@main
struct HapticEngineApp: App {
    @UIApplicationDelegateAdaptor(DownloadAppDelegate.self) private var downloadDelegate
    var body: some Scene {
        WindowGroup {
            IOSMainWindow()
        }
    }
}

final class DownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        ShakeOrientationController.shared.activate()
        do { try HapticEngineUserFolders.prepare() }
        catch { NSLog("HapticEngine Files initialization: %@", error.localizedDescription) }
        MusicAlignmentStartup.prepare()
        return true
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ShakeOrientationController.supportedOrientations
    }
}
