// The page the Mac app hosts in a WKWebView: one editor, reused for every note (the app swaps documents, not pages).
// Notion-style: the title, blocks with gutter handles, the / menu, the selection toolbar and the pickers.
import { Editor } from '@tiptap/core'
import { EditorState, Plugin, PluginKey, TextSelection, type Selection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { Fragment, Slice, type Node as PMNode } from '@tiptap/pm/model'
import { closeHistory, undoDepth, redoDepth } from '@tiptap/pm/history'
import { Mapping, ReplaceStep } from '@tiptap/pm/transform'
import { extensions, fields, paintNoteLink } from './extensions'
import {
  adoptOrigins,
  canonicalMarkdown,
  looksLikeMarkdown,
  markdownSlice,
  parseMarkdown,
  serializeMarkdown,
  type Note,
} from './markdown'
import { post, protocolVersion, readMessage } from './bridge'
import { hooks } from './hooks'
import { SlashMenu } from './slash'
import { Gutter } from './gutter'
import { SelectionToolbar } from './toolbar'
import { Pickers } from './pickers'
import { DiffView } from './diff'
import { duplicate, unitAt } from './blocks'
import './styles/base.css'
import './styles/blocks.css'
import './styles/menus.css'

const external = 'lore-external'
const column = document.getElementById('column')!

const editor: Editor = new Editor({
  element: document.getElementById('editor')!,
  extensions: extensions(),
  editorProps: {
    // A name VoiceOver reads for the editor, which had none (2026-12-25 walk).
    attributes: { class: 'doc', spellcheck: 'true', 'aria-label': 'Note' },
    // Copied from a browser or an editor, the clipboard carries HTML too, and ProseMirror took that: "# Title",
    // "- [ ]" and "[[Today]]" stayed plain text (2026-12-25 walk). Text that reads as Markdown wins over the HTML.
    handlePaste: (view, event) => {
      const text = event.clipboardData?.getData('text/plain') ?? ''
      const html = event.clipboardData?.getData('text/html') ?? ''
      // ⇧⌥⌘V pastes plain: the way ProseMirror reads it (Shift held, but not Shift-Insert), from its untyped input.
      const input = (view as unknown as { input: { shiftKey: boolean; lastKeyCode: number | null } }).input
      if (input.shiftKey && input.lastKeyCode !== 45) return false
      if (!html.trim() || !looksLikeMarkdown(text)) return false
      const tr = view.state.tr.replaceSelection(markdownSlice(view.state.schema, text)).scrollIntoView()
      view.dispatch(tr.setMeta('paste', true).setMeta('uiEvent', 'paste'))
      return true
    },
    // Plain-text paste is Markdown: `# x` pasted from anywhere becomes a heading. ⇧⌥⌘V (plain) stays text.
    clipboardTextParser: (text, _context, plain): Slice => {
      const { schema } = editor
      if (!plain) return markdownSlice(schema, text)
      const lines = text.split(/\r?\n/).map((l) => schema.nodes.paragraph.create(null, l ? schema.text(l) : null))
      return Slice.maxOpen(Fragment.from(lines))
    },
    // And copying puts Markdown on the clipboard as plain text, beside WebKit's rich HTML.
    clipboardTextSerializer: (slice) => {
      try {
        const first = slice.content.firstChild
        const blocks = first?.isInline ? editor.schema.nodes.paragraph.create(null, slice.content).content : slice.content
        const title = editor.schema.nodes.title.create()
        return canonicalMarkdown(editor.schema.topNodeType.create(null, [title, ...childrenOf(blocks)])).replace(/\n$/, '')
      } catch {
        return slice.content.textBetween(0, slice.content.size, '\n\n')
      }
    },
    handleClickOn: (_view, _pos, node, _nodePos, event) => {
      if (node.type.name === 'noteLink') {
        pickers.noteLink(node.attrs.title, (event.target as HTMLElement).closest('.pchip') ?? (event.target as HTMLElement))
        return true
      }
      const link = (event.target as HTMLElement).closest('a[href]')
      if (link && event.metaKey) {
        post({ type: 'openURL', href: link.getAttribute('href')! })
        return true
      }
      return false
    },
    handleKeyDown: (_view, event) => {
      if (gutter.key(event) || slash.key(event) || pickers.key(event) || toolbar.key(event)) return true
      if (event.metaKey && event.key === 'd') {
        const unit = unitAt(editor.state.doc, editor.state.selection.from)
        if (unit) duplicate(editor, unit)
        return true
      }
      return false
    },
  },
})

const childrenOf = (f: Fragment) => {
  const out: PMNode[] = []
  f.forEach((n) => out.push(n))
  return out
}

const slash = new SlashMenu(editor)
const gutter = new Gutter(editor, column, slash)
const toolbar = new SelectionToolbar(editor)
const pickers = new Pickers(editor, (m) => post(m))
const diff = new DiffView(editor)

hooks.openEmoji = (pos, anchor) => pickers.emoji(pos, anchor)
hooks.openLanguage = (pos, anchor) => pickers.language(pos, anchor)
hooks.copy = (text, toast) => post({ type: 'copy', text, toast })
hooks.toast = (text, undo) => post({ type: 'toast', text, undo })
hooks.embedImage = (pos, url) => editor.view.dispatch(editor.state.tr.setNodeAttribute(pos, 'src', url))
hooks.uploadImage = () =>
  post({ type: 'toast', text: 'Uploading images comes when Core keeps attachments. Embed a link for now.', undo: false })

// --- the note ----------------------------------------------------------------------------------------------------

let noteId = ''
let note: Note = parseMarkdown(editor.schema, '')
let version = 0
/** The Markdown Swift has (set or sent): an echo of it is no change. */
let synced = ''
let timer: ReturnType<typeof setTimeout> | undefined

const current = () => serializeMarkdown({ ...note, doc: diff.noteDoc })

/** Sends the note's Markdown if it changed. Mid-word in an input method (Japanese, Chinese) it waits (audit L-21),
 *  unless `now`: the note is leaving the page, and its words go with it. */
function flush(now = false) {
  clearTimeout(timer)
  timer = undefined
  if (editor.view.composing && !now) {
    timer = setTimeout(flush, 250)
    return
  }
  const markdown = current()
  synced = markdown
  base()
  if (markdown === lastSent) return post({ type: 'typing', holding: false })
  lastSent = markdown
  post({ type: 'changed', noteId, markdown, version, baseVersion })
}

/** The document Swift has now (set or sent), and this Mac's changes since: a change from elsewhere is made on that
 *  text, and is carried over the typing not sent yet. */
let baseDoc = editor.state.doc
/** The note's version in Core this page's text derives from (see `changed`'s `baseVersion`). */
let baseVersion = 0
let localMaps = new Mapping()
let lastSent = ''
function base() {
  baseDoc = editor.state.doc
  localMaps = new Mapping()
}

function changed() {
  version++
  if (!timer) post({ type: 'typing', holding: true })
  clearTimeout(timer)
  timer = setTimeout(flush, 250)
}

function setDocument(id: string, markdown: string, at: number) {
  if (diff.showing) diff.clear()
  if (id === noteId) {
    // The text the page has already, now at this version (this Mac's own save came back). Typing held since is typed
    // on that very text, so it derives from this version too: left on the old one, the next save reached Core as a
    // second writer, and a new note conflicted with itself (2027-01-01 walk).
    if (markdown === synced || markdown === current()) {
      synced = markdown
      baseVersion = at
      return
    }
    // The same note changed elsewhere, on the text Swift had: that change, made on `baseDoc`, is carried over this
    // Mac's typing not sent yet (nothing typed is replaced), so the caret and Undo stay. It never joins Undo (Undo
    // takes back only this Mac's typing) and closes the typing's Undo group.
    const next = parseMarkdown(editor.schema, markdown)
    const pending = !!timer
    const change = remoteStep(baseDoc, next.doc)
    const step = change?.map(localMaps)
    if (step === null || (change && pending && touchesLocal(change))) {
      // Both changed the same place: this Mac's words go now, still on the version they started from, so Core's
      // three-way merge (base_version) sees the overlap and asks, rather than one side overwriting the other.
      return flush(true)
    }
    if (step) {
      const tr = editor.state.tr
      if (!tr.maybeStep(step).failed)
        editor.view.dispatch(closeHistory(tr.setMeta('addToHistory', false).setMeta(external, true)))
    }
    // Every block now carries the source it has in the new text: the ones the page kept (equal content) included, or
    // the next save would write this Mac's old spelling back over the change made elsewhere (review 4).
    adoptOrigins(editor.state.doc, next, note.origins)
    note = { ...next, doc: editor.state.doc, origins: note.origins }
    synced = markdown
    // Taken in cleanly: the page's text now derives from this version.
    baseVersion = at
    base()
    // The merge (the other device's change and this Mac's typing) goes to Swift at once: what it saves next holds both.
    if (pending) {
      lastSent = markdown
      flush(true)
    }
    return reportState()
  } else {
    leaveNote()
    note = parseMarkdown(editor.schema, markdown)
    noteId = id
    version = 0
    baseVersion = at
    // A new state: this note's own Undo, the caret at the start.
    editor.view.updateState(EditorState.create({ doc: note.doc, plugins: editor.state.plugins }))
    window.scrollTo(0, 0)
    // Another note: no menu or picker of the last one stays open.
    slash.close()
    pickers.close()
    gutter.closeMenu()
    gutter.hide()
    toolbar.reset()
  }
  synced = lastSent = markdown
  base()
  reportState()
}

/** The change from `from` to `to`, as one replace step over the range that differs (none: no difference). */
function remoteStep(from: PMNode, to: PMNode): ReplaceStep | undefined {
  const start = from.content.findDiffStart(to.content)
  if (start == null) return undefined
  let { a: endA, b: endB } = from.content.findDiffEnd(to.content)!
  const overlap = start - Math.min(endA, endB)
  if (overlap > 0) {
    endA += overlap
    endB += overlap
  }
  return new ReplaceStep(start, endA, to.slice(start, endB))
}

/** Whether this Mac's unsent changes touch the range (on `baseDoc`) a change from elsewhere replaces: a side of it
 *  deleted, or text typed inside it. */
function touchesLocal(change: ReplaceStep): boolean {
  const from = localMaps.mapResult(change.from, 1)
  const to = localMaps.mapResult(change.to, -1)
  return from.deleted || to.deleted || to.pos - from.pos !== change.to - change.from
}

/** The page's note is going (another note, or a version of it on top): what was typed goes now, for this note, even
 *  mid-word in an input method, whose composition ends (a deferred send would go out under the next note's id). */
function leaveNote() {
  const composing = editor.view.composing
  if (timer || composing) flush(true)
  if (composing) (editor.view.dom as HTMLElement).blur()
}

editor.on('transaction', ({ transaction }) => {
  if (transaction.docChanged && !transaction.getMeta(external) && !diff.showing) {
    localMaps.appendMapping(transaction.mapping)
    changed()
  }
  slash.update()
  pickers.update()
  toolbar.update()
  reportState()
})
editor.on('focus', () => {
  toolbar.update()
  post({ type: 'focus', focused: true })
})
editor.on('blur', () => {
  if (timer) flush()
  slash.dismiss()
  // Leaving the page hides the toolbar, unless the focus went into one of its own pickers.
  setTimeout(() => !document.getElementById('pops')!.contains(document.activeElement) && toolbar.hide())
  post({ type: 'focus', focused: false })
})

let stateFrame = 0
function reportState() {
  cancelAnimationFrame(stateFrame)
  stateFrame = requestAnimationFrame(() =>
    post({ type: 'state', canUndo: undoDepth(editor.state) > 0, canRedo: redoDepth(editor.state) > 0 }),
  )
}

// A click under the last block writes on: a new empty block there, unless the last one already is.
document.getElementById('end')!.addEventListener('mousedown', (e) => {
  if (!editor.isEditable) return
  e.preventDefault()
  const doc = editor.state.doc
  const last = doc.lastChild!
  const tr = editor.state.tr
  if (!(last.type.name === 'paragraph' && !last.content.size)) tr.insert(doc.content.size, editor.schema.nodes.paragraph.create())
  tr.setSelection(TextSelection.atEnd(tr.doc))
  editor.view.dispatch(tr.scrollIntoView())
  editor.view.focus()
})

// --- Swift -> page -----------------------------------------------------------------------------------------------

/** Where a note is written: its empty title, else its first empty line, else its end. */
function writingPlace(doc: PMNode): Selection {
  if (!doc.firstChild!.content.size) return TextSelection.create(doc, 1)
  let at: number | null = null
  doc.descendants((n, pos) => {
    if (at != null) return false
    if (n.type.name === 'paragraph' && !n.content.size) at = pos + 1
    return n.isBlock && !n.isTextblock
  })
  return at != null ? TextSelection.create(doc, at) : TextSelection.atEnd(doc)
}

function jumpToHeading(text: string, nth: number) {
  let seen = 0
  let found = -1
  editor.state.doc.forEach((n, pos) => {
    if (found < 0 && (n.type.name === 'heading' || n.type.name === 'title') && n.textContent === text && seen++ === nth)
      found = pos
  })
  if (found < 0) return
  const dom = editor.view.nodeDOM(found) as HTMLElement | null
  if (!dom) return
  // One scroll, to 24 pt above the heading (a smooth scrollIntoView then a scrollBy cancelled the first, audit L-34).
  const still = window.matchMedia?.('(prefers-reduced-motion: reduce)').matches
  window.scrollTo({ top: dom.getBoundingClientRect().top + window.scrollY - 24, behavior: still ? 'auto' : 'smooth' })
  // The flash is a decoration: a class set on ProseMirror's own DOM went at its next redraw.
  editor.view.dispatch(editor.state.tr.setMeta(jumpKey, found))
  clearTimeout(jumpTimer)
  jumpTimer = setTimeout(() => editor.view.dispatch(editor.state.tr.setMeta(jumpKey, null)), 1300)
}

const jumpKey = new PluginKey<number | null>('jump')
let jumpTimer: ReturnType<typeof setTimeout> | undefined
editor.registerPlugin(
  new Plugin<number | null>({
    key: jumpKey,
    state: {
      init: () => null,
      apply: (tr, pos) => {
        const meta = tr.getMeta(jumpKey) as number | null | undefined
        if (meta !== undefined) return meta
        return pos == null ? null : tr.mapping.map(pos)
      },
    },
    props: {
      decorations: (state) => {
        const pos = jumpKey.getState(state)
        const node = pos == null ? null : state.doc.nodeAt(pos)
        return node ? DecorationSet.create(state.doc, [Decoration.node(pos!, pos! + node.nodeSize, { class: 'jump' })]) : null
      },
    },
  }),
)

function receive(json: string): unknown {
  const m = readMessage(json)
  if (!m) return console.warn('Lore editor: ignored a message it doesn’t know', json.slice(0, 200))
  switch (m.type) {
    case 'setDocument':
      return setDocument(m.noteId, m.markdown, m.version)
    case 'setTheme': {
      const root = document.documentElement
      for (const [k, v] of Object.entries(m.tokens)) if (k.startsWith('--')) root.style.setProperty(k, v)
      root.style.setProperty('--fs', `${m.fontSize}px`)
      root.dataset.theme = m.night ? 'night' : 'day'
      editor.view.dom.setAttribute('spellcheck', String(m.spellCheck))
      return
    }
    case 'setNotes':
      hooks.notes = new Map(m.notes.map((n) => [n.title.toLowerCase(), n]))
      document.querySelectorAll<HTMLElement>('.pchip').forEach(paintNoteLink)
      return
    case 'focus': {
      // A note from a template starts on its first field.
      const { doc } = editor.state
      const field = fields(doc)[0]
      const place = field ? TextSelection.create(doc, field.from, field.to) : writingPlace(doc)
      editor.view.dispatch(editor.state.tr.setSelection(place).scrollIntoView())
      return editor.view.focus()
    }
    case 'selectTitle': {
      const title = editor.state.doc.firstChild!
      editor.view.dispatch(editor.state.tr.setSelection(TextSelection.create(editor.state.doc, 1, 1 + title.content.size)))
      window.scrollTo(0, 0)
      return editor.view.focus()
    }
    case 'jumpToHeading':
      return jumpToHeading(m.text, m.nth)
    case 'undo':
      return editor.commands.undo()
    case 'redo':
      return editor.commands.redo()
    case 'showDiff':
      leaveNote()
      gutter.hide()
      return diff.show(m.markdown, m.added, m.removed)
    case 'clearDiff':
      return diff.clear()
    case 'getMarkdown':
      return current()
  }
}

Object.assign(window, { lore: { receive, editor } })
// The page's parts, for tests to drive as a person would; never in the app's build.
if (import.meta.env.MODE !== 'production') Object.assign((window as unknown as { lore: object }).lore, { ui: { gutter, slash, toolbar, pickers } })
post({ type: 'ready', protocol: protocolVersion, loadMs: Math.round(performance.now()) })
