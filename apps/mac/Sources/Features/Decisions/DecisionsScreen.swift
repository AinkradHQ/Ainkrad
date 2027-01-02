import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// Decisions (Ahmed, 2026-12-29, the approved mockup `Designs/rebuild/decisions`): what waits for you first, what
/// Ainkrad decided lately under it, and beside them how far each decision type is trusted. Its keys act only while
/// its window has focus.
struct DecisionsScreen: View {
    @Environment(DecisionsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var findFocused: Bool
    /// The screen holds keyboard focus when it shows, so ↑ ↓ ⏎ reach the waiting decisions at once.
    @FocusState private var focusedHere: Bool

    var body: some View {
        @Bindable var model = model
        // The width the window offers, never measured from the content.
        GeometryReader { proxy in
            let wide = proxy.size.width >= DecisionsLayout.twoColumns
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    header(wide: wide)
                    if model.paused == true { pausedNotice }
                    AwayNotices()
                    if wide {
                        HStack(alignment: .top, spacing: Space.s4) {
                            forYou
                            TrustIsland().frame(width: DecisionsLayout.trustWidth)
                        }
                    } else {
                        HStack(spacing: Space.s2) {
                            // One row of tabs: "Trust" held a second "Trust | Models" switch inside it.
                            CoreTabs(
                                "Decisions",
                                tabs: [
                                    CoreTab(Top.forYou, "Waiting and Recent", count: waitingCount, attention: true),
                                    CoreTab(Top.trust, "Trust"), CoreTab(Top.models, "Models"),
                                ], selection: top)
                            Spacer(minLength: Space.s2)
                            // While away, the notice above holds the one way back.
                            if model.autonomy?.away != true { AwayButton() }
                        }
                        if model.tab == .forYou { forYou } else { TrustIsland(switcher: false) }
                    }
                }
                .padding(Space.s6)
                .frame(width: proxy.size.width, alignment: .topLeading)
            }
            // Narrowed onto Waiting and Recent: the models left the view, as when their tab is left.
            .onChange(of: wide, initial: true) {
                model.wide = wide
                if !wide, model.tab != .trust { model.side = .trust }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focusedHere)
        .onAppear { focusedHere = true }
        .task(id: model.connectionID) { await model.load() }
        .onKeyPress(.upArrow, phases: .down) { press in press.modifiers.held.isEmpty ? key { model.move(-1) } : .ignored
        }
        .onKeyPress(.downArrow, phases: .down) { press in
            press.modifiers.held.isEmpty ? key { model.move(1) } : .ignored
        }
        .onKeyPress(.return, phases: .down) { press in
            press.modifiers.held.isEmpty
                ? key { model.revealedInView ? model.dismiss() : accept() } : .ignored
        }
        .onKeyPress(characters: .decimalDigits, phases: .down) { press in
            guard press.modifiers.held.isEmpty, let number = Int(press.characters) else { return .ignored }
            return key { model.choose(number) }
        }
        .coreEscape(active: focused && !model.searching) {
            if model.opened != nil {
                model.opened = nil
            } else if !model.query.isEmpty {
                model.query = ""
            } else {
                return false
            }
            return true
        }
        .background { keys }
        .onChange(of: model.current?.id) { model.inViewChanged() }
        .onChange(of: findFocused) { model.searching = findFocused }
        .coreModal(item: $model.promoting) { kind in PromoteSheet(kind: kind) }
        // The sheet stays while Core tries the model: the try goes on, and it would decide behind a closed sheet.
        .coreModal(item: Binding(get: { model.deciding }, set: { if !model.asking { model.deciding = $0 } })) { kind in
            DecideSheet(kind: kind)
        }
        // Esc closes it as Cancel does: a model that was only tried goes away again.
        .coreModal(
            item: Binding(
                get: { model.editing },
                set: { if let draft = $0 { model.editing = draft } else { model.cancelModel() } })
        ) { draft in
            // The sheet edits the model's own draft: Test fills its result in while it stays open.
            ModelSheet(draft: Binding(get: { model.editing ?? draft }, set: { model.editing = $0 }))
        }
    }

    private var focused: Bool { shell.takesKeys(.decisions) }

    /// The narrow layout's tabs: the Trust column's two sides are a tab each.
    private enum Top { case forYou, trust, models }

