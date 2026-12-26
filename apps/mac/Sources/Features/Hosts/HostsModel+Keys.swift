import AinkradKit
import AinkradUI
import Foundation

extension HostsModel {
    // MARK: Import from ~/.ssh/config

    /// Reads this Mac's ~/.ssh/config and lists what it found, or says why there is nothing to import.
    func startImport(reading url: URL = SSHConfig.url) {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            // Missing is not the same as unreadable (permissions, an encoding that isn't UTF-8).
            let missing = !FileManager.default.fileExists(atPath: url.path)
            showToast(
                missing
                    ? ToastItem("There is no ~/.ssh/config on this Mac to import from", kind: .info)
                    : ToastItem("Unable to read ~/.ssh/config. \(error.localizedDescription)", kind: .error))
            return
        }
        let found = SSHConfig.parse(text)
        guard !found.entries.isEmpty else {
            showToast(ToastItem("~/.ssh/config lists no hosts to import", kind: .info))
            return
        }
        importing = ImportDraft(found: found, hosts: hosts, group: groups.first ?? HostDraft.defaultGroup)
    }

    /// Import N Hosts: the picked ones in one batch, all or none.
    func runImport() {
        guard let draft = importing, draft.ready(hosts: hosts) else { return }
        var items = draft.items(hosts: hosts)
        importing = nil
        Task {
            if draft.bringKeys {
                let paths = Dictionary(
                    draft.found.entries.compactMap { e in e.identityFile.map { (e.alias, $0) } },
                    uniquingKeysWith: { a, _ in a })
                var ids: [String: String] = [:]
                for path in Set(items.compactMap { paths[$0.fields.name] }) {
                    if let id = await keyID(for: path) { ids[path] = id }
                }
                for index in items.indices {
                    if let path = paths[items[index].fields.name], let id = ids[path] {
                        items[index].fields.auth = .key(id: id)
                    }
                }
            }
            do throws(CoreError) {
                let made = try await source.importHosts(items)
                showToast(ToastItem("Imported \(HostWords.hosts(made.count))"))
            } catch {
                importing = draft
                showToast(ToastItem("Unable to import. \(error.line)", kind: .error))
            }
        }
    }

    /// The Core key for an IdentityFile: one already saved with its fingerprint, else the file imported. Nil (said in a
    /// toast) when it can't be read or Core refuses it: that host then signs in as before.
    private func keyID(for path: String) async -> String? {
        let name = (path as NSString).lastPathComponent
        switch KeyFile.read(URL(fileURLWithPath: path)) {
        case .failure:
            showToast(ToastItem("Unable to read the key \(name). Add it under Keys.", kind: .error))
            return nil
        case .success(let file):
            if let fingerprint = file.preview?.fingerprint,
                let saved = keys.first(where: { $0.fingerprint == fingerprint })
            {
                return saved.id
            }
            return await importKey(named: file.name, privateKey: file.text)?.id
        }
    }

    // MARK: Keys

    /// Generate New Key: an ed25519 key named as asked; nil when Core refused (it says why in a toast).
    /// `nameShown`: a name field is on screen to say a refused name under; else it is a toast too.
    func generateKey(named name: String, nameShown: Bool = true) async -> SshKeyItem? {
        do throws(CoreError) {
            let key = try await source.generateKey(named: name)
            showToast(ToastItem("Made \(key.name)"))
            return key
        } catch {
            refused(error, "Unable to make the key.", nameShown: nameShown)
            return nil
        }
    }

    /// Import: the private key as read, under the name asked; nil when Core refused (it says why in a toast). The key
    /// text goes only to Core, never into a toast or a log.
    func importKey(named name: String, privateKey: String) async -> SshKeyItem? {
        do throws(CoreError) {
            let key = try await source.importKey(named: name, privateKey: privateKey)
            showToast(ToastItem("Imported \(key.name)"))
            return key
        } catch {
            refused(error, "Unable to import the key.")
            return nil
        }
    }

    /// Import Key from its form: the key as read, under the name typed (or prefilled).
    func importKey(_ draft: KeyImportDraft) async -> SshKeyItem? {
        guard draft.ready, let key = draft.key else { return nil }
        return await importKey(named: draft.name.trimmingCharacters(in: .whitespaces), privateKey: key.text)
    }

    /// Core's refusal: a name it won't take is said under the name field, anything else in a toast.
    private func refused(_ error: CoreError, _ what: String, nameShown: Bool = true) {
        if nameShown, case .invalid(_, let fields) = error, let words = fields["name"], !words.isEmpty {
            keyNameProblem = words.joined(separator: " ")
        } else {
            showToast(ToastItem("\(what) \(error.line)", kind: .error))
        }
    }

    /// Delete is refused in words while hosts still sign in with it.
    func deleteKey(_ key: SshKeyItem) {
        guard key.usedBy == 0 else {
            showToast(
                ToastItem(
                    "\(key.name) is used by \(HostWords.hosts(key.usedBy)). Pick another key for them first.",
                    kind: .warn))
            return
        }
        Task {
            do throws(CoreError) {
                try await source.deleteKey(key.id)
                showToast(ToastItem("Deleted \(key.name)"))
            } catch {
                showToast(ToastItem("Unable to delete \(key.name). \(error.line)", kind: .error))
            }
        }
    }

    func copyPublicKey(_ key: SshKeyItem) {
        CoreClipboard.copy(key.publicKey)
        showToast(ToastItem("Copied the public key of \(key.name)"))
    }

    /// Install on Host…: ssh-copy-id in a terminal you can watch, on the connecting machine, so a password prompt shows.
    func install(_ key: SshKeyItem, on hostID: String) {
        guard let host = host(hostID), let machine = connectMachine else {
            showToast(ToastItem("No machine is online to install the key from", kind: .info))
            return
        }
        // ssh-copy-id hops with the machine's own keys: no hop on the way may sign in with a stored key.
        let chain = jumpChain(of: host)
        if let stored = chain.first(where: { $0.fields.auth.keyID != nil }) {
            showToast(
                ToastItem(
                    "Unable to install through \(stored.name): it signs in with a key in Ainkrad, which ssh-copy-id can’t use. Connect and add the key by hand.",
                    kind: .warn))
            return
        }
        keysShown = false
        runInTerminal(
            HostWords.installCommand(key.publicKey, host: host.fields, jumps: chain.map(\.fields)), machine.id,
            "Install \(key.name) on \(host.name)")
    }
}

extension HostWords {
    /// The line Install on Host… types, run by `sh` whatever the person's shell is (fish too): the script is one
    /// single-quoted word with no quote of its own inside, and the public key is its own argument (`$1`). Only the
    /// public key and the user, host and jump hosts (which passed Core's character rules) are put in it.
    static func installCommand(_ publicKey: String, host: HostFields, jumps: [HostFields]) -> String {
        var copy = ["ssh-copy-id", "-f", "-i", "\"$d/key.pub\""]
        if host.port != HostAddress.defaultPort { copy += ["-p", "\(host.port)"] }
        if !jumps.isEmpty { copy += ["-o", "ProxyJump=\(jumpList(jumps))"] }
        copy.append(host.user.isEmpty ? host.hostname : "\(host.user)@\(host.hostname)")
        let script =
            "d=$(mktemp -d) && printf \"%s\\n\" \"$1\" > \"$d/key.pub\" && \(copy.joined(separator: " ")); rm -rf \"$d\""
        return "sh -c '\(script)' sh \(singleQuoted(publicKey))"
    }

    /// A word in single quotes, a quote inside it written '\'' (sh, bash, zsh and fish all read it).
    static func singleQuoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
