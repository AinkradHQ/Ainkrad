import AinkradKit
import AinkradUI
import SwiftUI

/// A note in the thread: a turn that was stopped or refused, a session that failed or was interrupted. The last one of
/// a session that needs you says what it needs in one plain line, with the way on; the machine's own words stay folded
/// until asked for (2027-01-01 walk: a provider's refusal filled the screen).
struct ThreadNoteView: View {
    let note: ThreadBlock.Note
    let session: Session
    /// Nothing came after it: it is why the session stands where it does.
    let last: Bool
    @State private var showsDetail = false
    @Environment(SessionsModel.self) private var model
    @Environment(ProjectsModel.self) private var projects

    var body: some View {
        if note.kind == .quiet {
            Text(note.text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        } else {
            let critical = note.kind == .critical
            let words = Self.words(note, need: last ? session.need : nil)
            CoreNotice(
                symbol: critical ? "xmark.octagon" : "exclamationmark.triangle", title: words.title,
                text: [words.text, showsDetail ? note.detail : nil].compactMap { $0 }.joined(separator: "\n\n"),
                tone: critical ? .critical : .caution
            ) {
                if let repo = emptyRepo {
                    Button("Create the First Commit") {
                        Task {
                            if await projects.createFirstCommit(in: repo, of: session.projectId) { await model.retry() }
                        }
                    }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("Add a README as \(repo.name)’s first commit, then start this AI Session again")
                }
                if note.detail != nil {
                    Button(showsDetail ? "Hide Details" : "Show Details") { showsDetail.toggle() }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("The machine’s own words about what went wrong")
                }
                // A session that broke may fare better elsewhere: the last such place (another agent on its machine when
                // one is ready, else another machine); the rest are in its ••• menu.
                if last, critical, let place = RunPlace.all(for: session, in: model.stores).last {
                    Button(place.title) { Task { await model.runAgain(session.id, at: place) } }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Start its task again there, in a new AI Session")
                }
                if last, critical || session.needsYou {
                    // The main way on, with its key (no ask is open when it stopped).
                    Button("Try Again") { Task { await model.retry() } }
                        .buttonStyle(CoreButtonStyle(.prominent, size: .small))
                        .keyboardShortcut(.return, modifiers: .command)
                        .environment(\.coreKeycap, "⌘⏎")
                        .help("Send your last message again; a session that failed to start begins again")
                }
            }
        }
    }

    /// The notice's two lines. What the session needs, when this note is why it needs you: "Blocked: Its account is at
    /// its usage limit." over what to do about it; the note's own sentence otherwise.
    nonisolated static func words(_ note: ThreadBlock.Note, need: (kind: String?, line: String)?) -> (
        title: String, text: String?
    ) {
        guard let need, let kind = need.kind else { return (note.text, nil) }
        guard let stop = need.line.range(of: ". ") else { return ("\(kind): \(need.line)", nil) }
        return ("\(kind): \(need.line[..<stop.lowerBound]).", String(need.line[stop.upperBound...]))
    }

    /// The project's repo the session couldn't start in because nobody pushed to it, when the error names one.
    private var emptyRepo: Components.Schemas.ProjectRepo? {
        guard let full = PlainError.emptyRepo(note.detail ?? note.text) else { return nil }
        return model.stores.projects[session.projectId]?.repoList.first { Project.fullName($0.repoUrl) == full }
    }
}
