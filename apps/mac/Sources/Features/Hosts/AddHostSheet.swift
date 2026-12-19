import AinkradUI
import SwiftUI

/// Add Host, guided (the approved mockup's "Add Host" scenes): on the shared step sheet, as Add Machine and Settings'
/// logins are. A step track, the route picture (this machine → its jump host → the host, the link joining once the
/// address reads), one step under it, and the footer. Where is it? · How do you sign in? · Where does it belong?
/// (· More options) · Review. Return continues, Esc cancels, Back goes back; Add Now adds with the defaults from the
/// first two steps; on Review, ⌘Return adds and connects. The step change is the sheet's own calm motion (fades under
/// Reduce Motion).
struct AddHostSheet: View {
    @Environment(HostsModel.self) private var model
    @FocusState private var typing: Bool
    @State private var newGroup = false
    @State private var making = false
    /// The review's tile selects nothing.
    @Namespace private var glide

    var body: some View {
        if let draft = model.draft {
            CoreStepSheet(
                "Add Host", from: from, to: to(draft), link: link(draft), step: draft.step,
                steps: HostDraft.Step.titles, at: draft.step.track, via: via(draft), pictured: draft.step != .review,
                width: HostsLayout.addSheet
            ) {
                VStack(alignment: .leading, spacing: Space.s3) {
                    CoreStepText(headline(draft.step), line: line(draft.step))
                    step(draft)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } footer: {
                footer(draft)
            }
            .onExitCommand { model.draft = nil }
            .onAppear { typing = draft.step == .address }
        }
    }

    // MARK: The picture

    private var from: CoreStepNode {
        let machine = model.connectMachine
        return CoreStepNode(
            symbol: machine?.symbol ?? "laptopcomputer", title: machine?.name ?? "This Mac", line: "Runs ssh")
    }

    private func via(_ draft: HostDraft) -> [CoreStepNode] {
        guard let jump = model.host(draft.fields.jumpHostID) else { return [] }
        return [CoreStepNode(symbol: HostWords.symbol(os: jump.os), title: jump.name, line: "Jump host")]
    }

    /// The host as it forms: a ghost while empty, the reason while it can't be read, the name and address once it can.
    private func to(_ draft: HostDraft) -> CoreStepNode {
        if draft.addressProblem == nil {
            let name = draft.ready.name
            return CoreStepNode(symbol: "server.rack", title: name, line: HostWords.target(draft.fields))
        }
        if draft.typed.isEmpty {
            return CoreStepNode(symbol: "server.rack", title: "Your host", line: "Type its address")
        }
        return CoreStepNode(
            symbol: "server.rack", title: "Can’t read that yet", line: "Check the address below", failed: true)
    }

    private func link(_ draft: HostDraft) -> CoreStepLinkState {
        draft.addressProblem == nil ? .done : draft.typed.isEmpty ? .idle : .cut
    }

    // MARK: The steps

    private func headline(_ step: HostDraft.Step) -> String {
        switch step {
        case .address: "Where is it?"
        case .signIn: "How do you sign in?"
        case .belongs: "Where does it belong?"
        case .more: "More options"
        case .review: "Ready to add"
        }
    }

    private func line(_ step: HostDraft.Step) -> String {
        switch step {
        case .address: "The address you’d type after ssh."
        case .signIn: "Pick how this host checks it’s you."
        case .belongs: "Optional. It helps you find it later."
        case .more: "Optional. Most hosts need none of these."
        case .review: "This is the host as it will appear."
        }
    }

    @ViewBuilder private func step(_ draft: HostDraft) -> some View {
        switch draft.step {
        case .address: address(draft)
        case .signIn: signIn(draft)
        case .belongs: belongs(draft)
        case .more: HostAdvancedFields()
        case .review: review(draft)
        }
    }

    private func address(_ draft: HostDraft) -> some View {
        let typed = Binding(
            get: { model.draft?.typed ?? "" }, set: { text in model.editDraft { $0.type(text, hosts: model.hosts) } })
        return VStack(alignment: .leading, spacing: Space.s2) {
            CoreTextField("", placeholder: "deploy@web-3.example.com:22", text: typed, mono: true, prefix: "ssh")
                .focused(by: $typing)
                .accessibilityLabel("User, host and port")
            verdict(draft)
            Button("Import from ~/.ssh/config instead") {
                model.draft = nil
                model.startImport()
            }
            .buttonStyle(CoreButtonStyle(.plain, size: .small))
            .frame(maxWidth: .infinity)
        }
    }

    /// What the field understood, in a sentence: a check and who signs in where, the reason it can't, or a hint.
    @ViewBuilder private func verdict(_ draft: HostDraft) -> some View {
        if let problem = draft.addressProblem {
            if draft.typed.isEmpty {
                Label("Paste user@host:port or a whole ssh … command.", systemImage: "questionmark.circle")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            } else {
                CoreFieldError(problem.words)
            }
        } else {
            let f = draft.fields
            let who = f.user.isEmpty ? "No user given, so ssh uses yours" : "Signs in as \(f.user)"
            // Built as plain text first: a number in a localized label would read "2,222".
            let words = "\(who) on \(f.hostname), port \(String(f.port))."
            Label(words, systemImage: "checkmark")
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.green)
        }
    }

