import AinkradUI
import AppKit
import SwiftUI

/// AI Sessions: the list on the left, the open session on the right. Its own keys work only while its window has
/// focus: ↑ ↓ move through the list, ⌥⌘F finds, ⌃⌘S (or ⇧⌘F, Focus) hides or shows the list.
struct SessionsScreen: View {
    @Environment(SessionsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.appWindow) private var window
    @FocusState private var searchFocused: Bool

    /// The narrowest conversation that keeps its cards and reply box whole beside the list (a half-screen tile has it).
    static let conversationBeside: CGFloat = 540

    var body: some View {
        // The list sits beside the conversation only when both fit; the width comes from a GeometryReader (exactly what
        // the window or tile offers), never from the content, which overflowed a tiled third.
        GeometryReader { proxy in
            // Decided in this pass: a value kept from the last one drew a frame with the list and the panel both,
            // which took the conversation away and back.
            let narrow = proxy.size.width < SidePanelWidth.listNeeds(panelOpen: model.panel != nil)
            HStack(spacing: 0) {
                if !model.sidebarHidden, !narrow {
                    SessionsSidebar(searchFocused: $searchFocused)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                SessionDetail(window: proxy.size.width)
                    .coreIsland()
                    .padding(Space.s3)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay(alignment: .leading) {
                if narrow, model.listOver {
                    // Over the conversation: its own island, on the Look's background, never see-through.
                    SessionsSidebar(searchFocused: $searchFocused)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .clipped()
            .onChange(of: narrow, initial: true) { model.narrow = narrow }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .background { keys }
        // New AI Session goes to the window it brought forward, never to every window.
        .onChange(of: shell.newSessionRequest, initial: true) {
            if shell.newSessionWindow == window { model.answerNewSession(shell.newSessionRequest) }
        }
    }

    private var focused: Bool { shell.takesKeys(window) }

    private func move(_ delta: Int) -> KeyPress.Result {
        // While a text box has focus the arrows move its cursor, never the list.
        guard focused, !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
        model.move(delta)
        return .handled
    }

    /// Window-scoped shortcuts as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        Group {
            Button("Find AI Sessions") {
                model.showList()
                searchFocused = true
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Show or Hide the List") { model.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            // Focus, at the Terminals' key: the list hides or comes back.
            Button("Focus") { model.toggleSidebar() }
                .keyboardShortcut(TerminalKey.focus.shortcut)
            Button("Show or Hide the Side Panel") { model.togglePanel() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Write to the Open AI Session") { model.focusBox() }
                .keyboardShortcut("l", modifiers: .command)
            ForEach(1..<10) { n in
                Button("Open AI Session \(n)") { model.jump(n) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
            }
        }
        .coreHiddenShortcuts(active: focused)
    }
}
