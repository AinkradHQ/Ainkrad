// The message protocol between the page and the Mac app. Mirrors `NoteEditorBridge.swift`: change both together, and
// bump `protocolVersion` when a message changes shape.
export const protocolVersion = 2

/** Page -> Swift, through `window.webkit.messageHandlers.lore`. */
export type ToSwift =
  | { type: 'ready'; protocol: number; loadMs: number }
  /** Debounced. `version` counts edits since the note was set, so Swift can drop a stale save. */
  | { type: 'changed'; noteId: string; markdown: string; version: number }
  | { type: 'state'; canUndo: boolean; canRedo: boolean }
  | { type: 'openNote'; title: string }
  | { type: 'createNote'; title: string }
  | { type: 'openURL'; href: string }
  /** Text for the clipboard (a code block's Copy, Copy Link to Block). */
  | { type: 'copy'; text: string; toast: string }
  /** A word for the app's toast; `undo` offers Undo, which comes back as the `undo` command. */
  | { type: 'toast'; text: string; undo: boolean }
  | { type: 'focus'; focused: boolean }

/** A note the page can link to: `[[` and the toolbar's Link search them; a link to a title not here shows missing. */
export interface NoteRef {
  title: string
  folder: string | null
}

/** Swift -> page, through `window.lore.receive(json)`. */
export type FromSwift =
  /** The same `noteId` keeps the caret and Undo; another note starts fresh. */
  | { type: 'setDocument'; noteId: string; markdown: string }
  /** CSS custom properties (`--ink`, `--well`, …), the scheme, the body size in points and spell checking. */
  | { type: 'setTheme'; tokens: Record<string, string>; night: boolean; fontSize: number; spellCheck: boolean }
  | { type: 'setNotes'; notes: NoteRef[] }
  /** The caret: where a new note is written (the empty title, else the first empty line), or the end. */
  | { type: 'focus'; at?: 'start' | 'end' }
  /** Rename: the title's words, selected to type over. */
  | { type: 'selectTitle' }
  /** The Outline: scroll to the `nth` (from 0) heading with these words, and flash it once. */
  | { type: 'jumpToHeading'; text: string; nth: number }
  | { type: 'insert'; markdown?: string; text?: string }
  | { type: 'undo' }
  /** History: a version read-only, its added and removed lines (from 0, front-matter included) marked. */
  | { type: 'showDiff'; markdown: string; added: number[]; removed: number[] }
  | { type: 'clearDiff' }
  /** Answers at once with the Markdown as it is now, pending edits included. */
  | { type: 'getMarkdown' }

interface WebKitWindow {
  webkit?: { messageHandlers?: { lore?: { postMessage(m: unknown): void } } }
}

export function post(message: ToSwift) {
  ;(window as unknown as WebKitWindow).webkit?.messageHandlers?.lore?.postMessage(message)
}
