import AinkradKit
import AinkradUI
import SwiftUI

// The Advanced and Lock pictures (the mockup's `pv2.js` and `lockpv.js`): one entrance when the page opens, then they
// react to their controls in 150-250 ms. Nothing loops. Reduce Motion: fades only.

/// A small terminal that types `ainkrad status` once, then shows what it would say: this Core and its machines.
struct TerminalPreview: View {
    let lines: [String]
    @State private var typed = 0
    @State private var answered = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let command = "$ ainkrad status"
    static let ink = Color(red: 0.902, green: 0.902, blue: 0.902)
    static let dim = Color(red: 0.541, green: 0.565, blue: 0.608)
    static let screen = Color(red: 0.090, green: 0.098, blue: 0.118)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.half + 1) {
                ForEach([Color.red, .yellow, .green], id: \.self) {
                    coreShape(Space.half + 0.5).fill($0).frame(width: Space.s1 + 1, height: Space.s1 + 1)
                }
            }
            .padding(.bottom, Space.s2)
            Text(verbatim: String(Self.command.prefix(typed))).foregroundStyle(Self.ink)
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                Text(verbatim: line).foregroundStyle(Self.dim)
                    .opacity(answered ? 1 : 0)
                    .animation(.easeOut(duration: Motion.ui).delay(Double(i) * 0.15), value: answered)
            }
        }
        .font(.system(size: MacTextSize.micro, design: .monospaced))
        .lineLimit(1)
        .padding(Space.s2)
        .frame(maxWidth: .infinity, minHeight: Space.s8 * 2 + Space.s6, alignment: .topLeading)
        .background(Self.screen, in: coreShape(Radius.control))
        .task { await type() }
    }

    /// Types the command once (16 steps over 0.7 s), then the answer fades in; Reduce Motion shows it at once.
    private func type() async {
        guard typed == 0 else { return }
        if reduce {
            typed = Self.command.count
            answered = true
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        for step in 1...Self.command.count {
            guard !Task.isCancelled else { return }
            typed = step
            try? await Task.sleep(for: .milliseconds(44))
        }
        answered = true
    }

    /// What `ainkrad status` would answer, from this Core and its machines.
    @MainActor static func answer(core: String?, link: String, runners: [Runner], sessions: [Session]) -> [String] {
        let working = sessions.filter { $0.state.isBusy }.count
        return [
            "\(core ?? "core") · \(link.lowercased())",
            "\(Plural.of(runners.count, "machine")) · \(working) working",
        ]
    }
}

/// A short log, newest last; "No secrets" pops on it after Copy Diagnostics.
struct LogPreview: View {
    let lines: [(time: String, text: String)]
    let copied: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: Space.s1h) {
                    Text(verbatim: line.time).opacity(0.7)
                    Text(verbatim: line.text)
                }
            }
        }
        .font(.system(size: MacTextSize.micro, design: .monospaced))
        .foregroundStyle(GlassInk.tertiary)
        .lineLimit(1)
        .padding(Space.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
        .overlay(alignment: .bottomTrailing) {
            Label("No secrets", systemImage: "checkmark")
                .coreFont(size: MacTextSize.micro, weight: .semibold)
                .foregroundStyle(GlassInk.green)
                .padding(.horizontal, Space.s1h)
                .frame(height: MacSize.chip)
                .coreFrame(radius: Radius.chip)
                .padding(Space.s1h)
                .opacity(copied ? 1 : 0)
                .scaleEffect(copied || reduce ? 1 : 0.9)
                .animation(Motion.press(Motion.ui), value: copied)
        }
    }

    /// Before the app's log has lines: the newest happenings the app knows: machines coming and going, sessions starting and finishing. A sample
    /// stands in before there is any.
    @MainActor static func lines(runners: [Runner], sessions: [Session]) -> [(time: String, text: String)] {
        var events: [(Date, String)] = runners.compactMap { runner in
            runner.lastSeenAt.map { ($0, "\(runner.name) \(runner.online ? "online" : "offline")") }
        }
        for session in sessions.prefix(4) {
            events.append((session.createdAt, "session started"))
            if session.state.isOver { events.append((session.updatedAt, "session finished")) }
        }
        let format = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
        let shown = events.sorted { $0.0 < $1.0 }.suffix(4).map { (time: $0.0.formatted(format), text: $0.1) }
        return shown.isEmpty
            ? [
                ("09:41:02", "core connected"), ("09:41:05", "studio-mac online"), ("09:52:18", "session started"),
                ("10:03:44", "session finished"),
            ]
            : Array(shown)
    }
}

