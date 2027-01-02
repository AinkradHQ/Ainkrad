import AinkradKit
import Foundation

/// How a branch row speaks of itself.
enum BranchWords {
    /// "Working · Speed up route search" for a session's branch, else "Last commit 34 days ago".
    static func line(session: Session?, lastCommit: Date?) -> String {
        if let session { return "\(session.phaseLabel) · \(session.title)" }
        guard let lastCommit else { return "No commits yet" }
        return "Last commit \(ago(lastCommit))"
    }

    /// "4 min ago", "yesterday", "just now", "on 10 Dec": for the middle of a sentence.
    static func ago(_ date: Date, now: Date = .now) -> String {
        let short = SessionRow.ago(date, now: now)
        if short == "now" { return "just now" }
        if short == "Yesterday" { return "yesterday" }
        return short.hasSuffix("min") || short.hasSuffix(" h") || short.hasSuffix("days")
            ? "\(short) ago" : "on \(short)"
    }

    /// "22 min", "3 days", "a day": how long something has waited.
    static func span(_ since: Date, now: Date = .now) -> String {
        let short = SessionRow.ago(since, now: now)
        if short == "now" { return "under a minute" }  // "waiting a moment" read as vague (2026-12-25 walk)
        if short == "Yesterday" { return "a day" }
        if short.hasSuffix("min") || short.hasSuffix(" h") || short.hasSuffix("days") { return short }
        return "over a week"
    }

    /// The branch on GitHub, for a GitHub repo.
    static func url(project: Project, repo: String, branch: String) -> URL? {
        guard let full = project.repoList.first(where: { $0.name == repo }).map({ Project.fullName($0.repoUrl) }) else {
            return nil
        }
        return URL(string: "https://github.com/\(full)/tree/\(branch)")
    }
}
