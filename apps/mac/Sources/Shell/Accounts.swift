import AinkradKit
import Foundation

/// One login Core holds for an agent (the plan's C6: several accounts per agent, in priority order). A new AI Session
/// uses the first ready account, or the one it was pinned to; Core moves on to the next when one hits its limit.
struct LoginAccount: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case ready
        /// Hit its usage limit; back at that time, when Core knows it.
        case limited(until: Date?)
        /// Its login no longer works: Log In Again.
        case expired
    }

    let id: String
    let agent: String
    var label: String
    var priority: Int
    var state: State
    var updatedAt: Date

    init(_ login: Login) {
        id = login.id
        agent = login.agent
        label = login.label
        priority = login.priority
        state =
            switch login.state {
            case .ready: .ready
            case .limited: .limited(until: login.limitedUntil)
            case .expired: .expired
            }
        updatedAt = login.updatedAt
    }

    init(id: String, agent: String, label: String, priority: Int, state: State = .ready, updatedAt: Date = .now) {
        self.id = id
        self.agent = agent
        self.label = label
        self.priority = priority
        self.state = state
        self.updatedAt = updatedAt
    }

    var isReady: Bool { state == .ready }

    /// Its state in words, for VoiceOver.
    var spoken: String {
        switch state {
        case .ready: "Ready"
        case .limited(let until):
            ["Limit reached", LoginAccount.back(until, now: .now)].compactMap { $0 }.joined(separator: ", ")
        case .expired: "Expired, log in again"
        }
    }

    /// An agent's accounts in the order Core tries them.
    static func of(_ agent: String, in all: [LoginAccount]) -> [LoginAccount] {
        all.filter { $0.agent == agent }.sorted { ($0.priority, $0.id) < ($1.priority, $1.id) }
    }

    /// The account a new session would use: the first ready one in priority order.
    static func inUse(_ accounts: [LoginAccount]) -> LoginAccount? { accounts.first(where: \.isReady) }

    /// What an account chip says (Settings' picture, the New AI Session composer): the pinned account, "Auto · the
    /// first ready one", "Auto · none ready", or "No account yet".
    static func chipTitle(_ accounts: [LoginAccount], pinned: String?) -> String {
        if let pinned, let login = accounts.first(where: { $0.id == pinned }) { return login.label }
        guard !accounts.isEmpty else { return "No account yet" }
        return inUse(accounts).map { "Auto · \($0.label)" } ?? "Auto · none ready"
    }

    /// "back in 3 h", "back in 20 min", or nil when Core didn't say.
    static func back(_ until: Date?, now: Date) -> String? {
        guard let until, until > now else { return nil }
        let minutes = Int(until.timeIntervalSince(now) / 60)
        return minutes >= 60 ? "back in \(Int((Double(minutes) / 60).rounded())) h" : "back in \(max(1, minutes)) min"
    }
}

/// A GitHub connection on Core (contracts C7): a person's own account and the owners it reaches, in priority order.
/// Each repo uses the first usable connection that reaches its owner.
extension GitHubConnection {
    var ready: Bool { state == .ready }

    var kindName: String { kind == .user ? "personal" : "organization" }

    /// "2 connections · 46 repos", "@river-dev · 14 repos", "Not linked".
    static func summary(_ all: [GitHubConnection]) -> String {
        guard let first = all.first else { return "Not linked" }
        let repos = all.filter(\.ready).map(\.repos).reduce(0, +)
        return all.count == 1 ? "@\(first.login) · \(first.repos) repos" : "\(all.count) connections · \(repos) repos"
    }
}

/// Moving one item of a priority list: the list in its new order (the caller numbers it, 1 first). Out-of-range targets
/// are held to the ends; nil when nothing moves.
enum PriorityList {
    static func move<Item>(_ items: [Item], from: Int, to target: Int) -> [Item]? {
        guard items.indices.contains(from) else { return nil }
        let to = min(max(target, 0), items.count - 1)
        guard to != from else { return nil }
        var next = items
        next.insert(next.remove(at: from), at: to)
        return next
    }
}
