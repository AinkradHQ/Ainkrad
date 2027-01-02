import AinkradKit
import AinkradUI
import Foundation

/// The person's "always" answer to a command: its kind, kept by Core as a rule of the session's project.
extension SessionsModel {
    /// Always allows the kind of the open request's command in its project, starting with this one. The toast says
    /// what was saved, and Undo takes the rule back.
    func alwaysAllow(_ ask: SessionTimeline.Ask) async {
        guard let id = selection, let kind = ask.always else { return }
        var rule: Components.Schemas.PermissionRule?
        let sent = await answering(ask.id, of: id) { core throws(CoreError) in
            rule = try await core.call {
                try await $0.createPermissionRule(body: .json(.init(sessionId: id, askId: ask.id))).created.body.json
            }
        }
        guard sent, let rule else { return }
        let place = projectName(rule.projectId).map { " in \($0)" } ?? ""
        showToast(
            ToastItem(
                "Saved: always allow \(kind)\(place)", help: "Listed in Settings › AI Sessions",
                action: .undo { [weak self] in Task { await self?.stopAllowing(rule.id) } }))
    }

    private func stopAllowing(_ rule: String) async {
        await send(queued: true) { core throws(CoreError) in
            _ = try await core.call { try await $0.deletePermissionRule(path: .init(id: rule)).noContent }
        }
    }
}
