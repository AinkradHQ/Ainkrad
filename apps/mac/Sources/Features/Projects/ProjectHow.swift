import AinkradKit
import AinkradUI
import SwiftUI

/// How a project works, as the app words it and saves it: its own base branch, branch prefix and draft choice
/// (each starting from Settings → Projects until set), and the note the Brain tells its AI Sessions.
enum ProjectHow {
    /// What new branch names start with, `""` for nothing: the project's own, else Settings'.
    static func prefix(of project: Project, _ defaults: UserDefaults) -> String {
        project.branchPrefix ?? Prefs.branchPrefix(defaults) ?? ""
    }

    /// Whether its pull requests open as drafts: the project's own choice, else Settings'.
    static func drafts(of project: Project?, _ defaults: UserDefaults) -> Bool {
        project?.prDraft ?? Prefs.prDraft.read(defaults)
    }

    /// Whether anything here was set for this project alone.
    static func hasOwn(_ project: Project) -> Bool {
        project.baseBranch != nil || project.branchPrefix != nil || project.prDraft != nil
    }

    /// Under the prefix's field. Sessions are told it; nothing renames a branch.
    static func prefixHelp(_ prefix: String) -> String {
        prefix.isEmpty
            ? "Empty: sessions name branches the way the repo does."
            : "Sessions are told to start new branch names with this: \(prefix)fix/auth-cookie. "
                + "A branch you start a session on keeps its name."
    }

    /// What saving the note's editor does to the memory that holds it.
    enum NoteSave: Equatable { case keep, add, change, delete }

    /// `typed` is already trimmed; `saved` is nil while the project has no note.
    static func noteSave(_ typed: String, over saved: String?) -> NoteSave {
        guard let saved else { return typed.isEmpty ? .keep : .add }
        if typed == saved { return .keep }
        return typed.isEmpty ? .delete : .change
    }

    /// A repo's base on its row, and where that comes from.
    static func base(of repo: Components.Schemas.ProjectRepo, in project: Project) -> String {
        guard let branch = repo.startsFrom else { return "default branch from GitHub" }
        if repo.baseBranch != nil { return "base \(branch) (its own)" }
        return project.baseBranch == nil ? "base \(branch)" : "base \(branch) (project’s)"
    }

    static func words(in note: String) -> Int {
        note.split(whereSeparator: \.isWhitespace).count
    }
}

/// A settings field that saves by itself: one edit is sent once, and an answer that comes late never replaces
/// what was typed since.
struct SavedField: Equatable {
    var text = ""
    /// What the field was last filled with.
    private(set) var loaded = ""
    /// What was sent and not yet answered; a refused edit stays here, so leaving the field doesn't send it again.
    private var sent: String?

    private var typed: String { text.trimmingCharacters(in: .whitespaces) }

    /// The stored value is `stored` now: the field takes it unless something newer was typed.
    mutating func load(_ stored: String) {
        if typed == loaded || typed == stored { text = stored }
        loaded = stored
        if sent == stored { sent = nil }
    }

    /// What to send, or nil: nothing was edited, it is sent already (unless asked `again`), or `problem` refuses it.
    mutating func take(again: Bool = false, unless problem: (String) -> String?) -> String? {
        guard typed != sent ?? loaded || (again && typed != loaded), problem(typed) == nil else { return nil }
        sent = typed
        return typed
    }
}

extension Components.Schemas.ProjectRepo {
    /// The branch new work in this repo starts from and its pull requests target. `base` is Core's word for it;
    /// `defaultBranch` is the repo's own default, and stands in where Core sends no base.
    var startsFrom: String? { base ?? defaultBranch }
}

extension Project {
    /// The first repo's base.
    var startsFrom: String? { base ?? defaultBranch }

    /// The branches of `repo` that no list offers to delete or start on as new work: its default (taken as "main"
    /// when unknown) and its base.
    // ponytail: a repo without a stored default branch guards "main"; Core refuses the real default anyway.
    func heldBranches(of repo: String) -> Set<String> {
        let found = repoList.first { $0.name == repo }
        return Set([found?.defaultBranch ?? "main", found?.base].compactMap { $0 })
    }
}

extension CoreStores {
    /// The project's note, if the person wrote one.
    func note(of project: String) -> BrainMemory? {
        memories.records.first { $0.note == true && $0.projectId == project && $0.archivedAt == nil }
    }
}

extension ProjectsModel {
    /// Saves the project's own branch and draft choices. Only what is passed changes: `""` clears the base (or
    /// means no prefix), and `prefixOwn` or `draftOwn` false takes Settings' again (the client's JSON leaves a nil
    /// out, so a reset can't be a null).
    @discardableResult
    func setBranches(
        _ project: String, base: String? = nil, prefix: String? = nil, prefixOwn: Bool? = nil,
        draft: Bool? = nil, draftOwn: Bool? = nil
    ) async -> Bool {
        await send { core throws(CoreError) in
            let updated = try await core.call {
                try await $0.updateProject(
                    path: .init(id: project),
                    body: .json(
                        .init(
                            baseBranch: base, branchPrefix: prefix, branchPrefixOwn: prefixOwn, prDraft: draft,
                            prDraftOwn: draftOwn))
                ).ok.body.json
            }
            stores.projects.upsert(updated)
        }
    }

    /// Sets a repo's own base branch; `""` follows the project's again. True once Core took it.
    @discardableResult
    func setRepoBase(_ project: String, repo: String, to branch: String) async -> Bool {
        await send { core throws(CoreError) in
            let updated = try await core.call {
                try await $0.updateProjectRepo(
                    path: .init(id: project, repo: repo), body: .json(.init(baseBranch: branch))
                ).ok.body.json
            }
            stores.projects.upsert(updated)
        }
    }

    /// The repo's branches on GitHub, or why they can't be listed.
    func branchList(of repoURL: String) async -> NewProjectDraft.BranchList {
        guard case .link(let fullName) = NewProjectDraft.read(repoURL) else {
            return .failed("Not on GitHub, so its branches can’t be listed.")
        }
        return await branches(of: fullName)
    }

    /// Saves the project's note as the person typed it, a memory of the project like one added in the Brain;
    /// emptied, the memory is deleted. True once Core took it.
    func saveNote(_ text: String, of project: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = stores.note(of: project)
        let save = ProjectHow.noteSave(text, over: note?.body)
        guard save != .keep else { return true }
        return await send { core throws(CoreError) in
            let saved: Components.Schemas.MemoryChanged
            if let note, save == .delete {
                saved = try await core.call { try await $0.deleteMemory(path: .init(id: note.id)).ok.body.json }
            } else if let note {
                saved = try await core.call {
                    try await $0.changeMemory(path: .init(id: note.id), body: .json(.init(body: text))).ok.body.json
                }
            } else {
                saved = try await core.call {
                    try await $0.addMemory(
                        body: .json(.init(body: text, kind: .procedure, projectId: project, note: true))
                    ).created.body.json
                }
            }
            if let memory = saved.memory {
                stores.memories.upsert(memory)
            } else {
                try? await stores.memories.reload(using: core)
            }
            let said =
                save == .delete ? "Deleted. No AI Session is told it again." : "Saved. Sessions are told from now on"
            showToast(ToastItem(said, action: .undo { Task { await self.undoNote(saved.change) } }))
        }
    }

    private func undoNote(_ change: Int64) async {
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.undoMemoryChange(path: .init(id: change)).ok.body.json }
            try? await stores.memories.reload(using: core)
        }
    }
}
