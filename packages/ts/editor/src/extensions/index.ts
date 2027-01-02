// The editor's schema: the title, TipTap's blocks, and Lore's own (toggle, callout, code with a language, divider,
// image, note link, colours, raw Markdown), with their views. Shared by the page (main.ts) and the serializer tests.
import { Extension, InputRule, Mark, Node, mergeAttributes, type AnyExtension } from '@tiptap/core'
import { Plugin, PluginKey, TextSelection, type EditorState } from '@tiptap/pm/state'
import type { Node as PMNode, NodeType } from '@tiptap/pm/model'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import StarterKit from '@tiptap/starter-kit'
import CodeBlock from '@tiptap/extension-code-block'
import { BulletList, TaskItem, TaskList } from '@tiptap/extension-list'
import { TableCell, TableHeader, TableKit } from '@tiptap/extension-table'
import { safeLink } from '../catalog'
import Image from '@tiptap/extension-image'
import { Placeholder } from '@tiptap/extensions'
import { Callout } from './callout'
import { blockDecorations } from './decorations'
import { Code, Divider } from './code'
import { ImageBlock } from './image'
import { BgColor, NoteLink, RawBlock, RawInline, TextColor } from './inline'
export { paintNoteLink } from './inline'
export { toggleKey } from './toggle'
import { Details, DetailsContent, DetailsSummary } from './toggle'

/** The note: its title, then at least one block. */
const Doc = Node.create({ name: 'doc', topNode: true, content: 'title block+' })

