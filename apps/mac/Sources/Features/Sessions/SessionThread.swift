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
            // Its own scroll position and page count for each session.
            ThreadScroll(blocks: ThreadBlock.blocks(items), session: session).id(session.id)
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
    /// How many of the newest blocks are drawn; "Show Earlier Messages" adds a page.
    @State private var limit = Self.page

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain stack: a lazy one guessed row heights (1756 to 7148 pt for one thread) and a restored session
                // opened on rows it never built, blank until "Jump to latest" (2026-12-27 live pass). Only the newest
                // blocks are drawn, so a long session stays cheap.
                VStack(alignment: .leading, spacing: Space.s4) {
                    if blocks.count > limit {
                        Button("Show Earlier Messages") { limit += Self.page }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .frame(maxWidth: .infinity)
                            .help("Show the \(min(Self.page, blocks.count - limit)) messages before these")
                    }
                    let lastSteps = blocks.last { if case .steps = $0 { true } else { false } }?.id
                    ForEach(blocks.suffix(limit)) { block in
                        ThreadBlockView(block: block, session: session, lastSteps: lastSteps, newest: blocks.last?.id)
                    }
                    let waiting = model.waiting(session.id)
                    if waiting.isEmpty, session.takesPrompt, case .answer(_, let text)? = blocks.last,
                        let options = QuestionChoices.parse(text)
                    {
                        QuestionChoicesView(options: options)
                    }
                    ForEach(Array(waiting.enumerated()), id: \.offset) { _, message in
                        VStack(alignment: .trailing, spacing: Space.s1) {
                            YouBubble(
                                text: message.text, attachments: message.names, session: session)
                            PendingCaption(
                                message: message, session: session, agent: model.agentName(session),
                                sendNow: { Task { await model.stop(session.id) } },
                                drop: { model.unqueue(message, from: session.id) })
                        }
                    }
                    if session.state.isRunning && waiting.isEmpty { WorkingLine() }
                    if let note = model.guardNote(session) { SessionGuardNotice(note: note, session: session) }
                    Color.clear.frame(height: 1).id(Self.end)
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
            .onBottomChange { setAtBottom($0) }
            .onChange(of: blocks) { _, _ in
                if atBottom { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // An ask grows the box below and pushed the question it answers out of view (2026-12-25 walk): the newest
            // line stays in sight, once the box has its new height; unless you scrolled up to read.
            .onChange(of: session.state.rawValue) { _, state in
                guard atBottom, state == "asking" || state == "waiting" else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    proxy.scrollTo(Self.end, anchor: .bottom)
                }
            }
            .overlay(alignment: .bottom) {
                // The fade is scoped to the button: animating the whole thread on `atBottom` moved the end marker in
                // and out of view, which flipped `atBottom` again, and the app hung (2026-12-25 walk).
                ZStack {
                    if !atBottom {
                        Button {
                            withAnimation(Motion.out(Motion.move)) { proxy.scrollTo(Self.end, anchor: .bottom) }
                        } label: {
                            Label("Jump to latest", systemImage: "arrow.down")
                        }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        // It floats over the thread: on the control surface, like the toast's buttons, or the text
                        // shows through its tint (2026-12-27).
                        .coreGlass(radius: Radius.chip)
                        .padding(.bottom, Space.s3)
                        .transition(.opacity)
                        .help("Scroll to the newest message")
                    }
                }
                .animation(Motion.out(Motion.ui), value: atBottom)
            }
        }
    }

    /// Without animation, and only on a change: reaching or leaving the bottom must never move the layout.
    private func setAtBottom(_ value: Bool) {
        guard atBottom != value else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { atBottom = value }
    }

    private static let end = "thread-end"
    private static let page = 60
}

