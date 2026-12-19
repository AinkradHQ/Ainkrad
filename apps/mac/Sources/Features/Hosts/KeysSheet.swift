import AinkradUI
import SwiftUI

/// Keys (the mockup's sheet): the SSH keys Ainkrad keeps, each with who uses it, Copy Public Key and Install on Host…
/// (ssh-copy-id in a terminal you can watch). Generate asks only for a name; Import takes an OpenSSH private key, dropped,
/// chosen or pasted (KeyImportForm). Delete is refused in words while hosts still use the key.
struct KeysSheet: View {
    @Environment(HostsModel.self) private var model
    /// What the sheet is asking for in place: a new key's name, or a key to import.
    @State private var asking: Asking?
    @State private var name = ""
    @State private var busy = false
    /// Import's draft: dropped (with its key text) whenever the form closes.
    @State private var importing: KeyImportDraft

    enum Asking { case generate, importing }

    init(asking: Asking? = nil, importing: KeyImportDraft = KeyImportDraft()) {
        _asking = State(initialValue: asking)
        _importing = State(initialValue: importing)
    }

    var body: some View {
        CoreSheet(
            "Keys", symbol: "key",
            subtitle: "SSH keys kept in Ainkrad, encrypted on Core. A host that uses one gets it only while connected.",
            width: CoreSheetWidth.wide
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                switch asking {
                case .generate: ask()
                case .importing: importForm
                case nil: tools
                }
                if model.keys.isEmpty {
                    Text("No keys yet. Hosts sign in with each machine’s own keys until you add one.")
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                } else {
                    VStack(spacing: Space.half) { ForEach(model.keys) { row($0) } }
                }
            }
        } footer: {
            CoreDialogFooter(cancel: nil, primary: CoreAction("Done", key: .cancel) { model.keysShown = false })
        }
    }

    private var tools: some View {
        HStack(spacing: Space.s2) {
            Button("Generate New Key", systemImage: "plus") { start(.generate) }
                .buttonStyle(CoreButtonStyle(.prominent))
            Button("Import…", systemImage: "square.and.arrow.down") { start(.importing) }
                .buttonStyle(CoreButtonStyle(.secondary))
            Text(model.keys.count == 1 ? "1 key" : "\(model.keys.count) keys").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
        }
    }

    private func start(_ what: Asking) {
        name = ""
        model.keyNameProblem = nil
        importing = KeyImportDraft()
        asking = what
    }

    /// Import's fields, with its own Cancel and Import Key under them.
    private var importForm: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            KeyImportForm(draft: $importing)
            HStack(spacing: Space.s2) {
                Spacer()
                Button("Cancel") { stopImporting() }.buttonStyle(CoreButtonStyle(.secondary))
                Button("Import Key") {
                    busy = true
                    Task {
                        let made = await model.importKey(importing) != nil
                        busy = false
                        if made { stopImporting() }
                    }
                }
                .buttonStyle(CoreButtonStyle(.prominent, busy: busy))
                .disabled(!importing.ready || busy)
            }
        }
        .padding(.bottom, Space.s2)
    }

    private func stopImporting() {
        asking = nil
        importing = KeyImportDraft()
    }

    /// Generate's name, in place of the buttons.
    private func ask() -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreTextField("Name", placeholder: "laptop-ed25519", text: $name, error: model.keyNameProblem)
                .onChange(of: name) { model.keyNameProblem = nil }
            HStack(spacing: Space.s2) {
                Spacer()
                Button("Cancel") { asking = nil }.buttonStyle(CoreButtonStyle(.secondary))
                Button("Generate") { generate() }
                    .buttonStyle(CoreButtonStyle(.prominent, busy: busy))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func generate() {
        let name = name.trimmingCharacters(in: .whitespaces)
        busy = true
        Task {
            let made = await model.generateKey(named: name) != nil
            busy = false
            if made { asking = nil }
        }
    }

    /// The fingerprint's first 16 characters (the full one is in the row's help).
    static func shortFingerprint(_ fingerprint: String) -> String {
        fingerprint.count > 16 ? fingerprint.prefix(16) + "…" : fingerprint
    }

    private func row(_ key: SshKeyItem) -> some View {
        HStack(spacing: Space.s3) {
            IconTile("key", hue: .slate)
            VStack(alignment: .leading, spacing: Space.half) {
                // One line: a long name truncates, the use never wraps.
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text(key.name).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                        .truncationMode(.tail).help(key.name)
                    Text(key.usedBy == 0 ? "Not used yet" : "Used by \(HostWords.hosts(key.usedBy))")
                        .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).fixedSize()
                }
                Text("\(key.type) · \(Self.shortFingerprint(key.fingerprint))")
                    .coreFont(size: MacTextSize.meta, design: .monospaced).foregroundStyle(GlassInk.secondary)
                    .lineLimit(1).fixedSize().help(key.fingerprint)
            }
            // Before the spacer, which would otherwise split the room with it and cut a short name.
            .layoutPriority(1)
            Spacer(minLength: Space.s2)
            // An icon, so the name and fingerprint keep their room at the sheet's width.
            CoreIconButton(symbol: "doc.on.doc", label: "Copy Public Key") { model.copyPublicKey(key) }
            installButton(key).fixedSize()
                .help("Adds the public key to the host’s authorized_keys with ssh-copy-id, in a terminal you can watch")
            CoreDropdown(items: [
                CoreDropdownItem("Delete", symbol: "trash", destructive: true) { model.deleteKey(key) }
            ]) { CoreIconLabel("ellipsis") }
            .help("More")
            .accessibilityLabel("More")
        }
        .padding(.vertical, Space.s2)
    }

    /// Install on the host you came from (its page, or the selected tile), ⌄ for another; with none, the button is the
    /// host menu itself, so it never picks a host for you.
    @ViewBuilder private func installButton(_ key: SshKeyItem) -> some View {
        let menu = model.hosts.map { host in
            CoreDropdownItem(
                host.name, id: host.id, symbol: HostWords.symbol(os: host.os), note: HostWords.target(host.fields)
            ) { model.install(key, on: host.id) }
        }
        if let target = model.host(model.pageID ?? model.selection) {
            CoreSplitButton("Install on \(target.name)", size: .small, menu: menu, menuLabel: "Pick another host") {
                model.install(key, on: target.id)
            }
        } else {
            CoreDropdown(items: menu) { CoreButtonLabel("Install on Host…") }
                .disabled(model.hosts.isEmpty)
        }
    }
}
