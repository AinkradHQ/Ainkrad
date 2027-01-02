import AinkradKit
import AinkradUI
import SwiftUI

// The right pane of the Setup card, one view per page (mockup v2).

struct ConnectPage: View {
    @Environment(SetupModel.self) private var setup
    @State private var searchedAWhile = false

    var body: some View {
        @Bindable var setup = setup
        SetupHeader("Connect to your Core", "Pick how this Mac finds it. It takes one step.")
        if let link = setup.copied ?? setup.link {
            CoreSuggestion(
                symbol: setup.copied == nil ? "link" : "doc.on.clipboard",
                title: setup.copied == nil ? "Use this pairing link" : "Use the link you copied",
                detail: "\(link.endpoint.display) · code \(link.code)"
            ) {
                ConnectButton(link: link)
            }
        }
        VStack(alignment: .leading, spacing: Space.s1) {
            CoreFieldLabel("On this network")
            VStack(spacing: Space.s1) {
                ForEach(setup.nearby) { core in
                    CoreRow(
                        core.name, subtitle: core.endpoint.display, symbol: "server.rack", action: { setup.pick(core) }
                    ) {
                        Image(systemName: "chevron.right").foregroundStyle(GlassInk.tertiary)
                    }
                    .transition(.opacity.combined(with: .offset(y: 6)))
                }
                if setup.nearby.isEmpty, searchedAWhile {
                    // It spun forever for a remote Core (2026-12-25 walk): after a while it says so, and points on.
                    Text("No Core found on this network. Paste its pairing link, or enter its address and code.")
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                } else {
                    CoreSearching(setup.nearby.isEmpty ? "Looking for Cores on this network…" : "Still looking…")
                }
            }
        }
        CoreTextField("Or paste a pairing link", placeholder: "ainkrad://pair?core=…&code=…", text: $setup.linkText)
        ProblemNotice()
        SetupFooter {
            Button("Enter address and code") { setup.go(.manual) }.buttonStyle(CoreButtonStyle(.plain))
        } primary: {
            Button("No Core yet? Set one up →") { setup.go(.whereItRuns) }.buttonStyle(CoreButtonStyle(.plain))
        }
        .task {
            try? await Task.sleep(for: .seconds(8))
            searchedAWhile = true
        }
    }
}

struct CodePage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        @Bindable var setup = setup
        let core = setup.picked
        SetupHeader("Connect to \(core?.name ?? "your Core")", "Enter the code the Core printed.", back: .connect)
        if let core {
            CoreRow(core.name, subtitle: core.endpoint.display, symbol: "server.rack", selected: true) {
                CoreChip("On this network")
            }
        }
        CodeField(code: $setup.code)
        ProblemNotice()
        SetupFooter {
            EmptyView()
        } primary: {
            ConnectButton()
        }
    }
}

struct ManualPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        @Bindable var setup = setup
        SetupHeader("Enter address and code", "For a Core that isn’t on this network.", back: .connect)
        CoreTextField("Core address", placeholder: "core.example.com", text: $setup.address)
        CodeField(code: $setup.code)
        ProblemNotice()
        SetupFooter {
            EmptyView()
        } primary: {
            ConnectButton()
        }
    }
}

struct WherePage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        SetupHeader("Set up a new Core", "It keeps your AI Sessions, projects and machines.", back: .connect)
        GuideStepper()
        VStack(spacing: Space.s1) {
            CoreRow("A Linux server", subtitle: "Ubuntu or Debian, always on, with sudo.", symbol: "server.rack")
            CoreRow(
                "Port 443 open", subtitle: "In your provider’s firewall. The install opens the server’s own.",
                symbol: "lock.shield")
            CoreRow(
                "A domain, if you have one",
                subtitle: "Pointing to the server. Without one, the install suggests a free address.", symbol: "globe")
        }
        SetupFooter {
            EmptyView()
        } primary: {
            Button("Continue") { setup.go(.install) }.buttonStyle(CoreButtonStyle(.prominent))
                .keyboardShortcut(.defaultAction)
        }
    }
}

