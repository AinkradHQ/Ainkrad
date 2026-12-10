import SwiftUI

/// AI Sessions: the list and the thread arrive with E3. A placeholder until then.
struct SessionsScreen: View {
    @Environment(ShellModel.self) private var shell
    /// The empty line names the New AI Session keys.
    @ObservedObject private var shortcuts = ShortcutStore.shared

    var body: some View {
        ScreenCard(title: "AI Sessions", symbol: Route.sessions.symbol) {
            ShellItemList(
                items: shell.running, empty: "No AI Sessions yet. Start one with \(ShellShortcut.newSession.help).")
        }
    }
}
