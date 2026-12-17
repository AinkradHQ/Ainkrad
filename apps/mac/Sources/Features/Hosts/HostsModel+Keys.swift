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
        let items = draft.items(hosts: hosts)
        importing = nil
        Task {
            do throws(CoreError) {
                let made = try await source.importHosts(items)
                showToast(ToastItem("Imported \(HostWords.hosts(made.count))"))
            } catch {
                importing = draft
                showToast(ToastItem("Unable to import. \(error.line)", kind: .error))
            }
        }
    }

    // MARK: Keys

    /// Generate New Key: an ed25519 key named as asked; nil when Core refused (it says why in a toast).
    func generateKey(named name: String) async -> SshKeyItem? {
        do throws(CoreError) {
            let key = try await source.generateKey(named: name)
            showToast(ToastItem("Made \(key.name)"))
            return key
        } catch {
            showToast(ToastItem("Unable to make the key. \(error.line)", kind: .error))
            return nil
        }
    }

    func importKey(named name: String, privateKey: String) async -> Bool {
        do throws(CoreError) {
            let key = try await source.importKey(named: name, privateKey: privateKey)
            showToast(ToastItem("Imported \(key.name)"))
            return true
        } catch {
            showToast(ToastItem("Unable to import the key. \(error.line)", kind: .error))
            return false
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
        // ssh-copy-id hops with the machine's own keys: a jump host that signs in with a stored key can't be passed.
        if let jump = jumpHost(of: host), jump.fields.auth.keyID != nil {
            showToast(
                ToastItem(
                    "Unable to install through \(jump.name): it signs in with a key in Ainkrad, which ssh-copy-id can’t use. Connect and add the key by hand.",
                    kind: .warn))
            return
        }
        keysShown = false
        runInTerminal(
            HostWords.installCommand(key.publicKey, host: host.fields, jump: jumpHost(of: host)?.fields), machine.id,
            "Install \(key.name) on \(host.name)")
    }
}

extension HostWords {
    /// The shell line Install on Host… types: the public key into a private temporary file, ssh-copy-id with the
    /// host's port and jump host, then the file goes. User and host passed Core's character rules, so they need no
    /// quoting; the key is single-quoted.
    static func installCommand(_ publicKey: String, host: HostFields, jump: HostFields?) -> String {
        let quoted = "'" + publicKey.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var copy = ["ssh-copy-id", "-f", "-i", "\"$d/key.pub\""]
        if host.port != HostAddress.defaultPort { copy += ["-p", "\(host.port)"] }
        if let jump { copy += ["-o", "ProxyJump=\(fullTarget(jump))"] }
        copy.append(host.user.isEmpty ? host.hostname : "\(host.user)@\(host.hostname)")
        return
            "d=$(mktemp -d) && printf '%s\\n' \(quoted) > \"$d/key.pub\" && \(copy.joined(separator: " ")); rm -rf \"$d\""
    }
}
