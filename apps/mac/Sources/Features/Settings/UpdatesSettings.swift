import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// General › Updates (the approved mockup `Designs/rebuild/settings`, `updates.js`): what to do now, where it installs
/// (Core → machines → this app), and the automatic switch.
struct UpdatesSettings: View {
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        VStack(spacing: Space.s4) {
            if updates.core == nil {
                CoreStateCard(
                    symbol: "arrow.down.circle", title: "Updates show once this Mac is connected",
                    line: "Core runs every update: Core first, then its machines, then this app.")
            } else {
                UpdateHero()
                GlassSection(
                    "Where it installs", sub: "Core first, then machines, then this app", symbol: "server.rack",
                    hue: .accent, index: 1
                ) {
                    UpdatesMap()
                }
                AutomaticSection()
            }
        }
        .task { await updates.load() }
    }
}

// MARK: What to do now

/// The one thing to do now, as its own card: an update to run, one running, one that failed, a restart, or all clear.
private struct UpdateHero: View {
    @Environment(UpdatesModel.self) private var updates
    @Environment(ShellModel.self) private var shell
    @State private var confirming: UpdatesModel.Part?

    var body: some View {
        let hero = UpdatesHero(updates)
        // The buttons beside the words, or under them when the card is narrow.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s4) {
                words(hero)
                Spacer(minLength: Space.s3)
                actions(hero)
            }
            VStack(alignment: .trailing, spacing: Space.s3) {
                words(hero).frame(maxWidth: .infinity, alignment: .leading)
                actions(hero)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
        .accessibilityElement(children: .contain)
        .coreAnimation(Motion.out(Motion.ui), value: hero.title)
        .updateNowConfirm(
            confirming?.name ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
        ) {
            guard let part = confirming else { return }
            Task { await updates.updateMachine(part.id, now: true) }
        }
    }

    private func words(_ hero: UpdatesHero) -> some View {
        HStack(spacing: Space.s4) {
            IconTile(hero.symbol, hue: hero.hue, size: 44, bounce: hero.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(hero.title).coreFont(size: MacTextSize.title, weight: .semibold)
                Text(hero.line).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                if hero.busy { CoreBusyBar().frame(maxWidth: 240).padding(.top, Space.s2) }
            }
        }
    }

    @ViewBuilder private func actions(_ hero: UpdatesHero) -> some View {
        HStack(spacing: Space.s2) {
            switch hero.action {
            case .update(let count):
                if updates.release != nil {
                    Button("What's New") { updates.showingNews = true }.buttonStyle(CoreButtonStyle(.plain))
                }
                Button(count > 1 ? "Update All" : "Update") { Task { await updates.updateAll() } }
                    .buttonStyle(CoreButtonStyle(.prominent))
            case .retry(let part):
                Button("Copy Details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(updates.details(part), forType: .string)
                    shell.toast = ToastItem("Copied the details")
                }
                .buttonStyle(CoreButtonStyle(.plain))
                Button("Try Again") { Task { await updates.retry(part) } }.buttonStyle(CoreButtonStyle(.prominent))
            case .restart:
                Button("Restart Ainkrad") { updates.app.restart() }.buttonStyle(CoreButtonStyle(.prominent))
                    .help("Install the new version now; Ainkrad opens again where you left off")
            case .updateNow(let part):
                Button("Update Now…") { confirming = part }.buttonStyle(CoreButtonStyle(.secondary))
            case .check:
                Button("Check Now") { Task { await updates.check() } }
                    .buttonStyle(CoreButtonStyle(.secondary))
                    .disabled(updates.checking)
            case .none:
                EmptyView()
            }
        }
        .fixedSize()
    }
}

/// What the hero card says, in the mockup's order: running, failed, ready, restart, waiting, all clear.
struct UpdatesHero {
    enum Action {
        case update(Int)
        case retry(UpdatesModel.Part)
        case restart
        case updateNow(UpdatesModel.Part)
        case check, none
    }

    var symbol = "checkmark"
    var hue = Hue.accent
    var title = ""
    var line = ""
    var busy = false
    var action = Action.none

