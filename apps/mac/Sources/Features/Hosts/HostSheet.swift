import AinkradUI
import SwiftUI

/// Add Host and Edit Host (the mockup's sheet): one big field you type as you would after ssh, the small fields it
/// fills (they stay editable and write back), the group and projects, how it signs in, and Advanced (jump host,
/// forwards, allow-listed options), folded with a summary once set. Return adds; ⌘Return adds and connects.
struct HostSheet: View {
    @Environment(HostsModel.self) private var model
    @State private var newGroup = false
    @State private var making = false
    @FocusState private var typing: Bool

    private static let newGroupTag = "\u{0}new"

    var body: some View {
        if let draft = model.draft {
            let editing = draft.editing != nil
            CoreSheet(
                editing ? "Edit Host" : "Add Host", symbol: editing ? "pencil" : "plus",
                subtitle: "Type it the way you’d type it after ssh.", width: CoreSheetWidth.wide
            ) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        big(draft)
                        fields(draft)
                        keyChoice(draft)
                        advanced(draft)
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: HostsLayout.sheetScroll)
                .fixedSize(horizontal: false, vertical: true)
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) { model.draft = nil },
                    // Greyed out while something can't be added; each reason shows where it is.
                    primary: CoreAction(editing ? "Save" : "Add Host", key: .primary, enabled: draft.canSave) {
                        model.save()
                    },
                    alternate: editing
                        ? nil
                        : CoreAction("Add and Connect", key: .command, enabled: draft.canSave) {
                            model.save(connecting: true)
                        }
                )
            }
            .onAppear { typing = !editing }
        }
    }

    private func binding<V>(_ path: WritableKeyPath<HostFields, V>, writesBack: Bool = true) -> Binding<V> {
        Binding(
            get: { model.draft?.fields[keyPath: path] ?? HostFields()[keyPath: path] },
            set: { value in
                model.editDraft {
                    $0.fields[keyPath: path] = value
                    if writesBack { $0.edited() }
                }
            })
    }

    // MARK: The big field and what it filled

    private func big(_ draft: HostDraft) -> some View {
        let typed = Binding(
            get: { model.draft?.typed ?? "" }, set: { text in model.editDraft { $0.type(text, hosts: model.hosts) } })
        return VStack(alignment: .leading, spacing: Space.s1) {
            CoreTextField(
                "", placeholder: "deploy@web-1.example.com:22", text: typed, mono: true, prefix: "ssh"
            )
            .focused(by: $typing)
            .onSubmit { model.save() }
            .accessibilityLabel("Address, as typed after ssh")
            if let problem = draft.addressProblem, !draft.typed.isEmpty { CoreFieldError(problem.words) }
        }
    }

    private func fields(_ draft: HostDraft) -> some View {
        let port = Binding(
            get: { model.draft.map { "\($0.fields.port)" } ?? "" },
            set: { text in
                if let n = Int(text.filter(\.isNumber)) {
                    model.editDraft {
                        $0.fields.port = n
                        $0.edited()
                    }
                }
            })
        let name = Binding(get: { model.draft?.fields.name ?? "" }, set: { text in model.editDraft { $0.name(text) } })
        return Grid(alignment: .leading, horizontalSpacing: Space.s3, verticalSpacing: Space.s2) {
            GridRow {
                hostFieldLabel("Name")
                CoreTextField(
                    "", placeholder: draft.fields.hostname.isEmpty ? "web-1" : draft.fields.hostname, text: name)
            }
            GridRow {
                hostFieldLabel("Address")
                HStack(spacing: Space.s1h) {
                    CoreTextField("", placeholder: "user", text: binding(\.user), mono: true)
                        .frame(minWidth: HostsLayout.userField)
                    Text("@").foregroundStyle(GlassInk.tertiary)
                    CoreTextField("", placeholder: "host", text: binding(\.hostname), mono: true).layoutPriority(1)
                    Text(":").foregroundStyle(GlassInk.tertiary)
                    CoreTextField("", placeholder: "22", text: port, mono: true).frame(width: HostsLayout.portField)
                }
            }
            GridRow {
                hostFieldLabel("Group")
                group(draft)
            }
            if !model.stores.projects.records.isEmpty {
                GridRow {
                    hostFieldLabel("Projects")
                    // A host is in any number of projects: each chip turns on and off.
                    CoreFlow(spacing: Space.s1h) {
                        ForEach(model.stores.projects.records) { project in
                            CoreTokenChip(project.name, on: draft.fields.projects.contains(project.id)) {
                                model.editDraft { d in
                                    if d.fields.projects.contains(project.id) {
                                        d.fields.projects.removeAll { $0 == project.id }
                                    } else {
                                        d.fields.projects.append(project.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The groups hosts are in, and New Group… for a name of your own.
    @ViewBuilder private func group(_ draft: HostDraft) -> some View {
        let groups = Set(model.groups + [draft.fields.group]).filter { !$0.isEmpty }.sorted()
        if newGroup {
            CoreTextField("", placeholder: "Group name", text: binding(\.group, writesBack: false))
        } else {
            CoreSelect(
                nil,
                selection: Binding(
                    get: { model.draft?.fields.group ?? "" },
                    set: { value in
                        if value == Self.newGroupTag {
                            newGroup = true
                            model.editDraft { $0.fields.group = "" }
                        } else {
                            model.editDraft { $0.fields.group = value }
                        }
                    }),
                options: groups.map { CoreSelectOption($0, $0, symbol: "folder") }
                    + [CoreSelectOption(Self.newGroupTag, "New Group…", symbol: "plus")],
                accessibilityLabel: "Group")
        }
    }

    // MARK: Key

    private func keyChoice(_ draft: HostDraft) -> some View {
        let auth = draft.fields.auth
        return VStack(alignment: .leading, spacing: Space.half) {
            Text("Key").coreFont(size: MacTextSize.body, weight: .semibold).padding(.top, Space.s2)
            RadioRow(
                "This machine’s keys and agent",
                subtitle: "Whatever ssh on the machine already uses: ~/.ssh and ssh-agent.",
                selected: auth == .agent
            ) { model.editDraft { $0.fields.auth = .agent } }
            RadioRow(
                "A key in Ainkrad",
                subtitle: "Stored encrypted on Core and sent to the machine only while you’re connected.",
                selected: auth.keyID != nil
            ) { model.editDraft { $0.fields.auth = .key(id: model.keys.first?.id ?? "") } }
            if auth.keyID != nil {
                storedKey(draft)
                if let problem = draft.keyProblem { CoreFieldError(problem).padding(.leading, Space.s3) }
            }
            RadioRow(
                "Password at the prompt", subtitle: "ssh asks in the terminal. Ainkrad never stores it.",
                selected: auth == .password
            ) { model.editDraft { $0.fields.auth = .password } }
        }
    }

    /// The stored key: a picker, or Generate New Key when there is none yet.
    @ViewBuilder private func storedKey(_ draft: HostDraft) -> some View {
        HStack(spacing: Space.s2) {
            if !model.keys.isEmpty {
                CoreSelect(
                    nil,
                    selection: Binding(
                        get: { model.draft?.fields.auth.keyID ?? "" },
                        set: { id in model.editDraft { $0.fields.auth = .key(id: id) } }),
                    options: model.keys.map { CoreSelectOption($0.id, $0.name, symbol: "key", note: $0.type) },
                    accessibilityLabel: "Key")
            }
            Button(model.keys.isEmpty ? "Generate New Key" : "Generate…", systemImage: "plus") {
                making = true
                let name = (draft.fields.name.isEmpty ? draft.fields.hostname : draft.fields.name) + "-ed25519"
                Task {
                    if let key = await model.generateKey(named: name) {
                        model.editDraft { $0.fields.auth = .key(id: key.id) }
                    }
                    making = false
                }
            }
            .buttonStyle(CoreButtonStyle(.secondary, busy: making))
            .help("Make an ed25519 key in Ainkrad for this host")
        }
        .padding(.leading, Space.s3)
    }

    // MARK: Advanced

    @ViewBuilder private func advanced(_ draft: HostDraft) -> some View {
        Button {
            model.editDraft { $0.advanced.toggle() }
        } label: {
            HStack(spacing: Space.s2) {
                CoreDisclosureChevron(open: draft.advanced)
                Text("Advanced").fontWeight(.semibold).foregroundStyle(GlassInk.primary)
                Text(draft.advancedSummary(hosts: model.hosts)).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
            .coreFont(size: MacTextSize.body)
            .contentShape(Rectangle())
        }
        .buttonStyle(CoreQuietPressStyle())
        .padding(.top, Space.s2)
        .accessibilityValue(draft.advanced ? "Open" : "Closed")
        if draft.advanced { HostAdvancedFields() }
    }
}

/// A label in Add Host's left column, as tall as the field beside it: one look for the sheet and its Advanced part.
@MainActor func hostFieldLabel(_ text: String) -> some View {
    Text(text).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
        .frame(width: HostsLayout.label, height: MacSize.controlLg, alignment: .leading)
}
