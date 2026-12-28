import SwiftUI

/// One way to tell VoiceOver something happened that no focus change shows (offline, an approval, a failure).
public enum CoreAnnounce {
    public static func post(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    @MainActor static var pending: [String: Task<Void, Never>] = [:]

    /// Says `text` once nothing newer arrives on the same `channel` for `after`, so a link that flaps is read once.
    @MainActor public static func settled(_ channel: String, _ text: String, after: Duration = .seconds(2)) {
        pending[channel]?.cancel()
        pending[channel] = Task {
            try? await Task.sleep(for: after)
            if !Task.isCancelled { post(text) }
        }
    }
}
