import AinkradKit
import AinkradUI
import SwiftUI

/// The conversation: what you asked, what it said, the work it did, and what it asks, newest at the bottom. It stays
/// pinned to the bottom while it streams, unless you scroll up to read.
struct SessionThread: View {
    let session: Session
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let histories = model.stores.histories
        let items = histories[session.id]?.items ?? []
        if items.isEmpty && !histories.loaded.contains(session.id) && model.waiting(session.id).isEmpty {
            VStack(alignment: .leading, spacing: Space.s4) {
                ForEach(0..<3, id: \.self) { _ in CoreSkeleton().frame(height: Space.s8) }
            }
            .frame(maxWidth: SessionStart.width)
            .padding(Space.s6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityLabel("Loading the conversation")
        } else {
            ThreadScroll(blocks: ThreadBlock.blocks(items), session: session)
        }
    }
}

/// The scrolling column. It follows new content while you are at the bottom; scrolled up, it stays put and offers a
/// way back down.
private struct ThreadScroll: View {
    let blocks: [ThreadBlock]
    let session: Session
    @Environment(SessionsModel.self) private var model
    @State private var atBottom = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.s4) {
                    let lastSteps = blocks.last { if case .steps = $0 { true } else { false } }?.id
                    ForEach(blocks) { block in
                        ThreadBlockView(block: block, session: session, lastSteps: lastSteps)
                    }
                    let waiting = model.waiting(session.id)
                    ForEach(Array(waiting.enumerated()), id: \.offset) { _, message in
                        VStack(alignment: .trailing, spacing: Space.s1) {
                            YouBubble(text: message.text, images: message.images.map(\.name), session: session)
                            PendingCaption(message: message, session: session, agent: model.agentName(session)) {
                                model.unqueue(message, from: session.id)
                            }
                        }
                    }
                    if session.state.isRunning && waiting.isEmpty { WorkingLine(since: session.updatedAt) }
                    Color.clear.frame(height: 1).id(Self.end)
                        .onAppear { atBottom = true }
                        .onDisappear { atBottom = false }
                }
                .frame(maxWidth: SessionStart.width, alignment: .leading)
                .padding(.horizontal, Space.s6)
                // Room above the first message and below the last, so neither touches the header or the box.
                .padding(.top, Space.s6)
                .padding(.bottom, Space.s8)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .threadAnchors()
            .onChange(of: blocks) { _, _ in
                if atBottom { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !atBottom {
                    Button {
                        withAnimation(Motion.out(Motion.move)) { proxy.scrollTo(Self.end, anchor: .bottom) }
                    } label: {
                        Label("Jump to latest", systemImage: "arrow.down")
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .padding(.bottom, Space.s3)
                    .transition(.opacity)
                    .help("Scroll to the newest message")
                }
            }
            .animation(Motion.out(Motion.ui), value: atBottom)
        }
    }

    private static let end = "thread-end"
}

extension View {
    /// A short thread starts at the top, under the title (the AI Sessions mockup); a long one opens at its newest message.
    @ViewBuilder fileprivate func threadAnchors() -> some View {
        if #available(macOS 15, *) {
            defaultScrollAnchor(.top, for: .alignment).defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            defaultScrollAnchor(.bottom)
        }
    }
}

private struct ThreadBlockView: View {
    let block: ThreadBlock
    let session: Session
    /// The newest steps card: it shows the session's live state.
    let lastSteps: Int?
    @Environment(SessionsModel.self) private var model