/// Reset: the window strip gliding back to its first places (on the button's hover, and after a reset), the New AI
/// Session keys as keycaps that flip when they change, and the Core-Mac link that breaks red while Forget asks.
struct ResetPreview: View {
    let settled: Bool
    let keys: String
    let cut: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// Where each window sits out of place, before a reset.
    private static let scattered: [CGSize] = [
        CGSize(width: Space.s2h, height: Space.half + 1), CGSize(width: -Space.s2h, height: -Space.half),
        CGSize(width: Space.s1, height: Space.s1),
    ]

    var body: some View {
        HStack(spacing: Space.s2) {
            ForEach(0..<3, id: \.self) { i in
                coreShape(Space.s1 + 1).fill(GlassInk.wellHover)
                    .overlay { coreShape(Space.s1 + 1).strokeBorder(GlassInk.wellEdge.opacity(0.4), lineWidth: 1) }
                    .frame(width: Space.s8 + Space.s4, height: Space.s6)
                    .offset(settled || reduce ? .zero : Self.scattered[i])  // grid: ok the windows glide home
            }
        }
        .padding(Space.s1h)
        .frame(maxWidth: .infinity)
        .background(GlassInk.well, in: coreShape(Radius.control))
        .animation(Motion.out(Motion.ui), value: settled)
        HStack(spacing: Space.s1) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(verbatim: String(key)).coreFont(size: MacTextSize.detail, weight: .semibold)
                    .foregroundStyle(GlassInk.primary)
                    .frame(minWidth: Space.s6, minHeight: Space.s6)
                    .background(GlassInk.well, in: coreShape(Radius.chip))
                    .id(key)
                    .transition(reduce ? .opacity : .modifier(active: Flip(angle: 90), identity: Flip(angle: 0)))
            }
            Text(verbatim: "New AI Session").coreFont(size: MacTextSize.micro).padding(.leading, Space.s1h)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.out(Motion.ui - 0.02), value: keys)
        HStack(spacing: Space.s1h) {
            CorePreviewTile(symbol: "server.rack")
            HStack(spacing: cut ? Space.s2 : 0) {
                coreShape(1).fill(cut ? GlassInk.red : GlassInk.green).frame(height: 2)
                    .scaleEffect(x: cut && !reduce ? 0.8 : 1, anchor: .leading)
                coreShape(1).fill(cut ? GlassInk.red : GlassInk.green).frame(height: 2)
                    .scaleEffect(x: cut && !reduce ? 0.8 : 1, anchor: .trailing)
            }
            .frame(width: Space.s8 * 2)
            CorePreviewTile(symbol: "laptopcomputer")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.out(Motion.ui - 0.02), value: cut)
    }
}

/// A keycap turning over its top edge.
private struct Flip: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .opacity(angle == 0 ? 1 : 0)
    }
}

// MARK: Lock

/// When Ainkrad locks, on a small timeline: sleep, wake, 15 minutes away; the lock drops in where the choice asks for
/// Touch ID, and slides when the choice changes. Never: no lock.
struct LockTimelinePreview: View {
    let when: LockWhen

    private enum Size {
        static let width = Space.s8 * 5 + Space.s4
        static let marks: [(x: CGFloat, label: String)] = [
            (Space.s4 + Space.half, "Sleep"), (Space.s8 * 2 + Space.s1h, "Wake"),
            (Space.s8 * 4 + Space.s3, "15 min away"),
        ]
        static let track = Space.s6 + Space.s1h
    }

