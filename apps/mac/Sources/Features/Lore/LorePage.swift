import AinkradUI
import AppKit
import SwiftUI

/// The page (the mockup's `.bpage`): one island with the top bar (drawer, Back and Forward, the breadcrumb, the save
/// state, Outline · Linked · History, ⌘K, New Note), the note in the Notion-style web editor (one preloaded web view
/// for every note) fading under the top bar, and the slide-over beside it (a bottom sheet at 640). History's diff
/// shows in the editor, read-only.
struct LorePage: View {
    let width: LoreWidth
    /// The page's own width, from the window's (never measured from the content, which follows it): the top bar drops
    /// words under 760 pt, and follows a live resize.
    let pageWidth: CGFloat
    @Environment(LoreModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Prefs.loreFontSize) private var fontSize: String
    @AppStorage(Prefs.loreSpellCheck) private var spellCheck: Bool

    var body: some View {
        VStack(spacing: 0) {
            LoreTopBar(
                compact: pageWidth < LoreLayout.compactTop, medium: pageWidth < LoreLayout.mediumTop,
                narrow: pageWidth < LoreLayout.narrowTop,
                drawerButton: !model.drawerPinned || width == .narrow
            )
            .padding(.horizontal, Space.s3).padding(.top, Space.s2)
            CoreSlideOver(
                id: model.slide, compact: width == .narrow,
                width: width == .wide ? LoreLayout.slide : LoreLayout.slideMedium, inset: Space.s2, nested: true
            ) {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        notices
                        page.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if model.firstRun { hint }
                }
            } panel: { slide in
                // At 640 a sheet under the page, which keeps the room above it.
                LoreSlidePanel(slide: slide).frame(maxHeight: width == .narrow ? LoreLayout.sheet : nil)
            }
        }
        .coreIsland()
        .scaleEffect(model.opening == nil ? 1 : 0.985)
        .animation(Motion.calm(Motion.expo(0.32), reduce), value: model.currentID)
        .onAppear {
            // The page loads at launch, before this view listens: its version was kept.
            if NoteEditorHost.shared.incompatible { model.pageMismatch = true }
            // Behind the open note's document: a new note's focus waits for its document to reach the page.
            model.toEditor = { [weak lore = model] command in
                NoteEditorHost.shared.enqueue(command, afterDocument: lore?.currentID)
            }
        }
    }

    private var theme: NoteEditorTheme {
        NoteEditorTheme(
            night: scheme == .dark, fontSize: (LoreFontSize(rawValue: fontSize) ?? .medium).points,
            spellCheck: spellCheck, accent: NSColor(AccentPrefs.shared.accent.fill))
    }

    @ViewBuilder private var page: some View {
        if model.pageMismatch {
            CoreStateCard(
                symbol: "exclamationmark.triangle", title: "Unable to edit notes in this build",
                line: "Lore’s page and the app don’t match, so nothing typed would be kept. Build Ainkrad again.",
                framed: false
            )
            .frame(maxWidth: LoreLayout.emptyCard)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let id = model.currentID {
            NoteWebEditor(
                noteID: id, markdown: model.text, version: model.textVersion, theme: theme, notes: model.linkNotes,
                diff: diff, onEvent: handle,
                afterDocument: model.afterDocument
            )
            .mask(fade)
        }
    }

    /// History's picked version, its lines marked: green what it added, red what it removed.
    private var diff: NoteEditorDiff? {
        guard model.historyPick != nil, let body = model.historyBody else { return nil }
        let lines = model.historyLines
        guard !lines.isEmpty else { return NoteEditorDiff(markdown: body, added: [], removed: []) }
        return NoteEditorDiff(
            markdown: lines.map(\.text).joined(separator: "\n"),
            added: lines.indices.filter { lines[$0].kind == .added },
            removed: lines.indices.filter { lines[$0].kind == .removed })
    }

    private func handle(_ event: NoteEditorEvent) { Self.handle(event, model: model) }

    /// One page event. Typing is kept by the note it was typed in, whichever note is open by the time it arrives.
    static func handle(_ event: NoteEditorEvent, model: LoreModel) {
        switch event {
        case .changed(let id, let markdown, let base): model.edit(id: id, markdown: markdown, baseVersion: base)
        case .openNote(let title): model.openLink(title)
        case .createNote(let title): model.createLinked(title)
        case .openURL(let link):
            if let url = URL(string: link), NoteEditorHost.opensOutside(url) { NSWorkspace.shared.open(url) }
        case .copy(let text, let toast):
            CoreClipboard.copy(text)
            model.showToast(ToastItem(toast))
        case .toast(let text, let undo):
            model.showToast(ToastItem(text, action: undo ? .undo { NoteEditorHost.shared.enqueue([.undo]) } : nil))
        case .ready(let version): model.pageMismatch = version != NoteEditorBridge.protocolVersion
        case .focus(let focused): model.editorFocused = focused
        case .history, .typing: break
        }
    }

    /// The text fades where it scrolls under the top bar and off the page's foot.
    private var fade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Space.s6)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Space.s6)
        }
    }

    @ViewBuilder private var notices: some View {
        Group {
            if let merge = model.merged {
                CoreNotice(
                    symbol: "arrow.triangle.merge", title: "Merged changes from \(merge.device)",
                    text: LoreWords.merged(merge), tone: .positive
                ) {
                    Button("See Changes") { model.seeMergedChanges() }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    CoreIconButton(symbol: "xmark", label: "Dismiss") { model.dismissMerged() }
                }
            } else if model.save == .failed {
                CoreNotice(
                    symbol: "exclamationmark.triangle", title: "Couldn’t save to Core",
                    text: model.problem.map { "Core said: \($0) Your changes are kept on this Mac." }
                        ?? "Your changes are kept on this Mac. Lore tries again every 30 seconds.",
                    tone: .critical
                ) {
                    Button("Retry") { model.retry() }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    Button("Copy Note") { model.copyNote() }.buttonStyle(CoreButtonStyle(.plain, size: .small))
                }
            }
            if let pick = model.historyPick, let version = model.versions.first(where: { $0.n == pick }) {
                versionBar(version)
            }
        }
        .frame(maxWidth: LoreLayout.column)
        .padding(.horizontal, Space.s6)
        .padding(.top, Space.s3)
    }

    /// The picked version is loaded and nothing in it would be marked.
    private var unmarked: Bool {
        model.historyBody != nil && !model.historyLines.contains { $0.kind != .kept }
    }

    /// The bar over a version's changes: which version, Restore…, Done.
    private func versionBar(_ v: NoteVersion) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: LoreSymbol.history).foregroundStyle(GlassInk.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(LoreWords.versionTime(v.at)).fontWeight(.semibold)
                    + Text(" · \(v.device) · \(LoreWords.changed(v, first: false))")
                Text(
                    unmarked
                        ? "No line of text changed in this version."
                        : "Green is what this version added, red what it removed."
                )
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
            }
            .coreFont(size: MacTextSize.body)
            Spacer(minLength: Space.s2)
            // Now is what the note holds: nothing to restore.
            if v.n != model.versions.first?.n {
                Button("Restore…") { model.sheet = .restoreVersion(v.n) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
            Button("Done") { model.pickVersion(nil) }.buttonStyle(CoreButtonStyle(.plain, size: .small))
        }
        .padding(Space.s3)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
        .accessibilityElement(children: .contain)
    }

    /// In a narrow tile it drops the shortcuts, then the template, so it never wraps onto two lines.
    private var hint: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s1h) {
                Text("This is today’s note, from the Daily template.")
                CoreKeycap("⌘N")
                Text("new note ·")
                CoreKeycap("⌘K")
                Text("go to any note ·")
                CoreKeycap("[[")
                Text("link a note")
            }
            Text("This is today’s note, from the Daily template.")
            Text("Today’s note")
        }
        .lineLimit(1)
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .padding(.bottom, Space.s3)
    }
}

extension LoreWords {
    /// "2 lines in “What is new”, edited there at 10:41. Nothing was lost."
    static func merged(_ merge: SaveOutcome.Merge) -> String {
        let lines = merge.lines == 1 ? "1 line" : "\(merge.lines) lines"
        let place = merge.heading.map { " in “\($0)”" } ?? ""
        return "\(lines)\(place), edited there at \(merge.at.formatted(.dateTime.hour().minute())). Nothing was lost."
    }
}
