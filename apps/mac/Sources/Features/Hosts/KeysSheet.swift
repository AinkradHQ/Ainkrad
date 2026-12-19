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
    /// What Import starts from (the tests draw its states).
    private let importing: KeyImportDraft

    enum Asking { case generate, importing }

    init(asking: Asking? = nil, importing: KeyImportDraft = KeyImportDraft()) {
        _asking = State(initialValue: asking)
        self.importing = importing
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
                case .importing: KeyImportForm(importing) { _ in asking = nil }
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
        asking = what
    }

    /// Generate's name, in place of the buttons.
    private func ask() -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreTextField("Name", placeholder: "laptop-ed25519", text: $name)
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

    private func row(_ key: SshKeyItem) -> some View {
        HStack(spacing: Space.s3) {
            IconTile("key", hue: .slate)
            VStack(alignment: .leading, spacing: Space.half) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text(key.name).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                    Text(key.usedBy == 0 ? "Not used yet" : "Used by \(HostWords.hosts(key.usedBy))")
                        .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                }
                Text("\(key.type) · \(key.fingerprint)").coreFont(size: MacTextSize.meta, design: .monospaced)
                    .foregroundStyle(GlassInk.secondary).lineLimit(1).truncationMode(.middle).help(key.fingerprint)
            }
            Spacer(minLength: Space.s2)
            Button("Copy Public Key", systemImage: "doc.on.doc") { model.copyPublicKey(key) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            installButton(key)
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
