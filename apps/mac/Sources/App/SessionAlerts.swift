import AinkradKit
import AppKit
import Foundation
import UserNotifications

/// macOS notifications, in the background and in front (as banners): an AI Session starts asking, finishes a turn or
/// stops, or its pull request's checks fail; a machine goes offline, or an agent on it stops working; a decision starts
/// waiting for an answer; Core updated itself. Each kind can be turned off in Settings (General → Notifications).
/// Clicking a session's opens that session. Permission is asked once, in front, right after you start your first AI
/// Session: the moment it's clear why Ainkrad would want to tell you something.
@MainActor
final class SessionAlerts: NSObject, UNUserNotificationCenterDelegate {
    private let shell: ShellModel
    private let stores: CoreStores
    /// Where each session stood when last seen; nil until the first load, so old asks don't all ring at launch.
    private var seen: [String: SessionPhase]?
    /// The sessions the load guard had a note for when last seen (`SessionGuard`): each rings once.
    private(set) var seenGuarded: Set<String> = []
    /// Each machine as last seen: online, and its agents that were ready; nil until the first load.
    private var seenRunners: [String: RunnerLook]?
    /// The decisions that waited when last seen; nil until the first load.
    private var seenWaiting: Set<String>?
    /// The sessions whose pull request's checks wanted a look when last seen: each rings once.
    private var seenChecks: Set<String> = []
    private let defaults: UserDefaults

    /// Whether a session is on screen now: Ainkrad in front, AI Sessions in front, that session open. Its banner would
    /// only repeat what the person sees.
    var isShowing: @MainActor (String) -> Bool = { _ in false }
    /// Whether Decisions is on screen now; set by the app.
    var isShowingDecisions: @MainActor () -> Bool = { false }

    init(shell: ShellModel, stores: CoreStores, defaults: UserDefaults = .standard) {
        self.shell = shell
        self.stores = stores
        self.defaults = defaults
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Starts watching the sessions; call once.
    func start() {
        withObservationTracking {
            check()
            checkRunners()
            checkDecisions()
        } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
        }
    }

    private func check() {
        guard stores.sessions.loaded else { return }
        let sessions = stores.sessions.records
        // ponytail: checks that hang ring at the next change of any session after they pass the limit, not on the
        // minute; a timer would close that.
        let checks = sessions.filter { $0.archived != true && $0.checked()?.words.wantsALook == true }
        let guarded = sessions.compactMap { session in
            SessionGuard.note(session, on: stores.runners[session.runnerId], now: .now).map { (session, $0) }
        }
        defer {
            seen = Dictionary(sessions.map { ($0.id, $0.phase) }, uniquingKeysWith: { $1 })
            seenChecks = Set(checks.map(\.id))
            seenGuarded = Set(guarded.map(\.0.id))
        }
        guard let seen else { return }
        for session in checks
        where !seenChecks.contains(session.id) && Prefs.Alert.checksFailed.isOn(defaults) && !isShowing(session.id) {
            post(
                session, title: "\(session.checksLabel() ?? "Checks failed"): \(session.title)",
                body: "Its pull request needs a look.", kind: "checks")
        }
        for (session, note) in guarded
        where !seenGuarded.contains(session.id) && Prefs.Alert.needsYou.isOn(defaults) && !isShowing(session.id) {
            post(session, title: "\(session.title) may need you", body: note)
        }
        for session in sessions where seen[session.id] != session.phase && !isShowing(session.id) {
            let needs = session.need?.line ?? ""
            switch session.phase {
            case .asks where Prefs.Alert.needsYou.isOn(defaults):
                post(session, title: "\(session.title) needs you", body: needs)
            case .blocked where Prefs.Alert.needsYou.isOn(defaults):
                post(session, title: "\(session.title) is blocked", body: needs)
            case .failed where Prefs.Alert.failed.isOn(defaults):
                post(session, title: "\(session.title) failed", body: needs)
            case .ready where seen[session.id] == .working && Prefs.Alert.finished.isOn(defaults):
                post(session, title: "\(session.title) is ready", body: "It finished. Reply or review its changes.")
            default: continue
            }
        }
    }

    /// A decision that starts waiting rings once. A session's permission request rings as that session needing
    /// the person, so it is left out here.
    private func checkDecisions() {
        // Both, before the first look: a lesson that already waited isn't new once its sentence arrives.
        guard stores.decisions.loaded, stores.suggestions.loaded else { return }
        let waiting = stores.decisions.records.filter {
            $0.open && $0.kind != DecisionWords.permission && DecisionWords.shows($0, in: stores)
        }
        defer { seenWaiting = Set(waiting.map(\.id)) }
        guard let seenWaiting, Prefs.Alert.decisionWaits.isOn(defaults), !isShowingDecisions() else { return }
        for decision in waiting where !seenWaiting.contains(decision.id) {
            let content = UNMutableNotificationContent()
            content.title = "A decision waits for you"
            content.body = DecisionWords.question(decision, subject: stores.subject(of: decision))
            content.userInfo = ["decision": decision.id]
            deliver(UNNotificationRequest(identifier: "decision-\(decision.id)", content: content, trigger: nil))
        }
    }

