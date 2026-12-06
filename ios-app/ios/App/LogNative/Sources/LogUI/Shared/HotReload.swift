#if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
import SwiftUI

/// Observe this in a view to re-evaluate its body when the simulator reloads an edit.
final class HotReload: ObservableObject {
    static let shared = HotReload()
    let objectWillChange = NotificationCenter.default.publisher(for: Notification.Name("INJECTION_BUNDLE_NOTIFICATION"))
        .receive(on: DispatchQueue.main)
        .map { _ in () }
}
#endif
