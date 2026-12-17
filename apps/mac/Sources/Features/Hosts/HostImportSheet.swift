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
                width: CoreSheetWidth.wide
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
                    .frame(maxHeight: Space.s8 * 10)
                    .fixedSize(horizontal: false, vertical: true)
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
                    primary: draft.picked.isEmpty
                        ? nil
                        : CoreAction("Import \(HostWords.hosts(draft.picked.count).capitalized)", key: .primary) {
                            model.runImport()
                        })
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
        // An IdentityFile stays on the machine: the host signs in with the machine's own keys.
        let detail =
            HostWords.target(entry.fields) + (entry.jump.map { " · via \($0)" } ?? "")
            + (entry.identityFile ? " · this machine’s key" : "")
        return HStack(spacing: Space.s2) {
            CoreCheckbox(
                entry.alias, detail: detail,
                isOn: Binding(
                    get: { model.importing?.picked.contains(entry.alias) ?? false },
                    set: { on in edit { if on { $0.picked.insert(entry.alias) } else { $0.picked.remove(entry.alias) } }
                    }),
                mono: true
            )
            .disabled(added)
            if added {
                Text("Already added").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            }
        }
    }
}
