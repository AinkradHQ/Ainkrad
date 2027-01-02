import AinkradKit
import AinkradUI
import SwiftUI

/// AI Sessions: what a new AI Session starts with, how the composer sends, what it may do without asking, and whether
/// tokens and cost show (the mockup's `sessionsHTML`). Each control saves itself; its picture follows at once.
struct SessionsSettings: View {
    @Environment(SettingsModel.self) private var model
    @AppStorage(Prefs.agent) private var agent: String
    @AppStorage(Prefs.sendKey) private var sendKey: CoreSendKey
    @AppStorage(Prefs.keepDraft) private var keepDraft: Bool
    @AppStorage(Prefs.showUsage) private var showUsage: Bool
    @AppStorage(Prefs.sessionsStartInFocus) private var startInFocus: Bool
    @AppStorage(PermissionLane.read.pref) private var read: Bool
    @AppStorage(PermissionLane.edit.pref) private var edit: Bool
    @AppStorage(PermissionLane.execute.pref) private var execute: Bool

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection(
                "New session defaults", sub: "What a new AI Session starts with", symbol: Route.sessions.symbol,
                hue: .accent, index: 0
            ) {
                // The default agent's own settings (account, model, mode) live per agent: the rows and the picture are
                // drawn again for each agent, so they always read its keys.
                SessionDefaults(agent: $agent).id(agent)
            }
            composer
            permissions
            AlwaysAllowedSection(model: model.rules, stores: model.stores, index: 3)
            usage
            opening
        }
    }

    private var composer: some View {
        GlassSection("Composer", sub: "Typing a task", symbol: "arrow.up", hue: .accent, index: 1) {
            CorePreviewSplit {
                CoreSettingLine("Send with") {
                    CoreSegmented(
                        "Send with",
                        segments: [CoreSegment(CoreSendKey.return, "Return"), CoreSegment(.commandReturn, "⌘ Return")],
                        selection: $sendKey, small: true)
                }
                SwitchLine(
                    title: "Keep a draft per session", sub: "What you type stays when you switch sessions",
                    isOn: $keepDraft)
            } preview: {
                SendPreview(sendKey: sendKey, keepDraft: keepDraft)
            }
        }
    }

    private var permissions: some View {
        GlassSection(
            "Permissions", sub: "What a new AI Session may do without asking", symbol: "lock", hue: .accent, index: 2
        ) {
            CorePreviewSplit {
                lane(.read, $read)
                lane(.edit, $edit)
                lane(.execute, $execute)
            } preview: {
                LanesPreview(allowed: [.read: read, .edit: edit, .execute: execute])
            }
        }
    }

    private func lane(_ lane: PermissionLane, _ allowed: Binding<Bool>) -> some View {
        CoreSettingLine(lane.title) {
            CoreSegmented(
                lane.title, segments: [CoreSegment(false, "Asks first"), CoreSegment(true, "Allowed")],
                selection: allowed, small: true)
        }
    }

    private var usage: some View {
        GlassSection("Usage", sub: "Tokens and cost on each AI Session", symbol: "chart.bar", hue: .accent, index: 4) {
            CorePreviewSplit {
                SwitchLine(title: "Show tokens and cost", sub: "On each session and in its details", isOn: $showUsage)
            } preview: {
                UsagePreview(shown: showUsage)
            }
        }
    }

    private var opening: some View {
        GlassSection(
            "Opening an AI Session", sub: "How much is around a conversation when it opens",
            symbol: "arrow.up.left.and.arrow.down.right", hue: .accent, index: 5
        ) {
            SwitchLine(
                title: "Start AI Sessions in Focus",
                sub: "The list hidden when it has the screen to itself. ⇧⌘F or ⌃⌘S shows it.",
                isOn: $startInFocus)
        }
    }
}

// MARK: Pictures

/// The composer with the chips a new session would start with.
struct ComposerPreview: View {
    let agent: LoginAgent
    let account: String
    let mode: String
    let machine: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(verbatim: "Fix the login redirect").foregroundStyle(GlassInk.secondary)
            CoreFlow(spacing: Space.s1, lineSpacing: Space.s1) {
                CoreChip(agent.name, symbol: agent.symbol, mark: agent.id, compact: true, swaps: true)
                CoreChip(account, compact: true, trailing: "chevron.down", swaps: true)
                CoreChip(mode, compact: true, swaps: true)
                CoreChip(machine, symbol: Route.machines.symbol, compact: true, swaps: true)
            }
        }
        .padding(Space.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }
}

