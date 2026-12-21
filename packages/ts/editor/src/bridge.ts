// The message protocol between the page and the Mac app. Mirrors `NoteEditorBridge.swift`: change both together, and
// bump `protocolVersion` when a message changes shape.
import type { NoteRef } from './hooks'

export const protocolVersion = 4

/** Page -> Swift, through `window.webkit.messageHandlers.lore`. */
export type ToSwift =
  | { type: 'ready'; protocol: number; loadMs: number }
  /** Debounced. `version` counts edits since the note was set, so Swift can drop a stale save. `baseVersion` is the
   *  note's version in Core that this text derives from: the save's base_version, so Core's three-way merge sees
   *  exactly what this Mac started from (and flags an overlap with a change it didn't take in). */
  | { type: 'changed'; noteId: string; markdown: string; version: number; baseVersion: number }
  | { type: 'state'; canUndo: boolean; canRedo: boolean }
  | { type: 'openNote'; title: string }
  | { type: 'createNote'; title: string }
  | { type: 'openURL'; href: string }
  /** Text for the clipboard (a code block's Copy, Copy Link to Block). */
  | { type: 'copy'; text: string; toast: string }
  /** A word for the app's toast; `undo` offers Undo, which comes back as the `undo` command. */
  | { type: 'toast'; text: string; undo: boolean }
  | { type: 'focus'; focused: boolean }
  /** `holding`: the page started its pause with typing not sent yet (true), or the pause ended with nothing new to
   *  send (false); `changed` ends it too. The app asks for the Markdown on quit only while the page holds typing. */
  | { type: 'typing'; holding: boolean }

/** Swift -> page, through `window.lore.receive(json)`. */
export type FromSwift =
  /** The same `noteId` keeps the caret and Undo; another note starts fresh. `version` is that text's version in Core. */
  | { type: 'setDocument'; noteId: string; markdown: string; version: number }
  /** CSS custom properties (`--ink`, `--well`, …), the scheme, the body size in points and spell checking. */
  | { type: 'setTheme'; tokens: Record<string, string>; night: boolean; fontSize: number; spellCheck: boolean }
  | { type: 'setNotes'; notes: NoteRef[] }
  /** The caret where a note is written: its empty title, else its first empty line, else its end. */
  | { type: 'focus' }
  /** Rename: the title's words, selected to type over. */
  | { type: 'selectTitle' }
  /** The Outline: scroll to the `nth` (from 0) heading with these words, and flash it once. */
  | { type: 'jumpToHeading'; text: string; nth: number }
  /** Edit ▸ Undo and Redo, and a toast's Undo. */
  | { type: 'undo' }
  | { type: 'redo' }
  /** History: a version read-only, its added and removed lines (from 0, front-matter included) marked. */
  | { type: 'showDiff'; markdown: string; added: number[]; removed: number[] }
  | { type: 'clearDiff' }
  /** Answers at once with the Markdown as it is now, pending edits included (the app asks on quit). */
  | { type: 'getMarkdown' }

type Fields = Record<string, unknown>
const str = (v: unknown) => typeof v === 'string'
const num = (v: unknown) => typeof v === 'number' && Number.isFinite(v)
const lines = (v: unknown) => Array.isArray(v) && v.every((n) => Number.isInteger(n) && n >= 0)

/** What each message must hold, by its type. */
const shapes: Record<FromSwift['type'], (m: Fields) => boolean> = {
  setDocument: (m) => str(m.noteId) && str(m.markdown) && Number.isInteger(m.version) && (m.version as number) >= 0,
  setTheme: (m) =>
    !!m.tokens &&
    typeof m.tokens === 'object' &&
    Object.values(m.tokens as object).every(str) &&
    typeof m.night === 'boolean' &&
    num(m.fontSize) &&
    typeof m.spellCheck === 'boolean',
  setNotes: (m) =>
    Array.isArray(m.notes) &&
    m.notes.every((n: Fields) => !!n && str(n.title) && (n.folder === null || str(n.folder))),
  focus: () => true,
  selectTitle: () => true,
  jumpToHeading: (m) => str(m.text) && Number.isInteger(m.nth),
  undo: () => true,
  redo: () => true,
  showDiff: (m) => str(m.markdown) && lines(m.added) && lines(m.removed),
  clearDiff: () => true,
  getMarkdown: () => true,
}

/** A message from Swift, checked against its type's shape; nil for anything else (unknown, malformed, not JSON). */
export function readMessage(json: string): FromSwift | null {
  let m: unknown
  try {
    m = JSON.parse(json)
  } catch {
    return null
  }
  if (!m || typeof m !== 'object') return null
  const type = (m as Fields).type
  const shape = typeof type === 'string' && Object.hasOwn(shapes, type) ? shapes[type as FromSwift['type']] : null
  return shape?.(m as Fields) ? (m as FromSwift) : null
}

interface WebKitWindow {
  webkit?: { messageHandlers?: { lore?: { postMessage(m: unknown): void } } }
}

export function post(message: ToSwift) {
  ;(window as unknown as WebKitWindow).webkit?.messageHandlers?.lore?.postMessage(message)
}
