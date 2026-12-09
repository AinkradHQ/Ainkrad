import AinkradUI
import SwiftUI

/// Machines: the runner list arrives with E3. A placeholder until then.
struct MachinesScreen: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        ScreenCard(title: "Machines", symbol: Route.machines.symbol) {
            EmptyLine("No machines yet. Add one to run AI Sessions on it.")
        } actions: {
            Button("Add machine…") { shell.perform(.addMachine) }.buttonStyle(CoreButtonStyle(.secondary))
        }
    }
}