/// The task box with the send key, and "Draft kept" when drafts stay.
struct SendPreview: View {
    let sendKey: CoreSendKey
    let keepDraft: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        HStack {
            Text(verbatim: "Describe a task…")
            Spacer()
            CoreSwapText(sendKey.keys).coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(GlassInk.secondary)
                .padding(.horizontal, Space.s1h)
                .frame(minWidth: Space.s6 + Space.s1, minHeight: MacSize.chip)
                .background(GlassInk.well, in: coreShape(Radius.chip))
        }
        .padding(.leading, Space.s2h)
        .padding(.trailing, Space.s1h)
        .frame(height: MacSize.controlLg)
        .background(GlassInk.well, in: coreShape(Radius.control))
        CorePreviewNote("Draft kept", dot: GlassInk.green)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(keepDraft ? 1 : 0)
            .offset(y: keepDraft || reduce ? 0 : Space.s1)
            .animation(Motion.out(Motion.hover), value: keepDraft)
    }
}

/// Each lane with its lock: open and green when allowed.
struct LanesPreview: View {
    let allowed: [PermissionLane: Bool]

    var body: some View {
        VStack(spacing: Space.s2) {
            ForEach(PermissionLane.allCases, id: \.self) { lane in
                let open = allowed[lane] ?? false
                HStack(spacing: Space.s1h) {
                    Image(systemName: open ? "lock.open" : "lock")
                        .foregroundStyle(open ? GlassInk.green : GlassInk.tertiary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: Space.s4)
                    // One line each: the name keeps its width, the state gives way first.
                    Text(verbatim: lane.title).fontWeight(.medium).foregroundStyle(GlassInk.secondary)
                        .lineLimit(1).fixedSize().layoutPriority(1)
                    Spacer(minLength: Space.s1)
                    CoreSwapText(open ? "Allowed" : "Asks first")
                }
                .animation(Motion.out(Motion.hover), value: open)
            }
        }
    }
}

/// A session row, with its tokens and cost under it while they show.
struct UsagePreview: View {
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        HStack(spacing: Space.s2) {
            StatusDot(color: GlassInk.green, size: Space.s1h)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "Fix the login redirect").fontWeight(.semibold).foregroundStyle(GlassInk.secondary)
                Text(verbatim: "Working · studio-mac").coreFont(size: MacTextSize.micro)
            }
            Spacer(minLength: 0)
        }
        Text(verbatim: "12.4k tokens · $0.18").foregroundStyle(GlassInk.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Space.s4)
            .opacity(shown ? 1 : 0)
            .offset(x: shown || reduce ? 0 : Space.s1h)
            .animation(Motion.out(Motion.hover), value: shown)
    }
}

/// The models and modes an agent offers, as its machines report them (`AgentInfo.models`, `.modes`).
enum AgentChoices {
    /// From the first online machine that reports each, else any machine; empty when none does.
    static func reported(_ agent: String, in runners: [Runner]) -> (models: [Choice], modes: [Choice]) {
        let infos = (runners.filter(\.online) + runners.filter { !$0.online }).compactMap { runner in
            runner.agents.first { $0.id == agent }
        }
        return (
            infos.lazy.compactMap { $0.models }.first { !$0.isEmpty } ?? [],
            infos.lazy.compactMap { $0.modes }.first { !$0.isEmpty } ?? []
        )
    }

    typealias Choice = Components.Schemas.Choice
}

/// New session defaults for one agent: the agent, its account (Auto or pinned), its model and mode (its own when its
/// machines report them, the generic choices for whichever of the two none reports), the machine, and the composer
/// picture. Drawn once per agent, so each `@AppStorage` here reads that agent's key.
private struct SessionDefaults: View {
    @Binding var agent: String
    @Environment(SettingsModel.self) private var model
    @AppStorage private var pinned: String
    @AppStorage private var ownModel: String
    @AppStorage private var ownMode: String
    @AppStorage(Prefs.model) private var modelChoice: ModelChoice
    @AppStorage(Prefs.mode) private var mode: ModeChoice
    @AppStorage(Prefs.sessionMachine) private var machine: String

    init(agent: Binding<String>) {
        _agent = agent
        _pinned = AppStorage(Prefs.account(agent.wrappedValue))
        _ownModel = AppStorage(Prefs.agentModel(agent.wrappedValue))
        _ownMode = AppStorage(Prefs.agentMode(agent.wrappedValue))
    }

