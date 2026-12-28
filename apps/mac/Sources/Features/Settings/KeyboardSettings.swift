import AinkradUI
import AppKit
import SwiftUI

/// Keyboard: every command and its keys, from the catalogue the menu bar binds (`ShellShortcut`). Click a shortcut and
/// press new keys: Esc cancels, ⌫ removes it. Keys another command, macOS or text editing already use are refused, with
/// the reason under the row. A changed shortcut can go back to its default, one at a time or all at once.
struct KeyboardSettings: View {
    @ObservedObject private var store = ShortcutStore.shared
    @State private var recorder = KeyRecorder()
    @State private var recording: ShellShortcut?
    @State private var problem: (command: ShellShortcut, message: String)?

    var body: some View {
        VStack(spacing: Space.s4) {
            SettingsFoot(
                symbol: "info.circle", text: "Click a shortcut, then press the new keys. Esc cancels, ⌫ removes it."
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(ShellShortcut.Group.allCases.enumerated()), id: \.offset) { index, group in
                GlassSection(group.title, sub: group.sub, symbol: group.symbol, hue: .accent, index: index) {
                    // The mockup's small plain Restore Defaults, in the first card's header.
                    if index == 0 {
                        Button("Restore Defaults") {
                            stop()
                            problem = nil
                            store.resetAll()
                        }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .disabled(!store.anyChanged)
                    }
                } content: {
                    VStack(spacing: 0) {
                        ForEach(ShellShortcut.allCases.filter { $0.group == group }, id: \.self) { row($0) }
                    }
                }
            }
        }
        .onDisappear { stop() }
        .coreAnimation(Motion.out(Motion.ui), value: problem?.message)
    }

    private func row(_ command: ShellShortcut) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s2) {
                Text(command.title).coreFont(size: MacTextSize.body)
                Spacer(minLength: Space.s3)
                if store.isChanged(command), recording != command {
                    Button {
                        problem = store.reset(command).map { (command, $0.message) }
                    } label: {
                        Image(systemName: "arrow.uturn.backward").coreFont(size: MacTextSize.meta, weight: .semibold)
                            .frame(width: MacSize.controlSm, height: MacSize.controlSm)
                            .contentShape(coreShape(Radius.chip))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(GlassInk.secondary)
                    .help("Back to \(command.defaultCombo?.display ?? "none")")
                    .accessibilityLabel("Restore the default shortcut for \(command.title)")
                }
                ShortcutField(
                    keys: store.combo(command)?.display, recording: recording == command,
                    title: command.title
                ) {
                    start(command)
                }
            }
            .frame(minHeight: 34)
            if let problem, problem.command == command {
                Text(problem.message).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.amberInk)
                    .padding(.bottom, Space.s2)
                    .transition(.opacity)
            }
        }
    }

    private func start(_ command: ShellShortcut) {
        problem = nil
        recording = command
        store.recording = true
        recorder.start { key in
            switch key {
            case .cancel: stop()
            case .remove:
                store.set(nil, for: command)
                stop()
            case .keys(let combo):
                if let refusal = store.set(combo, for: command) {
                    problem = (command, refusal.message)
                } else {
                    stop()
                }
            }
        }
    }

    private func stop() {
        recorder.stop()
        recording = nil
        store.recording = false
    }
}

/// A shortcut's keys as a keycap, or "None"; while it waits for keys, a lit field that says so.
private struct ShortcutField: View {
    let keys: String?
    let recording: Bool
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if recording {
                    Text("Type the keys").coreFont(size: MacTextSize.meta, weight: .medium)
                        .foregroundStyle(GlassInk.primary)
                        .padding(.horizontal, Space.s3)
                        .frame(height: MacSize.controlSm + Space.s1)
                        .background(GlassInk.selection, in: coreShape(Radius.control))
                } else if let keys {
                    CoreKeycap(keys)
                } else {
                    Text("None").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                        .padding(.horizontal, Space.s3)
                        .frame(height: MacSize.controlSm + Space.s1)
                }
            }
            .padding(Space.s1)
            .background(hover && !recording ? GlassInk.wellHover : .clear, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        // While recording, a click anywhere (this field too) cancels, through `KeyRecorder`.
        .allowsHitTesting(!recording)
        .onHover { hover = $0 }
        .help(recording ? "Press the new keys. Esc cancels, ⌫ removes the shortcut." : "Click to change")
        .accessibilityLabel("\(title) shortcut: \(keys ?? "none")")
        .accessibilityHint(recording ? "Press the new keys" : "Changes the shortcut")
    }
}

/// Takes the next keys pressed while a shortcut is being changed, before any menu or shortcut sees them. A click
/// anywhere cancels.
@MainActor
final class KeyRecorder {
    enum Key {
        case keys(KeyCombo)
        case cancel
        case remove
    }

    private var monitor: Any?

    func start(_ took: @escaping (Key) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            // True when the event was taken (a key); a click cancels and still goes where it was aimed.
            let taken = MainActor.assumeIsolated { () -> Bool in
                guard event.type == .keyDown else {
                    took(.cancel)
                    return false
                }
                let bare = event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
                if bare, event.keyCode == 53 {
                    took(.cancel)
                } else if bare, event.keyCode == 51 || event.keyCode == 117 {
                    took(.remove)
                } else if let combo = KeyCombo(event: event) {
                    took(.keys(combo))
                }
                return true
            }
            return taken ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
