// The editor's schema: TipTap's blocks plus Lore's own (callout, note link, colour, raw Markdown). Shared by the page
// (main.ts) and the serializer tests, so both run on the very same schema.
import { Extension, InputRule, Mark, Node, mergeAttributes, type AnyExtension } from '@tiptap/core'
import StarterKit from '@tiptap/starter-kit'
import { TaskItem, TaskList } from '@tiptap/extension-list'
import { TableKit } from '@tiptap/extension-table'
import { Details, DetailsContent, DetailsSummary } from '@tiptap/extension-details'
import Image from '@tiptap/extension-image'

/** `> [!note]` — a quote with a kind (note, tip, important, warning, caution, or any word). */
export const Callout = Node.create({
  name: 'callout',
  group: 'block',
  content: 'block+',
  defining: true,
  addAttributes() {
    return { kind: { default: 'note', parseHTML: (el) => el.getAttribute('data-callout') ?? 'note' } }
  },
  parseHTML: () => [{ tag: 'div[data-callout]' }],
  renderHTML: ({ node, HTMLAttributes }) => [
    'div',
    mergeAttributes(HTMLAttributes, { 'data-callout': node.attrs.kind, class: 'callout' }),
    0,
  ],
})

/** `[[Title]]` — a link to another note, one atom the caret steps over. */
export const NoteLink = Node.create({
  name: 'noteLink',
  group: 'inline',
  inline: true,
  atom: true,
  selectable: true,
  addAttributes() {
    return { title: { default: '', parseHTML: (el) => el.getAttribute('data-note-link') ?? '' } }
  },
  parseHTML: () => [{ tag: 'a[data-note-link]' }],
  renderHTML: ({ node }) => ['a', { 'data-note-link': node.attrs.title, class: 'note-link' }, node.attrs.title],
  renderText: ({ node }) => `[[${node.attrs.title}]]`,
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

/** Text colour by name (`gray`, `red`, … — themed in CSS), stored as `<span data-color="red">`. */
export const TextColor = Mark.create({
  name: 'textColor',
  // Outside bold and italic (so `<span>` wraps `*…*` as written), inside a link.
  priority: 200,
  addAttributes() {
    return { color: { default: 'gray', parseHTML: (el) => el.getAttribute('data-color') ?? 'gray' } }
  },
  parseHTML: () => [{ tag: 'span[data-color]' }],
  renderHTML: ({ mark }) => ['span', { 'data-color': mark.attrs.color }, 0],
})

/** Markdown the editor has no block for (raw HTML, say): kept byte for byte and shown as its source. */
export const RawBlock = Node.create({
  name: 'rawBlock',
  group: 'block',
  atom: true,
  code: true,
  addAttributes() {
    return { source: { default: '' } }
  },
  parseHTML: () => [{ tag: 'pre[data-raw]', getAttrs: (el) => ({ source: el.textContent ?? '' }) }],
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
  parseHTML: () => [{ tag: 'code[data-raw]', getAttrs: (el) => ({ source: el.textContent ?? '' }) }],
  renderHTML: ({ node }) => ['code', { 'data-raw': '', class: 'raw' }, node.attrs.source],
})

/** Lists remember whether Markdown wrote them tight (no blank lines between items). New lists are tight. */
const ListTightness = Extension.create({
  name: 'listTightness',
  addGlobalAttributes: () => [
    {
      types: ['bulletList', 'orderedList', 'taskList'],
      attributes: { tight: { default: true, rendered: false, keepOnSplit: true } },
    },
  ],
})

/** Tab and ⇧Tab never leave the page: in a list they indent (the list items' own keys run first), elsewhere nothing. */
const KeepTab = Extension.create({
  name: 'keepTab',
  priority: 50,
  addKeyboardShortcuts: () => ({ Tab: () => true, 'Shift-Tab': () => true }),
})

export function extensions(): AnyExtension[] {
  return [
    StarterKit.configure({
      // No Markdown for underline: ⌘U would make text the file can't keep.
      underline: false,
      link: { openOnClick: false, autolink: true },
    }),
    TaskList,
    TaskItem.configure({ nested: true }),
    TableKit.configure({ table: { resizable: false } }),
    Details.configure({ persist: false }),
    DetailsSummary,
    DetailsContent,
    Image.configure({ inline: true, allowBase64: true }),
    Callout,
    NoteLink,
    TextColor,
    RawBlock,
    RawInline,
    ListTightness,
    KeepTab,
  ]
}
