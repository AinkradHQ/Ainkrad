import AinkradUI
import SwiftUI

/// Import from ~/.ssh/config (the mockup's sheet): every host block this Mac's file lists, as a checklist (the ones
/// already in Ainkrad greyed out), the group they go to, and Import N Hosts.
struct HostImportSheet: View {
    @Environment(HostsModel.self) private var model

    var body: some View {
        if let draft = model.importing {
            let open = draft.found.entries.filter { !SSHConfig.isAdded($0, among: model.hosts) }
            CoreSheet(
                "Import from ~/.ssh/config", symbol: "square.and.arrow.down", subtitle: subtitle(draft),
                width: CoreModalWidth.wide
            ) {
                VStack(alignment: .leading, spacing: Space.s3) {
                    HStack {
                        Text("Host entries").coreFont(size: MacTextSize.body, weight: .semibold)
                        Spacer()
                        let all = draft.picked.count == open.count
                        Button(all ? "Deselect All" : "Select All") {
                            edit { $0.picked = all ? [] : Set(open.map(\.alias)) }
                        }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .disabled(open.isEmpty)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.half) {
                            ForEach(draft.found.entries, id: \.alias) { entry in row(entry, draft: draft) }
                        }
                    }
                    .frame(maxHeight: HostsLayout.importList)
                    .fixedSize(horizontal: false, vertical: true)
                    if draft.found.entries.contains(where: { draft.picked.contains($0.alias) && $0.identityFile != nil }
                    ) {
                        CoreCheckbox(
                            "Bring the keys these hosts use",
                            detail: "Saved encrypted on Core, so the hosts connect from any machine.",
                            isOn: Binding(
                                get: { model.importing?.bringKeys ?? false }, set: { on in edit { $0.bringKeys = on } })
                        )
                    }
                    HStack(spacing: Space.s3) {
                        Text("Add to group").foregroundStyle(GlassInk.secondary)
                        CoreTextField(
                            "", placeholder: HostDraft.defaultGroup,
                            text: Binding(get: { model.importing?.group ?? "" }, set: { g in edit { $0.group = g } }))
                    }
                }
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) { model.importing = nil },
                    // Greyed out until every picked host's jump host is settled (each row says what it waits for).
                    primary: CoreAction(
                        "Import \(HostWords.hosts(draft.picked.count).capitalized)", key: .primary,
                        enabled: draft.ready(hosts: model.hosts)
                    ) { model.runImport() })
            }
        }
    }

    /// "6 hosts found on this Mac. Host * was skipped."
    private func subtitle(_ draft: ImportDraft) -> String {
        let found = "\(HostWords.hosts(draft.found.entries.count)) found on this Mac."
        guard !draft.found.skipped.isEmpty else { return found }
        let names = draft.found.skipped.map { "Host \($0)" }.joined(separator: ", ")
        return "\(found) \(names) \(draft.found.skipped.count == 1 ? "was" : "were") skipped."
    }

    private func edit(_ change: (inout ImportDraft) -> Void) {
        guard var draft = model.importing else { return }
        change(&draft)
        model.importing = draft
    }

    private func row(_ entry: SSHConfig.Entry, draft: ImportDraft) -> some View {
        let added = SSHConfig.isAdded(entry, among: model.hosts)
        let jump = draft.jump(of: entry.alias, hosts: model.hosts)
        let key = entry.identityFile.map { " · key " + ($0 as NSString).lastPathComponent } ?? ""
        let detail = HostWords.target(entry.fields) + via(jump) + key
        return VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s2) {
                CoreCheckbox(
                    entry.alias, detail: detail,
                    isOn: Binding(
                        get: { model.importing?.picked.contains(entry.alias) ?? false },
                        set: { on in edit { $0.pick(entry.alias, on, hosts: model.hosts) } }),
                    mono: true
                )
                .disabled(added)
                if added {
                    Text("Already added").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                }
            }
            if draft.picked.contains(entry.alias) { choice(entry.alias, jump) }
        }
    }

    /// The row's "via …" words for each kind of jump host.
    private func via(_ jump: ImportDraft.Jump) -> String {
        switch jump {
        case .none: ""
        case .known(let name): " · via \(name)"
        case .along(let name): " · via \(name), imported too"
        case .left(let name), .missing(let name): " · jumps via \(name)"
        case .straight(let name): " · connects straight, without \(name)"
        }
    }

    /// A jump host that isn't in Ainkrad: said in words, with the ways on (never dropped without a word).
    @ViewBuilder private func choice(_ alias: String, _ jump: ImportDraft.Jump) -> some View {
        switch jump {
        case .left(let name):
            CoreNotice(symbol: "arrow.turn.up.right", title: "\(name) isn’t in Ainkrad yet.", tone: .caution) {
                Button("Import It Too") { edit { $0.picked.insert(name) } }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                Button("Connect Straight") { edit { $0.straight.insert(alias) } }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
            }
        case .missing(let name):
            CoreNotice(
                symbol: "arrow.turn.up.right", title: "\(name) isn’t in Ainkrad or this file.",
                text: "Add it first, or import this host to connect straight.", tone: .caution
            ) {
                Button("Connect Straight") { edit { $0.straight.insert(alias) } }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
        case .straight:
            Button("Use the Jump Host") { edit { $0.straight.remove(alias) } }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .padding(.leading, Space.s6)
        default: EmptyView()
        }
    }
}
