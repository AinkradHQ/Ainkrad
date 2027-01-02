import AinkradKit
import AinkradUI
import Foundation

extension LoreModel {
    /// Lore as the app runs it: Core's notes, toasts on the shell, and the shell's keys and launcher rows that reach it.
    static func wired(shell: ShellModel, stores: CoreStores, core: @escaping () -> CoreConnection?) -> LoreModel {
        #if DEBUG
        // `-shellPreview`: the made-up notes, no Core.
        if CommandLine.arguments.contains("-shellPreview") { return wired(shell: shell, source: PreviewLoreSource()) }
        #endif
        return wired(shell: shell, source: CoreLoreSource(stores: stores, core: core))
    }

    /// Lore on any source (`-shellPreview` passes the made-up one).
    static func wired(shell: ShellModel, source: any LoreSource) -> LoreModel {
        // Unsaved text is kept per app copy and per Core; the test host never touches the person's notes on disk.
        let pending = { () -> PendingStore in
            AinkradMacApp.isTesting
                ? PendingStore(folder: nil)
                : .standard(core: UserDefaults.standard.string(forKey: CoreAccount.endpointKey))
        }
        let lore = LoreModel(source: source, pending: pending())
        lore.currentPending = pending
        lore.showToast = { [shell] toast in shell.toast = toast }
        lore.openSession = { [shell] id in shell.perform(.openSession(id: id)) }
        shell.loreAction = { [lore] action in lore.run(action) }
        return lore
    }
}