    private var top: Binding<Top> {
        Binding {
            model.tab == .forYou ? .forYou : model.side == .models ? .models : .trust
        } set: { top in
            model.tab = top == .forYou ? .forYou : .trust
            model.side = top == .models ? .models : .trust
        }
    }

    private var waitingCount: String? { model.waitingCount == 0 ? nil : "\(model.waitingCount)" }

    /// Narrow, the header has room for one button beside the search: Away moves to the tabs' row.
    private func header(wide: Bool) -> some View {
        CoreGalleryHeader("Decisions", subtitle: summary) {
            CoreSearchField(
                "Find a decision", text: Bindable(model).query, keys: DecisionKey.find.keys, focus: $findFocused,
                height: MacSize.controlLg)
        } action: {
            HStack(spacing: Space.s2) {
                if wide, model.autonomy?.away != true { AwayButton() }
                PauseButton()
            }
        }
    }

    /// "3 waiting for you · 1 of 2 types act by themselves".
    private var summary: String {
        if model.paused == true { return "Autonomy is paused: everything asks you first" }
        if model.autonomy?.away == true { return "You’re away: Ainkrad answers what your rules allow" }
        let waiting = model.waitingCount
        let acting = model.kinds.count { $0.level == .act }
        return [
            waiting == 0 ? "Nothing waiting" : "\(waiting) waiting for you",
            model.kinds.isEmpty ? nil : "\(acting) of \(model.kinds.count) types act by themselves",
        ]
        .compactMap(\.self).joined(separator: " · ")
    }

    private var pausedNotice: some View {
        CoreNotice(
            symbol: "pause", title: "Autonomy is paused",
            text: "Every decision asks you first. Your levels are kept and come back when you resume.", tone: .caution
        ) { PauseButton(prominent: true) }
    }

    private var forYou: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            WaitingIsland()
            RecentIsland()
        }
    }

    /// Return: takes Ainkrad's pick, or opens the session where the request is answered.
    private func accept() {
        if let session = model.current.flatMap(DecisionWords.sessionToAnswerIn) {
            shell.perform(.openSession(id: session))
        } else {
            model.acceptPick()
        }
    }

    /// A key on the waiting decisions, only while no text is being edited and nothing lies over them.
    private func key(_ act: () -> Void) -> KeyPress.Result {
        guard shell.answersKeys(Route.decisions), NSApp.keyWindow?.isTyping != true else { return .ignored }
        act()
        return .handled
    }

    /// Window-scoped shortcuts as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        Group {
            Button("Find a Decision") { findFocused = true }.keyboardShortcut(DecisionKey.find.shortcut)
            Button("Pause Autonomy") { model.togglePause() }.keyboardShortcut(DecisionKey.pause.shortcut)
        }
        .coreHiddenShortcuts(active: focused)
    }
}

/// Pause Autonomy, or Resume while it is paused. The one switch that makes everything ask first.
struct PauseButton: View {
    var prominent = false
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let paused = model.paused == true
        Button {
            model.togglePause()
        } label: {
            Label(paused ? "Resume Autonomy" : "Pause Autonomy", systemImage: paused ? "play" : "pause")
        }
        .buttonStyle(CoreButtonStyle(prominent ? .prominent : .secondary, size: .large))
        .environment(\.coreKeycap, DecisionKey.pause.keys)
        .help(
            paused
                ? "Give each type its level back" : "Everything asks you first until you resume. Your levels are kept.")
    }
}

/// Decisions' own keys, in one table: the binding and the words shown for it.
enum DecisionKey {
    case find, pause

    var combo: KeyCombo {
        switch self {
        case .find: KeyCombo("f", [.command, .option])
        case .pause: KeyCombo("p", [.command, .option])
        }
    }

    var shortcut: KeyboardShortcut { combo.shortcut }
    var keys: String { combo.display }
}

enum DecisionsLayout {
    /// From this width the trust column sits beside the decisions; under it, the two are tabs.
    static let twoColumns: CGFloat = 860
    static let trustWidth: CGFloat = 392
    /// The model picker on a type's card.
    static let modelSelect: CGFloat = 176
    /// A route stage's dot in a row.
    static let dot = CGSize(width: 14, height: 4)
}
