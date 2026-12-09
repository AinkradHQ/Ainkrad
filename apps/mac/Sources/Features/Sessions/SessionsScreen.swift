import SwiftUI

/// AI Sessions: the list and the thread arrive with E3. A placeholder until then.
struct SessionsScreen: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        ScreenCard(title: "AI Sessions", symbol: Route.sessions.symbol) {
            ShellItemList(items: shell.running, empty: "No AI Sessions yet. Start one with New AI Session (⌘N).")
        }
    }
}
