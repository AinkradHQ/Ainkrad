import Foundation
import Testing

@testable import AinkradKit

/// Lore's calls: a save answers saved, merged or an overlap (a 409 the app acts on, not an error); search ranges come
/// as UTF-16 and are marked as characters; a Lore event reloads the Lore lists.
struct LoreCallsTests {
    private static let note = """
        {"id":"not_1","folder_id":"nfd_1","title":"Release","preview":"","pinned":false,"version":VERSION,
        "word_count":2,"linked_count":0,"updated_by":"air-mac","created_at":"2026-12-19T09:00:00Z",
        "updated_at":"2026-12-19T10:41:00Z","body":"BODY","links_out":[]MERGED}
        """

    private func note(version: Int, body: String, merged: String = "") -> String {
        Self.note.replacingOccurrences(of: "VERSION", with: "\(version)").replacingOccurrences(of: "BODY", with: body)
            .replacingOccurrences(of: "MERGED", with: merged)
    }

    @Test func aCleanSaveAndAMergeAreSaved() async throws {
        let merged =
            #","merged_from":{"version":15,"device":"air-mac","at":"2026-12-19T10:41:00Z","lines":2,"section":"What is new"}"#
        let core = try connection(
            ScriptedTransport([
                .json(200, note(version: 15, body: "# Release")),
                .json(200, note(version: 16, body: "# R", merged: merged)),
            ]))
        guard case .saved(let first) = try await core.saveNote("not_1", title: "Release", body: "# Release", base: 14)
        else { throw Failure() }
        #expect(first.summary.version == 15 && first.mergedFrom == nil)
        guard case .saved(let second) = try await core.saveNote("not_1", title: "R", body: "# R", base: 14)
        else { throw Failure() }
        #expect(second.mergedFrom?.device == "air-mac" && second.mergedFrom?.lines == 2)
        #expect(second.mergedFrom?.section == "What is new")
    }

    @Test func anOverlapComesBackWithCoresNoteAndAPlainConflictStaysAnError() async throws {
        let overlap = """
            {"error":{"code":"conflict","message":"air-mac changed the same lines."},"conflict":{"base_version":14,
            "head":\(note(version: 15, body: "- [ ] by Friday")),"yours":"- [ ] noon",
            "regions":[{"line":1,"base":"- [ ]","head":"- [ ] by Friday","yours":"- [ ] noon"}]}}
            """
        let plain = #"{"error":{"code":"conflict","message":"Restore it first."}}"#
        let core = try connection(ScriptedTransport([.json(409, overlap), .json(409, plain)]))
        guard
            case .overlap(let head, let regions, let title) = try await core.saveNote(
                "not_1", title: "R", body: "x", base: 14)
        else { throw Failure() }
        #expect(head.summary.version == 15 && head.body == "- [ ] by Friday" && regions.map(\.line) == [1])
        #expect(regions.first?.yours == "- [ ] noon" && regions.first?.head == "- [ ] by Friday" && title == nil)
        await #expect(throws: CoreError.conflict(message: "Restore it first.")) {
            _ = try await core.saveNote("not_1", title: "R", body: "x", base: 14)
        }
    }

    /// A template note carries this computer's date; "" takes a note out of every folder.
    @Test func aTemplateNoteSendsTheDateAndAnEmptyFolderMeansNone() async throws {
        let transport = ScriptedTransport([
            .json(201, note(version: 1, body: "# 2026-12-19 Meeting")), .json(200, note(version: 1, body: "x")),
        ])
        let core = try connection(transport)
        _ = try await core.createNote(title: "2026-12-19 Meeting", folder: nil, template: "not_t", date: "2026-12-19")
        _ = try await core.editNote("not_1", folder: "")
        let bodies = try await transport.bodies.map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        #expect(bodies[0]["date"] as? String == "2026-12-19" && bodies[0]["template_id"] as? String == "not_t")
        #expect(bodies[1]["folder_id"] as? String == "" && bodies[1]["base_version"] == nil)
    }

    /// Two renames from a stale base: no regions, the three titles.
    @Test func aTitleClashComesWithItsThreeTitles() async throws {
        let clash = """
            {"error":{"code":"conflict","message":"Both renamed it."},"conflict":{"base_version":14,
            "head":\(note(version: 15, body: "# Theirs")),"yours":"# Mine","regions":[],
            "title":{"base":"Release","head":"Theirs","yours":"Mine"}}}
            """
        let core = try connection(ScriptedTransport([.json(409, clash)]))
        guard
            case .overlap(_, let regions, let title) = try await core.saveNote(
                "not_1", title: "Mine", body: "# Mine", base: 14)
        else { throw Failure() }
        #expect(regions.isEmpty && title?.base == "Release" && title?.head == "Theirs" && title?.yours == "Mine")
    }

    @Test func utf16RangesBecomeCharacterRanges() {
        // "🙂" is two UTF-16 units and one character.
        let text = "🙂 roll back now"
        #expect(NoteHitRecord.characters(text, [[3, 7], [8, 12]]) == [2..<6, 7..<11])
        #expect(NoteHitRecord.characters(text, [[3, 99], [5, 5], [1]]).isEmpty)
    }

    @Test func loreEventsReloadTheLoreLists() {
        #expect(CoreStores.Part.reloaded(by: "note.updated") == [.notes])
        #expect(CoreStores.Part.reloaded(by: "note.trashed") == [.notes, .trashedNotes])
        #expect(CoreStores.Part.reloaded(by: "note.deleted") == [.trashedNotes])
        #expect(CoreStores.Part.reloaded(by: "note_folder.deleted") == [.noteFolders])
        #expect(CoreStores.Part.reloaded(by: "host.updated").isEmpty)
    }

    private struct Failure: Error {}

    /// A bad date is a 422 at `date` on today's note (no 400 any more): an invalid field, never "no Lore" or offline.
    @Test func aBadDateIsAnInvalidField() async throws {
        let invalid = """
            {"error":{"code":"invalid","message":"Check the date.","fields":{"date":["Give the date as YYYY-MM-DD, \
            a day on the calendar."]}}}
            """
        let core = try connection(ScriptedTransport([.json(422, invalid), .json(422, invalid)]))
        for call in 0..<2 {
            do {
                if call == 0 {
                    _ = try await core.todayNote(date: "2026-02-30")
                } else {
                    _ = try await core.createNote(title: nil, folder: nil, template: "not_t", date: "20261220")
                }
                Issue.record("a bad date was taken")
            } catch {
                guard case .invalid(_, let fields) = error else {
                    Issue.record("not an invalid field: \(error)")
                    continue
                }
                #expect(fields["date"]?.first?.hasPrefix("Give the date as YYYY-MM-DD") == true)
            }
        }
    }
}
