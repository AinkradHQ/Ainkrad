import AinkradKit
import AinkradUI
import SwiftUI

/// The place's memories: a field to add one, the kinds as tabs, and a row per memory in the order a session is told.
struct MemoriesIsland: View {
    @Environment(BrainModel.self) private var model

    var body: some View {
        let all = model.memories(in: model.place)
        let shown = model.shown
        CoreIsland(model.placeName, count: all.count, subtitle: line, fill: false) {
            if !shown.isEmpty {
                HStack(spacing: Space.s2) {
                    hint("↑ ↓", "move")
                    hint("⏎", "open")
                }
                .accessibilityHidden(true)
            }
        } content: {
            VStack(alignment: .leading, spacing: Space.s2) {
                AddRow()
                if !all.isEmpty { KindTabs(all: all) }
                if shown.isEmpty {
                    empty(all: all)
                } else {
                    VStack(alignment: .leading, spacing: Space.half) {
                        ForEach(shown) { MemoryRow(memory: $0) }
                    }
                }
            }
        }
    }

    private func hint(_ keys: String, _ word: String) -> some View {
        HStack(spacing: Space.s1) {
            CoreKeycap(keys)
            Text(word).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
        }
    }

    /// How many an agent's change put in doubt, first so a narrow window still shows it; then who is told these, and
    /// in what order.
    private var line: String {
        let everywhere = model.memories(in: nil).count { $0.archivedAt == nil }
        let told =
            model.place == nil
            ? "Told to every AI Session first."
            : everywhere == 0
                ? "Told to AI Sessions here, in this order."
                : "Told after the \(everywhere) from Everywhere, in this order."
        let here = model.memories(in: model.place)
        let doubted = here.count { $0.recheck != nil && $0.archivedAt == nil }
        let archived = here.count { $0.archivedAt != nil }
        let parts: [String?] = [
            doubted == 0 ? nil : "\(doubted) \(doubted == 1 ? "needs" : "need") a recheck.",
            archived == 0 ? nil : "\(archived) archived.", told,
        ]
        return parts.compactMap(\.self).joined(separator: " ")
    }

    private func empty(all: [BrainMemory]) -> some View {
        state(all: all).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func state(all: [BrainMemory]) -> some View {
        if !model.stores.memories.loaded {
            CoreIslandNote("Loading memories…")
        } else if let kind = model.kind, !all.isEmpty {
            CoreStateCard(
                symbol: BrainWords.symbol(kind), title: "No \(BrainWords.plural(kind).lowercased()) for \(place)",
                line: "Type one above. It is saved as \(BrainWords.one(kind)).", framed: false)
        } else if model.memories.isEmpty {
            CoreStateCard(
                symbol: "book", title: "Ainkrad knows nothing yet",
                line:
                    "Type a rule above, or write “remember: …” in an AI Session. Every session after that is told it before your first prompt.",
                framed: false)
        } else if model.place == nil {
            CoreStateCard(
                symbol: "book", title: "Nothing saved for every project",
                line: "Add a rule every AI Session should follow, in any project.", framed: false)
        } else {
            CoreStateCard(
                symbol: "book", title: "Nothing saved for \(place)",
                line: "AI Sessions here are told what is saved for Everywhere. Add what is special about this project.",
                framed: false)
        }
    }

    private var place: String { model.place == nil ? "every project" : model.placeName }
}

/// "Add a rule for Harbor app | Add | Advanced…": Return or Add saves it at once; Advanced opens the sheet.
private struct AddRow: View {
    @Environment(BrainModel.self) private var model
    var body: some View {
        @Bindable var model = model
        HStack(alignment: .top, spacing: Space.s2) {
            CoreTextField("", placeholder: prompt, text: $model.quick)
                .onSubmit { model.quickAdd() }
                .accessibilityLabel(prompt)
            // A "⏎" drawn in the field looked like a button and wasn't one: the pointer and VoiceOver had no Save.
            Button("Add") { model.quickAdd() }
                .buttonStyle(CoreButtonStyle(.prominent, size: .large))
                .disabled(model.quick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Save it as written (⏎)")
            Button("Advanced…") {
                model.adding = MemoryDraft(body: model.quick, kind: model.kind ?? .rule, project: model.place)
                model.quick = ""
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .large))
            .help("Choose its kind, where it applies and the reason")
        }
    }

