import AinkradKit
import AinkradUI
import ServiceManagement
import SwiftUI

/// General, in tabs (Ahmed, 2026-12-27: tabs, not one long page): This Mac (This Core, its Backups and Startup),
/// Notifications, and Updates; most with a live picture (the mockup's `generalHTML`).
struct GeneralSettings: View {
    let tab: SettingsTab
    @Environment(SettingsModel.self) private var model

    var body: some View {
        VStack(spacing: Space.s4) {
            switch tab {
            case .notifications: NotificationsSection()
            case .updates: UpdatesSettings()
            default:
                ThisCoreSection()
                BackupsSection(model: model.backups)
                StartupSection()
            }
        }
    }
}

/// A quiet line at a card's foot: an icon and a sentence.
struct SettingsFoot: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(verbatim: text)
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .padding(.top, Space.s1)
    }
}

/// A switch row: the name, a line, and the switch.
struct SwitchLine: View {
    let title: String
    var sub: String?
    @Binding var isOn: Bool

    var body: some View {
        CoreSettingLine(title, sub: sub) {
            CoreSwitch(isOn: $isOn).accessibilityLabel(title)
        }
    }
}

// MARK: This Core

private struct ThisCoreSection: View {
    @Environment(ShellModel.self) private var shell
    @Environment(SettingsModel.self) private var model
    @State private var renaming: String?
    @State private var confirming = false
    @FocusState private var nameFocused: Bool
    @Environment(\.corePalette) private var palette

    private var macName: String { model.thisMac.me?.name ?? Host.current().localizedName ?? "This Mac" }
    private var machineName: String? {
        let mine = TerminalLocal.machineID
        return model.stores.runners.records.first { $0.id == mine }?.name
    }

    var body: some View {
        GlassSection(
            "This Core", sub: "Where this Mac keeps its projects, AI Sessions and logins", symbol: "server.rack",
            hue: .accent, index: 0
        ) {
            CorePreviewSplit {
                CoreSettingLine(shell.coreName ?? "No Core", symbol: "server.rack") {
                    Text(verbatim: shell.coreAddress ?? "").coreFont(size: MacTextSize.detail, design: .monospaced)
                } trailing: {
                    CoreStatusLine(
                        shell.link.label, color: linkColor, breathe: shell.link == .reconnecting
                    )
                    .coreFont(size: MacTextSize.detail, weight: .medium)
                    .foregroundStyle(GlassInk.secondary)
                }
                macRow
                CoreSettingLine(nil, sub: "Signs out of Core. AI Sessions keep running.", symbol: "power") {
                    Button("Disconnect this Mac…") { confirming = true }
                        .buttonStyle(CoreButtonStyle(.quietDanger))
                        .disabled(!model.connected)
                }
            } preview: {
                LinkPreview(connected: shell.link == .connected, mac: macName)
            }
        }
        .coreConfirm(
            "Disconnect this Mac?", isPresented: $confirming,
            message: "It signs out of Core and needs a new code to connect again.", confirmTitle: "Disconnect",
            destructive: true
        ) {
            Task { await model.thisMac.disconnect() }
        }
    }

    private var linkColor: Color {
        switch shell.link {
        case .connected: GlassInk.green
        case .reconnecting: palette.tone(.caution)
        case .updateCore: palette.tone(.critical)
        case .notConnected: GlassInk.tertiary
        }
    }

    @ViewBuilder private var macRow: some View {
        if let draft = renaming {
            HStack(spacing: Space.s2) {
                IconTile("laptopcomputer", hue: .slate)
                CoreTextField(
                    "", placeholder: "This Mac's name",
                    text: Binding(get: { draft }, set: { renaming = $0 })
                )
                .focused(by: $nameFocused)
                .onSubmit(save)
                .frame(maxWidth: SettingsControl.field)
                .accessibilityLabel("This Mac's name")
                Spacer(minLength: Space.s2)
                Button("Cancel") { renaming = nil }.buttonStyle(CoreButtonStyle(.plain))
                Button("Save", action: save).buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
            }
            .padding(.vertical, Space.s2)
            .frame(minHeight: CoreSettingLine<Text?, EmptyView>.minHeight)
            .onAppear { nameFocused = true }
            // Esc cancels the rename, ahead of the overlay's own Esc (which closes Settings).
            .coreEscape {
                renaming = nil
                return true
            }
        } else {
            CoreSettingLine(
                macName, sub: ThisMacModel.line(name: macName, machine: machineName), symbol: "laptopcomputer"
            ) {
                Button("Rename…") { renaming = macName }
                    .buttonStyle(CoreButtonStyle(.secondary))
                    .disabled(model.thisMac.me == nil)
                    .help("Change the name Machines and Devices show for this Mac")
            }
            .coreFlash(while: model.flash.flashingRow == "mac")
        }
    }

    private func save() {
        guard let name = renaming else { return }
        renaming = nil
        Task { await model.thisMac.rename(to: name) }
    }
}

// MARK: Startup

