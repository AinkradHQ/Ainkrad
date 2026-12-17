import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// How wide the window is, from the size it is offered (never measured from its content): the mockup's 1400 / 900 / 640.
enum TerminalWidth: Equatable {
    case wide, medium, narrow

    init(_ width: CGFloat) {
        self = width < Self.narrowBelow ? .narrow : width < Self.mediumBelow ? .medium : .wide
    }

    static let mediumBelow: CGFloat = 1100
    static let narrowBelow: CGFloat = 720
}

/// Terminals (the approved mockup, `Designs/rebuild/terminals/`): the list grouped by machine, each terminal with its
/// live last line; opened, the list folds into a rail beside the terminal. Its keys act only while its window has focus.
struct TerminalsScreen: View {
    @Environment(TerminalsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var findFocused: Bool

    var body: some View {
        TerminalStage(focused: focused) { width in
            TerminalListView(width: width, findFocused: $findFocused)
        }
        .onKeyPress(.upArrow) { listKey { model.move(-1) } }
        .onKeyPress(.downArrow) { listKey { model.move(1) } }
        .onKeyPress(.return) { listKey { if let id = model.selection { model.open(id) } } }
        .background {
            Button("Find a Terminal") {
                model.back()
                findFocused = true
            }
            .keyboardShortcut(TerminalKey.find.shortcut)
            .coreHiddenShortcuts(active: focused)
        }
        .sheet(item: Bindable(model).draft) { _ in NewTerminalSheet() }
    }

    private var focused: Bool { shell.takesKeys(.terminals) }

    /// The list's arrows and Return, only while no text is being edited.
    private func listKey(_ act: () -> Void) -> KeyPress.Result {
        guard focused, model.openID == nil, !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
        act()
        return .handled
    }
}

/// What every place that opens terminals shares (Terminals, and Hosts with its own model): `list` until one opens,
/// then the open view with its rail, Focus, the keys that act on it (⌘[, ⌃⌘S, ⌘1…⌘9, ⌘⌫, Esc in Focus) and End's
/// confirm. `focused`: the window holding it is the focused one, so its keys act.
struct TerminalStage<List: View>: View {
    let focused: Bool
    @ViewBuilder let list: (TerminalWidth) -> List
    @Environment(TerminalsModel.self) private var model
    /// The stage holds keyboard focus when its list shows, so the list's keys (set around it) reach it at once.
    @FocusState private var focusedHere: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = TerminalWidth(proxy.size.width)
            ZStack {
                if model.openID == nil {
                    list(width).transition(.opacity)
                } else {
                    TerminalOpenView(width: width).transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay { if model.focus, model.openID != nil { TerminalFocusLayer(width: width) } }
            .onChange(of: width == .narrow, initial: true) { _, narrow in model.narrow = narrow }
        }
        .coreAnimation(Motion.out(Motion.ui), value: model.openID == nil)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedHere)
        .onAppear { if model.openID == nil { focusedHere = true } }
        .onChange(of: model.openID == nil) { _, list in if list { focusedHere = true } }
        // In front: the terminal on screen is seen, so its "Bell rang" goes.
        .onChange(of: focused, initial: true) { _, now in if now { model.cameToFront() } }
        // ⌘⌫ ends the highlighted or open terminal from the list or the rail; never a menu shortcut, which would fire in
        // a text field too (there ⌘⌫ deletes to the start of the line). The terminal well handles its own (the surface).
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers == .command, focused,
                let id = model.endTarget(firstResponder: NSApp.keyWindow?.firstResponder)
            else { return .ignored }
            model.askEnd(id)
            return .handled
        }
        .coreEscape(active: focused && model.focus && model.openID != nil) {
            // Esc leaves Focus, except inside a full-screen program (htop, vim), which needs it: ⇧⌘F works there.
            guard !(model.current.flatMap { model.link($0.id) }?.surface.fullScreenProgram ?? false) else {
                return false
            }
            model.setFocus(false)
            return true
        }
        .background { keys }
        .sheet(item: confirming) { item in EndTerminalSheet(item: item) }
    }

    private var confirming: Binding<TerminalItem?> {
        Binding(get: { model.item(model.confirming) }, set: { model.confirming = $0?.id })
    }

    /// Window-scoped shortcuts as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        let open = model.openID != nil
        return Group {
            Group {
                Button("Back to All \(model.scope.title)") { model.back() }.keyboardShortcut(TerminalKey.back.shortcut)
                Button(model.sidebarTitle) { model.toggleRail() }.keyboardShortcut(TerminalKey.sidebar.shortcut)
            }
            .disabled(!open)
            ForEach(1..<10) { n in
                Button("Terminal \(n)") { model.jump(n) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
            }
        }
        .coreHiddenShortcuts(active: focused)
    }
}

/// The dark strip with a terminal's last line: the list's identity. A new line slides up in; Reduce Motion fades.
struct LastLineStrip: View {
    let text: String
    let look: TerminalLook
    let style: TerminalStyle
    var height: CGFloat = MacSize.controlMd

    var body: some View {
        let colors = style.colors
        let ink =
            switch look.tone {
            case .quiet, .offline: colors.dim
            case .amber: colors.yellow
            default: colors.text
            }
        CoreSwapText(text.isEmpty ? " " : text)
            .font(style.font.swiftUI(MacTextSize.detail))
            .foregroundStyle(TerminalColors.color(ink))
            .lineLimit(1)
            .padding(.horizontal, Space.s2h)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(TerminalColors.color(colors.background), in: coreShape(Radius.chip))
            .clipped()
            .help(text)
    }
}
