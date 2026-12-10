import AinkradUI
import AppKit
import SwiftUI

/// Setup over the whole window, as the Settings overlay: the screen goes dark behind the card, and nothing behind it
/// answers until this Mac has a Core.
struct SetupOverlay: View {
    var body: some View {
        ZStack {
            Scrim(opacity: 0.55) {}
            SetupCard().coreModalEntrance()
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Setup")
    }
}

/// The Setup card, centred over the dark screen (mockup `Designs/rebuild/setup/index.html`): one glass panel whose
/// page changes in place. Return connects, Esc goes back a step in the guide.
struct SetupCard: View {
    @Environment(SetupModel.self) private var setup
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let width: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            page
                .id(setup.page)
                .transition(
                    reduce
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: setup.back ? -10 : 10)), removal: .opacity))
        }
        .frame(width: Self.width, alignment: .leading)
        .corePanel(radius: Radius.pane, padding: Space.s5)
        .coreAnimation(Motion.calm(Motion.out(Motion.move), reduce), value: setup.page)
        .coreAnimation(Motion.out(Motion.ui), value: setup.problem)
        .coreEscape {
            guard let back = setup.page.backPage else { return false }
            setup.go(back)
            return true
        }
    }

    @ViewBuilder private var page: some View {
        switch setup.page {
        case .link: LinkPage()
        case .manual: ManualPage()
        case .whereItRuns: WherePage()
        case .install: InstallPage()
        case .pair: PairPage()
        case .firstMachine: MachinePage()
        }
    }
}

extension SetupModel.Page {
    /// Where the back button and Esc go: only the guide has a way back.
    var backPage: Self? {
        switch self {
        case .whereItRuns: .link
        case .install: .whereItRuns
        case .pair: .install
        default: nil
        }
    }
}

// MARK: Pages

private struct LinkPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        @Bindable var setup = setup
        SetupHeader("Connect to your Core", "Paste the pairing link your Core printed.")
        LinkField(text: $setup.linkText)
        ProblemNotice()
        SetupFooter {
            Button("Enter address and code instead") { setup.go(.manual) }.buttonStyle(CoreButtonStyle(.plain))
        } primary: {
            ConnectButton()
        }
        NewCoreLink()
    }
}

private struct ManualPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        @Bindable var setup = setup
        SetupHeader("Connect to your Core", "The Core’s address and the code it printed.")
        HStack(alignment: .top, spacing: Space.s3) {
            CoreTextField("Core address", placeholder: "core.example.com", text: $setup.address)
            CoreTextField("Pairing code", placeholder: "XXXX-XXXX", text: $setup.code, mono: true)
                .frame(width: 150)
        }
        ProblemNotice()
        SetupFooter {
            Button("Paste a link instead") { setup.go(.link) }.buttonStyle(CoreButtonStyle(.plain))
        } primary: {
            ConnectButton()
        }
        NewCoreLink()
    }
}

private struct WherePage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        SetupHeader("Set up a new Core", "The Core keeps your AI Sessions, projects and machines.", back: .link)
        GuideStepper()
        VStack(spacing: Space.s2) {
            ForEach(SetupModel.Place.allCases) { place in
                CoreRow(
                    place.title, subtitle: place.detail, symbol: place.symbol, selected: setup.place == place,
                    action: { setup.place = place }
                ) {
                    if place == .linux { CoreChip("Recommended") }
                }
            }
        }
        SetupFooter {
            EmptyView()
        } primary: {
            Button("Continue") { setup.go(.install) }.buttonStyle(CoreButtonStyle(.prominent))
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct InstallPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        SetupHeader("Install the Core", setup.place.runHere, back: .whereItRuns)
        GuideStepper()
        HStack(spacing: Space.s2) {
            CoreChip("Coming in M3")
            Text("The install commands ship with M3.").foregroundStyle(GlassInk.tertiary)
        }
        .coreFont(size: MacTextSize.detail)
        ForEach(Array(setup.place.commands.enumerated()), id: \.offset) { i, command in
            NumberedStep(i + 1) { CommandBox(command) }
        }
        Text("It sets up the database and the service.").coreFont(size: MacTextSize.detail)
            .foregroundStyle(GlassInk.tertiary)
        SetupFooter {
            EmptyView()
        } primary: {
            Button("It’s installed") { setup.go(.pair) }.buttonStyle(CoreButtonStyle(.prominent))
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// The guide's last step: the link the Core prints already holds its address, so Connect checks it and pairs in one.
private struct PairPage: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        @Bindable var setup = setup
        SetupHeader("Pair this Mac", "On the Core, run this. It prints a pairing link.", back: .install)
        GuideStepper()
        CommandBox("ainkrad-core pair")
        LinkField(text: $setup.linkText, hint: false)
        ProblemNotice()
        SetupFooter {
            EmptyView()
        } primary: {
            ConnectButton()
        }
    }
}