private struct StartupSection: View {
    @State private var atLogin = Self.registered
    @AppStorage(Prefs.confirmQuit) private var confirmQuit: Bool
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GlassSection("Startup", sub: "When Ainkrad opens and quits", symbol: "power", hue: .accent, index: 2) {
            CorePreviewSplit {
                SwitchLine(
                    title: "Open Ainkrad at login", sub: "It opens in the background, ready when you are.",
                    isOn: Binding(get: { atLogin }, set: { set($0) }))
                SwitchLine(
                    title: "Confirm before quitting", sub: "⌘Q asks first. Return quits, Esc stays.",
                    isOn: $confirmQuit)
            } preview: {
                StartupPreview(on: atLogin)
            }
        }
    }

    /// Registers the app as a login item with macOS, or takes it off; the switch shows what macOS says after. Called
    /// from a closure, not passed as the setter: Swift 6.3 (Xcode 26) crashes reabstracting a method reference here.
    private func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            shell.toast = ToastItem(
                "macOS didn't change the login item. Check System Settings → General → Login Items.", kind: .warn)
        }
        atLogin = Self.registered
    }

    /// On once macOS has it, also while it waits for approval in System Settings → Login Items.
    private static var registered: Bool { [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) }
}

// MARK: Notifications

private struct NotificationsSection: View {
    var body: some View {
        GlassSection(
            "Notifications", sub: "When Ainkrad tells you about something", symbol: "bell", hue: .accent, index: 0
        ) {
            VStack(alignment: .leading, spacing: Space.s1) {
                // Every kind in one place: they were spread over General, Decisions and Machines (2027-01-01 walk).
                AlertSwitches()
                SettingsFoot(symbol: "info.circle", text: "macOS asks for permission the first time Ainkrad sends one.")
            }
        }
    }
}

/// Alert switches, one per kind, with the picture of a sample banner: the kind flipped last, else the first that is
/// on. Turning one on asks macOS for permission the first time.
private struct AlertSwitches: View {
    private let kinds = Prefs.Alert.allCases
    @State private var on: [Prefs.Alert: Bool] = [:]
    @State private var last: Prefs.Alert?

    var body: some View {
        CorePreviewSplit {
            ForEach(kinds, id: \.self) { kind in
                SwitchLine(title: kind.title, sub: kind.line, isOn: binding(kind))
            }
        } preview: {
            let kind = last ?? kinds.first(where: isOn) ?? kinds[0]
            BannerPreview(sample: kind.sample, shown: isOn(kind))
        }
        .onAppear {
            for kind in kinds { on[kind] = kind.isOn(.standard) }
        }
    }

    private func isOn(_ kind: Prefs.Alert) -> Bool { on[kind] ?? kind.pref.initial }

    private func binding(_ kind: Prefs.Alert) -> Binding<Bool> {
        Binding {
            isOn(kind)
        } set: {
            on[kind] = $0
            UserDefaults.standard.set($0, forKey: kind.pref.key)
            last = kind
            if $0 { SessionAlerts.askOnce() }
        }
    }
}

extension Prefs.Alert {
    var title: String {
        switch self {
        case .needsYou: "An AI Session needs you"
        case .finished: "An AI Session finished"
        case .failed: "An AI Session failed or stopped"
        case .checksFailed: "A pull request's checks failed"
        case .coreUpdated: "Core updated itself"
        case .machineOffline: "A machine goes offline"
        case .agentLoggedOut: "An agent stops working on a machine"
        case .decisionWaits: "A decision waits for you"
        }
    }

    var line: String? {
        switch self {
        case .needsYou: "A question, a plan to approve, a permission, or it is blocked"
        case .checksFailed: "Or they have run far longer than checks do"
        case .coreUpdated: "While Ainkrad wasn't in front"
        case .decisionWaits: "Once per decision: a machine, an account, a model or a lesson to keep"
        default: nil
        }
    }

    /// The made-up notification each switch's picture shows.
    var sample: BannerPreview.Sample {
        switch self {
        case .needsYou: .init(title: "Needs you", line: "Fix the login redirect · studio-mac", tone: .caution)
        case .finished: .init(title: "Finished", line: "Fix the login redirect · studio-mac", tone: .positive)
        case .failed: .init(title: "Stopped", line: "Update dependencies · lab-box", tone: .critical)
        case .checksFailed:
            .init(title: "Checks failed: Fix the login redirect", line: "Northwind Atlas · #42", tone: .critical)
        case .coreUpdated: .init(title: "Core updated to 0.4.2", line: "Its machines follow", tone: .positive)
        case .machineOffline: .init(title: "lab-box went offline", line: "2 AI Sessions paused", tone: .critical)
        case .agentLoggedOut:
            .init(title: "Codex stopped working", line: "on lab-box · see why in Machines", tone: .caution)
        case .decisionWaits:
            .init(
                title: "A decision waits for you", line: "Which machine should “Fix the login redirect” run on?",
                tone: .caution)
        }
    }
}
