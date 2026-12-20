import AinkradKit
import Foundation

/// Where Lore gets its notes, folders, versions and search, and sends what a person does: Core (`CoreLoreSource`), or
/// the made-up one the preview and the tests use. One door, so every screen and test goes through the same calls.
@MainActor
protocol LoreSource: AnyObject {
    /// Every note not in Trash (templates included), newest first, without bodies.
    var notes: [NoteItem] { get }
    /// Notes in Trash, most recently deleted first.
    var trash: [NoteItem] { get }
    /// Folders in the person's order.
    var folders: [NoteFolder] { get }
    /// The first load finished: until then an empty list means "nobody knows yet".
    var loaded: Bool { get }
    /// Whether Core can be reached: nil before the first try, false while the live link retries.
    var reachable: Bool? { get }

    /// One note with its body.
    func note(_ id: String) async throws(CoreError) -> NoteItem
    /// Today's note, made from the Daily template the first time it is asked for each day.
    func today(template: String?) async throws(CoreError) -> NoteItem
    /// A new note in `folder` (nil: top level), from a template note or blank, titled `title`.
    func create(title: String, folder: String?, template: String?) async throws(CoreError) -> NoteItem
    /// Saves a body against the version it was edited from; Core merges another device's change on its own, or says
    /// both changed the same line.
    func save(_ id: String, body: String, baseVersion: Int) async throws(CoreError) -> SaveOutcome
    /// Moves a note to Trash; `restore` is its Undo.
    func trash(_ id: String) async throws(CoreError)
    func restore(_ id: String) async throws(CoreError) -> NoteItem
    func deleteForever(_ id: String) async throws(CoreError)
    func emptyTrash() async throws(CoreError)
    func duplicate(_ id: String) async throws(CoreError) -> NoteItem
    func move(_ id: String, to folder: String?) async throws(CoreError) -> NoteItem
    func pin(_ id: String, _ pinned: Bool) async throws(CoreError) -> NoteItem

    /// Every version, newest first.
    func versions(of id: String) async throws(CoreError) -> [NoteVersion]
    func body(of id: String, version n: Int) async throws(CoreError) -> String
    func restore(_ id: String, version n: Int) async throws(CoreError) -> NoteItem

    /// Full-text search over titles and bodies (only titles for the `[[` picker; Trash too when asked), best first.
    func search(_ query: String, titles: Bool, trash: Bool) async throws(CoreError) -> [NoteHit]
    /// The notes that link here, and those that mention this note's title without linking it.
    func backlinks(of id: String) async throws(CoreError) -> (linked: [Backlink], mentions: [Backlink])

    func createFolder(named name: String) async throws(CoreError) -> NoteFolder
    func renameFolder(_ id: String, to name: String) async throws(CoreError)
    /// Removes the folder; its notes move to Trash. `restoreFolder` is its Undo.
    func deleteFolder(_ id: String) async throws(CoreError)
    func restoreFolder(_ id: String) async throws(CoreError)

    /// Whether AI Sessions may search, read and write notes, as Core keeps it.
    func aiAccess() async throws(CoreError) -> Bool
    /// Turns AI Sessions' notes tools on or off; returns the setting as it now is.
    func setAIAccess(_ on: Bool) async throws(CoreError) -> Bool
}
