import AinkradKit
import AinkradUI
import SwiftUI

/// The load guard: an AI Session that has worked for long, or whose machine is short of memory, needs a look even though
/// it asks nothing (2027-01-01 walk: one ran tests for 45 minutes and pushed its Mac deep into swap under a green
/// "Working"). It shows under "Needs you" and at the end of its thread, with Stop and Keep Going.
enum SessionGuard {
    /// ponytail: one fixed span for every session; a time or cost budget per session when one is asked for.
    static let long: TimeInterval = 30 * 60

    /// Why a working session needs a look now, or nil.
    static func note(_ session: Session, on runner: Runner?, now: Date) -> String? {
        guard session.state == .working else { return nil }
        if let runner, let short = MachineFacts.shortOfMemory(runner) {
            return "\(runner.name) is \(short.prefix(1).lowercased() + short.dropFirst())."
        }
        if let since = session.workingSince, now.timeIntervalSince(since) >= long {
            return "It has worked for \(Int(now.timeIntervalSince(since) / 60)) min without a pause."
        }
        return nil
    }
}

extension SessionsModel {
    /// Why a session needs a look, unless you said Keep Going less than `SessionGuard.long` ago.
    func guardNote(_ session: Session, now: Date = .now) -> String? {
        if let until = keptGoing[session.id], now < until { return nil }
        return SessionGuard.note(session, on: stores.runners[session.runnerId], now: now)
    }

    /// Keep Going: the note stays away for another `SessionGuard.long`.
    func keepGoing(_ id: String) { keptGoing[id] = Date.now.addingTimeInterval(SessionGuard.long) }

    /// Stops what a session is doing (the open one by default); it keeps its history and can be written to again.
    func stop(_ session: String? = nil) async {
        guard let id = session ?? selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.cancelSession(path: .init(id: id)).accepted }
        }
    }
}

/// The guard's note at the end of a working thread: what is wrong, Stop, and Keep Going.
struct SessionGuardNotice: View {
    let note: String
    let session: Session
    @Environment(SessionsModel.self) private var model

    var body: some View {
        CoreNotice(
            symbol: "exclamationmark.triangle", title: note,
            text: "It is still working. Stop it, or let it go on and hear of it again in half an hour.", tone: .caution
        ) {
            Button("Keep Going") { model.keepGoing(session.id) }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .help("Let it work on; this note comes back in 30 minutes if nothing changed")
            Button("Stop") { Task { await model.stop(session.id) } }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Stop what it is doing. It keeps its history, and you can write to it again")
        }
    }
}
