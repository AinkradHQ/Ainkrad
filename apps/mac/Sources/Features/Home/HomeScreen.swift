import AinkradUI
import SwiftUI

/// Home: Needs you across the top, then Running, Machines and Recent projects. A placeholder composition: E2-4 fills it
/// with live data; until then it lists what the shell knows and says so when it knows nothing.
struct HomeScreen: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        VStack(spacing: Space.s3) {
            ScreenCard(title: "Needs you", symbol: "bubble.left") {
                if let asks = shell.asks, !asks.isEmpty {
                    HStack(alignment: .top, spacing: Space.s3) {
                        ForEach(asks.prefix(3)) { AskCard(ask: $0) }
                        ForEach(0..<max(0, 3 - asks.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                    }
                } else {
                    EmptyLine("Nothing needs you. Your AI Sessions keep working.")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s3) {
                ScreenCard(title: "Running", symbol: Route.sessions.symbol) {
                    ShellItemList(items: shell.running, empty: "No AI Sessions running.")
                } actions: {
                    Button("All AI Sessions") { shell.go(.sessions) }.environment(\.coreKeycap, "⌘2").fixedSize()
                }
                .frame(maxWidth: .infinity)
                HStack(spacing: Space.s3) {
                    ScreenCard(title: "Machines", symbol: Route.machines.symbol) {
                        EmptyLine(
                            shell.subtitle(for: .machines).isEmpty ? "No machines yet." : shell.subtitle(for: .machines)
                        )
                    } actions: {
                        Button("Add machine…") { shell.perform(.addMachine) }.fixedSize()
                    }
                    ScreenCard(title: "Recent projects", symbol: Route.projects.symbol) {
                        ShellItemList(items: shell.projects.map { Array($0.prefix(3)) }, empty: "No projects yet.")
                    } actions: {
                        // Both fit beside the title: the key chip goes first when the card is narrow.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Space.s2) {
                                Button("All projects") { shell.go(.projects) }.environment(\.coreKeycap, "⌘3")
                                    .fixedSize()
                                Button("New project…") { shell.perform(.newProject) }.fixedSize()
                            }
                            HStack(spacing: Space.s2) {
                                Button("All projects") { shell.go(.projects) }.fixedSize()
                                Button("New project…") { shell.perform(.newProject) }.fixedSize()
                            }
                            HStack(spacing: Space.s2) {
                                Button("All projects") { shell.go(.projects) }.fixedSize()
                                Button {
                                    shell.perform(.newProject)
                                } label: {
                                    Image(systemName: "plus")
                                }
                                .help("New project…")
                                .accessibilityLabel("New project…")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(CoreButtonStyle(.secondary))
        }
    }
}

/// One open question as a card: what, where, and its two answers.
private struct AskCard: View {
    let ask: ShellItem
    @Environment(ShellModel.self) private var shell

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            VStack(alignment: .leading, spacing: 0) {
                Text(ask.title).coreFont(size: MacTextSize.body, weight: .semibold)
                Text(ask.detail).coreFont(size: 12).foregroundStyle(ShellInk.tertiary)
            }
            .lineLimit(1)
            HStack(spacing: Space.s2) {
                Spacer(minLength: 0)
                Button("Reject") { shell.perform(.answer(id: ask.id, allow: false)) }
                    .buttonStyle(CoreButtonStyle(.secondary))
                Button("Allow once") { shell.perform(.answer(id: ask.id, allow: true)) }
                    .buttonStyle(CoreButtonStyle(.prominent))
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }
}
