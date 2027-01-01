import AinkradKit
import AinkradUI
import Foundation

typealias Checks = Components.Schemas.Checks

/// What a pull request's checks (CI) say, in the words every screen uses: the session's header, the project's rows and
/// Pulse, the bell. On the 2027-01-01 walk a pull request's checks failed, hung for an hour, or never started, and no
/// screen said any of it.
struct CheckWords: Equatable {
    /// "checks failed", "checks have run for 2 h", "no checks ran": the end of a sentence.
    let sentence: String
    let tone: Tone
    let symbol: String
    /// They failed, or have run far longer than checks do: Pulse and the bell raise it.
    let wantsALook: Bool

    /// Checks still running after this long are stuck, not running.
    static let stuckAfter: TimeInterval = 45 * 60

    init(_ checks: Checks, now: Date = .now) {
        let stuck = checks.state == .running && now.timeIntervalSince(checks.since) > Self.stuckAfter
        wantsALook = checks.state == .failed || stuck
        switch checks.state {
        case .none: (sentence, tone, symbol) = ("no checks ran", .neutral, "minus.circle")
        case .running where stuck:
            sentence = "checks have run for \(BranchWords.span(checks.since, now: now))"
            (tone, symbol) = (.caution, "clock.badge.exclamationmark")
        case .running: (sentence, tone, symbol) = ("checks are running", .neutral, "clock")
        case .failed: (sentence, tone, symbol) = ("checks failed", .critical, "xmark.circle")
        case .passed: (sentence, tone, symbol) = ("checks passed", .positive, "checkmark.circle")
        }
    }

    /// "Checks failed": the sentence standing alone.
    var label: String { sentence.prefix(1).uppercased() + sentence.dropFirst() }
}

/// One pull request of a session: where it is and what its checks say.
struct SessionPullRequest: Equatable {
    let repo: String?
    let number: Int
    var url: String?
    var checks: Checks?
}

extension Session {
    /// Its pull requests: the repo and number from each branch's pull request address, with that branch's checks.
    var pullRequests: [SessionPullRequest] {
        (branches ?? []).compactMap { branch in
            guard let url = branch.prUrl, let number = Int(url.split(separator: "/").last ?? "") else { return nil }
            return SessionPullRequest(repo: branch.repo, number: number, url: url, checks: branch.checks)
        }
    }

    /// The pull request whose checks say the most: one that wants a look before one still running, before one with
    /// none, before one that passed. Nil when it has no pull request or Core hasn't read its checks yet.
    func checked(now: Date = .now) -> (pr: SessionPullRequest, words: CheckWords)? {
        let rank: [Tone: Int] = [.critical: 0, .caution: 1, .neutral: 2, .positive: 3]
        return pullRequests.compactMap { pr in pr.checks.map { (pr, CheckWords($0, now: now)) } }
            .min { rank[$0.1.tone, default: 2] < rank[$1.1.tone, default: 2] }
            .map { (pr: $0.0, words: $0.1) }
    }

    /// "Checks failed", or "Checks failed on #7" when it has several pull requests.
    func checksLabel(now: Date = .now) -> String? {
        guard let (pr, words) = checked(now: now) else { return nil }
        return pullRequests.count > 1 ? "\(words.label) on #\(pr.number)" : words.label
    }
}
