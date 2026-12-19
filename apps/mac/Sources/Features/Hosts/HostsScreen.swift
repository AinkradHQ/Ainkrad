import AinkradUI
import AppKit
import SwiftUI

/// Hosts (Ahmed, 2026-12-17, the approved mockup `Designs/rebuild/hosts`, direction A): a shelf of host tiles per group
/// under a project filter, a quick view that slides over for a glance, and a full page per host. Connecting shows the
/// Terminals view (its open view, rail and keys) with Hosts' own copy of the model, listing only host terminals.
/// Its keys act only while its window has focus.
struct HostsScreen: View {
    @Environment(HostsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var findFocused: Bool
    /// The tile and its page's header share it, so opening a page morphs one into the other.
    @Namespace private var morph

    var body: some View {
        @Bindable var model = model
        TerminalStage(focused: focused) { width in
            Group {
                if let host = model.host(model.pageID) {
                    HostPage(host: host, width: width, morph: reduce ? nil : morph).transition(.opacity)
                } else {
                    HostShelfView(width: width, morph: reduce ? nil : morph, findFocused: $findFocused)
                        .transition(.opacity)
                }
            }
            .animation(Motion.calm(Motion.inOut(Motion.morph), reduce), value: model.pageID)
        }
        .environment(model.terminals)
        // ⌘↓ is a key that moves in text, so it is caught here, never as a shortcut that a text field would lose.
        .onKeyPress(.downArrow, phases: .down) { press in
            guard press.modifiers == .command else { return .ignored }
            return shelfKey { model.openPage() }
        }
        .onKeyPress(.leftArrow, phases: .down) { press in
            press.modifiers.isEmpty ? shelfKey { model.move(-1) } : .ignored
        }
        .onKeyPress(.rightArrow, phases: .down) { press in
            press.modifiers.isEmpty ? shelfKey { model.move(1) } : .ignored
        }
        .onKeyPress(.return, phases: .down) { press in
            guard focused, !(NSApp.keyWindow?.firstResponder is NSText), model.terminals.openID == nil,
                press.modifiers.isEmpty
            else { return .ignored }
            model.connect()
            return .handled
        }
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers == .command, focused, model.terminals.openID == nil,
                !(NSApp.keyWindow?.firstResponder is NSText),
                model.host(model.pageID ?? model.quickID ?? model.selection) != nil
            else { return .ignored }
            model.delete()
            return .handled
        }
        .coreEscape(active: focused && model.terminals.openID == nil && !model.searching) {
            if model.pageID != nil {
                model.back()
            } else if model.quickID != nil {
                model.closeQuickView()
            } else if !model.query.isEmpty {
                model.query = ""
            } else {
                return false
            }
            return true
        }
        .background { keys }
        .onChange(of: model.hosts.map(\.id)) { model.dropStale() }
        .onChange(of: shell.addHostRequest, initial: true) { model.answerAddHost(shell.addHostRequest) }
        .onChange(of: findFocused) { model.searching = findFocused }
        // Add Host is guided, step by step; Edit Host shows every field at once.
        .sheet(item: $model.draft) { draft in
            if draft.editing == nil { AddHostSheet() } else { HostSheet() }
        }
        .sheet(item: $model.importing) { _ in HostImportSheet() }
        .sheet(isPresented: $model.keysShown) { KeysSheet() }
    }

    private var focused: Bool { shell.takesKeys(.hosts) }

    /// ← → on the shelf, only while no text is being edited and no terminal is open.
    private func shelfKey(_ act: () -> Void) -> KeyPress.Result {
        guard focused, model.pageID == nil, model.terminals.openID == nil,
            !(NSApp.keyWindow?.firstResponder is NSText)
        else { return .ignored }
        act()
        return .handled
    }

    /// Window-scoped shortcuts as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        let shelf = model.terminals.openID == nil
        return Group {
            Button("Find a Host") {
                model.terminals.back()
                model.back()
                findFocused = true
            }
            .keyboardShortcut(HostKey.find.shortcut)
            Group {
                Button("Back to Hosts") { model.back() }.keyboardShortcut(HostKey.back.shortcut)
                    .disabled(model.pageID == nil)
            }
            .disabled(!shelf)
        }
        .coreHiddenShortcuts(active: focused)
    }
}

/// Hosts' sizes (the mockup's `.tiles`, `.apanel`, `.hphead`).
enum HostsLayout {
    /// A tile's narrowest: four to a row at 1400, three at 1100.
    static let tileMin: CGFloat = 280
    static let tileIcon: CGFloat = 44
    static let pageIcon: CGFloat = 64
    /// The quick view's width beside the shelf (narrower under 1100, still room for its two button columns); at 640 it
    /// is a sheet over the shelf's bottom.
    static let quickView: CGFloat = 340
    static let quickViewMedium: CGFloat = 320
    /// The machine picker beside a page's Connect, and Settings' select.
    static let machinePicker: CGFloat = 200
    static let settingsSelect: CGFloat = 240
    /// Add Host's label column, and its user and port fields' widths.
    static let label: CGFloat = 96
    static let userField: CGFloat = 96
    static let portField: CGFloat = 72
    /// The most a sheet's list shows before it scrolls: Add Host's form, Import's checklist.
    static let sheetScroll: CGFloat = 576
    static let importList: CGFloat = 320
    /// The quick view's recent sessions: three rows, their room kept while they load.
    static let quickSessionRows = 3
    static let quickSessions: CGFloat = 92
    /// The guided Add Host sheet's width (the mockup's), and its New Group field.
    static let addSheet: CGFloat = 520
    static let newGroupField: CGFloat = 160
    /// How many recent sessions are asked for (Core keeps the last 50).
    static let recentSessions = 20
}
