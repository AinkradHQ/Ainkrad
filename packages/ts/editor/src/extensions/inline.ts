import { InputRule, Mark, Node } from '@tiptap/core'
import { Decoration } from '@tiptap/pm/view'
import { blockDecorations } from './decorations'
import { houseColor } from '../catalog'
import { hooks } from '../hooks'
import { el, icon } from '../icons'

// --- inline --------------------------------------------------------------------------------------------------------

/** `[[Title]]` — a chip that opens the note; dimmed and outlined when no note has that title. */
export const NoteLink = Node.create({
  name: 'noteLink',
  group: 'inline',
  inline: true,
  atom: true,
  selectable: true,
  addAttributes() {
    return { title: { default: '', parseHTML: (e) => e.getAttribute('data-note-link') ?? '' } }
  },
  parseHTML: () => [{ tag: 'a[data-note-link]' }, { tag: 'span[data-note-link]' }],
  renderHTML: ({ node }) => ['a', { 'data-note-link': node.attrs.title }, node.attrs.title],
  renderText: ({ node }) => `[[${node.attrs.title}]]`,
  addNodeView() {
    return ({ node }) => {
      const dom = el('span', 'pchip')
      dom.contentEditable = 'false'
      dom.dataset.noteLink = node.attrs.title
      paintNoteLink(dom)
      return { dom, ignoreMutation: () => true }
    }
  },
  // A link alone on its line is the block: a full-width row with the folder and an open glyph.
  addProseMirrorPlugins: () => [
    blockDecorations('linkRows', (n, pos) =>
      n.type.name === 'paragraph' && n.childCount === 1 && n.firstChild!.type.name === 'noteLink'
        ? Decoration.node(pos, pos + n.nodeSize, { class: 'linkrow' })
        : null,
    ),
  ],
  addInputRules() {
    return [
      new InputRule({
        find: /\[\[([^[\]\n]+)\]\]$/,
        handler: ({ state, range, match }) => {
          state.tr.replaceWith(range.from, range.to, this.type.create({ title: match[1].trim() }))
        },
      }),
    ]
  },
})

/** Draws a chip from its title and what the app knows: solid (note icon, folder for a link row) or missing. */
export function paintNoteLink(dom: HTMLElement) {
  const title = dom.dataset.noteLink ?? ''
  const info = hooks.notes.get(title.toLowerCase())
  const missing = hooks.notes.size > 0 && !info
  dom.classList.toggle('miss', missing)
  dom.title = missing ? `No note called “${title}” yet: click to create it` : `Open ${title}`
  dom.innerHTML = `${icon(missing ? 'plus' : 'note')}<b></b><span class="k"></span>${icon('open')}`
  dom.querySelector('b')!.textContent = title
  dom.querySelector('.k')!.textContent = info?.folder ?? ''
}

const colourMark = (name: string, attr: string, priority: number) =>
  Mark.create({
    name,
    // Text colour outside bold and italic (so `<span>` wraps `*…*` as written), inside a link.
    priority,
    // A house colour name, whatever came in (pasted HTML, a mark set by hand): never markup.
    addAttributes() {
      return { color: { default: 'grey', parseHTML: (e) => houseColor(e.getAttribute(attr)) } }
    },
    parseHTML: () => [{ tag: `span[${attr}]` }],
    renderHTML: ({ mark }) => ['span', { [attr]: houseColor(mark.attrs.color) }, 0],
  })

/** Text colour by name, stored as `<span data-color="green">`. */
export const TextColor = colourMark('textColor', 'data-color', 200)
/** A highlight behind the text, stored as `<span data-bg="amber">`. */
export const BgColor = colourMark('bgColor', 'data-bg', 210)

/** Markdown the editor has no block for (raw HTML, say): kept byte for byte and shown as its source. */
export const RawBlock = Node.create({
  name: 'rawBlock',
  group: 'block',
  atom: true,
  code: true,
  addAttributes() {
    return { source: { default: '' } }
  },
  parseHTML: () => [{ tag: 'pre[data-raw]', getAttrs: (e) => ({ source: e.textContent ?? '' }) }],
  renderHTML: ({ node }) => ['pre', { 'data-raw': '', class: 'raw' }, node.attrs.source],
})

/** Inline HTML the editor doesn't know, kept as is. */
export const RawInline = Node.create({
  name: 'rawInline',
  group: 'inline',
  inline: true,
  atom: true,
  addAttributes() {
    return { source: { default: '' } }
  },
  parseHTML: () => [{ tag: 'code[data-raw]', getAttrs: (e) => ({ source: e.textContent ?? '' }) }],
  renderHTML: ({ node }) => ['code', { 'data-raw': '', class: 'raw' }, node.attrs.source],
})
