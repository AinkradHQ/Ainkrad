import AinkradKit
import AinkradUI
import Foundation

/// Renaming, archiving, deleting and restoring a session, and taking its changes back: each goes to Core and the
/// list follows its answer.
extension SessionsModel {
    /// Renames a session; a blank name keeps the old one.
    func rename(_ id: String, to title: String) async {
        renaming = nil
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != stores.sessions[id]?.title else { return }
        await edit(id, .init(title: title))
    }

    /// Archives a session (out of the list, still found by Find), with Undo; or brings it back.
    func archive(_ id: String, _ archived: Bool = true) async {
        await edit(id, .init(archived: archived))
        if archived, problem == nil {
            if selection == id { selection = nil }
            showToast(
                ToastItem(
                    "AI Session archived", help: "Find still finds it",
                    action: .undo { [weak self] in Task { await self?.archive(id, false) } }))
        }
    }

    /// Deletes an ended session from every list, with Undo.
    func delete(_ id: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.deleteSession(path: .init(id: id)).noContent }
            self.stores.sessions.remove(id)
            if self.selection == id { self.selection = nil }
            self.showToast(
                ToastItem(
                    "AI Session deleted",
                    action: .undo { [weak self] in Task { await self?.restore(id) } }))
        }
    }

    private func restore(_ id: String) async {
        await send { core throws(CoreError) in
            let session = try await core.call { try await $0.restoreSession(path: .init(id: id)).ok.body.json }
            self.stores.sessions.upsert(session)
            self.selection = session.id
        }
    }

    /// Changes a session on Core and keeps what comes back.
    func edit(_ id: String, _ body: Operations.UpdateSession.Input.Body.JsonPayload) async {
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.updateSession(path: .init(id: id), body: .json(body)).ok.body.json
            }
            self.stores.sessions.upsert(session)
        }
    }

    /// Puts a session's files back as a checkpoint holds them, then reads the changes again.
    func rewind(_ id: String, to checkpoint: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.rewindSession(path: .init(id: id), body: .json(.init(checkpoint: checkpoint))).noContent
            }
            self.showToast(ToastItem("Files put back as they were before that message"))
        }
        await loadChanges(id)
    }

    /// Takes one hunk of a session's changes back (in `repo`, across repos), then reads the changes again.
    func revert(_ id: String, patch: String, repo: String? = nil) async {
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.revertSessionHunk(path: .init(id: id), body: .json(.init(repo: repo, patch: patch)))
                    .noContent
            }
        }
        await loadChanges(id)
    }
}
