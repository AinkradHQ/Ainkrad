import AinkradUI
import AppKit
import Foundation

// The typed messages between Swift and the web note editor (`packages/ts/editor/src/bridge.ts`). Change both sides
// together, and bump `NoteEditorBridge.protocolVersion` with the page's `protocolVersion`.
enum NoteEditorBridge {
    static let protocolVersion = 1
    /// The script message handler's name: `window.webkit.messageHandlers.lore`.
    static let handlerName = "lore"
}

/// What the selection sits on, for a toolbar: the marks at the caret, the block's type (`heading2`, `taskItem`, …).
struct NoteEditorSelection: Equatable, Sendable, Decodable {
    var from: Int
    var to: Int
    var empty: Bool
    var marks: [String]
    var block: String
    var canUndo: Bool
    var canRedo: Bool
}

/// Page → Swift.
enum NoteEditorEvent: Equatable, Sendable {
    case ready(protocolVersion: Int, loadMs: Int)
    /// Debounced. `version` counts edits since the note was set, so a stale save can be dropped.
    case changed(noteID: String, markdown: String, version: Int)
    case selection(NoteEditorSelection)
    case openNote(title: String)
    case openURL(String)
    /// The person typed `[[query`: answer with `.linkCandidates(id:titles:)`.
    case linkQuery(id: Int, query: String)
    case height(CGFloat)
    case focus(Bool)

    private struct Wire: Decodable {
        var type: String
        var `protocol`: Int?
        var loadMs: Int?
        var noteId: String?
        var markdown: String?
        var version: Int?
        var title: String?
        var href: String?
        var id: Int?
        var query: String?
        var height: CGFloat?
        var focused: Bool?
    }

    /// Reads a `postMessage` body (a dictionary from WebKit). Nil for a message this build doesn't know.
    init?(body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let w = try? JSONDecoder().decode(Wire.self, from: data)
        else { return nil }
        switch w.type {
        case "ready": self = .ready(protocolVersion: w.protocol ?? 0, loadMs: w.loadMs ?? 0)
        case "changed":
            guard let id = w.noteId, let md = w.markdown else { return nil }
            self = .changed(noteID: id, markdown: md, version: w.version ?? 0)
        case "state":
            guard let s = try? JSONDecoder().decode(NoteEditorSelection.self, from: data) else { return nil }
            self = .selection(s)
        case "openNote": self = .openNote(title: w.title ?? "")
        case "openURL": self = .openURL(w.href ?? "")
        case "linkQuery": self = .linkQuery(id: w.id ?? 0, query: w.query ?? "")
        case "height": self = .height(w.height ?? 0)
        case "focus": self = .focus(w.focused ?? false)
        default: return nil
        }
    }
}

/// The app's look, as the page's CSS custom properties: resolved from AinkradUI's inks in the given appearance, so the
/// page and the native screens share one source.
struct NoteEditorTheme: Equatable, Sendable {
    var night: Bool
    var fontSize: CGFloat
    var accent: NSColor

    @MainActor var tokens: [String: String] {
        var out: [String: String] = [:]
        let inks: [(String, NSColor)] = [
            ("--ink", NSColor(GlassInk.primary)), ("--ink2", NSColor(GlassInk.secondary)),
            ("--ink3", NSColor(GlassInk.tertiary)), ("--well", NSColor(GlassInk.well)),
            ("--code", NSColor(GlassInk.stage)), ("--selection", NSColor(GlassInk.selection)),
            ("--track", NSColor(GlassInk.track)), ("--green", NSColor(GlassInk.green)),
            ("--amber", NSColor(GlassInk.amber)), ("--red", NSColor(GlassInk.red)), ("--accent", accent),
        ]
        NSAppearance(named: night ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            for (name, color) in inks { out[name] = Self.css(color) }
        }
        return out
    }

    static func css(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "transparent" }
        let rgb = [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        return "rgba(\(rgb[0]), \(rgb[1]), \(rgb[2]), \((c.alphaComponent * 1000).rounded() / 1000))"
    }
}

/// Swift → page.
enum NoteEditorCommand: Sendable {
    /// The same `noteID` keeps the caret and Undo (only what differs is replaced); another note starts fresh.
    case setDocument(noteID: String, markdown: String)
    case setTheme(NoteEditorTheme)
    case focus(atEnd: Bool?)
    case insertMarkdown(String)
    case insertText(String)
    case linkCandidates(id: Int, titles: [String])
    /// Answers at once with the Markdown as it is now, pending edits included.
    case getMarkdown

    @MainActor var json: String {
        let object: [String: Any] =
            switch self {
            case .setDocument(let id, let md): ["type": "setDocument", "noteId": id, "markdown": md]
            case .setTheme(let t):
                ["type": "setTheme", "tokens": t.tokens, "night": t.night, "fontSize": Double(t.fontSize)]
            case .focus(let atEnd):
                ["type": "focus", "at": atEnd.map { $0 ? "end" : "start" } ?? NSNull()]
            case .insertMarkdown(let md): ["type": "insert", "markdown": md]
            case .insertText(let text): ["type": "insert", "text": text]
            case .linkCandidates(let id, let titles): ["type": "linkCandidates", "id": id, "titles": titles]
            case .getMarkdown: ["type": "getMarkdown"]
            }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
