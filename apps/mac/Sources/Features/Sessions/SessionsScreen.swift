import AinkradUI
import AppKit
import SwiftUI

/// AI Sessions: the list on the left, the open session on the right. Its own keys work only while its window has
/// focus: ↑ ↓ move through the list, ⌥⌘F finds, ⌃⌘S hides or shows the list.
struct SessionsScreen: View {
    @Environment(SessionsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var searchFocused: Bool

    /// The narrowest conversation that keeps its cards and reply box whole beside the list (a half-screen tile has it).
    static let conversationBeside: CGFloat = 540

    var body: some View {
        // The list sits beside the conversation only when both fit; the width comes from a GeometryReader (exactly what
        // the window or tile offers), never from the content, which overflowed a tiled third.
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if !model.sidebarHidden, !model.narrow {
                    SessionsSidebar(searchFocused: $searchFocused)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                SessionDetail()
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay(alignment: .leading) {
                if model.narrow, model.listOver {
                    // Over the conversation it is an outer surface: the Look's background behind its card, never see-through.
                    SessionsSidebar(searchFocused: $searchFocused)
                        .background {
                            Color.clear.coreFrame(radius: Radius.cardMac).padding([.leading, .vertical], Space.s3)
                        }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .clipped()
            .onChange(of: proxy.size.width, initial: true) {
                model.narrow = proxy.size.width < SessionsSidebar.width + Self.conversationBeside
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .background { keys }
        .onChange(of: shell.newSessionRequest, initial: true) { model.answerNewSession(shell.newSessionRequest) }
    }

    private var focused: Bool { shell.route == .sessions && shell.stripInFront }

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
            Button("Show or Hide the Side Panel") { model.togglePanel() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Write to the Open AI Session") { model.focusBox() }
                .keyboardShortcut("l", modifiers: .command)
            ForEach(1..<10) { n in
                Button("Open AI Session \(n)") { model.jump(n) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
            }
        }
        .disabled(!focused)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
