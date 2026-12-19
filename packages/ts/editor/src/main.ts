// The page the Mac app hosts in a WKWebView: one editor, reused for every note (the app swaps documents, not pages).
import { Editor } from '@tiptap/core'
import { EditorState, TextSelection } from '@tiptap/pm/state'
import { Fragment, Slice, type Node as PMNode } from '@tiptap/pm/model'
import { undoDepth, redoDepth } from '@tiptap/pm/history'
import { extensions } from './extensions'
import { canonicalMarkdown, parseMarkdown, serializeMarkdown, type Note } from './markdown'
import { post, protocolVersion, type FromSwift } from './bridge'
import './editor.css'

const external = 'lore-external'
const element = document.getElementById('editor')!

const editor: Editor = new Editor({
  element,
  extensions: extensions(),
  editorProps: {
    attributes: { class: 'doc', spellcheck: 'true' },
    // Plain-text paste is Markdown: `# x` pasted from anywhere becomes a heading. ⇧⌥⌘V (plain) stays text.
    clipboardTextParser: (text, _context, plain): Slice => {
      const { schema } = editor
      if (!plain) return Slice.maxOpen(parseMarkdown(schema, text).doc.content)
      const lines = text.split(/\r?\n/).map((l) => schema.nodes.paragraph.create(null, l ? schema.text(l) : null))
      return Slice.maxOpen(Fragment.from(lines))
    },
    // And copying puts Markdown on the clipboard as plain text, beside WebKit's rich HTML.
    clipboardTextSerializer: (slice) => {
      try {
        const first = slice.content.firstChild
        const blocks = first?.isInline ? editor.schema.nodes.paragraph.create(null, slice.content).content : slice.content
        return canonicalMarkdown(editor.schema.topNodeType.create(null, blocks)).replace(/\n$/, '')
      } catch {
        return slice.content.textBetween(0, slice.content.size, '\n\n')
      }
    },
    handleClickOn: (_view, _pos, node, _nodePos, event) => {
      if (node.type.name === 'noteLink') {
        post({ type: 'openNote', title: node.attrs.title })
        return true
      }
      const link = (event.target as HTMLElement).closest('a[href]')
      if (link && event.metaKey) {
        post({ type: 'openURL', href: link.getAttribute('href')! })
        return true
      }
      return false
    },
    handleKeyDown: (_view, event) => linkMenu.key(event),
  },
})

// --- the note --------------------------------------------------------------------------------------------------

let noteId = ''
let note: Note = parseMarkdown(editor.schema, '')
let version = 0
/** The Markdown Swift has (set or sent): an echo of it is no change. */
let synced = ''
let timer: ReturnType<typeof setTimeout> | undefined

const current = () => serializeMarkdown({ ...note, doc: editor.state.doc })

function flush() {
  clearTimeout(timer)
  timer = undefined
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
  if (id === noteId) {
    if (markdown === synced || markdown === current()) return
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
    editor.view.updateState(
      EditorState.create({ doc: note.doc, plugins: editor.state.plugins, selection: undefined }),
    )
  }
  synced = markdown
  reportState()
}

editor.on('transaction', ({ transaction }) => {
  if (transaction.docChanged && !transaction.getMeta(external)) changed()
  linkMenu.update()
  reportState()
})
editor.on('focus', () => post({ type: 'focus', focused: true }))
editor.on('blur', () => {
  if (timer) flush()
  post({ type: 'focus', focused: false })
})

let stateFrame = 0
function reportState() {
  cancelAnimationFrame(stateFrame)
  stateFrame = requestAnimationFrame(() => {
    const { from, to, empty, $from } = editor.state.selection
    post({
      type: 'state',
      from,
      to,
      empty,
      marks: (editor.state.storedMarks ?? $from.marks()).map((m) => m.type.name),
      block: $from.parent.type.name + ($from.parent.attrs.level ? $from.parent.attrs.level : ''),
      canUndo: undoDepth(editor.state) > 0,
      canRedo: redoDepth(editor.state) > 0,
    })
  })
}

new ResizeObserver(() => post({ type: 'height', height: Math.ceil(element.getBoundingClientRect().height) })).observe(
  element,
)

// --- `[[` note-link menu ---------------------------------------------------------------------------------------

const linkMenu = (() => {
  const box = document.createElement('div')
  box.className = 'link-menu'
  box.hidden = true
  document.body.append(box)
  let query: { id: number; from: number; to: number } | null = null
  let titles: string[] = []
  let active = 0
  let ids = 0

  function pick(title: string) {
    if (!query) return
    const node = editor.schema.nodes.noteLink.create({ title })
    editor.view.dispatch(editor.state.tr.replaceWith(query.from, query.to, node))
    close()
    editor.view.focus()
  }
  function close() {
    query = null
    box.hidden = true
  }
  function render() {
    box.replaceChildren(
      ...titles.map((t, i) => {
        const b = document.createElement('button')
        b.textContent = t
        b.className = i === active ? 'active' : ''
        b.onmousedown = (e) => {
          e.preventDefault()
          pick(t)
        }
        return b
      }),
    )
    box.hidden = !titles.length
    if (query && titles.length) {
      const at = editor.view.coordsAtPos(query.from)
      box.style.left = `${at.left}px`
      box.style.top = `${at.bottom + 4}px`
    }
  }
  return {
    update() {
      const { $from, empty } = editor.state.selection
      const before = empty ? $from.parent.textBetween(Math.max(0, $from.parentOffset - 80), $from.parentOffset, '', '￼') : ''
      const m = /\[\[([^[\]\n￼]*)$/.exec(before)
      if (!m) return close()
      const from = $from.pos - m[0].length
      if (query && query.from === from && query.to === $from.pos) return
      query = { id: ++ids, from, to: $from.pos }
      post({ type: 'linkQuery', id: query.id, query: m[1] })
    },
    answer(id: number, list: string[]) {
      if (query?.id !== id) return
      titles = list
      active = 0
      render()
    },
    key(event: KeyboardEvent): boolean {
      if (!query || box.hidden) return false
      if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
        active = (active + (event.key === 'ArrowDown' ? 1 : titles.length - 1)) % titles.length
        render()
        return true
      }
      if (event.key === 'Enter' || event.key === 'Tab') {
        pick(titles[active])
        return true
      }
      if (event.key === 'Escape') {
        close()
        return true
      }
      return false
    },
  }
})()

// --- Swift -> page ---------------------------------------------------------------------------------------------

function insert(markdown?: string, text?: string) {
  const { state } = editor
  if (text != null) editor.view.dispatch(state.tr.insertText(text))
  else if (markdown != null) {
    const doc: PMNode = parseMarkdown(editor.schema, markdown).doc
    editor.view.dispatch(state.tr.replaceSelection(Slice.maxOpen(doc.content)).scrollIntoView())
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
      root.style.setProperty('--font-size', `${m.fontSize}px`)
      root.dataset.theme = m.night ? 'night' : 'day'
      return
    }
    case 'focus': {
      const at = m.at === 'end' ? TextSelection.atEnd(editor.state.doc) : TextSelection.atStart(editor.state.doc)
      if (m.at) editor.view.dispatch(editor.state.tr.setSelection(at))
      return editor.view.focus()
    }
    case 'insert':
      return insert(m.markdown, m.text)
    case 'linkCandidates':
      return linkMenu.answer(m.id, m.titles)
    case 'getMarkdown':
      return current()
  }
}

Object.assign(window, { lore: { receive, editor } })
post({ type: 'ready', protocol: protocolVersion, loadMs: Math.round(performance.now()) })
