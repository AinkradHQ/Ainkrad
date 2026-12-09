import SwiftUI

/// Projects: the gallery and the project page arrive with E3. A placeholder until then.
struct ProjectsScreen: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        ScreenCard(title: "Projects", symbol: Route.projects.symbol) {
            ShellItemList(items: shell.projects, empty: "No projects yet.")
        }
    }
}
