#if DEBUG
import Foundation

/// The mockup's made-up notes (`Designs/rebuild/lore/js/data.js`): a fictional Harbor project, meetings, recipes.
enum PreviewLoreData {
    static let folders = [
        NoteFolder(id: "daily", name: "Daily", kind: .daily, position: 0),
        NoteFolder(id: "harbor", name: "Harbor", position: 1),
        NoteFolder(id: "meet", name: "Meetings", position: 2),
        NoteFolder(id: "recipes", name: "Recipes", position: 3),
        NoteFolder(id: "ideas", name: "Ideas", position: 4),
        NoteFolder(id: "travel", name: "Travel", position: 5),
        NoteFolder(id: "tpl", name: "Templates", kind: .templates, position: 6),
    ]

    static let release = """
        # Release 2.4 checklist
        Harbor 2.4 ships on **Monday 21 Dec**. Follow [[Harbor deploy]] step by step; this note only lists what is \
        different this time.

        ## Before the window
        - [x] Release notes merged into `main`
        - [x] Staging green for 30 minutes
        - [ ] Tell the ops channel the window
        - [ ] Check [[Rollback runbook]] still matches the new schema

        ## What is new
        - The queue worker moves to its own host
        - Postgres 16, with the migration below

        ```sh
        harbor migrate --env prod --plan
        harbor deploy --env prod --tag v2.4.0
        ```

        > If p95 latency stays above 400 ms for five minutes, stop and roll back.

        ## Who does what
        | Step | Who | When |
        | --- | --- | --- |
        | Migration plan | Mira | 09:00 |
        | Deploy | Jonas | 09:30 |
        | Watch the dashboards | Ana | until 18:00 |

        ---

        ## Open questions
        Who watches the dashboards after 18:00? Ask at the [[2026-12-17 Harbor standup]]. The numbers go in \
        [[Load test results]].
        """

    static func today(_ now: Date) -> String {
        """
        # \(LoreWords.todayTitle(now))
        ## Plan
        - [x] Finish the [[Release 2.4 checklist]]
        - [ ] Buy lentils for the [[Lentil soup]]
        - [ ] Reply to Mira about the design review

        ## Notes
        Dry run of [[Harbor deploy]] went fine; the migration plan takes 40 s.

        ## Tomorrow
        - [ ] Release day: start at 08:45
        """
    }

    static func todayEmpty(_ now: Date) -> String {
        "# \(LoreWords.todayTitle(now))\n## Plan\n- [ ] \n\n## Notes\n\n## Tomorrow\n"
    }

    static let queueWorker = """
        # Queue worker split
        Why the worker moves to its own host, and what it costs.

        ## Rollout plan
        - Copy the worker config
        - Start it beside the old one

        Rollout follows [[Harbor deploy]].

        ## Cost
        The new host is **€38 a month**; the old box keeps serving the API.

        ## Checks
        - [x] Worker reads the same queue
        - [ ] Queue depth under 100

        ```sh
        harbor worker start --host qw-1
        harbor worker status
        ```
        """

    static let meeting = """
        # Meeting
        **When** {{when}} · **Who** {{who is there}}

        ## Agenda
        - {{first topic}}

        ## Decisions
        - {{what you decided}}

        ## Actions
        - [ ] {{who does what, by when}}
        """

