import AinkradKit
import AinkradUI
import SwiftUI

/// The Tools block of a machine's page: what was found on it. A machine reports its tools when it connects and looks
/// again every 10 minutes, so a notice can stay up to 10 minutes after an install. An older one reports none, and
/// shows neither this nor `MachineNeedsMore`.
struct MachineToolsSections: View {
    let runner: Runner

    var body: some View {
        if let tools = runner.tools { found(tools) }
    }

    private func found(_ tools: [String]) -> some View {
        let absent = MachineTools.all.filter { !tools.contains($0) }
        let rule = "A tool counts when its command is on the PATH of AI Sessions here."
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("Tools").coreFont(size: MacTextSize.body, weight: .semibold).accessibilityAddTraits(.isHeader)
            CoreFlow(spacing: Space.s1h, lineSpacing: Space.s1h) {
                ForEach(MachineTools.all.filter { tools.contains($0) }, id: \.self) { tool in
                    CoreChip(MachineTools.name(tool), symbol: "checkmark")
                        .help("\(tool) is on the PATH of AI Sessions here")
                }
            }
            Text(absent.isEmpty ? rule : "Not found: \(MachineTools.list(absent)). \(rule)")
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The projects this machine lacks something for, each with its install line.
struct MachineNeedsMore: View {
    let runner: Runner
    @Environment(MachinesModel.self) private var model

    var body: some View {
        if runner.online, let tools = runner.tools { more(tools) }
    }

    /// `gh` has its own row, for every project, so a project's row leaves it out.
    @ViewBuilder private func more(_ tools: [String]) -> some View {
        let short = model.stores.projects.records
            .map { (project: $0, lacks: MachineTools.lacks($0.toolNeeds, tools: tools).filter { $0 != "gh" }) }
            .filter { !$0.lacks.isEmpty }
            .sorted { $0.project.name.localizedStandardCompare($1.project.name) == .orderedAscending }
        let noGh = !tools.contains("gh")
        if noGh || !short.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Projects that need more").coreFont(size: MacTextSize.body, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
                ForEach(short, id: \.project.id) { row in
                    notice(
                        "\(row.project.name) needs \(MachineTools.list(row.lacks))",
                        text: Self.elsewhere(
                            row.project.toolNeeds, besides: runner.id, among: model.stores.runners.records),
                        installs: row.lacks)
                }
                if noGh {
                    notice(
                        "Every project: gh isn’t installed",
                        text: "AI Sessions here can’t open pull requests or read CI.", installs: ["gh"])
                }
            }
        }
    }

    /// Where a project's AI Sessions go instead: Core may take any machine that has everything, so one is only an
    /// example.
    static func elsewhere(_ needs: [String], besides runner: String, among runners: [Runner]) -> String {
        let other = MachineFacts.sorted(runners)
            .first { $0.online && $0.id != runner && MachineTools.hasAll(needs, $0) }
        return other.map { "Its AI Sessions go to a machine that has everything, like \($0.name)." }
            ?? "No connected machine has them all, so its AI Sessions can start here."
    }

    private func notice(_ title: String, text: String, installs: [String]) -> some View {
        CoreNotice(symbol: "exclamationmark.triangle", title: title, text: text, tone: .caution) {
            CopyInstallLine(commands: installs, runner: runner, toast: model.showToast)
        }
    }
}

/// "Copy Install Line" for the tools a machine lacks, saying which the line leaves out; no button when no tool has a
/// package there.
struct CopyInstallLine: View {
    let commands: [String]
    let runner: Runner
    let toast: (ToastItem) -> Void

    var body: some View {
        if let line = MachineTools.installLine(commands, platform: runner.platform) {
            let leftOut = MachineTools.leftOut(commands, platform: runner.platform)
            Button("Copy Install Line") {
                CoreClipboard.copy(line)
                toast(ToastItem(["Copied: \(line)", leftOut].compactMap(\.self).joined(separator: " · ")))
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help(["Copy “\(line)” to run on \(runner.name)", leftOut].compactMap(\.self).joined(separator: " · "))
        }
    }
}
