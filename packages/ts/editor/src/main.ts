// The page the Mac app hosts in a WKWebView: one editor, reused for every note (the app swaps documents, not pages).
// Notion-style: the title, blocks with gutter handles, the / menu, the selection toolbar and the pickers.
import { Editor } from '@tiptap/core'
import { EditorState, Plugin, PluginKey, TextSelection, type Selection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { Fragment, Slice, type Node as PMNode } from '@tiptap/pm/model'
import { undoDepth, redoDepth } from '@tiptap/pm/history'
import { extensions, paintNoteLink } from './extensions'
import { canonicalMarkdown, parseMarkdown, serializeMarkdown, type Note } from './markdown'
import { post, protocolVersion, type FromSwift } from './bridge'
import { hooks } from './hooks'
import { SlashMenu } from './slash'
import { Gutter } from './gutter'
import { SelectionToolbar } from './toolbar'
import { Pickers } from './pickers'
import { DiffView } from './diff'
import { duplicate, unitAt } from './blocks'
import './editor.css'

const external = 'lore-external'
const column = document.getElementById('column')!

const editor: Editor = new Editor({
  element: document.getElementById('editor')!,
  extensions: extensions(),
  editorProps: {
    attributes: { class: 'doc', spellcheck: 'true' },
    // Plain-text paste is Markdown: `# x` pasted from anywhere becomes a heading. ⇧⌥⌘V (plain) stays text.
    clipboardTextParser: (text, _context, plain): Slice => {
      const { schema } = editor
      if (!plain) {
        const doc = parseMarkdown(schema, text).doc
        // The pasted text's own `# ` line is a heading here, not a second title.
        const blocks: PMNode[] = []
        doc.forEach((b) =>
          blocks.push(b.type.name === 'title' ? schema.nodes.heading.create({ level: 1 }, b.content) : b),
        )
        const content = blocks[0]?.type.name === 'heading' && !blocks[0].content.size ? blocks.slice(1) : blocks
        return Slice.maxOpen(Fragment.from(content))
      }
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

function flush() {
  clearTimeout(timer)
  timer = undefined
  // Never mid-word in an input method (Japanese, Chinese): the composing text isn't the note yet (audit L-21).
  if (editor.view.composing) {
    timer = setTimeout(flush, 250)
    return
  }
  const markdown = current()
  if (markdown === synced) return
  synced = markdown
  post({ type: 'changed', noteId, markdown, version })
}

function changed() {
  version++
  clearTimeout(timer)
  timer = setTimeout(flush, 250)
}

function setDocument(id: string, markdown: string) {
  if (diff.showing) diff.clear()
  if (id === noteId) {
    if (markdown === synced) return
    if (markdown === current()) {
      synced = markdown
      return
    }
    // Typing here that Swift hasn't had yet goes first: Core merges it with the change from elsewhere
    // (base_version), and the merged text comes back here once nothing is pending. Nothing typed is replaced.
    if (timer) return flush()
    // The same note changed elsewhere: replace only what differs, so the caret and Undo stay.
    const next = parseMarkdown(editor.schema, markdown, note.origins)
    const doc = editor.state.doc
    const start = doc.content.findDiffStart(next.doc.content)
    if (start != null) {
      let { a: endA, b: endB } = doc.content.findDiffEnd(next.doc.content)!
      const overlap = start - Math.min(endA, endB)
      if (overlap > 0) {
        endA += overlap
        endB += overlap
      }
      const tr = editor.state.tr.replace(start, endA, next.doc.slice(start, endB))
      editor.view.dispatch(tr.setMeta('addToHistory', false).setMeta(external, true))
    }
    note = { ...next, doc: editor.state.doc, origins: note.origins }
  } else {
    if (timer) flush()
    note = parseMarkdown(editor.schema, markdown)
    noteId = id
    version = 0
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
  synced = markdown
  reportState()
}

editor.on('transaction', ({ transaction }) => {
  if (transaction.docChanged && !transaction.getMeta(external) && !diff.showing) changed()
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

function insert(markdown?: string, text?: string) {
  const { state } = editor
  if (text != null) editor.view.dispatch(state.tr.insertText(text))
  else if (markdown != null) {
    const doc = parseMarkdown(editor.schema, markdown).doc
    const blocks = childrenOf(doc.content).filter((b) => b.type.name !== 'title' || b.content.size)
    editor.view.dispatch(state.tr.replaceSelection(Slice.maxOpen(Fragment.from(blocks))).scrollIntoView())
  }
}

function receive(json: string): unknown {
  const m = JSON.parse(json) as FromSwift
  switch (m.type) {
    case 'setDocument':
      return setDocument(m.noteId, m.markdown)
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
      const sel: Selection = m.at === 'end' ? TextSelection.atEnd(editor.state.doc) : m.at === 'start' ? TextSelection.atStart(editor.state.doc) : writingPlace(editor.state.doc)
      editor.view.dispatch(editor.state.tr.setSelection(sel).scrollIntoView())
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
    case 'insert':
      return insert(m.markdown, m.text)
    case 'undo':
      return editor.commands.undo()
    case 'showDiff':
      if (timer) flush()
      gutter.hide()
      return diff.show(m.markdown, m.added, m.removed)
    case 'clearDiff':
      return diff.clear()
    case 'getMarkdown':
      return current()
  }
}

// `ui` is for tests: the page's parts, driven as a person would.
Object.assign(window, { lore: { receive, editor, ui: { gutter, slash, toolbar, pickers } } })
post({ type: 'ready', protocol: protocolVersion, loadMs: Math.round(performance.now()) })
