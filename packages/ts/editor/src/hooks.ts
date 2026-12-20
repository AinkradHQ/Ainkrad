// What the block views ask of the page around them (pickers, the bridge), filled in by main.ts. Kept apart so the
// schema stays importable without a page (the serializer tests run in Node).

/** A note the page can link to (from the app's `setNotes`): `[[` and the toolbar's Link search these. */
export interface NoteRef {
  title: string
  folder: string | null
}

export const hooks = {
  /** Every note's title the app knows, lowercased, for solid vs missing note links. Empty: every link is solid. */
  notes: new Map<string, NoteRef>(),
  openEmoji: (_pos: number, _anchor: HTMLElement) => {},
  openLanguage: (_pos: number, _anchor: HTMLElement) => {},
  copy: (_text: string, _toast: string) => {},
  toast: (_text: string, _undo: boolean) => {},
  embedImage: (_pos: number, _url: string) => {},
  /** Upload, chosen or dropped: Core keeps no attachments yet, so the page says so. */
  uploadImage: () => {},
}