    private var prompt: String {
        let kind = model.kind ?? (model.place == nil ? .rule : nil)
        return "Add \(BrainWords.one(kind)) for \(model.place == nil ? "every project" : model.placeName)"
    }
}

/// All, then each kind with its count.
private struct KindTabs: View {
    let all: [BrainMemory]
    @Environment(BrainModel.self) private var model

    var body: some View {
        let tabs =
            [CoreTab<MemoryKind?>(nil, "All", count: "\(all.count)")]
            + MemoryKind.allCases.map { kind in
                let count = all.count { $0.kind == kind }
                return CoreTab(kind, BrainWords.plural(kind), count: count == 0 ? nil : "\(count)")
            }
        ScrollView(.horizontal) {
            CoreTabs(
                "Kinds", tabs: tabs,
                selection: Binding(
                    get: { model.kind },
                    set: {
                        model.kind = $0
                        model.selection = nil
                        model.opened = nil
                        model.editing = nil
                    }))
        }
        .scrollIndicators(.never)
    }
}

/// One memory: the sentence, where it came from and how often sessions were told it. Opens to its details.
struct MemoryRow: View {
    let memory: BrainMemory
    @Environment(BrainModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let open = model.opened == memory.id
        let selected = model.selection == memory.id
        VStack(alignment: .leading, spacing: Space.s2) {
            if model.editing == memory.id {
                MemoryEditor()
            } else {
                HStack(spacing: Space.s2) {
                    Button {
                        model.toggle(memory.id)
                    } label: {
                        HStack(spacing: Space.s3) {
                            IconTile(BrainWords.symbol(memory.kind), hue: .accent)
                            VStack(alignment: .leading, spacing: Space.half) {
                                Text(memory.body).coreFont(size: MacTextSize.body, weight: .semibold)
                                    .foregroundStyle(GlassInk.primary).lineLimit(open ? nil : 2)
                                    .multilineTextAlignment(.leading)
                                Text(BrainWords.line(of: memory)).coreFont(size: MacTextSize.detail)
                                    .foregroundStyle(GlassInk.tertiary).lineLimit(1)
                            }
                            Spacer(minLength: Space.s2)
                        }
                        .contentShape(coreShape(Radius.row))
                    }
                    .buttonStyle(CoreQuietPressStyle())
                    .accessibilityHint(open ? "Hides its details" : "Shows its reason, source and history")
                    if hovering || selected {
                        actions
                    } else if memory.archivedAt != nil {
                        StateBadge(BrainWords.archived, tone: .neutral)
                    } else if memory.recheck != nil {
                        StateBadge(BrainWords.recheck, tone: .caution)
                    } else {
                        Text(BrainWords.use(of: memory)).coreFont(size: MacTextSize.detail)
                            .foregroundStyle(GlassInk.tertiary).monospacedDigit().lineLimit(1)
                    }
                }
                .padding(Space.s2)
                if open { MemoryDetail(memory: memory).padding([.horizontal, .bottom], Space.s3) }
            }
        }
        .background(open ? GlassInk.well : selected || hovering ? GlassInk.dim : .clear, in: coreShape(Radius.row))
        .onHover { hovering = $0 }
        .coreContextMenu {
            let confirm = CoreDropdownItem(confirmTitle, symbol: "checkmark") { model.stillHolds(memory) }
            return (memory.standsToConfirm ? [confirm] : []) + [
                CoreDropdownItem("Edit", symbol: "pencil") { model.edit(memory) },
                CoreDropdownItem("Delete", symbol: "trash", destructive: true) { model.delete(memory) },
            ]
        }
    }

    private var confirmTitle: String { memory.archivedAt == nil ? "Confirm" : "Bring Back" }