    @MainActor init(_ updates: UpdatesModel) {
        let parts = updates.parts
        let target = updates.target ?? ""
        let ready = updates.ready
        if let part = updates.running, case .running(let step) = part.state {
            (symbol, title, busy) = ("arrow.down.circle", "Updating to \(part.next ?? target)", true)
            line = "\(part.kind == .app ? "This app" : part.name): \(step.sentence)"
        } else if let part = updates.failed, case .failed(let why) = part.state {
            // Core's reason is the server's own output (Copy Details has it); a machine's is one plain sentence.
            let back = "Core \(updates.core?.current ?? "") is back, as it was. Copy Details says what went wrong."
            (symbol, hue, title) = ("exclamationmark.triangle", .red, "\(part.name) didn't update")
            line = part.kind == .core ? back : why
            action = .retry(part)
        } else if !ready.isEmpty {
            (symbol, title) = ("arrow.down.circle", "Ainkrad \(target) is ready")
            line = "For \(UpdatesModel.names(ready))"
            action = .update(ready.count)
        } else if parts.contains(where: { $0.state == .restart }) {
            (symbol, title) = ("arrow.clockwise", "Restart to finish")
            line = "This app finishes when it restarts, or the next time you quit."
            action = .restart
        } else if let part = parts.first(where: { $0.state == .waiting }) {
            (symbol, title) = ("hourglass", "\(part.next ?? target) waits for \(part.name)")
            line = "\(part.name) is running an AI Session. It updates when that finishes."
            action = .updateNow(part)
        } else if let why = updates.core?.checkError {
            (symbol, hue, title, line) = ("exclamationmark.triangle", .red, "Unable to look for updates", why.sentence)
            action = .check
        } else {
            (hue, title) = (.green, "Everything is up to date")
            let checked = updates.core?.checkedAt.map { " · checked \($0.formatted(.relative(presentation: .named)))" }
            line = "Ainkrad \(updates.core?.current ?? "")\(checked ?? "")"
            action = .check
        }
    }
}

// MARK: Where it installs

/// Core → its machines → this app, each node with its version and state; a column under the other when narrow.
private struct UpdatesMap: View {
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        let parts = updates.parts
        let machines = parts.filter { $0.kind == .machine }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                stage(parts.first { $0.kind == .core })
                CoreLinkLine(on: true, busy: updates.updating).frame(minWidth: Space.s6)
                // One width for the column: the widest node's.
                VStack(spacing: Space.s2) { ForEach(machines) { UpdateNode(part: $0) } }.fixedSize()
                CoreLinkLine(on: true, busy: updates.updating).frame(minWidth: Space.s6)
                stage(parts.first { $0.kind == .app })
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                ForEach(parts) { UpdateNode(part: $0) }
            }
        }
        .padding(.vertical, Space.s2)
    }

    @ViewBuilder private func stage(_ part: UpdatesModel.Part?) -> some View {
        if let part { UpdateNode(part: part).fixedSize() }
    }
}

/// One part on the map: its tile, name, and version or state.
private struct UpdateNode: View {
    let part: UpdatesModel.Part
    @Environment(UpdatesModel.self) private var updates
    @Environment(\.corePalette) private var palette
    @State private var confirming = false

    var body: some View {
        HStack(spacing: Space.s3) {
            IconTile(part.symbol, hue: .accent)
            VStack(alignment: .leading, spacing: 0) {
                Text(part.name).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                HStack(spacing: Space.s1h) {
                    if let color { StatusDot(color: color, size: StatusDot.small) }
                    Text(line).lineLimit(1).monospacedDigit()
                }
                .coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary)
            }
            if part.state == .waiting {
                Button("Update Now…") { confirming = true }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
        .opacity(part.state == .offline ? 0.55 : 1)
        .accessibilityElement(children: .combine)
        // VoiceOver says "right arrow" for →.
        .accessibilityLabel("\(part.name), \(line.replacingOccurrences(of: " → ", with: ", update to "))")
        .updateNowConfirm(part.name, isPresented: $confirming) {
            Task { await updates.updateMachine(part.id, now: true) }
        }
    }

    private var line: String {
        let target = part.next ?? ""
        switch part.state {
        case .current: return part.version
        case .ready: return "\(part.version) → \(target)"
        case .running(let step): return step.sentence
        case .waiting: return "Waits for an AI Session"
        case .failed: return "Didn't update"
        case .offline: return "Offline · \(part.version)"
        case .withApp: return "\(part.version) · with the app"
        case .restart: return "\(target) · restart to finish"
        }
    }

    private var color: Color? {
        switch part.state {
        case .current, .withApp, .restart: GlassInk.green
        case .running, .waiting: palette.tone(.caution)
        case .failed: palette.tone(.critical)
        case .offline: GlassInk.tertiary
        case .ready: nil
        }
    }
}

// MARK: Automatic

private struct AutomaticSection: View {
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        GlassSection("Automatic updates", symbol: "power", hue: .accent, index: 2) {
            SwitchLine(
                title: "Install updates automatically",
                sub: "At a quiet moment, when nothing is running. Core backs up its database first, and if a new "
                    + "Core doesn't start, the one before comes back.",
                isOn: Binding(
                    get: { updates.core?.auto ?? true },
                    set: { on in Task { await updates.setAutomatic(on) } }))
            if updates.core?.installable == false {
                SettingsFoot(
                    symbol: "info.circle",
                    text:
                        "This Core's server can't update itself yet. Run sudo ainkrad core update --latest there once.")
            }
        }
    }
}

// MARK: What's New

/// The newest release's notes, from the toast or the hero card.
struct WhatsNewSheet: View {
    let release: Release
    let done: () -> Void

    var body: some View {
        CoreSheet("What's New in \(release.version)", symbol: "sparkles") {
            // As tall as the notes, scrolling past 360 pt.
            ScrollView { CoreMarkdown(release.notes) }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Done", action: done).buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
        }
    }
}