    private var machines: [Runner] { model.stores.runners.records }

    var body: some View {
        let reported = AgentChoices.reported(agent, in: machines)
        let accounts = model.logins.accounts(of: agent)
        CorePreviewSplit {
            CoreSettingLine("Agent") {
                CoreSelect(
                    nil, selection: $agent,
                    options: LoginAgent.all.map { CoreSelectOption($0.id, $0.name, symbol: $0.symbol) },
                    accessibilityLabel: "Agent"
                )
                .frame(width: SettingsControl.width)
            }
            CoreSettingLine("Account", sub: "Auto takes the first ready account and switches when one hits its limit") {
                if accounts.isEmpty {
                    Text(verbatim: "No account yet · log in under Logins").coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                } else {
                    CoreSelect(
                        nil,
                        selection: Binding(
                            get: { accounts.contains { $0.id == pinned } ? pinned : "" }, set: { pinned = $0 }),
                        options: [CoreSelectOption("", "Auto (by priority)")]
                            + accounts.map { CoreSelectOption($0.id, $0.label) },
                        accessibilityLabel: "Account"
                    )
                    .frame(width: SettingsControl.width)
                }
            }
            CoreSettingLine("Model") {
                if reported.models.isEmpty {
                    CoreSelect(
                        nil, selection: $modelChoice,
                        options: ModelChoice.allCases.map { CoreSelectOption($0, $0.title) },
                        accessibilityLabel: "Model"
                    )
                    .frame(width: SettingsControl.width)
                } else {
                    CoreSelect(
                        nil,
                        // "" is Auto: also what a stored model the agent no longer offers falls back to.
                        selection: Binding(
                            get: { reported.models.contains { $0.id == ownModel } ? ownModel : "" },
                            set: { ownModel = $0 }),
                        options: [CoreSelectOption("", ModelChoice.standard.title, note: ModelChoice.autoNote)]
                            + reported.models.map { CoreSelectOption($0.id, $0.name) },
                        accessibilityLabel: "Model"
                    )
                    .frame(width: SettingsControl.width)
                }
            }
            if reported.modes.isEmpty {
                CoreSettingLine(
                    // The usual row: a machine's check has no login of its own, so agents rarely report modes.
                    "Mode",
                    sub: "Manual asks before each edit. Plan thinks first. Reading and searching never ask. New AI "
                        + "Sessions start in it; a mode picked inside one stays in that session."
                ) {
                    CoreSegmented(
                        "Mode", segments: ModeChoice.allCases.map { CoreSegment($0, $0.title) }, selection: $mode,
                        small: true)
                }
            } else {
                // The same words as the composer's mode menu, and what changed: looking around never asks now.
                CoreSettingLine(
                    "Mode",
                    sub: "How much it may do before it asks. Reading and searching never ask. New AI Sessions "
                        + "start in it; a mode picked inside one stays in that session."
                ) {
                    CoreSelect(
                        nil, selection: offered($ownMode, in: reported.modes),
                        options: reported.modes.map { CoreSelectOption($0.id, $0.name, note: ModeWords.note($0.id)) },
                        accessibilityLabel: "Mode"
                    )
                    .frame(width: SettingsControl.width)
                }
            }
            CoreSettingLine("Machine") {
                CoreSelect(
                    nil, selection: $machine,
                    options: [CoreSelectOption("", "Any free machine")]
                        + machines.map { CoreSelectOption($0.id, $0.name, note: $0.online ? nil : "Offline") },
                    accessibilityLabel: "Machine"
                )
                .frame(width: SettingsControl.width)
            }
        } preview: {
            ComposerPreview(
                agent: LoginAgent.named(agent),
                account: LoginAccount.chipTitle(accounts, pinned: pinned),
                mode: reported.modes.isEmpty
                    ? mode.title : (reported.modes.first { $0.id == ownMode } ?? reported.modes[0]).name,
                machine: machines.first { $0.id == machine }?.name ?? "Any machine")
        }
    }

    /// The stored choice while the agent still offers it, else its first (its default).
    private func offered(_ stored: Binding<String>, in choices: [AgentChoices.Choice]) -> Binding<String> {
        Binding {
            choices.contains { $0.id == stored.wrappedValue } ? stored.wrappedValue : choices[0].id
        } set: {
            stored.wrappedValue = $0
        }
    }
}
