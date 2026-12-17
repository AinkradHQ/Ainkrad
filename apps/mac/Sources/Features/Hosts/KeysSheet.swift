import AinkradUI
import SwiftUI

/// Keys (the mockup's sheet): the SSH keys Ainkrad keeps, each with who uses it, Copy Public Key and Install on Host…
/// (ssh-copy-id in a terminal you can watch). Generate asks only for a name; Import takes an OpenSSH private key. Delete
/// is refused in words while hosts still use the key.
struct KeysSheet: View {
    @Environment(HostsModel.self) private var model
    /// What the sheet is asking for in place: a new key's name, or a key to import.
    @State private var asking: Asking?
    @State private var name = ""
    @State private var privateKey = ""
    @State private var busy = false

    private enum Asking { case generate, importing }

    var body: some View {
        CoreSheet(
            "Keys", symbol: "key",
            subtitle: "SSH keys kept in Ainkrad, encrypted on Core. A host that uses one gets it only while connected.",
            width: CoreSheetWidth.wide
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let asking { ask(asking) } else { tools }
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
        privateKey = ""
        asking = what
    }

    /// Generate's name, or Import's name and key, in place of the buttons.
    private func ask(_ what: Asking) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreTextField("Name", placeholder: "laptop-ed25519", text: $name)
            if what == .importing {
                CoreTextArea(
                    "Private key", placeholder: "-----BEGIN OPENSSH PRIVATE KEY-----", text: $privateKey,
                    design: .monospaced)
                Text("A key with a passphrase stays encrypted: ssh asks for it in the terminal. Core never sees it.")
                    .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            }
            HStack(spacing: Space.s2) {
                Spacer()
                Button("Cancel") { asking = nil }.buttonStyle(CoreButtonStyle(.secondary))
                Button(what == .generate ? "Generate" : "Import") { finish(what) }
                    .buttonStyle(CoreButtonStyle(.prominent, busy: busy))
                    .disabled(
                        name.trimmingCharacters(in: .whitespaces).isEmpty || (what == .importing && privateKey.isEmpty))
            }
        }
    }

    private func finish(_ what: Asking) {
        let name = name.trimmingCharacters(in: .whitespaces)
        busy = true
        Task {
            let done =
                what == .generate
                ? await model.generateKey(named: name) != nil
                : await model.importKey(named: name, privateKey: privateKey)
            busy = false
            if done { asking = nil }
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
            // The main side installs on the host you came from (its page, or the selected tile); ⌄ picks another.
            let target = model.host(model.pageID ?? model.selection)
            CoreSplitButton(
                target.map { "Install on \($0.name)" } ?? "Install on Host…", size: .small,
                menu: model.hosts.map { host in
                    CoreDropdownItem(
                        host.name, id: host.id, symbol: HostWords.symbol(os: host.os),
                        note: HostWords.target(host.fields)
                    ) {
                        model.install(key, on: host.id)
                    }
                },
                menuLabel: "Pick the host to install it on"
            ) { model.install(key, on: (target ?? model.hosts.first)?.id ?? "") }
            .disabled(model.hosts.isEmpty)
            .help("Adds the public key to the host’s authorized_keys with ssh-copy-id, in a terminal you can watch")
            CoreDropdown(items: [
                CoreDropdownItem("Delete", symbol: "trash", destructive: true) { model.deleteKey(key) }
            ]) { CoreIconLabel("ellipsis") }
            .help("More")
            .accessibilityLabel("More")
        }
        .padding(.vertical, Space.s2)
    }
}
