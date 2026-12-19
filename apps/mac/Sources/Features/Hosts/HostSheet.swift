import AinkradUI
import SwiftUI

/// Add Host and Edit Host, one sheet (Ahmed, 2026-12-19: "an enhanced visualized UI, with the same data and features as
/// the old app", Leyline's connection editor): a live picture of the host at the top (this Mac → the host, filling in as
/// you type), then Name, Host and Port, User, and how it signs in (a key or a password). Pasting `user@host:port` or a
/// whole `ssh …` line into Host splits it. Edit adds the folded Advanced (group, projects, jump host, forwards, options);
/// Add takes the group and project from the shelf's filter. Return adds (or saves), ⌘Return adds and connects, Esc
/// cancels. Each problem is said under its own field.
struct HostSheet: View {
    @Environment(HostsModel.self) private var model
    @State private var newGroup = false
    @State private var making = false
    /// Import Key… is open under the key picker (what it starts from, for the tests' pictures).
    @State private var importingKey: KeyImportDraft?

    init(importingKey: KeyImportDraft? = nil) { _importingKey = State(initialValue: importingKey) }

    private static let newGroupTag = "\u{0}new"
    /// The key picker's rows that aren't a stored key: this Mac's own keys (the default), Generate… and Import Key….
    private static let agentTag = ""
    private static let generateTag = "\u{0}generate"
    private static let importTag = "\u{0}import"