private struct MachinePage: View {
    @Environment(SetupModel.self) private var setup
    @Environment(ShellModel.self) private var shell

    var body: some View {
        SetupHeader(
            "Connected to \(shell.coreName ?? "your Core")", "Now add a machine. Machines run your AI Sessions.",
            done: true)
        NumberedStep(1) {
            Text("On a Linux server or a Mac, run:")
            if let line = setup.joinLine {
                CommandBox(line)
                Text("Works once, for 10 minutes.").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary)
            } else if setup.joinFailed {
                CoreNotice(
                    symbol: "exclamationmark.triangle.fill", title: "Couldn’t make a join line.",
                    text: "Add a machine later from Machines.", tone: .caution)
            } else {
                CoreSkeleton(coreShape(Radius.control)).frame(height: 40)
            }
        }
        if !setup.joinFailed { NumberedStep(2) { MachineWait(machine: setup.joined) } }
        SetupFooter {
            EmptyView()
        } primary: {
            if setup.joined == nil {
                Button("Skip for now") { setup.finish() }.buttonStyle(CoreButtonStyle(.secondary))
            } else {
                Button("Done") { setup.finish() }.buttonStyle(CoreButtonStyle(.prominent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .task { await setup.watchForMachine() }
    }
}

// MARK: Parts

/// The card's heading: an optional way back, the app's mark (a check once connected), the title and one line.
private struct SetupHeader: View {
    let title: String
    let text: String
    var back: SetupModel.Page?
    var done = false
    @Environment(SetupModel.self) private var setup

    init(_ title: String, _ text: String, back: SetupModel.Page? = nil, done: Bool = false) {
        self.title = title
        self.text = text
        self.back = back
        self.done = done
    }

    var body: some View {
        HStack(spacing: Space.s3) {
            if let back {
                CoreIconButton(symbol: "chevron.left", label: "Back") { setup.go(back) }
            }
            Group {
                if done {
                    Image(systemName: "checkmark").coreFont(size: MacTextSize.large, weight: .bold)
                        .foregroundStyle(GlassInk.green)
                } else {
                    Image("AinkradMark").resizable().scaledToFit().frame(width: 22, height: 22)
                }
            }
            .frame(width: 40, height: 40)
            .background(done ? GlassInk.green.opacity(0.16) : GlassInk.well, in: coreShape(Radius.control + 2))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).coreFont(size: MacTextSize.large, weight: .semibold).accessibilityAddTraits(.isHeader)
                Text(text).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct GuideStepper: View {
    @Environment(SetupModel.self) private var setup
    var body: some View {
        CoreStepper(["Where it runs", "Install", "Pair"], at: setup.page.guideStep ?? 0)
    }
}

/// The pairing link: once it reads as one, a line under it says which Core and code it holds.
private struct LinkField: View {
    @Binding var text: String
    var hint = true
    @Environment(SetupModel.self) private var setup

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreTextField("Pairing link", placeholder: "ainkrad://pair?core=…&code=…", text: $text)
            if let link = setup.link {
                Label {
                    Text("Core **\(link.endpoint.display)** · code **\(link.code)**")
                } icon: {
                    Image(systemName: "checkmark").foregroundStyle(GlassInk.green)
                }
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .transition(.opacity)
            } else if hint {
                Text("On the Core, run `ainkrad-core pair`. It prints the link.")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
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

/// Connect: busy while it checks and claims, a check once connected. Return presses it.
private struct ConnectButton: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        Button {
            Task { await setup.connect() }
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
        .disabled(!setup.canConnect && !setup.connected)
        .keyboardShortcut(.defaultAction)
    }
}

private struct SetupFooter<Leading: View, Primary: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let primary: Primary
    var body: some View {
        HStack(spacing: Space.s3) {
            leading
            Spacer(minLength: Space.s2)
            primary
        }
        .padding(.top, Space.s1)
    }
}

private struct NewCoreLink: View {
    @Environment(SetupModel.self) private var setup
    var body: some View {
        HStack(spacing: Space.s1) {
            Text("No Core yet?").foregroundStyle(GlassInk.tertiary)
            Button("Set up a new Core") { setup.go(.whereItRuns) }.buttonStyle(CoreButtonStyle(.plain, size: .small))
        }
        .coreFont(size: MacTextSize.detail)
    }
}

/// A numbered step of a short list.
private struct NumberedStep<Content: View>: View {
    let number: Int
    @ViewBuilder let content: Content
    init(_ number: Int, @ViewBuilder content: () -> Content) {
        self.number = number
        self.content = content()
    }
    var body: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            Text("\(number)").coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
                .frame(width: 20, height: 20).background(GlassInk.well, in: coreShape(6))
            VStack(alignment: .leading, spacing: Space.s2) { content }
                .coreFont(size: MacTextSize.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A command to run elsewhere, with Copy.
private struct CommandBox: View {
    let command: String
    @State private var copied = false
    init(_ command: String) { self.command = command }

    var body: some View {
        HStack(spacing: Space.s2) {
            Text(command).coreFont(size: MacTextSize.detail, design: .monospaced).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        }
        .padding(.leading, Space.s3).padding(.trailing, Space.s2).padding(.vertical, Space.s2)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }
}

/// Step two of the machine page: a live wait, then the machine that joined and its ready agents.
private struct MachineWait: View {
    let machine: SetupModel.Machine?

    var body: some View {
        HStack(spacing: Space.s3) {
            StatusDot(color: machine == nil ? GlassInk.amber : GlassInk.green, breathe: machine == nil ? 1.2 : nil)
            VStack(alignment: .leading, spacing: Space.s1) {
                if let machine {
                    Text("\(machine.name) joined").coreFont(size: MacTextSize.body, weight: .medium)
                    if !machine.readyAgents.isEmpty {
                        HStack(spacing: Space.s1) {
                            ForEach(machine.readyAgents, id: \.self) { CoreChip("\($0) ready") }
                        }
                    }
                } else {
                    Text("Waiting for the machine…").coreFont(size: MacTextSize.body, weight: .medium)
                    Text("It shows here as soon as it joins.").coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                    CoreBusyBar()
                }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
        .accessibilityElement(children: .combine)
    }
}

extension SetupModel.Place {
    var title: String {
        switch self {
        case .linux: "A Linux server"
        case .mac: "A Mac that stays on"
        case .docker: "Docker"
        }
    }

    var detail: String {
        switch self {
        case .linux: "Always on, so AI Sessions keep running. Best for most people."
        case .mac: "This Mac or another one. Sessions pause while it sleeps."
        case .docker: "Any box that runs containers."
        }
    }

    var symbol: String {
        switch self {
        case .linux: "server.rack"
        case .mac: "desktopcomputer"
        case .docker: "shippingbox"
        }
    }

    var runHere: String {
        switch self {
        case .linux: "On the Linux server, run:"
        case .mac: "On the Mac, run:"
        case .docker: "On the box with Docker, run:"
        }
    }

    /// Proposed for M3 (E4-1, E4-2): only the Linux install is planned so far.
    var commands: [String] {
        switch self {
        case .linux: ["curl -fsSL https://ainkrad.io/install.sh | sh", "sudo ainkrad core install"]
        case .mac: ["brew install ainkradhq/ainkrad/ainkrad", "ainkrad core install"]
        case .docker:
            ["docker run -d --name ainkrad-core -p 7420:7420 -v ainkrad:/data ghcr.io/ainkradhq/core"]
        }
    }
}