struct InstallPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        SetupHeader("Install the Core", "On the Linux server, run:", back: .whereItRuns)
        GuideStepper()
        CoreCommand(SetupModel.installCommand, layout: .scrolls)
        Text("It suggests a domain you can change, then ends with a code and a link for this Mac.")
            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        SetupFooter {
            EmptyView()
        } primary: {
            Button("It’s installed") { setup.go(.pair) }.buttonStyle(CoreButtonStyle(.prominent))
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// The guide's last step: once the link the Core prints is copied, Setup connects by itself.
struct PairPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        SetupHeader(
            "Pair this Mac", "Copy the link the install printed. For a new one, run on the server:", back: .install)
        GuideStepper()
        CoreCommand("sudo ainkrad core pair")
        watch
        ProblemNotice()
        SetupFooter {
            Button("Enter address and code") { setup.go(.manual) }.buttonStyle(CoreButtonStyle(.plain))
        } primary: {
            EmptyView()
        }
    }

    @ViewBuilder private var watch: some View {
        let link = setup.copied.map { "\($0.endpoint.display) · code \($0.code)" }
        if setup.connected {
            CoreSuggestion(symbol: "checkmark", title: "Connected", detail: link ?? "", look: .done)
        } else if setup.connecting {
            CoreSuggestion(
                symbol: "doc.on.clipboard", title: "Found the link. Connecting…", detail: link ?? "", look: .waiting)
        } else {
            CoreSuggestion(
                symbol: "doc.on.clipboard", title: "Copy the link and Setup connects by itself",
                detail: "Watching for a copied pairing link.", look: .waiting)
        }
    }
}

struct MachinePage: View {
    let coreName: String?
    @Environment(SetupModel.self) private var setup
    @State private var otherComputer = false

