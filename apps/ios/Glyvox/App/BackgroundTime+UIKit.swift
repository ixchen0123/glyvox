import GlyvoxCore
import UIKit

extension BackgroundTime {
    /// The app's own grant from iOS. It needs no permission and opens no input.
    static func system(_ name: String) -> BackgroundTime {
        BackgroundTime(request: { expired in
            let id = UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expired)
            return id == .invalid ? nil : id.rawValue
        }, giveBack: { UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: $0)) })
    }
}