/** The first `# ` line, shown as the page's title. */
const Title = Node.create({
  name: 'title',
  content: 'inline*',
  defining: true,
  parseHTML: () => [{ tag: 'h1.title' }],
  renderHTML: () => ['h1', { class: 'title' }, 0],
  // "Untitled" whenever the title is empty, wherever the caret is (other blocks hint only under the caret).
  addProseMirrorPlugins: () => [
    new Plugin({
      props: {
        // And an empty note's one block hints at the / menu, wherever the caret is.
        decorations: (state) => {
          const doc = state.doc
          const title = doc.firstChild!
          const decos: Decoration[] = []
          if (!title.content.size)
            decos.push(Decoration.node(0, title.nodeSize, { class: 'is-empty', 'data-placeholder': 'Untitled' }))
          const first = doc.childCount === 2 ? doc.child(1) : null
          if (first?.type.name === 'paragraph' && !first.content.size)
            decos.push(
              Decoration.node(title.nodeSize, title.nodeSize + first.nodeSize, {
                class: 'is-empty',
                'data-placeholder': 'Type ‘/’ for commands',
              }),
            )
          return DecorationSet.create(doc, decos)
        },
      },
    }),
  ],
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

/** The spec's keys over TipTap's own (they ran first and swapped the lists, audit L-11): ⌘1–⌘3, ⇧⌘7 bullets,
 *  ⇧⌘8 numbers, ⇧⌘X strike; ⌫ in an empty heading or quote line makes it text first (audit L-35). */
const Keys = Extension.create({
  name: 'loreKeys',
  priority: 1000,
  addKeyboardShortcuts() {
    const c = () => this.editor.commands
    return {
      'Mod-1': () => c().setHeading({ level: 1 }),
      'Mod-2': () => c().setHeading({ level: 2 }),
      'Mod-3': () => c().setHeading({ level: 3 }),
      'Mod-Shift-7': () => c().toggleBulletList(),
      'Mod-Shift-8': () => c().toggleOrderedList(),
      'Mod-Shift-x': () => c().toggleStrike(),
      Backspace: ({ editor }) => {
        const { $from, empty } = editor.state.selection
        const block = $from.parent
        if (!empty || $from.parentOffset > 0 || block.content.size || block.type.name !== 'heading') return false
        return editor.commands.setParagraph()
      },
    }
  },
})

/** A marker typed at the start of a list item is about the item, never words in it: the next lines of typed Markdown
 *  kept a literal "- " and "- [ ]" inside the bullet, saved escaped (2027-01-01 walk). "- " makes a to-do a bullet
 *  where the list holds both, "[ ] " makes a bullet a to-do. ⌫ straight after keeps the typed words. */
const ItemMarkers = Extension.create({
  name: 'itemMarkers',
  priority: 1000,
  addInputRules() {
    const { nodes } = this.editor.schema
    type Becomes = { type: NodeType; attrs?: Record<string, unknown> } | null
    const rule = (find: RegExp, becomes: (list: string, item: PMNode, typed: string) => Becomes) =>
      new InputRule({
        find,
        handler: ({ state, range, match }) => {
          const $at = state.doc.resolve(range.from)
          const d = $at.depth
          if (d < 3 || $at.index(d - 1) !== 0) return null
          const item = $at.node(d - 1)
          if (item.type !== nodes.listItem && item.type !== nodes.taskItem) return null
          const to = becomes($at.node(d - 2).type.name, item, match[1] ?? '')
          if (!to) return null
          state.tr.delete(range.from, range.to).setNodeMarkup($at.before(d - 1), to.type, to.attrs)
        },
      })
    return [
      rule(/^[-*+]\s$/, (list, item) =>
        list === 'bulletList' ? { type: nodes.listItem } : list === 'taskList' ? item : null,
      ),
      rule(/^\d{1,3}[.)]\s$/, (list, item) => (list === 'orderedList' ? item : null)),
      rule(/^\[([ xX]?)\]\s$/, (list, _item, mark) =>
        list === 'orderedList' ? null : { type: nodes.taskItem, attrs: { checked: /x/i.test(mark) } },
      ),
    ]
  },
})

/** Where a template's `{{placeholder}}`s are, outside code blocks and inline code. */
export function fields(doc: PMNode): { from: number; to: number }[] {
  const out: { from: number; to: number }[] = []
  doc.descendants((node, pos) => {
    if (!node.isTextblock) return true
    if (node.type.spec.code) return false
    for (const m of node.textBetween(0, node.content.size, undefined, '\ufffc').matchAll(/\{\{[^{}\n]+\}\}/g)) {
      const from = pos + 1 + m.index
      const to = from + m[0].length
      if (!doc.rangeHasMark(from, to, doc.type.schema.marks.code)) out.push({ from, to })
    }
    return false
  })
  return out
}

/** A template's placeholders are fields: Tab and ⇧Tab select the next and the one before, and typing replaces it
 *  (2027-01-01 walk: they were plain braces to delete by hand). Tab keeps its own work in code and tables, and with
 *  the caret at the start of a list item, where it indents. */
const Fields = Extension.create({
  name: 'fields',
  priority: 1000,
  addKeyboardShortcuts() {
    const step = (back: boolean) => () => {
      const { from, to, empty, $from } = this.editor.state.selection
      if ($from.parent.type.spec.code) return false
      for (let d = $from.depth; d > 0; d--) {
        const name = $from.node(d).type.name
        if (name === 'table') return false
        if (empty && !$from.parentOffset && (name === 'listItem' || name === 'taskItem')) return false
      }
      const all = fields(this.editor.state.doc)
      if (!all.length) return false
      // Round again at either end.
      const next = back
        ? ([...all].reverse().find((f) => f.to <= from) ?? all.at(-1)!)
        : (all.find((f) => f.from >= to) ?? all[0])
      return this.editor.chain().setTextSelection(next).scrollIntoView().run()
    }
    return { Tab: step(false), 'Shift-Tab': step(true) }
  },
  addProseMirrorPlugins: () => [
    new Plugin({
      props: {
        decorations: (state) =>
          DecorationSet.create(
            state.doc,
            fields(state.doc).map((f) => Decoration.inline(f.from, f.to, { class: 'field' })),
          ),
      },
    }),
  ],
})

/** Tab never leaves the page: in a list it indents (the list items' own keys run first), in code it is a tab
 *  (audit L-39), elsewhere nothing. */
const KeepTab = Extension.create({
  name: 'keepTab',
  priority: 50,
  addKeyboardShortcuts: () => ({
    Tab: ({ editor }) => {
      if (editor.state.selection.$from.parent.type.name === 'codeBlock') editor.commands.insertContent('\t')
      return true
    },
    'Shift-Tab': () => true,
  }),
})

/** A list item takes the direction of its own words, so its marker sits on an Arabic line's start side (audit L-15).
 *  Worked out here, not by `dir=auto`: a to-do's hidden label ("Task item checkbox for …") starts in English and
 *  would win; and a `dir` on the paragraphs would hide their words from the item. Paragraphs find theirs in CSS. */
const rtl = /[\p{Script=Arabic}\p{Script=Hebrew}\p{Script=Syriac}\p{Script=Thaana}\p{Script=Nko}]/u
const firstStrongIsRTL = (text: string) => rtl.test(/\p{L}/u.exec(text)?.[0] ?? '')
const Direction = Extension.create({
  name: 'direction',
  addProseMirrorPlugins: () => [
    blockDecorations('direction', (node, pos) =>
      (node.type.name === 'listItem' || node.type.name === 'taskItem') && firstStrongIsRTL(node.textContent)
        ? Decoration.node(pos, pos + node.nodeSize, { dir: 'rtl' })
        : null,
    ),
  ],
})

/** A table cell's column alignment (`:---`, `---:`, `:---:`), drawn as its text alignment. */
function aligned(this: { parent?: () => Record<string, unknown> }) {
  return {
    ...this.parent?.(),
    align: {
      default: null,
      parseHTML: (e: HTMLElement) => e.style.textAlign || null,
      renderHTML: (a: { align: string | null }) => (a.align ? { style: `text-align: ${a.align}` } : {}),
    },
  }
}

const placeholders: Record<string, string> = {
  title: 'Untitled',
  callout: '',
  paragraph: 'Type ‘/’ for commands',
  heading: 'Heading',
  detailsSummary: 'Toggle',
}

export function extensions(): AnyExtension[] {
  return [
    Doc,
    Title,
    StarterKit.configure({
      document: false,
      codeBlock: false,
      horizontalRule: false,
      // No Markdown for underline: ⌘U would make text the file can't keep.
      underline: false,
      // Headings 4–6 keep their level (the / menu offers 1–3); they draw a step under heading 3.
      heading: { levels: [1, 2, 3, 4, 5, 6] },
      bulletList: false,
      link: { openOnClick: false, autolink: true, isAllowedUri: (url) => safeLink(url) },
      trailingNode: false,
    }),
    // A bulleted list may hold to-dos among its items (`- [ ] a` then `- b`), as Markdown writes them.
    BulletList.extend({ content: '(listItem | taskItem)+' }),
    Code,
    Divider,
    TaskList,
    TaskItem.configure({ nested: true }),
    TableKit.configure({ table: { resizable: false }, tableHeader: false, tableCell: false }),
    TableHeader.extend({ addAttributes: aligned }),
    TableCell.extend({ addAttributes: aligned }),
    Details,
    DetailsSummary,
    DetailsContent,
    Image.configure({ inline: true, allowBase64: true }),
    ImageBlock,
    Callout,
    NoteLink,
    TextColor,
    BgColor,
    RawBlock,
    RawInline,
    ListTightness,
    Keys,
    ItemMarkers,
    Fields,
    KeepTab,
    Direction,
    Placeholder.configure({
      includeChildren: true,
      showOnlyCurrent: true,
      placeholder: ({ node }) =>
        node.type.name === 'heading' ? `Heading ${node.attrs.level}` : (placeholders[node.type.name] ?? ''),
    }),
  ]
}