    var body: some View {
        SetupHeader(
            "Connected to \(coreName ?? "your Core")",
            setup.joined.isEmpty
                ? "Now add a machine. Machines run your AI Sessions." : "Add another machine, or open Ainkrad.")
        VStack(spacing: Space.s2) {
            ForEach(setup.joined) { joinedRow($0) }
            if !setup.joinFailed {
                ForEach(setup.choices, id: \.self) { choice($0) }
            }
        }
        if setup.joinFailed {
            CoreNotice(
                symbol: "exclamationmark.triangle.fill", title: "Couldn’t make a join code.",
                text: "Add a machine later from Machines.", tone: .caution)
        } else {
            if let problem = setup.addProblem {
                CoreNotice(
                    symbol: "exclamationmark.triangle.fill", title: "It didn’t join.", text: problem, tone: .caution)
            }
            other
        }
        SetupFooter {
            EmptyView()
        } primary: {
            if setup.joined.isEmpty {
                Button("Skip for now") { setup.finish() }.buttonStyle(CoreButtonStyle(.secondary))
            } else {
                Button("Open Ainkrad") { setup.finish() }.buttonStyle(CoreButtonStyle(.prominent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .task { await setup.watchForMachine() }
    }

    /// A machine that joined, with the agents ready on it.
    private func joinedRow(_ machine: SetupModel.Machine) -> some View {
        CoreSuggestion(symbol: "checkmark", title: "\(machine.name) joined", look: .done) {
            HStack(spacing: Space.s1) {
                ForEach(machine.readyAgents, id: \.self) { CoreChip("\($0) ready") }
            }
        } trailing: {
            EmptyView()
        }
    }

    /// One way to add a machine: an offer with Add, then its live status while it joins.
    private func choice(_ kind: SetupModel.Adding) -> some View {
        let running = setup.adding == kind
        return CoreSuggestion(
            symbol: kind.symbol, title: running ? kind.addingTitle : kind.title,
            detail: running ? (setup.addStatus ?? kind.detail) : kind.detail, look: running ? .waiting : .offer
        ) {
            if !running {
                Button("Add") { Task { await setup.add(kind) } }.buttonStyle(CoreButtonStyle(.secondary))
                    .disabled(!setup.canAdd(kind))
            }
        }
    }

    /// The command, for a computer the app can't reach: out of the way until asked for.
    @ViewBuilder private var other: some View {
        if otherComputer, let line = setup.joinLine {
            VStack(alignment: .leading, spacing: Space.s1) {
                CoreFieldLabel("On another Linux server or Mac, run")
                // One line that scrolls: wrapped, it broke mid-code ("…/j/1YNY-" / "YP7G | sh", 2026-12-25 walk).
                CoreCommand(line, layout: .scrolls)
                Text("Works once, for \(SetupProblem.codeLifetime).").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary).padding(.top, Space.s1)
            }
        } else {
            // The same kind of choice as This Mac and the server, not a bare text button.
            CoreSuggestion(
                symbol: "terminal", title: "Another computer", detail: "Run one line on a Linux server or Mac"
            ) {
                Button("Show Command") { otherComputer = true }.buttonStyle(CoreButtonStyle(.secondary))
                    .disabled(setup.joinLine == nil)
            }
        }
    }
}

// MARK: Parts

/// A page's heading: an optional way back, the title and one line.
private struct SetupHeader: View {
    let title: String
    let text: String
    var back: SetupModel.Page?
    @Environment(SetupModel.self) private var setup

    init(_ title: String, _ text: String, back: SetupModel.Page? = nil) {
        self.title = title
        self.text = text
        self.back = back
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            if let back {
                CoreIconButton(symbol: "chevron.left", label: "Back") { setup.go(back) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).coreFont(size: MacTextSize.large, weight: .semibold).accessibilityAddTraits(.isHeader)
                Text(text).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, Space.s1)
    }
}

private struct GuideStepper: View {
    @Environment(SetupModel.self) private var setup
    var body: some View {
        CoreStepper(["Where it runs", "Install", "Pair"], at: setup.page.guideStep ?? 0)
    }
}

/// The pairing code, large and monospaced, with where to get it.
private struct CodeField: View {
    @Binding var code: String
    /// What the field shows. A field keeps its own typed text when its binding reshapes it in the same pass, so the
    /// shaped code is written back a pass later.
    @State private var typed = ""
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            CoreTextField("Pairing code", placeholder: "XXXX-XXXX", text: $typed, mono: true)
                .onAppear { typed = code }
                .onChange(of: typed) {
                    code = typed
                    typed = code
                }
            Text("On the server, run `sudo ainkrad core pair`.").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
        }
    }
}

private struct ProblemNotice: View {
    @Environment(SetupModel.self) private var setup
    var body: some View {
        if let problem = setup.problem {
            CoreNotice(
                symbol: problem.warning ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill",
                title: problem.title, text: problem.text, tone: problem.warning ? .caution : .critical
            )
            .transition(.opacity)
        }
    }
}

/// Connect: busy while it checks and claims, a check once connected. Return presses it. With `link`, it connects with
/// that link (the copied-link card); without, with the page's fields.
private struct ConnectButton: View {
    var link: PairingLink?
    @Environment(SetupModel.self) private var setup

    var body: some View {
        Button {
            Task { await setup.connect(link) }
        } label: {
            if setup.connected {
                Label("Connected", systemImage: "checkmark")
            } else {
                Text(setup.connecting ? "Connecting…" : "Connect")
            }
        }
        .buttonStyle(CoreButtonStyle(.prominent))
        .overlay(alignment: .bottom) {
            if setup.connecting { CoreBusyBar().padding(.horizontal, Space.s2) }
        }
        .disabled(setup.connecting || (link == nil && !setup.canConnect && !setup.connected))
        .keyboardShortcut(.defaultAction)
    }
}

private struct SetupFooter<Leading: View, Primary: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let primary: Primary
    var body: some View {
        Spacer(minLength: 0)
        HStack(spacing: Space.s3) {
            leading
            Spacer(minLength: Space.s2)
            primary
        }
    }
}

extension SetupModel.Adding {
    var title: String {
        switch self {
        case .thisMac: "This Mac"
        case .server: "The Core’s server"
        }
    }

    var addingTitle: String {
        switch self {
        case .thisMac: "Adding this Mac…"
        case .server: "Adding the Core’s server…"
        }
    }

    var detail: String {
        switch self {
        case .thisMac: "Runs AI Sessions while this Mac is awake."
        case .server: "Always on. Runs as its own user, apart from the Core."
        }
    }

    var symbol: String {
        switch self {
        case .thisMac: "laptopcomputer"
        case .server: "server.rack"
        }
    }
}