    var body: some View {
        switch block {
        case .you(let id, let text):
            let history = model.stores.histories[session.id]
            YouBubble(
                text: text, images: history?.images[id] ?? [], checkpoint: history?.checkpoints[id],
                session: session)
        case .answer(_, let text):
            CoreMarkdown(text)
                .coreFont(size: MacTextSize.body)
                .foregroundStyle(GlassInk.primary)
        case .thought(_, let text, let seconds):
            ThoughtView(text: text, seconds: seconds)
        case .steps(let id, let rows, let span, let waited):
            let last = id == lastSteps
            StepsCard(
                rows: rows, span: span, waited: waited,
                live: rows.contains { $0.step?.status == .inProgress } || (last && session.state == .working),
                waitingForYou: last && session.state == .asking)
        case .note(_, let note):
            switch note.kind {
            case .quiet:
                Text(note.text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            case .caution:
                CoreNotice(symbol: "exclamationmark.triangle", title: note.text, tone: .caution)
            case .critical:
                CoreNotice(symbol: "xmark.octagon", title: note.text, text: note.detail ?? "", tone: .critical) {
                    // The mockup's main way on: a prominent Try again with its key (no ask is open when it stopped).
                    Button("Try Again") { Task { await model.retry() } }
                        .buttonStyle(CoreButtonStyle(.prominent, size: .small))
                        .keyboardShortcut(.return, modifiers: .command)
                        .environment(\.coreKeycap, "⌘⏎")
                        .help("Send your last message again; a session that failed to start begins again")
                }
            }
        }
    }
}

/// The agent's thinking, folded to one line until asked for.
private struct ThoughtView: View {
    let text: String
    let seconds: Int
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button {
                withAnimation(Motion.out(Motion.ui)) { open.toggle() }
            } label: {
                HStack(spacing: Space.s2) {
                    CoreDisclosureChevron(open: open)
                    Text(seconds >= 1 ? "Thought for \(CoreFormat.span(seconds))" : "Thought")
                }
                .coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .help(open ? "Hide its thinking" : "Show its thinking")
            if open {
                Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, Space.s4)
            }
        }
    }
}

/// "Working · 12 s" under the last block while it works.
private struct WorkingLine: View {
    let since: Date

    var body: some View {
        HStack(spacing: Space.s2) {
            ProgressView().controlSize(.mini)
            WorkingTime(since: since)
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .accessibilityElement(children: .combine)
    }
}

/// "Working · 12 s", counting up from `since`: the header's state and the line under the last block.
struct WorkingTime: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text("Working · \(CoreFormat.span(Int(context.date.timeIntervalSince(since))))")
        }
    }
}

/// What you wrote, on the right.
private struct YouBubble: View {
    let text: String
    /// The names of the images sent with it.
    var images: [String] = []
    /// The snapshot of the files taken just before it: on hover, it can put them back.
    var checkpoint: String?
    let session: Session
    @Environment(SessionsModel.self) private var model
    @State private var hover = false
    @State private var asking = false

    /// The room left of a bubble, so yours never runs the thread's full width.
    private static let leftRoom = Space.s8 * 2

    var body: some View {
        HStack(alignment: .top, spacing: Space.s1) {
            Spacer(minLength: 0)
            if let checkpoint, session.canRewind {
                CoreIconButton(symbol: "arrow.uturn.backward", label: "Put files back") { asking = true }
                    .help("Put the files back as they were before this message")
                    .opacity(hover ? 1 : 0)
                    .confirmationDialog(
                        "Put the files back as they were before this message?", isPresented: $asking
                    ) {
                        Button("Put Files Back", role: .destructive) {
                            Task { await model.rewind(session.id, to: checkpoint) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(
                            "Changes made since then are undone in its working copy. Its commits and this conversation stay."
                        )
                    }
            }
            bubble
        }
        .padding(.leading, Self.leftRoom)
        .onHover { hover = $0 }
        // The button only shows on hover; VoiceOver and the keyboard reach it here.
        .accessibilityAction(named: "Put Files Back") {
            if checkpoint != nil, session.canRewind { asking = true }
        }
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(text)
                .coreFont(size: MacTextSize.body)
                .foregroundStyle(GlassInk.primary)
                .textSelection(.enabled)
            ForEach(Array(images.enumerated()), id: \.offset) { _, name in
                Label(name, systemImage: "photo")
                    .coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .coreWell(radius: Radius.cardMac)
    }
}

/// Under a message the agent hasn't picked up yet: why it waits, and for how long.
private struct PendingCaption: View {
    let message: PendingMessage
    let session: Session
    let agent: String
    /// Drops a queued message.
    let drop: () -> Void

    var body: some View {
        HStack(spacing: Space.s2) {
            if message.queued {
                Image(systemName: "clock")
                Text("Queued · sends when this step ends")
                Button("Remove", systemImage: "xmark", action: drop)
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                    .help("Take it out of the queue; its words go back in the box")
            } else {
                ProgressView().controlSize(.mini)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = Int(context.date.timeIntervalSince(message.sentAt))
                    Text(seconds >= 1 ? "\(reason) · \(CoreFormat.span(seconds))" : reason)
                }
            }
        }
        .coreFont(size: MacTextSize.meta)
        .foregroundStyle(GlassInk.tertiary)
        .accessibilityElement(children: .combine)
    }

    private var reason: String {
        if session.state == .starting { return "Starting \(agent)" }
        return "Sent · waiting for \(agent)"
    }
}
