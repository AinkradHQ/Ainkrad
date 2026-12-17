import AinkradKit
import AinkradUI
import AppKit
import Foundation

extension HostsModel {
    /// Hosts as the app runs it: Core's hosts and keys, and its own copy of the Terminals model that lists only host
    /// terminals (by group, under "Hosts"), so the same open view, rail and keys show inside Hosts while Terminals lists
    /// every terminal, host ones too.
    static func wired(
        shell: ShellModel, stores: CoreStores, terminals: TerminalsModel, machines: MachinesModel,
        core: @escaping () -> CoreConnection?
    ) -> HostsModel {
        let own = TerminalsModel(stores: stores, core: core)
        let hosts = HostsModel(stores: stores, source: CoreHostsSource(stores: stores, core: core), terminals: own)
        hosts.showToast = { [shell] toast in shell.toast = toast }
        own.showToast = { [shell] toast in shell.toast = toast }
        own.inFront = { [shell] in NSApp.isActive && shell.takesKeys(.hosts) }
        own.showApp = { [shell] in shell.go(.hosts) }
        own.showMachine = { [shell, machines] id in
            machines.open = id
            shell.go(.machines)
        }
        own.scope = TerminalScope(
            title: Route.hosts.title,
            includes: { [stores] item in stores.terminals[item.id]?.hostId != nil },
            groups: { [stores, hosts] items in HostsModel.railGroups(items, stores: stores, hosts: hosts.hosts) },
            add: ("Add a host" + Keys.of(.addHost), { [shell] in shell.run(.addHost) }), listEnds: false)
        hosts.openTerminal = { [own] id in own.open(id) }
        // Install on Host… runs in a plain shell, so it shows in Terminals, where a password prompt can be answered.
        hosts.runInTerminal = { [shell, terminals] command, machine, title in
            terminals.create(on: machine, folder: .init(kind: .home), title: title) { [terminals] id in
                terminals.link(id)?.sendOnAttach(Data((command + "\r").utf8))
            }
            shell.go(.terminals)
        }
        shell.connectHost = { [hosts] id in hosts.connect(id) }
        return hosts
    }

    /// The rail's groups in Hosts: each host terminal under its host's group, groups by name, oldest first inside each
    /// (so ⌘1…⌘9 stay put).
    static func railGroups(_ items: [TerminalItem], stores: CoreStores, hosts: [HostItem]) -> [TerminalList.Group] {
        let groupOf = { (item: TerminalItem) -> String in
            let host = stores.terminals[item.id]?.hostId.flatMap { id in hosts.first { $0.id == id } }
            return host?.group.isEmpty == false ? host?.group ?? "" : HostDraft.defaultGroup
        }
        return Dictionary(grouping: items, by: groupOf)
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { name, items in
                TerminalList.Group(
                    machine: TerminalMachine(id: "group.\(name)", name: name, online: true, isMac: false),
                    terminals: items.sorted { $0.startedAt < $1.startedAt })
            }
    }
}