    /// (id, folder, title, preview line, minutes ago, pinned, linked, tasks body)
    private static let plain: [(String, String, String, String, Double, Bool, Int, String)] = [
        (
            "d18", "daily", "Friday 18 December", "Rollback drill done in 4 min 10 s. Ramen for dinner.", 1500, false,
            0,
            "- [x] Drill\n- [x] Notes\n- [x] Ramen"
        ),
        (
            "dep", "harbor", "Harbor deploy", "How we ship Harbor to production, from the tag to the last check.", 1400,
            false, 5, ""
        ),
        (
            "rb", "harbor", "Rollback runbook", "Roll back in under five minutes: pin the previous tag, then…", 5000,
            false, 2, ""
        ),
        (
            "oc", "harbor", "On-call handbook", "Who to page, which dashboards, and the first three things to check.",
            10_000, false, 0, ""
        ),
        (
            "pg", "harbor", "Postgres 16 notes", "Migration plan, the two extensions we need, and the dry-run timings.",
            23_000, false, 0, ""
        ),
        (
            "su", "meet", "2026-12-17 Harbor standup",
            "Rollback drill on Friday. Mira owns the release notes. Dashboards…",
            3000, false, 1, ""
        ),
        (
            "dr", "meet", "2026-12-15 Design review", "Settings sheet approved; the empty states need one more pass.",
            5800,
            false, 0, ""
        ),
        (
            "pl", "meet", "2026-12-10 Planning", "Q1 themes: the worker split, faster deploys, quieter alerts.", 13_000,
            false, 0, ""
        ),
        (
            "soup", "recipes", "Lentil soup", "Red lentils, cumin, one lemon. 35 minutes, serves four.", 7300, true, 0,
            "- [ ] Lentils\n- [ ] Cumin\n- [ ] Lemon\n- [ ] Onion\n- [ ] Garlic\n- [ ] Stock"
        ),
        (
            "sd", "recipes", "Sourdough starter", "Feed 1:5:5 at 9:00 and 21:00. Ready when it doubles in 6 h.", 16_000,
            false, 0, ""
        ),
        (
            "sh", "recipes", "Shakshuka for four", "Six eggs, two tins of tomatoes, smoked paprika, feta to finish.",
            24_000, false, 0, ""
        ),
        (
            "ra", "recipes", "Weeknight ramen", "Miso, tahini and chilli oil base; soft eggs from the night before.",
            30_000, false, 0, ""
        ),
        (
            "rl", "ideas", "Reading list", "A Pattern Language, The Design of Everyday Things, Shape Up…", 11_500,
            false, 0,
            ""
        ),
        (
            "gp", "ideas", "Garden plan", "Tomatoes on the south wall, herbs by the door, beans in May.", 27_000, false,
            0,
            ""
        ),
        ("tdaily", "tpl", "Daily", "Plan · Notes · Tomorrow. Used by the Today note.", 26_000, false, 0, ""),
        ("tcheck", "tpl", "Checklist", "A title, a goal line and an empty checklist.", 26_000, false, 0, ""),
    ]

    /// The mockup's every-block note (`js/editor.js`, KICK): the editor's scenes draw it.
    static let kickoff = """
        # Harbor 2.5 kickoff
        Plan for the next Harbor release. Owner: the platform crew. Read [[Release 2.4 checklist]] first.

        ## Goals
        - [x] Pick the scope
        - [ ] Agree the dates with Mira
        - [ ] Book the load test window

        ### What ships
        - The queue worker on its own host
        - Faster deploys (target: <span data-color="green">under 6 minutes</span>)
        1. Freeze on 8 Jan
        2. Release on 15 Jan

        <details><summary>Why not December?</summary>
        The holiday freeze runs until 4 Jan, and on-call is thin.
        </details>

        > Ship small, ship often.

        > [!note] 💡
        > The dashboards moved: use the new latency board for the load test.

        ```sh
        harbor deploy --env staging --tag v2.5.0-rc1
        ```

        ---

        | Step | Who | When |
        | --- | --- | --- |
        | Scope | Mira | 6 Jan |
        | Load test | Ana | 12 Jan |

        ![p95 latency during the 2.4 release](\(latencyChart))

        [[Rollback runbook]]
        """

