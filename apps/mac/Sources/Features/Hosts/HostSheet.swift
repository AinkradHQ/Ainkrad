import AinkradUI
import SwiftUI

/// Add Host and Edit Host, one sheet (Ahmed, 2026-12-19: "an enhanced visualized UI, with the same data and features as
/// the old app", Leyline's connection editor): a live picture of the host at the top (this Mac → the host, filling in
/// as you type), then Name, Host and Port, User, and how it signs in (a key or a password). Pasting `user@host:port` or
/// a whole `ssh …` line into Host splits it. Edit adds the folded Advanced (group, projects, jump host, forwards,
/// options); Add takes the group from the shelf's filter and offers the projects, the filter's one already on. Return
/// adds (or saves), ⌘Return adds and connects, Esc cancels. Each problem is said under its own field.
struct HostSheet: View {
    @Environment(HostsModel.self) private var model
    @State private var newGroup = false
    /// What the Host field shows. Its own state: a field being typed in keeps its text when only the binding's getter
    /// changes, so the draft's split (a pasted ssh command) is written back here (2027-01-01 walk).
    @State private var hostText = ""
    /// Generate… or Import Key is waiting on Core.
    @State private var making = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The Import Key page is showing, with its draft (what it starts from, for the tests' pictures).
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
            let importing = importingKey != nil
            CoreSheet(
                importing ? "Import Key" : editing ? "Edit Host" : "Add Host",
                symbol: importing ? "key" : editing ? "pencil" : "plus",
                subtitle: importing
                    ? "Once imported, this host signs in with it. Saved encrypted in Ainkrad."
                    : "Paste user@host:port or an ssh command into Host.",
                width: CoreModalWidth.wide
            ) {
                // Import Key… swaps the page in place (one modal at a time); Back returns with everything typed kept.
                ZStack {
                    if importing {
                        KeyImportForm(
                            draft: Binding(
                                get: { importingKey ?? KeyImportDraft() }, set: { changed in importingKey = changed })
                        )
                        .frame(maxWidth: HostsLayout.sheetContent)
                        .transition(.coreStepChange(reduce))
                    } else {
                        hostPage(draft).transition(.coreStepChange(reduce))
                    }
                }
                .coreAnimation(Motion.out(Motion.ui - 0.02), value: importing)
            } footer: {
                if importing { importFooter } else { hostFooter(draft) }
            }
        }
    }

    private func hostPage(_ draft: HostDraft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                picture(draft)
                fields(draft)
                signIn(draft)
                if draft.editing != nil {
                    advanced(draft)
                } else if !model.stores.projects.records.isEmpty {
                    // The shelf's filter picks one to start with; Edit has this under Advanced.
                    VStack(alignment: .leading, spacing: Space.s2) {
                        CoreFieldLabel("Projects")
                        projects(draft)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A scroll view takes its content's ideal width, which ran fields past the sheet's right edge: it gets
        // the sheet's own content width, or less in a narrow window.
        .frame(maxWidth: HostsLayout.sheetContent)
        .frame(maxHeight: HostsLayout.sheetScroll)
        .fixedSize(horizontal: false, vertical: true)
        .scrollIndicators(.automatic)
    }

    private func hostFooter(_ draft: HostDraft) -> some View {
        let editing = draft.editing != nil
        return CoreDialogFooter(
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

    /// Back (Esc) to the host form; Import Key (Return) imports it and picks it for this host.
    private var importFooter: some View {
        CoreDialogFooter(
            cancel: CoreAction("Back", key: .cancel) { importingKey = nil },
            primary: CoreAction("Import Key", key: .primary, enabled: importingKey?.ready == true && !making) {
                guard let draft = importingKey else { return }
                making = true
                Task {
                    if let key = await model.importKey(draft) {
                        importingKey = nil
                        model.editDraft { $0.fields.auth = .key(id: key.id) }
                    }
                    making = false
                }
            })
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
            // The machine's name gives way first: the host side is what is being typed.
            Text(machine?.name ?? "This Mac").coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                .truncationMode(.tail)
            CoreStepLink(state: state).frame(width: Space.s8)
            IconTile("server.rack", hue: .slate)
            VStack(alignment: .leading, spacing: Space.half) {
                if problem == nil {
                    Text(f.name).coreFont(size: MacTextSize.body, weight: .semibold)
                    Text(HostWords.target(f)).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(GlassInk.secondary)
                } else if draft.fields.hostname.isEmpty {
                    Text("Your host").coreFont(size: MacTextSize.body, weight: .semibold)
                    Text("Type its address").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                } else {
                    Text("Can’t read that yet").coreFont(size: MacTextSize.body, weight: .semibold)
                    Text("Check the address below").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.redInk)
                }
            }
            .lineLimit(1)
            .layoutPriority(1)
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
        let port = Binding(
            get: { model.draft.map { $0.fields.port == 0 ? "" : String($0.fields.port) } ?? "" },
            set: { text in model.editDraft { $0.port(text) } })
        let user = Binding(
            get: { model.draft?.fields.user ?? "" },
            set: { text in model.editDraft { $0.fields.user = text.trimmingCharacters(in: .whitespaces) } })
        let name = Binding(get: { model.draft?.fields.name ?? "" }, set: { text in model.editDraft { $0.name(text) } })
        return VStack(alignment: .leading, spacing: Space.s3) {
            CoreTextField(
                "Name", placeholder: problem == nil ? draft.ready.hostname : "Same as the host", text: name)
            HStack(alignment: .top, spacing: Space.s2) {
                CoreTextField(
                    "Host", placeholder: "example.com", text: $hostText,
                    error: shown && (problem == .host || problem == .shape) ? problem?.words : nil, mono: true
                )
                .onChange(of: hostText) { _, text in
                    guard text != model.draft?.hostText else { return }
                    model.editDraft { $0.host(text, hosts: model.hosts) }
                    hostText = model.draft?.hostText ?? ""
                }
                .onChange(of: model.draft?.hostText, initial: true) { _, text in hostText = text ?? "" }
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

    /// Two tiles, as the old app's Key | Password: a key (this Mac's own, or one kept in Ainkrad), or a password, saved
    /// encrypted in Ainkrad or typed at ssh's prompt each time.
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
    /// Key…, which swaps to the Import Key page.
    private func keyPicker(_ draft: HostDraft) -> some View {
        CoreSelect(
            "Key",
            selection: Binding(
                get: { model.draft?.fields.auth.keyID ?? Self.agentTag },
                set: { choice in
                    switch choice {
                    case Self.generateTag: generate(draft)
                    case Self.importTag:
                        model.keyNameProblem = nil
                        importingKey = KeyImportDraft()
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
        let name = Self.keyName(draft, machine: model.connectMachine?.name)
        Task {
            if let key = await model.generateKey(named: name, nameShown: false) {
                model.editDraft { $0.fields.auth = .key(id: key.id) }
            }
            making = false
        }
    }

    /// Generate…'s name, one Core takes: the host's name, else its address, else the machine's, then "-ed25519"
    /// (never a bare "-ed25519").
    static func keyName(_ draft: HostDraft, machine: String?) -> String {
        let f = draft.ready
        let suffix = "-ed25519"
        let base = [f.name, f.hostname, machine ?? ""].lazy.compactMap(HostWords.keyName).first ?? "ainkrad"
        return String(base.prefix(HostWords.keyNameMost - suffix.count)) + suffix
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
                row("System") { system(draft) }
                HostAdvancedFields()
            }
        }
    }

    /// What the host runs, for its mark: set by hand until Ainkrad learns it. Other leaves it unknown (the rack).
    private func system(_ draft: HostDraft) -> some View {
        let picked = HostWords.osChoice(draft.fields.os)
        return CoreFlow(spacing: Space.s1h) {
            ForEach(HostWords.osChoices, id: \.value) { choice in
                CoreTokenChip(choice.title, on: picked == choice.value) {
                    model.editDraft { $0.fields.os = choice.value }
                }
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
