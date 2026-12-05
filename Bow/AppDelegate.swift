import BowLibrary
import BookKit

/// One background session per process, shared by the download center.
enum Downloads {
    static let transfer = BackgroundURLSessionTransfer()
}

#if os(iOS)
import UIKit

/// The few things SwiftUI still routes through an app delegate.
final class AppDelegate: NSObject, UIApplicationDelegate {

    /// The system relaunched Bow to deliver finished background downloads.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundURLSessionTransfer.identifier else {
            completionHandler()
            return
        }
        nonisolated(unsafe) let completion = completionHandler
        Downloads.transfer.setBackgroundEventsCompletion { completion() }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?)
        -> UIInterfaceOrientationMask {
        BKReaderOrientationLock.supportedOrientations(for: window)
    }
}
#endif