    private func signIn(_ draft: HostDraft) -> some View {
        let auth = draft.fields.auth
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .top, spacing: Space.s2) {
                choice(
                    "This machine’s keys", "~/.ssh and ssh-agent, as ssh already uses them.", symbol: "laptopcomputer",
                    on: auth == .agent, tag: "Recommended"
                ) { .agent }
                choice(
                    "A key in Ainkrad", "Stored encrypted on Core, sent only while connected.", symbol: "key",
                    on: auth.keyID != nil
                ) { .key(id: model.keys.first?.id ?? "") }
                choice(
                    "Password at the prompt", "ssh asks in the terminal. Never stored.", symbol: "lock",
                    on: auth == .password
                ) { .password }
            }
            .fixedSize(horizontal: false, vertical: true)
            if auth.keyID != nil { storedKey(draft) }
        }
    }

    private func choice(
        _ name: String, _ detail: String, symbol: String, on: Bool, tag: String? = nil,
        auth: @escaping () -> HostAuth
    ) -> some View {
        Button {
            let value = auth()
            model.editDraft { $0.fields.auth = value }
        } label: {
            ScopeTile(symbol: symbol, name: name, detail: detail, hue: .accent, on: on, upright: true, tag: tag)
        }
        .buttonStyle(CoreQuietPressStyle())
        .accessibilityLabel(name)
    }

    /// The stored key: its picker and Generate…, and why Add waits when there is none.
    private func storedKey(_ draft: HostDraft) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s2) {
                if !model.keys.isEmpty {
                    CoreSelect(
                        nil,
                        selection: Binding(
                            get: { model.draft?.fields.auth.keyID ?? "" },
                            set: { id in model.editDraft { $0.fields.auth = .key(id: id) } }),
                        options: model.keys.map { CoreSelectOption($0.id, $0.name, symbol: "key", note: $0.type) },
                        accessibilityLabel: "The key this host uses")
                }
                Button(model.keys.isEmpty ? "Generate New Key" : "Generate…", systemImage: "plus") {
                    generate(draft)
                }
                .buttonStyle(CoreButtonStyle(.secondary, busy: making))
                .help("Make a new ed25519 key for this host")
            }
            if let problem = draft.keyProblem { CoreFieldError(problem) }
        }
    }

    private func generate(_ draft: HostDraft) {
        making = true
        let name = (draft.fields.name.isEmpty ? draft.fields.hostname : draft.fields.name) + "-ed25519"
        Task {
            if let key = await model.generateKey(named: name) { model.editDraft { $0.fields.auth = .key(id: key.id) } }
            making = false
        }
    }

    private func belongs(_ draft: HostDraft) -> some View {
        let name = Binding(get: { model.draft?.fields.name ?? "" }, set: { text in model.editDraft { $0.name(text) } })
        return VStack(alignment: .leading, spacing: Space.s3) {
            Grid(alignment: .topLeading, horizontalSpacing: Space.s3, verticalSpacing: Space.s3) {
                GridRow {
                    hostFieldLabel("Name")
                    CoreTextField("", placeholder: draft.fields.hostname, text: name)
                }
                GridRow {
                    hostFieldLabel("Group")
                    CoreFlow(spacing: Space.s1h) {
                        ForEach(groups(draft), id: \.self) { group in
                            CoreTokenChip(group, on: draft.fields.group == group) {
                                model.editDraft { $0.fields.group = group }
                            }
                        }
                        if newGroup {
                            CoreTextField(
                                "", placeholder: "New group",
                                text: Binding(
                                    get: { model.draft?.fields.group ?? "" },
                                    set: { text in model.editDraft { $0.fields.group = text } })
                            )
                            .frame(width: HostsLayout.newGroupField)
                        } else {
                            CoreTokenChip("New Group…", on: false) {
                                newGroup = true
                                model.editDraft { $0.fields.group = "" }
                            }
                        }
                    }
                }
                if !model.stores.projects.records.isEmpty {
                    GridRow {
                        hostFieldLabel("Projects")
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
            Button {
                model.editDraft { $0.step = .more }
            } label: {
                HStack(spacing: Space.s2) {
                    CoreDisclosureChevron(open: false)
                    Text("More options").fontWeight(.semibold).foregroundStyle(GlassInk.primary)
                    Text(draft.advancedSummary(hosts: model.hosts)).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
                .coreFont(size: MacTextSize.body)
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
        }
    }

    /// The groups hosts are in, and the draft's own when it is a new one.
    private func groups(_ draft: HostDraft) -> [String] {
        let all = model.groups.isEmpty ? [HostDraft.defaultGroup] : model.groups
        let own = draft.fields.group
        return own.isEmpty || all.contains(own) || newGroup ? all : all + [own]
    }

    private func review(_ draft: HostDraft) -> some View {
        let host = HostItem(id: "preview", fields: draft.ready)
        let jumps = model.jumpChain(of: host).map(\.fields)
        return VStack(alignment: .leading, spacing: Space.s3) {
            HostTile(host: host, index: 0, morph: nil, glide: glide)
                .allowsHitTesting(false)
                .frame(width: HostsLayout.quickView)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            CoreCommand(HostWords.command(draft.ready, jumps: jumps), truncates: true)
            VStack(spacing: 0) {
                InfoRow("Signs in with", HostWords.signsIn(draft.fields.auth, keys: model.keys))
                InfoRow("Group", draft.ready.group)
                InfoRow(
                    "Projects",
                    draft.fields.projects.isEmpty
                        ? "None" : draft.fields.projects.map(model.projectName).joined(separator: ", "))
                if draft.fields.jumpHostID != nil || !draft.fields.forwards.isEmpty || !draft.fields.options.isEmpty {
                    InfoRow("More", draft.advancedSummary(hosts: model.hosts))
                }
            }
        }
    }

    // MARK: The footer

    @ViewBuilder private func footer(_ draft: HostDraft) -> some View {
        let valid = draft.addressProblem == nil
        switch draft.step {
        case .address, .signIn:
            CoreDialogFooter(
                cancel: draft.step == .address
                    ? CoreAction("Cancel", key: .cancel) { model.draft = nil }
                    : CoreAction("Back") { model.editDraft { $0.backward() } },
                primary: CoreAction("Continue", key: .primary, enabled: valid) { model.editDraft { $0.forward() } },
                alternate: CoreAction("Add Now", enabled: draft.canSave) { model.save() })
        case .belongs, .more:
            CoreDialogFooter(
                cancel: CoreAction("Back") { model.editDraft { $0.backward() } },
                primary: CoreAction("Review", key: .primary, enabled: valid) { model.editDraft { $0.forward() } })
        case .review:
            CoreDialogFooter(
                cancel: CoreAction("Back") { model.editDraft { $0.backward() } },
                primary: CoreAction("Add Host", key: .primary, enabled: draft.canSave) { model.save() },
                alternate: CoreAction("Add and Connect", key: .command, enabled: draft.canSave) {
                    model.save(connecting: true)
                })
        }
    }
}