    private var actions: some View {
        HStack(spacing: Space.s1) {
            if memory.standsToConfirm {
                Button(confirmTitle) { model.stillHolds(memory) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .environment(\.coreKeycap, BrainKey.confirmKeys)
                    .help(
                        memory.archivedAt == nil
                            ? "Say it still holds. AI Sessions are told it as a fact again."
                            : "Say it still holds. AI Sessions are told it again.")
            }
            Button("Edit") { model.edit(memory) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .environment(\.coreKeycap, BrainKey.editKeys)
                .help("Change what it says. The version before stays under History.")
            Button("Delete") { model.delete(memory) }
                .buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
                .environment(\.coreKeycap, BrainKey.deleteKeys)
                .help("No AI Session is told it again. You can undo.")
        }
    }
}

/// The memory's text in a field: Return saves it as a new version, Esc leaves it as it was.
private struct MemoryEditor: View {
    @Environment(BrainModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        // A project's note has lines: Return starts one, and ⌘⏎ saves.
        let note = model.editing.flatMap { model.stores.memories[$0] }?.note == true
        VStack(alignment: .leading, spacing: Space.s2) {
            if note {
                CoreTextArea(nil, placeholder: "How this project works", text: $model.draft)
            } else {
                CoreTextField("", placeholder: "The memory, as one sentence", text: $model.draft)
                    .focused(by: $focused)
                    .onSubmit { model.saveEdit() }
            }
            HStack(spacing: Space.s2) {
                Text("Saved as a new version. The one before stays under History.")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                Spacer(minLength: Space.s2)
                Button("Cancel") { model.editing = nil }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small)).environment(\.coreKeycap, "esc")
                if note {
                    Button("Save") { model.saveEdit() }
                        .buttonStyle(CoreButtonStyle(.prominent, size: .small)).coreShortcut(.command)
                } else {
                    Button("Save") { model.saveEdit() }
                        .buttonStyle(CoreButtonStyle(.prominent, size: .small)).environment(\.coreKeycap, "⏎")
                }
            }
        }
        .padding(Space.s2)
        .onAppear { focused = true }
    }
}

/// An opened memory: its reason, where it came from, its kind and place, and what it said before.
private struct MemoryDetail: View {
    let memory: BrainMemory
    @Environment(BrainModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if let day = memory.archivedAt {
                fact(BrainWords.archived, BrainWords.faded(day))
            }
            if let recheck = memory.recheck {
                fact(BrainWords.recheck, BrainWords.doubt(recheck, archived: memory.archivedAt != nil))
            }
            if let why = memory.why { fact("Why", why) }
            if let other = memory.insteadOf {
                fact(
                    "In place of", "“\(other)” from \(BrainWords.everywhere), which every other project is still told.")
            }
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                fact("Source", "\(BrainWords.source(of: memory)), \(BrainWords.day(memory.createdAt))")
                if let source = memory.source {
                    Button("Open Session") { model.openSession(source.sessionId, Int(source.seq)) }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Open “\(source.sessionTitle)” at the line it came from")
                }
            }
            fact("Use", use)
            // A project's note is always its project's, and has no kind to pick.
            if memory.note != true {
                HStack(alignment: .top, spacing: Space.s3) {
                    CoreSelect(
                        "Kind", selection: Binding(get: { memory.kind }, set: { model.setKind($0, of: memory) }),
                        options: BrainWords.kinds
                    )
                    .frame(width: BrainLayout.select)
                    CoreSelect(
                        "Applies to",
                        selection: Binding(get: { memory.projectId }, set: { model.move(memory, to: $0) }),
                        options: model.places
                    )
                    .frame(width: BrainLayout.select)
                }
            }
            if let history = memory.history, !history.isEmpty {
                VStack(alignment: .leading, spacing: Space.s1) {
                    CoreFieldLabel("History")
                    ForEach(Array(history.enumerated()), id: \.offset) { _, version in
                        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                            VStack(alignment: .leading, spacing: Space.half) {
                                Text(version.body).foregroundStyle(GlassInk.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("Until \(BrainWords.day(version.until))").foregroundStyle(GlassInk.tertiary)
                            }
                            Spacer(minLength: Space.s2)
                            Button("Restore") { model.restore(version, of: memory) }
                                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                                .help("Make the memory say this again")
                        }
                        .coreFont(size: MacTextSize.detail)
                    }
                }
            }
        }
    }

    private var use: String {
        let given = memory.lastGivenAt.map { "\(BrainWords.use(of: memory)), last on \(BrainWords.day($0))." }
        let matched = BrainWords.matched(memory)
        // One a running session heard with a prompt was told, though no session started with it.
        let none = matched == nil ? "No AI Session was told it yet." : nil
        return [given ?? none, matched, BrainWords.confirmed(memory)].compactMap(\.self).joined(separator: " ")
    }

    private func fact(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Space.half) {
            CoreFieldLabel(label)
            Text(text).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
