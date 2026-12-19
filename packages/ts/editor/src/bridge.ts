// The message protocol between the page and the Mac app. Mirrors `NoteEditorBridge.swift`: change both together, and
// bump `protocolVersion` when a message changes shape.
export const protocolVersion = 1

/** Page -> Swift, through `window.webkit.messageHandlers.lore`. */
export type ToSwift =
  | { type: 'ready'; protocol: number; loadMs: number }
  /** Debounced. `version` counts edits since the note was set, so Swift can drop a stale save. */
  | { type: 'changed'; noteId: string; markdown: string; version: number }
  | {
      type: 'state'
      from: number
      to: number
      empty: boolean
      marks: string[]
      block: string
      canUndo: boolean
      canRedo: boolean
    }
  | { type: 'openNote'; title: string }
  | { type: 'openURL'; href: string }
  /** The person typed `[[query`: Swift answers with `linkCandidates` and the same id. */
  | { type: 'linkQuery'; id: number; query: string }
  | { type: 'height'; height: number }
  | { type: 'focus'; focused: boolean }

/** Swift -> page, through `window.lore.receive(json)`. */
export type FromSwift =
  /** The same `noteId` keeps the caret and Undo; another note starts fresh. */
  | { type: 'setDocument'; noteId: string; markdown: string }
  /** CSS custom properties (`--ink`, `--accent`, …), the scheme and the body size in points. */
  | { type: 'setTheme'; tokens: Record<string, string>; night: boolean; fontSize: number }
  | { type: 'focus'; at?: 'start' | 'end' }
  | { type: 'insert'; markdown?: string; text?: string }
  | { type: 'linkCandidates'; id: number; titles: string[] }
  /** Answers at once with the Markdown as it is now, pending edits included. */
  | { type: 'getMarkdown' }

interface WebKitWindow {
  webkit?: { messageHandlers?: { lore?: { postMessage(m: unknown): void } } }
}

export function post(message: ToSwift) {
  ;(window as unknown as WebKitWindow).webkit?.messageHandlers?.lore?.postMessage(message)
}