    private var lockX: CGFloat? {
        switch when {
        case .macLocks: Size.marks[1].x
        case .alsoAway: Size.marks[2].x
        case .never: nil
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            coreShape(1).fill(GlassInk.secondary.opacity(0.35))
                .frame(width: Size.width - Space.s4, height: 2)
                .offset(x: Space.s2, y: Size.track)  // grid: ok the timeline's track
            ForEach(Size.marks, id: \.label) { mark in
                VStack(spacing: Space.s1) {
                    coreShape(1).fill(GlassInk.tertiary).frame(width: 2, height: Space.s2h)
                    Text(verbatim: mark.label).coreFont(size: MacTextSize.micro).fixedSize()
                }
                .frame(width: Space.s8 * 2)
                .offset(x: mark.x - Space.s8, y: Size.track - Space.s1)  // grid: ok a mark on the track
            }
            IconTile("lock", hue: .slate, size: Space.s5)
                .offset(x: (lockX ?? Size.marks[1].x) - Space.s5 / 2)  // grid: ok the lock over its moment
                .opacity(lockX == nil ? 0 : 1)
        }
        .frame(width: Size.width, height: Space.s8 + Space.s6, alignment: .topLeading)
        .animation(Motion.out(Motion.ui - 0.04), value: when)
        CorePreviewNote(Self.note(when))
    }

    static func note(_ when: LockWhen) -> String {
        switch when {
        case .macLocks: "Asks when your Mac wakes"
        case .alsoAway: "Also asks after 15 minutes away"
        case .never: "Never asks"
        }
    }
}

/// Unlock: the Touch ID sensor reads once when the page opens (a sweep down it), then rests; with Touch ID off, the
/// password field instead.
struct TouchPreview: View {
    let touchID: Bool
    @State private var swept: CGFloat = 0
    @State private var sweepGone = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// The sensor glyph's size (the mockup's 30 pt).
    private static let sensor = Space.s6 + Space.s1h

    var body: some View {
        ZStack {
            Image(systemName: "touchid").font(.system(size: Self.sensor, weight: .light))
                .foregroundStyle(GlassInk.tertiary)
                .overlay {
                    Image(systemName: "touchid").font(.system(size: Self.sensor, weight: .light))
                        .foregroundStyle(GlassInk.primary)
                        .mask { Rectangle().scaleEffect(x: 1, y: swept, anchor: .top) }
                        .opacity(sweepGone ? 0 : 1)
                }
                .frame(width: Space.s8 + Space.s6, height: Space.s8 + Space.s6)
                .background(GlassInk.wellHover, in: coreShape(Radius.cardMac + 2))
                .opacity(touchID ? 1 : 0)
                .scaleEffect(touchID || reduce ? 1 : 0.96)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(verbatim: "Password").coreFont(size: MacTextSize.micro)
                Text(verbatim: "••••••••").coreFont(size: MacTextSize.detail).kerning(1.5)
                    .foregroundStyle(GlassInk.secondary)
                    .padding(.horizontal, Space.s2h)
                    .frame(maxWidth: .infinity, minHeight: MacSize.controlMd, alignment: .leading)
                    .background(GlassInk.well, in: coreShape(Radius.control))
            }
            .frame(width: Space.s8 * 5)
            .opacity(touchID ? 0 : 1)
            .scaleEffect(touchID && !reduce ? 0.97 : 1)
        }
        .frame(height: Space.s8 * 2)
        .animation(Motion.out(Motion.ui - 0.02), value: touchID)
        .task {
            guard !reduce, swept == 0 else { return }
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(Motion.out(0.6)) { swept = 1 }
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation(.easeOut(duration: 0.3)) { sweepGone = true }
        }
        CorePreviewNote(touchID ? "Touch ID, or your Mac password" : "Your Mac password")
    }
}
