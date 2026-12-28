import AinkradUI
import AppKit
import Foundation
import SwiftUI

// The typed messages between Swift and the web note editor (`packages/ts/editor/src/bridge.ts`). Change both sides
// together, and bump `NoteEditorBridge.protocolVersion` with the page's `protocolVersion`.
enum NoteEditorBridge {
    static let protocolVersion = 4
    /// The script message handler's name: `window.webkit.messageHandlers.lore`.
    static let handlerName = "lore"
}

/// Page → Swift.
enum NoteEditorEvent: Equatable, Sendable {
    case ready(protocolVersion: Int)
    /// Debounced (250 ms), so it may come after the page moved on to another note: it says which note it is, and the
    /// Core version its text derives from (`baseVersion`, the save's base: a change from elsewhere that arrived while it
    /// was typed is merged by Core, never written over).
    case changed(noteID: String, markdown: String, baseVersion: Int?)
    /// For the Edit menu's Undo and Redo.
    case history(canUndo: Bool, canRedo: Bool)
    /// The page started holding typing for its pause (true), or its pause ended with nothing new to send (false);
    /// `changed` ends it too. Quitting asks the page for its text only while it holds some.
    case typing(Bool)
    case openNote(title: String)
    /// The `[[` picker's or a missing link's Create.
    case createNote(title: String)
    case openURL(String)
    /// Text for the clipboard (a code block's Copy, Copy Link to Block), and the toast that says so.
    case copy(text: String, toast: String)
    /// A word for the app's toast; `undo` offers Undo (the `.undo` command).
    case toast(text: String, undo: Bool)
    /// The page took or lost the keyboard: while it has it, Esc is the page's (its menus, pickers, an input method).
    case focus(Bool)

    private struct Wire: Decodable {
        var type: String
        var `protocol`: Int?
        var noteId: String?
        var markdown: String?
        var baseVersion: Int?
        var canUndo: Bool?
        var canRedo: Bool?
        var title: String?
        var href: String?
        var text: String?
        var toast: String?
        var undo: Bool?
        var focused: Bool?
        var holding: Bool?
    }

    /// Reads a `postMessage` body (a dictionary from WebKit). Nil for a message this build doesn't know.
    init?(body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let w = try? JSONDecoder().decode(Wire.self, from: data)
        else { return nil }
        switch w.type {
        case "ready": self = .ready(protocolVersion: w.protocol ?? 0)
        case "changed":
            guard let id = w.noteId, let md = w.markdown else { return nil }
            self = .changed(noteID: id, markdown: md, baseVersion: w.baseVersion)
        case "state": self = .history(canUndo: w.canUndo ?? false, canRedo: w.canRedo ?? false)
        case "openNote": self = .openNote(title: w.title ?? "")
        case "createNote": self = .createNote(title: w.title ?? "")
        case "openURL": self = .openURL(w.href ?? "")
        case "copy": self = .copy(text: w.text ?? "", toast: w.toast ?? "Copied")
        case "toast": self = .toast(text: w.text ?? "", undo: w.undo ?? false)
        case "focus": self = .focus(w.focused ?? false)
        case "typing": self = .typing(w.holding ?? true)
        default: return nil
        }
    }
}

/// A note the page can link to: `[[` and the toolbar's Link search these; a link to a title not among them is missing.
struct NoteEditorNote: Equatable, Sendable {
    var title: String
    var folder: String?
}

/// The app's look and the editor settings, as the page's CSS custom properties: resolved from AinkradUI's inks in the
/// given appearance, so the page and the native screens share one source.
struct NoteEditorTheme: Equatable, Sendable {
    var night: Bool
    var fontSize: CGFloat
    var spellCheck: Bool
    /// A ticked checkbox's fill, as `CoreCheckbox` draws it.
    var accent: NSColor

    @MainActor var tokens: [String: String] {
        var out: [String: String] = [:]
        let inks: [(String, Color, Double)] = [
            ("--ink", GlassInk.primary, 1), ("--ink2", GlassInk.secondary, 1), ("--ink3", GlassInk.tertiary, 1),
            ("--well", GlassInk.well, 1), ("--wellh", GlassInk.wellHover, 1), ("--sel", GlassInk.selection, 1),
            ("--track", GlassInk.track, 1), ("--code", GlassInk.stage, 1), ("--live", GlassInk.live, 1),
            ("--livefill", GlassInk.live, 0.16), ("--textsel", GlassInk.live, 0.28), ("--green", GlassInk.green, 1),
            ("--addf", GlassInk.green, 0.13), ("--amber", GlassInk.amberInk, 1), ("--amberfill", GlassInk.amber, 0.2),
            ("--red", GlassInk.red, 1), ("--redfill", GlassInk.red, 0.14), ("--delf", GlassInk.red, 0.13),
        ]
        NSAppearance(named: night ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            for (name, color, alpha) in inks { out[name] = Self.css(NSColor(color), alpha: alpha) }
            out["--acc"] = Self.css(accent, alpha: 1)
        }
        return out
    }

    static func css(_ color: NSColor, alpha: Double = 1) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "transparent" }
        let rgb = [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        let a = (c.alphaComponent * alpha * 1000).rounded() / 1000
        return "rgba(\(rgb[0]), \(rgb[1]), \(rgb[2]), \(a))"
    }
}

/// Swift → page.
enum NoteEditorCommand: Sendable {
    /// The same `noteID` keeps the caret and Undo (only what differs is replaced); another note starts fresh.
    /// `version`: the Core version the text derives from (the page's `baseVersion` for what is typed on it).
    case setDocument(noteID: String, markdown: String, version: Int = 0)
    case setTheme(NoteEditorTheme)
    case setNotes([NoteEditorNote])
    /// The caret where a note is written (its empty title, else its first empty line).
    case focus
    /// Rename: the title's words, selected to type over.
    case selectTitle
    /// The Outline: the `nth` (from 0) heading with these words, scrolled to and flashed once.
    case jumpToHeading(text: String, nth: Int)
    case undo
    case redo
    /// History: a version read-only, its added and removed lines (from 0) marked.
    case showDiff(markdown: String, added: [Int], removed: [Int])
    case clearDiff
    /// Answers at once with the Markdown as it is now, typing not yet sent included.
    case getMarkdown

    @MainActor var json: String {
        let object: [String: Any] =
            switch self {
            case .setDocument(let id, let md, let version):
                ["type": "setDocument", "noteId": id, "markdown": md, "version": version]
            case .setTheme(let t):
                [
                    "type": "setTheme", "tokens": t.tokens, "night": t.night, "fontSize": Double(t.fontSize),
                    "spellCheck": t.spellCheck,
                ]
            case .setNotes(let notes):
                [
                    "type": "setNotes",
                    "notes": notes.map { ["title": $0.title, "folder": $0.folder as Any? ?? NSNull()] },
                ]
            case .focus: ["type": "focus"]
            case .selectTitle: ["type": "selectTitle"]
            case .jumpToHeading(let text, let nth): ["type": "jumpToHeading", "text": text, "nth": nth]
            case .undo: ["type": "undo"]
            case .redo: ["type": "redo"]
            case .showDiff(let md, let added, let removed):
                ["type": "showDiff", "markdown": md, "added": added, "removed": removed]
            case .clearDiff: ["type": "clearDiff"]
            case .getMarkdown: ["type": "getMarkdown"]
            }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