    /// What a machine alert compares: whether it was online, and which agents were ready.
    struct RunnerLook: Equatable {
        let online: Bool
        let ready: Set<String>
    }

    /// The machine alerts due between two looks at the machines: one went offline, or an agent on an online machine
    /// stopped being ready (Core reports no login state, so any ready → not ready counts). Ids of machines seen for the
    /// first time are skipped.
    static func machineAlerts(
        before: [String: RunnerLook], now runners: [Runner], offline: Bool, loggedOut: Bool
    ) -> [(id: String, title: String, body: String)] {
        var alerts: [(id: String, title: String, body: String)] = []
        for runner in runners {
            guard let was = before[runner.id] else { continue }
            if offline, was.online, !runner.online {
                alerts.append((runner.id, "\(runner.name) went offline", "Its AI Sessions wait until it's back."))
            }
            guard loggedOut, runner.online else { continue }
            for agent in runner.agents where was.ready.contains(agent.id) && !agent.ready {
                alerts.append(
                    (
                        "\(runner.id)-\(agent.id)", "\(agent.name) stopped working",
                        "On \(runner.name). See why in Machines."
                    ))
            }
        }
        return alerts
    }

    private func checkRunners() {
        guard stores.runners.loaded else { return }
        let runners = stores.runners.records
        defer {
            seenRunners = Dictionary(
                runners.map { ($0.id, RunnerLook(online: $0.online, ready: Set($0.agents.filter(\.ready).map(\.id)))) },
                uniquingKeysWith: { $1 })
        }
        guard let seenRunners else { return }
        let alerts = Self.machineAlerts(
            before: seenRunners, now: runners, offline: Prefs.Alert.machineOffline.isOn(defaults),
            loggedOut: Prefs.Alert.agentLoggedOut.isOn(defaults))
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            deliver(
                UNNotificationRequest(
                    identifier: "machine-\(alert.id)-\(Date.now.timeIntervalSince1970)", content: content, trigger: nil)
            )
        }
    }

    /// One per session and `kind` (its state by default): a newer one of the same kind replaces the older.
    private func post(_ session: Session, title: String, body: String, kind: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["session": session.id]
        deliver(
            UNNotificationRequest(
                identifier: "\(session.id)-\(kind ?? session.state.rawValue)", content: content, trigger: nil)
        )
    }

    /// Core moved to a new version by itself. In front, the toast says so already.
    func coreUpdated(_ words: String) {
        guard Prefs.Alert.coreUpdated.isOn(defaults), !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = words
        content.body = "Its machines follow it."
        deliver(UNNotificationRequest(identifier: "core-updated", content: content, trigger: nil))
    }

    /// Posts it if notifications are allowed. `asking` (only while Ainkrad is in front) asks first if never asked;
    /// never from the background: a prompt out of nowhere gets denied.
    private func deliver(_ request: UNNotificationRequest, asking: Bool = false) {
        Task {
            let center = UNUserNotificationCenter.current()
            if asking, await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            try? await center.add(request)
        }
    }

    /// A terminal you aren't looking at rang its bell: "harbor-web rang · ✓ 54 tests passed" (Ahmed, 2026-12-15).
    /// Clicking it opens that terminal. Permission is asked when the Notify switch turns on, or at a bell while Ainkrad is
    /// in front: never from the background.
    func terminalBell(_ bell: TerminalBell) {
        let content = UNMutableNotificationContent()
        content.title = bell.words
        content.userInfo = ["terminal": bell.id]
        deliver(
            UNNotificationRequest(identifier: "terminal-\(bell.id)", content: content, trigger: nil),
            asking: NSApp.isActive)
    }

    /// Opens one terminal in Terminals; set by the app.
    var openTerminal: @MainActor (String) -> Void = { _ in }

    /// Asks macOS for permission to notify, if it was never asked. Call it right after the person starts a session.
    static func askOnce() {
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// In front too: a banner, as when Ainkrad is in the background.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        if let terminal = info["terminal"] as? String {
            await MainActor.run {
                NSApp.activate(ignoringOtherApps: true)
                openTerminal(terminal)
            }
            return
        }
        if let decision = info["decision"] as? String {
            await MainActor.run {
                NSApp.activate(ignoringOtherApps: true)
                shell.perform(.openDecision(id: decision))
            }
            return
        }
        guard let id = info["session"] as? String else { return }
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            shell.perform(.openSession(id: id))
        }
    }
}
