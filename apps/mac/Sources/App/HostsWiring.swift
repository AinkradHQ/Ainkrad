import AinkradKit
import AinkradUI
import Foundation

extension HostsModel {
    /// Hosts as the app runs it: Core's hosts and keys. Every terminal it opens (a connect, a recent session, Install on
    /// Host…) opens in Terminals, exactly as one opened there: Terminals comes forward with it open.
    static func wired(
        shell: ShellModel, stores: CoreStores, windows: AppWindows, core: @escaping () -> CoreConnection?
    ) -> HostsModel {
        let hosts = HostsModel(stores: stores, source: CoreHostsSource(stores: stores, core: core))
        hosts.showToast = { [shell] toast in shell.toast = toast }
        hosts.openTerminal = { [shell, windows] id in
            windows.frontTerminals.open(id)
            shell.go(.terminals)
        }
        hosts.openingSize = { [windows] in windows.frontTerminals.openingSize }
        // Install on Host… runs in a plain shell, where a password prompt can be answered.
        hosts.runInTerminal = { [shell, windows] command, machine, title in
            let terminals = windows.frontTerminals
            terminals.create(on: machine, folder: .init(kind: .home), title: title) { [terminals] id in
                terminals.link(id)?.sendOnAttach(Data((command + "\r").utf8))
            }
            shell.go(.terminals)
        }
        shell.connectHost = { [hosts] id in hosts.connect(id) }
        return hosts
    }
}