    var body: some View {
        if let draft = model.draft {
            let editing = draft.editing != nil
            CoreSheet(
                editing ? "Edit Host" : "Add Host", symbol: editing ? "pencil" : "plus",
                subtitle: "Paste user@host:port or an ssh command into Host.", width: CoreSheetWidth.wide
            ) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        picture(draft)
                        fields(draft)
                        signIn(draft)
                        if editing { advanced(draft) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // A scroll view takes its content's ideal width, which ran fields past the sheet's right edge: it gets
                // the sheet's own content width.
                .frame(width: HostsLayout.sheetContent)
                .frame(maxHeight: HostsLayout.sheetScroll)
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.automatic)
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) { model.draft = nil },
                    // Greyed out while something can't be saved; each reason shows where it is.
                    primary: CoreAction(editing ? "Save" : "Add Host", key: .primary, enabled: draft.canSave) {
                        model.save()
                    },
                    alternate: editing
                        ? nil
                        : CoreAction("Add and Connect", key: .command, enabled: draft.canSave) {
                            model.save(connecting: true)
                        })
            }
        }
    }

    // MARK: The picture

    /// This Mac → the host, one row: the link joins with a check once the address reads, breaks while it can't, and the
    /// host fills in (its name, the address you'd type, how it signs in) as you type.
    private func picture(_ draft: HostDraft) -> some View {
        let machine = model.connectMachine
        let f = draft.ready
        let problem = draft.addressProblem
        let state: CoreStepLinkState = problem == nil ? .done : draft.fields.hostname.isEmpty ? .idle : .cut
        return HStack(spacing: Space.s2) {
            IconTile(machine?.symbol ?? "laptopcomputer", hue: .slate)
            Text(machine?.name ?? "This Mac").coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                .fixedSize()
            CoreStepLink(state: state).frame(width: Space.s8)
            IconTile("server.rack", hue: .slate)
            VStack(alignment: .leading, spacing: Space.half) {
                if problem == nil {
                    Text(f.name).coreFont(size: MacTextSize.body, weight: .semibold)
                    Text(HostWords.target(f)).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(GlassInk.secondary)
                } else if draft.fields.hostname.isEmpty {
                    Text("Your host").coreFont(size: MacTextSize.body, weight: .semibold)
                    Text("Type its address below").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                } else {
                    Text("Can’t read that yet").coreFont(size: MacTextSize.body, weight: .semibold)
                    Text("Check the address below").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.redInk)
                }
            }
            .lineLimit(1)
            Spacer(minLength: Space.s2)
            CoreChip(
                HostWords.keyChip(f.auth, keys: model.keys, savedPassword: draft.savesPassword),
                compact: true)
        }
        .padding(Space.s3)
        // The names in the primary ink, not the sheet's quiet tint: they are what was typed.
        .foregroundStyle(GlassInk.primary)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
        .accessibilityElement(children: .combine)
    }

    // MARK: The address

    private func fields(_ draft: HostDraft) -> some View {
        let problem = draft.addressProblem
        let shown = !draft.fields.hostname.isEmpty
        let host = Binding(
            get: { model.draft?.fields.hostname ?? "" },
            set: { text in model.editDraft { $0.host(text, hosts: model.hosts) } })
        let port = Binding(
            get: { model.draft.map { $0.fields.port == 0 ? "" : String($0.fields.port) } ?? "" },
            set: { text in model.editDraft { $0.fields.port = Int(text.filter(\.isNumber).prefix(5)) ?? 0 } })
        let user = Binding(
            get: { model.draft?.fields.user ?? "" },
            set: { text in model.editDraft { $0.fields.user = text.trimmingCharacters(in: .whitespaces) } })
        let name = Binding(get: { model.draft?.fields.name ?? "" }, set: { text in model.editDraft { $0.name(text) } })
        return VStack(alignment: .leading, spacing: Space.s3) {
            CoreTextField(
                "Name", placeholder: problem == nil ? draft.fields.hostname : "Prod web", text: name)
            HStack(alignment: .top, spacing: Space.s2) {
                CoreTextField(
                    "Host", placeholder: "example.com", text: host,
                    error: shown && (problem == .host || problem == .shape) ? problem?.words : nil, mono: true)
                CoreTextField(
                    "Port", placeholder: "22", text: port, error: problem == .port ? "1 to 65535" : nil, mono: true
                )
                .frame(width: HostsLayout.portField)
            }
            CoreTextField(
                "User", placeholder: "deploy (empty: yours)", text: user,
                error: problem == .user ? problem?.words : nil,
                mono: true)
        }
    }

    // MARK: Signing in

    /// Two tiles, as the old app's Key | Password: a key (this Mac's own, or one kept in Ainkrad), or a password typed at
    /// ssh's prompt, which Ainkrad never stores.
    private func signIn(_ draft: HostDraft) -> some View {
        let auth = draft.fields.auth
        return VStack(alignment: .leading, spacing: Space.s2) {
            CoreFieldLabel("Sign in")
            // Side by side at one height, the taller's: the selected tile never stands out by size.
            HStack(alignment: .top, spacing: Space.s2) {
                tile("key", symbol: "key", detail: "This Mac’s keys, or one kept in Ainkrad", on: auth != .password) {
                    $0.fields.auth = .agent
                }
                tile(
                    "password", symbol: "lock", detail: "Saved in Ainkrad, or typed at ssh’s prompt",
                    on: auth == .password
                ) {
                    $0.fields.auth = .password
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if auth == .password {
                passwordField(draft)
            } else {
                keyPicker(draft)
                if let importingKey {
                    // The key it imports becomes this host's.
                    KeyImportForm(importingKey) { key in
                        self.importingKey = nil
                        if let key { model.editDraft { $0.fields.auth = .key(id: key.id) } }
                    }
                }
            }
        }
    }

    /// The saved password: typed here (never shown back), cleared with Clear, or left empty to type it each time. A jump
    /// host can't take one, so the field rests then and says why.
    private func passwordField(_ draft: HostDraft) -> some View {
        let text = Binding(
            get: { model.draft?.password ?? "" },
            set: { typed in
                model.editDraft {
                    $0.password = typed
                    if !typed.isEmpty { $0.clearingPassword = false }
                }
            })
        let saved = draft.passwordSaved && !draft.clearingPassword
        return VStack(alignment: .leading, spacing: Space.s1h) {
            HStack(alignment: .bottom, spacing: Space.s2) {
                CoreSecureField(
                    "Password", placeholder: saved ? "Saved — type to change" : "Optional", text: text,
                    error: draft.passwordProblem)
                if saved {
                    Button("Clear") { model.editDraft { $0.clearingPassword = true } }
                        .buttonStyle(CoreButtonStyle(.plain, size: .large))
                        .help("Forget the saved password; ssh asks in the terminal")
                }
            }
            .disabled(draft.passwordBlocked)
            Label(
                draft.passwordBlocked
                    ? "A saved password can’t be used through a jump host: ssh will ask."
                    : "Saved encrypted in Ainkrad and given to ssh when you connect. Leave empty to type it each time.",
                systemImage: "info.circle"
            )
            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tile(
        _ name: String, symbol: String, detail: String, on: Bool, pick: @escaping (inout HostDraft) -> Void
    ) -> some View {
        Button {
            if !on { model.editDraft(pick) }
        } label: {
            ScopeTile(symbol: symbol, name: name, detail: detail, hue: .accent, on: on, fillsHeight: true)
        }
        .buttonStyle(CoreQuietPressStyle())
        .accessibilityLabel(name.capitalized)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// This Mac's keys (the default), each key kept in Ainkrad, Generate…, which makes one for this host, and Import
    /// Key…, which opens the import form under the picker.
    private func keyPicker(_ draft: HostDraft) -> some View {
        CoreSelect(
            "Key",
            selection: Binding(
                get: { model.draft?.fields.auth.keyID ?? Self.agentTag },
                set: { choice in
                    switch choice {
                    case Self.generateTag: generate(draft)
                    case Self.importTag: importingKey = KeyImportDraft()
                    case Self.agentTag: model.editDraft { $0.fields.auth = .agent }
                    default: model.editDraft { $0.fields.auth = .key(id: choice) }
                    }
                }),
            options: [CoreSelectOption(Self.agentTag, "This Mac’s keys (ssh-agent)", symbol: "laptopcomputer")]
                + model.keys.map { CoreSelectOption($0.id, $0.name, symbol: "key", note: $0.type) }
                + [
                    CoreSelectOption(Self.generateTag, making ? "Generating…" : "Generate…", symbol: "plus"),
                    CoreSelectOption(Self.importTag, "Import Key…", symbol: "square.and.arrow.down"),
                ],
            accessibilityLabel: "Key")
    }

    private func generate(_ draft: HostDraft) {
        guard !making else { return }
        making = true
        let name = (draft.fields.name.isEmpty ? draft.fields.hostname : draft.fields.name) + "-ed25519"
        Task {
            if let key = await model.generateKey(named: name) { model.editDraft { $0.fields.auth = .key(id: key.id) } }
            making = false
        }
    }

    // MARK: Advanced (Edit Host)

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
        if draft.advanced {
            VStack(alignment: .leading, spacing: Space.s3) {
                row("Group") { group(draft) }
                if !model.stores.projects.records.isEmpty { row("Projects") { projects(draft) } }
                HostAdvancedFields()
            }
        }
    }

    /// A label in the left column and its field taking the rest of the row.
    private func row(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .top, spacing: Space.s3) {
            hostFieldLabel(label)
            field().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The groups hosts are in, and New Group… for a name of your own.
    @ViewBuilder private func group(_ draft: HostDraft) -> some View {
        let groups = Set(model.groups + [draft.fields.group]).filter { !$0.isEmpty }.sorted()
        if newGroup {
            CoreTextField(
                "", placeholder: "Group name",
                text: Binding(
                    get: { model.draft?.fields.group ?? "" },
                    set: { text in model.editDraft { $0.fields.group = text } }))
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

    /// A host is in any number of projects: each chip turns on and off.
    private func projects(_ draft: HostDraft) -> some View {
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

/// A label in Edit Host's Advanced, in the left column and as tall as the field beside it: one look for its rows.
@MainActor func hostFieldLabel(_ text: String) -> some View {
    Text(text).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
        .frame(width: HostsLayout.label, height: MacSize.controlLg, alignment: .leading)
}