extension View {
    /// Whether the scroll view shows its last points. In a plain stack every row "appears" at once, so the end marker's
    /// `onAppear` can't tell; on macOS 14 it reads as always at the bottom (it follows new content, no "Jump to latest").
    @ViewBuilder fileprivate func onBottomChange(_ action: @escaping (Bool) -> Void) -> some View {
        if #available(macOS 15, *) {
            onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - Space.s8 - Space.s4
            } action: { _, atBottom in
                action(atBottom)
            }
        } else {
            self
        }
    }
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
    /// The thread's last block: nothing came after it yet.
    let newest: Int?
    @Environment(SessionsModel.self) private var model
    @Environment(BrainModel.self) private var brain
    @Environment(ProjectsModel.self) private var projects

    var body: some View {
        switch block {
        case .you(let id, let text):
            let history = model.stores.histories[session.id]
            VStack(alignment: .trailing, spacing: Space.s1) {
                YouBubble(
                    text: text, attachments: history?.attachments[id] ?? [], checkpoint: history?.checkpoints[id],
                    session: session)
                if let memory = model.stores.memory(savedFrom: Int64(id), in: session.id) {
                    SavedCaption(memory: memory)
                } else if id != newest, model.stores.memories.loaded, let asked = BrainWords.remembered(text),
                    !brain.knows(asked.sentence, everywhere: asked.everywhere, in: session.projectId)
                {
                    // Once something came after it: Core saves a typed one as the turn starts.
                    UnsavedCaption(sentence: asked.sentence) {
                        brain.remember(asked.sentence, everywhere: asked.everywhere, from: id, of: session)
                    }
                }
            }
        case .answer(_, let text):
            CoreMarkdown(text)
                .coreFont(size: MacTextSize.body)
                .foregroundStyle(GlassInk.primary)
        case .thought(_, let text, let seconds):
            ThoughtView(text: text, seconds: seconds)
        case .plan(_, let text, let approved, let choice):
            AnsweredPlan(text: text, approved: approved, choice: choice)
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
                    if let repo = emptyRepo(note) {
                        Button("Create the First Commit") {
                            Task {
                                if await projects.createFirstCommit(in: repo, of: session.projectId) {
                                    await model.retry()
                                }
                            }
                        }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Add a README as \(repo.name)’s first commit, then start this AI Session again")
                    }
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

extension ThreadBlockView {
    /// The project's repo the session couldn't start in because nobody pushed to it, when the error names one.
    fileprivate func emptyRepo(_ note: ThreadBlock.Note) -> Components.Schemas.ProjectRepo? {
        guard let full = PlainError.emptyRepo(note.detail ?? note.text) else { return nil }
        return model.stores.projects[session.projectId]?.repoList.first { Project.fullName($0.repoUrl) == full }
    }
}

/// A plan you answered, folded to one line until asked for: what the work is checked against.
private struct AnsweredPlan: View {
    let text: String
    let approved: Bool
    let choice: String

    var body: some View {
        FoldedLine(
            approved ? "Approved plan" : "Plan sent back",
            show: choice.isEmpty ? "Show the plan" : "Show the plan. You chose: \(choice)", hide: "Hide the plan"
        ) {
            CoreMarkdown(text).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                .padding(Space.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .coreWell(radius: Radius.control)
        }
    }
}

/// The agent's thinking, folded to one line until asked for.
private struct ThoughtView: View {
    let text: String
    let seconds: Int

    var body: some View {
        FoldedLine(
            seconds >= 1 ? "Thought for \(CoreFormat.span(seconds))" : "Thought", show: "Show its thinking",
            hide: "Hide its thinking"
        ) {
            Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .textSelection(.enabled)
                .padding(.leading, Space.s4)
        }
    }
}

/// One quiet line with a chevron that opens what it folds underneath: a thought, an answered plan.
private struct FoldedLine<Content: View>: View {
    let title: String
    let show: String
    let hide: String
    let content: Content
    @State private var open = false

    init(_ title: String, show: String, hide: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.show = show
        self.hide = hide
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button {
                withAnimation(Motion.out(Motion.ui)) { open.toggle() }
            } label: {
                HStack(spacing: Space.s2) {
                    CoreDisclosureChevron(open: open)
                    Text(title)
                }
                .coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .help(open ? hide : show)
            if open { content }
        }
    }
}

/// "Working…" under the last block while it works.
private struct WorkingLine: View {
    var body: some View {
        HStack(spacing: Space.s2) {
            ProgressView().controlSize(.mini)
            WorkingTime()
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .accessibilityElement(children: .combine)
    }
}

/// "Working…": the header's state and the line under the last block. No time here: it counted from the
/// session's last update, so it restarted on each step and three clocks disagreed (2026-12-25 walk). The steps
/// card's "Working for …" is the one that counts.
struct WorkingTime: View {
    var body: some View { Text("Working…") }
}

/// What you wrote, on the right.
private struct YouBubble: View {
    let text: String
    /// The names of the images and files sent with it.
    var attachments: [String] = []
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
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, name in
                Label(name, systemImage: Attachment.symbol(name))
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

/// Under a prompt the Brain keeps as a memory ("remember: …", or a line saved from a search): the sign that it did.
private struct SavedCaption: View {
    let memory: BrainMemory

    var body: some View {
        Label("Saved as a memory", systemImage: Route.brain.symbol)
            .coreFont(size: MacTextSize.meta)
            .foregroundStyle(GlassInk.tertiary)
            .help("New sessions are told: \(memory.body)")
    }
}

/// Under a prompt that asked to be remembered and wasn't: Core saves such a line only from words it saw typed, so a
/// pasted or dictated one was lost with the person and the agent each sure the other kept it (2027-01-01 walk).
private struct UnsavedCaption: View {
    let sentence: String
    let save: () -> Void

    var body: some View {
        HStack(spacing: Space.s2) {
            Label("Not saved as a memory", systemImage: Route.brain.symbol)
                .coreFont(size: MacTextSize.meta)
                .foregroundStyle(GlassInk.tertiary)
                .help("Ainkrad saves a “remember: …” line by itself only when it saw you type it, never pasted words")
            Button("Save as Memory", action: save)
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Save “\(sentence)”")
        }
    }
}

/// Under a message the agent hasn't picked up yet: why it waits, and for how long.
private struct PendingCaption: View {
    let message: PendingMessage
    let session: Session
    let agent: String
    /// Stops the session so a queued message goes out now: an agent takes no message in the middle of a turn, and a
    /// turn can last an hour (2027-01-01 walk).
    let sendNow: () -> Void
    /// Drops a queued message.
    let drop: () -> Void

    var body: some View {
        HStack(spacing: Space.s2) {
            if message.queued {
                Image(systemName: "clock")
                // The whole turn, not the step it is on: an agent takes a message only between turns.
                Text("Queued · sends when \(agent) finishes this turn")
                if session.state == .working {
                    Button("Stop and Send Now", action: sendNow)
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .help("Stop what \(agent) is doing and send this message now")
                }
                Button("Remove", systemImage: "xmark", action: drop)
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                    .help("Take it out of the queue; it goes back in the box")
            } else {
                ProgressView().controlSize(.mini)
                CoreTicking { now in
                    let seconds = Int(now.timeIntervalSince(message.sentAt))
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
