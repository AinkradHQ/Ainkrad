import AinkradEditor
import AinkradUI
import SwiftUI

/// The page (the mockup's `.bpage`): one island with the top bar (drawer, Back and Forward, the breadcrumb, the save
/// state, ⌘K, New Note), the note in a 680 pt live-preview column with no scroll bar, fading under the top bar and the
/// dock, and the slide-over beside it (a bottom sheet at 640). History's diff draws in the page.
struct LorePage: View {
    let width: LoreWidth
    /// The page's own width, from the window's (never measured from the content, which follows it): the top bar drops
    /// words under 760 pt, and follows a live resize.
    let pageWidth: CGFloat
    @Environment(LoreModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The read-only diff's own controller, kept across redraws.
    @State private var diffController = LoreEditorController()
    @AppStorage(Prefs.loreFontSize) private var fontSize: String
    @AppStorage(Prefs.loreSpellCheck) private var spellCheck: Bool
    @AppStorage(Prefs.loreShowMarkers) private var showMarkers: Bool

    var body: some View {
        VStack(spacing: 0) {
            LoreTopBar(
                compact: pageWidth < LoreLayout.compactTop, medium: pageWidth < LoreLayout.mediumTop,
                drawerButton: !model.drawerPinned || width == .narrow
            )
            .padding(.horizontal, Space.s3).padding(.top, Space.s2)
            CoreSlideOver(
                id: model.slide, compact: width == .narrow,
                width: width == .wide ? LoreLayout.slide : LoreLayout.slideMedium, inset: Space.s2
            ) {
                ZStack(alignment: .bottom) {
                    VStack(spacing: Space.s3) {
                        notices
                        page.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if model.firstRun { hint.padding(.bottom, LoreLayout.underDock + Space.s1) }
                    LoreDock(compact: width == .narrow).padding(.bottom, LoreLayout.dockMargin)
                }
            } panel: { slide in
                // At 640 a sheet over the page's bottom, not the whole page.
                LoreSlidePanel(slide: slide).frame(height: width == .narrow ? LoreLayout.sheet : nil)
            }
        }
        .coreIsland()
        .scaleEffect(model.opening == nil ? 1 : 0.985)
        .animation(Motion.calm(Motion.expo(0.32), reduce), value: model.currentID)
    }

    private var settings: LoreEditorSettings {
        LoreEditorSettings(
            fontSize: (LoreFontSize(rawValue: fontSize) ?? .medium).points, spellCheck: spellCheck,
            markersOnActiveLine: showMarkers, column: LoreLayout.column, topInset: Space.s6,
            bottomInset: LoreLayout.textBottom)
    }

    @ViewBuilder private var page: some View {
        if model.historyPick != nil, model.historyBody != nil {
            let lines = model.historyLines
            LoreEditor(
                text: .constant(lines.map(\.text).joined(separator: "\n")), controller: diffController,
                settings: diffSettings(lines)
            )
            .id(model.historyPick)
            .mask(fade)
        } else {
            LoreEditor(
                text: Binding(get: { model.text }, set: { model.edit($0) }), controller: model.editor,
                settings: settings, links: links
            )
            .id(model.currentID)
            .mask(fade)
            .transition(.opacity.combined(with: .offset(y: coreMove(reduce, Space.s2h))))
        }
    }

    /// The page read-only, each changed line on its well.
    private func diffSettings(_ lines: [DiffLine]) -> LoreEditorSettings {
        var read = settings
        read.editable = false
        for (i, line) in lines.enumerated() {
            if line.kind == .added { read.lineWells[i] = .added }
            if line.kind == .removed { read.lineWells[i] = .removed }
        }
        return read
    }

    private var links: LoreEditorLinks {
        var links = LoreEditorLinks(
            candidates: { [model] in model.linkCandidates($0) },
            exists: { [model] in model.noteTitled($0) != nil },
            open: { [model] in model.openLink($0) },
            create: { [model] in model.createLinked($0) })
        links.folder = model.folder(model.newNoteFolder)?.name
        // A note made, renamed or trashed changes which links are solid.
        links.revision = model.writing.map(\.title).hashValue
        return links
    }

    /// The text fades where it scrolls under the top bar and the dock.
    private var fade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Space.s6)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(
                height: LoreLayout.underDock)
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
                    CoreIconButton(symbol: "xmark", label: "Dismiss") { model.merged = nil }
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

    /// The bar over a version's changes: which version, Restore…, Done.
    private func versionBar(_ v: NoteVersion) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: LoreSymbol.history).foregroundStyle(GlassInk.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(LoreWords.versionTime(v.at)).fontWeight(.semibold)
                    + Text(" · \(v.device) · \(LoreWords.changed(v, first: false))")
                Text("Green is what this version added, red what it removed.").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.secondary)
            }
            .coreFont(size: MacTextSize.body)
            Spacer(minLength: Space.s2)
            Button("Restore…") { model.sheet = .restoreVersion(v.n) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            Button("Done") { model.pickVersion(nil) }.buttonStyle(CoreButtonStyle(.plain, size: .small))
        }
        .padding(Space.s3)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
        .accessibilityElement(children: .contain)
    }

    private var hint: some View {
        HStack(spacing: Space.s1h) {
            Text("This is today’s note, from the Daily template.")
            CoreKeycap("⌘N")
            Text("new note ·")
            CoreKeycap("⌘K")
            Text("go to any note ·")
            CoreKeycap("[[")
            Text("link a note")
        }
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