    /// The kickoff note's latency chart, drawn here so the preview needs no network.
    static let latencyChart =
        "data:image/svg+xml;base64,"
        + Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="704" height="206" viewBox="0 0 704 206">\
            <rect width="704" height="206" rx="12" fill="#14161B"/>\
            <path d="M42 40H682M42 144H682" stroke="#ffffff" stroke-opacity=".08"/>\
            <path d="M42 92H682" stroke="#FFB34D" stroke-width="1.5" stroke-dasharray="5 4"/>\
            <text x="46" y="86" fill="#ffffff" fill-opacity=".7" font-family="-apple-system" font-size="12">400 ms</text>\
            <path d="M42 154C120 150 180 146 210 136S280 70 322 70S400 140 470 141S640 133 682 131" \
            stroke="#8EC5FF" stroke-width="2" fill="none"/>\
            <g fill="#ffffff" fill-opacity=".7" font-family="-apple-system" font-size="12">\
            <text x="46" y="192">09:30</text><text x="332" y="192">10:15</text><text x="632" y="192">11:00</text></g>\
            </svg>
            """.utf8
        ).base64EncodedString()

    static func notes(now: Date) -> [NoteItem] {
        let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
        var all = [
            NoteItem(id: "today", folderID: "daily", body: today(now), version: 3, day: "today", updatedAt: ago(2)),
            NoteItem(
                id: "rel", folderID: "harbor", body: release, pinned: true, version: 14, linkedCount: 3,
                updatedAt: ago(30)),
            NoteItem(id: "qw", folderID: "harbor", body: queueWorker, updatedAt: ago(14_500)),
            NoteItem(id: "kick", folderID: "harbor", body: kickoff, updatedAt: ago(90)),
            NoteItem(id: "tmeet", folderID: "tpl", body: meeting, updatedAt: ago(26_000)),
        ]
        for (id, folder, title, line, minutes, pinned, linked, tasks) in plain {
            let body = "# \(title)\n\(line)" + (tasks.isEmpty ? "" : "\n\n\(tasks)")
            var note = NoteItem(
                id: id, folderID: folder, body: body, pinned: pinned, linkedCount: linked, updatedAt: ago(minutes))
            note.preview = line
            all.append(note)
        }
        for (id, title, folder, days) in [
            ("x1", "Old deploy notes", "harbor", 2.0), ("x2", "Banana bread (too dry)", "recipes", 6),
            ("x3", "Untitled", "daily", 12),
        ] {
            all.append(
                NoteItem(
                    id: id, folderID: folder, body: "# \(title)\n", updatedAt: ago(days * 1440 + 60),
                    deletedAt: ago(days * 1440)))
        }
        return all
    }

    static func versions(now: Date) -> [(NoteVersion, String)] {
        let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
        let before = release.replacingOccurrences(
            of: "- The queue worker moves to its own host\n- Postgres 16, with the migration below",
            with: "- The queue worker moves to a new host")
        return [
            (NoteVersion(n: 14, at: ago(30), device: "studio-mac", wordsAdded: 2, wordsRemoved: 0), release),
            (NoteVersion(n: 13, at: ago(44), device: "AI Session · Harbor", wordsAdded: 9, wordsRemoved: 4), release),
            (
                NoteVersion(n: 12, at: ago(960), device: "ainkrad CLI on build-box", wordsAdded: 38, wordsRemoved: 0),
                before
            ),
            (NoteVersion(n: 11, at: ago(3300), device: "air-mac", wordsAdded: 120, wordsRemoved: 0), before),
            (
                NoteVersion(n: 1, kind: .created, at: ago(4400), device: "studio-mac", wordsAdded: 0, wordsRemoved: 0),
                before
            ),
        ]
    }

    static func rollbackHits(_ all: [NoteItem]) -> [NoteHit] {
        let rows: [(String, String, [Range<Int>])] = [
            ("rb", "Roll back in under five minutes: pin the previous tag, then…", [0..<9]),
            ("rel", "…stays above 400 ms for five minutes, stop and roll back.", [47..<56]),
            ("dep", "If the health check fails twice, roll back with the runbook.", [33..<42]),
            ("su", "Rollback drill on Friday; aim for under five minutes.", [0..<8]),
        ]
        return rows.compactMap { id, line, marks in
            all.first { $0.id == id }.map { NoteHit(note: $0, snippet: line, marks: marks) }
        }
    }

    static func backlinks(_ all: [NoteItem]) -> (linked: [Backlink], mentions: [Backlink]) {
        func note(_ id: String) -> NoteItem? { all.first { $0.id == id } }
        let linked: [(String, String)] = [
            ("today", "Finish the Release 2.4 checklist"),
            ("su", "Mira drafts the Release 2.4 checklist by Friday."),
            ("dep", "This release: see Release 2.4 checklist."),
        ]
        let rows = linked.compactMap { id, line in
            note(id).map { n in
                let start = line.distance(
                    from: line.startIndex, to: line.range(of: "Release 2.4 checklist")!.lowerBound)
                return Backlink(note: n, line: line, marks: [start..<(start + 21)])
            }
        }
        let mention = note("oc").map {
            Backlink(note: $0, line: "During the release 2.4 window, page the platform crew first.", marks: [11..<22])
        }
        return (rows, mention.map { [$0] } ?? [])
    }
}
#endif
