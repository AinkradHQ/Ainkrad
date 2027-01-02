import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// Brain (Ahmed, 2026-12-30, the approved mockup `Designs/rebuild/brain`): what Ainkrad knows, by place. Everywhere
/// and the projects on the left, the place's memories beside them, and one search over memories and past sessions.
/// Its keys act only while its window has focus.
struct BrainScreen: View {
    @Environment(BrainModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var findFocused: Bool
    /// The screen holds keyboard focus when it shows, so ↑ ↓ ⏎ reach the memories at once.
    @FocusState private var focusedHere: Bool

    var body: some View {
        @Bindable var model = model
        // The width the window offers, never measured from the content.
        GeometryReader { proxy in
            let wide = proxy.size.width >= BrainLayout.twoColumns
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    header
                    if let why = model.notLearning { notLearning(why) }
                    if wide {
                        HStack(alignment: .top, spacing: Space.s4) {
                            VStack(spacing: Space.s4) {
                                PlacesIsland()
                                WeekIsland()
                            }
                            .frame(width: BrainLayout.side)
                            main
                        }
                    } else {
                        PlaceTabs()
                        main
                        WeekIsland()
                    }
                }
                .padding(Space.s6)
                .frame(width: proxy.size.width, alignment: .topLeading)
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
            press.modifiers.held.isEmpty ? key { selected.map { model.toggle($0.id) } } : .ignored
        }
        .onKeyPress(.delete, phases: .down) { press in
            press.modifiers.held.isEmpty ? key { selected.map(model.delete) } : .ignored
        }
        .onKeyPress(characters: .letters, phases: .down) { press in
            guard press.modifiers.held.isEmpty else { return .ignored }
            switch press.characters.lowercased() {
            case BrainKey.edit: return key { selected.map(model.edit) }
            case BrainKey.confirm: return key { selected.map(model.stillHolds) }
            default: return .ignored
            }
        }
        .coreEscape(active: focused) {
            if model.editing != nil {
                model.editing = nil
            } else if model.opened != nil {
                model.opened = nil
            } else if !model.query.isEmpty {
                model.query = ""
            } else {
                return false
            }
            focusedHere = true
            return true
        }
        .background { keys }
        .coreModal(item: $model.adding) { AddMemorySheet(draft: $0) }
        .coreModal(item: $model.told) { ToldSheet(page: $0) }
    }

    private var focused: Bool { shell.takesKeys(.brain) }

    private var selected: BrainMemory? { model.selection.flatMap { model.stores.memories[$0] } }

    @ViewBuilder private var main: some View {
        if model.isSearching { ResultsIsland() } else { MemoriesIsland() }
    }

    private var header: some View {
        CoreGalleryHeader("Brain", subtitle: summary) {
            CoreSearchField(
                "Search the Brain", text: Bindable(model).query, keys: BrainKey.find.display,
                focus: $findFocused, height: MacSize.controlLg)
        } action: {
            Button {
                model.showTold()
            } label: {
                Label("What Sessions Are Told", systemImage: "eye")
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .large))
            .help("The notes an AI Session in \(model.placeName) gets before your first prompt")
        }
    }

    /// A Brain that learns nothing looked the same as one with nothing to learn (2027-01-01 walk): it says why.
    private func notLearning(_ why: String) -> some View {
        CoreNotice(
            symbol: "exclamationmark.triangle", title: "Not learning from your sessions", text: why, tone: .caution
        ) {
            Button("Open Settings") {
                shell.settings.open(.brain)
                if !shell.settingsOpen { shell.go(.settings) }
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help("Settings → Brain, where its writer is set")
        }
    }

    /// "20 memories · said again 6 times in the week of 28 Dec".
    private var summary: String {
        guard model.stores.memories.loaded else { return "Loading what Ainkrad knows…" }
        let count = model.memories.count
        let again = model.weeks.last.map {
            "said again \($0.repeated) \($0.repeated == 1 ? "time" : "times") in the week of \(WeekIsland.day($0.id))"
        }
        return [count == 1 ? "1 memory" : "\(count) memories", again].compactMap(\.self).joined(separator: " · ")
    }

    /// A key on the memories, only while no text is being edited.
    private func key(_ act: () -> Void) -> KeyPress.Result {
        guard focused, !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
        act()
        return .handled
    }

    /// Window-scoped shortcuts as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        Button("Search Memories and Past Sessions") { findFocused = true }
            .keyboardShortcut(BrainKey.find.shortcut)
            .coreHiddenShortcuts(active: focused)
    }
}

/// The Brain's own keys: the binding and the words shown for it.
enum BrainKey {
    static let find = KeyCombo("f", [.command, .option])
    /// Plain keys on the selected memory.
    static let edit = "e"
    static let editKeys = "E"
    static let confirm = "c"
    static let confirmKeys = "C"
    static let deleteKeys = "⌫"
}

enum BrainLayout {
    /// From this width the places sit beside the memories; under it, they are tabs above them.
    static let twoColumns: CGFloat = 860
    static let side: CGFloat = 272
    /// The weekly measure's bars.
    static let bars: CGFloat = 56
    /// A select in an opened memory.
    static let select: CGFloat = 200
    /// The tallest each part of the told page shows before it scrolls: the two fit a sheet that doesn't.
    static let page: CGFloat = 200
}
