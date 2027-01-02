import AinkradKit
import AinkradUI
import Observation
import SwiftUI

typealias PermissionRule = Components.Schemas.PermissionRule

/// The commands the person always allows, per project (`GET /permission-rules`): each was made from a request's
/// "Always allow…" and can be taken back here.
@MainActor @Observable
final class PermissionRulesModel {
    private(set) var rules: [PermissionRule] = []
    @ObservationIgnored private let list: @MainActor () async throws(CoreError) -> [PermissionRule]?
    @ObservationIgnored private let delete: @MainActor (String) async throws(CoreError) -> Void
    @ObservationIgnored private let restore: @MainActor (PermissionRule) async throws(CoreError) -> Void
    @ObservationIgnored private let toast: @MainActor (ToastItem) -> Void

    /// `list` answers nil when there is no Core to ask.
    init(
        list: @escaping @MainActor () async throws(CoreError) -> [PermissionRule]?,
        delete: @escaping @MainActor (String) async throws(CoreError) -> Void,
        restore: @escaping @MainActor (PermissionRule) async throws(CoreError) -> Void,
        toast: @escaping @MainActor (ToastItem) -> Void
    ) {
        self.list = list
        self.delete = delete
        self.restore = restore
        self.toast = toast
    }

    convenience init(context: SettingsContext) {
        self.init(
            list: { () throws(CoreError) in
                try await context.core?.call { try await $0.listPermissionRules().ok.body.json }
            },
            delete: { id throws(CoreError) in
                guard let core = context.core else { throw .unreachable }
                _ = try await core.call { try await $0.deletePermissionRule(path: .init(id: id)).noContent }
            },
            restore: { rule throws(CoreError) in
                guard let core = context.core else { throw .unreachable }
                _ = try await core.call {
                    try await $0.createPermissionRule(body: .json(.init(projectId: rule.projectId, kind: rule.kind)))
                        .created
                }
            },
            toast: { context.toast($0) })
    }

    /// This Mac left its Core: its rules are not the next one's, whose list may not load.
    func reset() { rules = [] }

    func load() async {
        if let found = try? await list() { rules = found }
    }

    /// Commands of the rule's kind ask again. Undo puts the rule back.
    func remove(_ rule: PermissionRule) async {
        do throws(CoreError) {
            try await delete(rule.id)
        } catch {
            toast(ToastItem(error.line, kind: .error))
            return
        }
        rules.removeAll { $0.id == rule.id }
        toast(
            ToastItem(
                "Removed: \(rule.kind) asks again",
                action: .undo { [weak self] in Task { await self?.putBack(rule) } }))
    }

    private func putBack(_ rule: PermissionRule) async {
        do throws(CoreError) {
            try await restore(rule)
        } catch {
            toast(ToastItem(error.line, kind: .error))
        }
        await load()
    }

    /// Another device, or a request's "Always allow…", changed them.
    func heard(_ event: Event) {
        if event.kind == "permission_rules.changed" { Task { await load() } }
    }
}

/// Settings → AI Sessions → Always allowed: what never asks, and the person's own rules with Remove.
struct AlwaysAllowedSection: View {
    let model: PermissionRulesModel
    /// Where a rule's project and session get their names.
    let stores: CoreStores
    let index: Int

    var body: some View {
        let rules = model.rules
        GlassSection(
            "Always allowed", sub: "What never asks, in every mode", symbol: "checkmark.shield", hue: .accent,
            index: index
        ) {
            CoreSettingLine(
                "Reading and searching in the session’s folder", sub: "Files, searches and commands that only look",
                symbol: "eye"
            ) {
                CoreChip("Never asks", compact: true)
            }
            if rules.isEmpty {
                CoreSettingLine(
                    "No rules of your own yet", sub: "Press “Always allow…” on a request and its rule appears here.",
                    symbol: "terminal")
            }
            ForEach(rules, id: \.id) { rule in
                CoreSettingLine(rule.kind, sub: words(rule), symbol: "terminal") {
                    Button("Remove") { Task { await model.remove(rule) } }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .help("\(rule.kind) asks again in \(project(rule))")
                }
            }
        }
        .settingsCard("rules")
        .task { await model.load() }
    }

    private func project(_ rule: PermissionRule) -> String {
        stores.projects[rule.projectId]?.name ?? "its project"
    }

    /// "In Lanterna · saved 1 Jan 2027 from “Fix the login” · answered 12 times".
    private func words(_ rule: PermissionRule) -> String {
        let from = rule.sessionId.flatMap { stores.sessions[$0]?.title }.map { " from “\($0)”" } ?? ""
        let saved = rule.createdAt.formatted(date: .abbreviated, time: .omitted)
        let answered =
            rule.used == 0 ? "not used yet" : rule.used == 1 ? "answered once" : "answered \(rule.used) times"
        return "In \(project(rule)) · saved \(saved)\(from) · \(answered)"
    }
}
