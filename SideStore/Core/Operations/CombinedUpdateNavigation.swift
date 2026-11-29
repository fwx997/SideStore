import Foundation

/// Retains a cold-launch request until the normal tab controller is visible.
@MainActor
enum CombinedUpdateNavigation {
    static let requested = Notification.Name("LCCombinedUpdateRequested")
    private static var pending = false

    static func request() {
        pending = true
        NotificationCenter.default.post(name: requested, object: nil)
    }

    static func takeRequest() -> Bool {
        defer { pending = false }
        return pending
    }
}
