import AinkradKit
import Foundation
import OpenAPIRuntime
import Testing

@testable import AinkradMac

/// The AI Sessions list: what needs you first, then each project under Today, This week and Earlier; search and the
/// project filter narrow it.
struct SessionListTests {
    /// Thursday 11 December 2026, 15:00 in UTC.
    private let now = Date(timeIntervalSince1970: 1_797_087_600)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let projects = [project("p1", "Orbit"), project("p2", "Nimbus")]

    @Test func needsYouComesFirstThenEachProjectInItsOrder() {
        let list = SessionList(
            sessions: [
                session("a", "p2", .working, minutesAgo: 1),
                session("b", "p1", .asking, minutesAgo: 2),
                session("c", "p1", .ended, minutesAgo: 3),
            ], projects: projects, now: now, calendar: calendar)
        #expect(list.groups.map(\.title) == ["Needs you", "Orbit", "Nimbus"])
        #expect(list.groups[0].buckets.flatMap(\.sessions).map(\.id) == ["b"])
        #expect(list.order.map(\.id) == ["b", "c", "a"])
        #expect(list.groups[2].working == 1)
    }

    @Test func sessionsFallIntoTodayThisWeekAndEarlier() {
        let list = SessionList(
            sessions: [
                session("today", "p1", .ended, minutesAgo: 60),
                session("week", "p1", .ended, minutesAgo: 60 * 24 * 3),
                session("old", "p1", .ended, minutesAgo: 60 * 24 * 30),
            ], projects: projects, now: now, calendar: calendar)
        let buckets = list.groups[0].buckets
        #expect(buckets.map(\.age) == [.today, .week, .earlier])
        #expect(buckets.map { $0.sessions.map(\.id) } == [["today"], ["week"], ["old"]])
    }

    @Test func searchMatchesEveryWordInTheTitleOrTheProject() {
        let sessions = [
            session("a", "p1", .ended, title: "Fix the login test"),
            session("b", "p2", .ended, title: "Fix the export"),
        ]
        let byTitle = SessionList(sessions: sessions, projects: projects, query: "fix LOGIN", now: now)
        #expect(byTitle.order.map(\.id) == ["a"])
        let byProject = SessionList(sessions: sessions, projects: projects, query: "nimbus fix", now: now)
        #expect(byProject.order.map(\.id) == ["b"])
        #expect(SessionList(sessions: sessions, projects: projects, query: "kubernetes", now: now).isEmpty)
    }

    @Test func theProjectFilterKeepsOneProjectIncludingWhatNeedsYou() {
        let list = SessionList(
            sessions: [session("a", "p1", .asking), session("b", "p2", .asking), session("c", "p2", .ended)],
            projects: projects, project: "p2", now: now)
        #expect(list.order.map(\.id) == ["b", "c"])
    }

    @Test func aSessionOfAnUnknownProjectStillShows() {
        let list = SessionList(sessions: [session("a", "gone", .ended)], projects: projects, now: now)
        #expect(list.groups.map(\.title) == ["Other project"])
    }

    @Test func agesAreShortAndCalendarAware() {
        func ago(_ minutes: Double) -> String {
            SessionRow.ago(now.addingTimeInterval(-minutes * 60), now: now, calendar: calendar)
        }
        #expect(ago(0.5) == "now")
        #expect(ago(4) == "4 min")
        #expect(ago(180) == "3 h")
        #expect(ago(60 * 20) == "Yesterday")
        #expect(ago(60 * 24 * 3) == "3 days")
    }

    @Test func theAskSaysWhatItWants() throws {
        #expect(try asking("edit", "Edit src/a.ts").askSummary == "Wants to edit src/a.ts")
        #expect(try asking("execute", "pnpm build").askSummary == "Wants to run a command")
        #expect(try asking("fetch", "https://example.com").askSummary == "Wants to read a web page")
        #expect(session("a", "p1", .working).askSummary == nil)
    }

    @MainActor @Test func aDraftStartsWhereYouWorkedLastOnThatProjectsMachine() {
        let stores = CoreStores()
        stores.projects.load(projects)
        stores.runners.load([
            Runner(id: "r", name: "studio", platform: "macos", online: true, agents: [], version: nil, lastSeenAt: nil)
        ])
        stores.sessions.load([session("a", "p2", .ended)])
        var draft = SessionDraft()
        #expect(draft.project(in: stores)?.id == "p2")
        #expect(draft.runner(in: stores)?.id == "r")
        #expect(draft.agent(in: stores) == nil)
        draft.project = "p1"
        #expect(draft.project(in: stores)?.id == "p1")
    }

    @MainActor @Test func newAISessionOpensTheStartScreenOncePerRequest() {
        let model = SessionsModel(stores: CoreStores()) { nil }
        model.selection = "a"
        model.answerNewSession(1)
        #expect(model.selection == nil)
        model.selection = "a"
        model.answerNewSession(1)
        #expect(model.selection == "a")
    }

    // MARK: Helpers

    private func asking(_ kind: String, _ title: String) throws -> Session {
        var session = session("a", "p1", .asking)
        let call = try OpenAPIObjectContainer(unvalidatedValue: ["kind": kind, "title": title])
        session.pendingAsk = .init(askId: "ask", toolCall: call, options: [])
        return session
    }

    private func session(
        _ id: String, _ project: String, _ state: Components.Schemas.SessionState, title: String = "Task",
        minutesAgo: Double = 1
    ) -> Session {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return Session(
            id: id, projectId: project, runnerId: "r", agent: "claude", title: title, state: state, branch: "b",
            mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil, createdAt: at,
            updatedAt: at)
    }
}

private func project(_ id: String, _ name: String) -> Project {
    let at = Date(timeIntervalSince1970: 0)
    return Project(id: id, name: name, repoUrl: nil, defaultBranch: nil, runnerId: nil, createdAt: at, updatedAt: at)
}
