import AinkradKit
import AppKit
import Foundation
import UserNotifications

/// macOS notifications for AI Sessions while Ainkrad is in the background: one when a session starts asking, one when
/// it finishes a turn. Clicking one opens that session. Asks for permission the first time it has something to say.
@MainActor
final class SessionAlerts: NSObject, UNUserNotificationCenterDelegate {
    private let shell: ShellModel
    private let stores: CoreStores
    /// Each session's state when last seen; nil until the first load, so old asks don't all ring at launch.
    private var seen: [String: Components.Schemas.SessionState]?

    init(shell: ShellModel, stores: CoreStores) {
        self.shell = shell
        self.stores = stores
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Starts watching the sessions; call once.
    func start() {
        withObservationTracking {
            check()
        } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
        }
    }

    private func check() {
        guard stores.sessions.loaded else { return }
        let sessions = stores.sessions.records
        defer { seen = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { $1 }) }
        guard let seen, !NSApp.isActive else { return }
        for session in sessions where seen[session.id] != session.state {
            switch session.state {
            case .asking:
                post(session, title: "\(session.title) needs you", body: session.askSummary ?? "It asks you something.")
            case .waiting where seen[session.id] == .working:
                post(session, title: "\(session.title) is ready", body: "It finished. Reply or review its changes.")
            case .failed:
                post(session, title: "\(session.title) stopped", body: session.error ?? "It stopped with an error.")
            default: continue
            }
        }
    }

    private func post(_ session: Session, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["session": session.id]
        let request = UNNotificationRequest(
            identifier: "\(session.id)-\(session.state.rawValue)", content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let id = response.notification.request.content.userInfo["session"] as? String else { return }
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            shell.perform(.openSession(id: id))
        }
    }
}
