// Blocks as the person sees them: a top-level block, or one item of a top-level list. What the handles, the / menu and
// Turn into act on.
import type { Editor } from '@tiptap/core'
import { Fragment, type Node as PMNode } from '@tiptap/pm/model'
import { NodeSelection, TextSelection } from '@tiptap/pm/state'
import type { BlockKind } from './catalog'
import { toggleKey } from './extensions'

export interface Unit {
  /** Where the block starts (before it). */
  pos: number
  node: PMNode
  /** 1 for a top-level block, 2 for a list item. */
  depth: number
}

const lists = new Set(['bulletList', 'orderedList', 'taskList'])

/** The block a document position is in; never the title. */
export function unitAt(doc: PMNode, pos: number): Unit | null {
  const $pos = doc.resolve(Math.max(0, Math.min(pos, doc.content.size)))
  if ($pos.depth === 0) {
    const node = doc.nodeAt(pos)
    return node && pos > 0 ? { pos, node, depth: 1 } : null
  }
  if ($pos.node(1).type.name === 'title') return null
  if ($pos.depth >= 2 && lists.has($pos.node(1).type.name)) return { pos: $pos.before(2), node: $pos.node(2), depth: 2 }
  // Between a list's items (a checkbox's label resolves there): the item after.
  if ($pos.depth === 1 && lists.has($pos.node(1).type.name)) {
    const item = $pos.nodeAfter ?? $pos.nodeBefore
    if (item) return { pos: $pos.nodeAfter ? $pos.pos : $pos.pos - item.nodeSize, node: item, depth: 2 }
  }
  return { pos: $pos.before(1), node: $pos.node(1), depth: 1 }
}

/** The kind the / menu and Turn into call this block. */
export function kindOf(unit: Unit, doc: PMNode): BlockKind {
  const n = unit.node
  if (unit.depth === 2) {
    if (n.type.name === 'taskItem') return 'todo'
    const list = doc.resolve(unit.pos).parent.type.name
    return list === 'taskList' ? 'todo' : list === 'orderedList' ? 'ol' : 'ul'
  }
  switch (n.type.name) {
    case 'heading':
      return `h${n.attrs.level}` as BlockKind
    case 'blockquote':
      return 'quote'
    case 'callout':
      return 'callout'
    case 'details':
      return 'toggle'
    case 'codeBlock':
      return 'code'
    case 'horizontalRule':
      return 'hr'
    case 'table':
      return 'table'
    case 'imageBlock':
      return 'img'
    default:
      return n.childCount === 1 && n.firstChild?.type.name === 'noteLink' ? 'link' : 'p'
  }
}

/** The first position inside the block's first textblock, for a caret. */
function textStart(doc: PMNode, unit: Unit): number | null {
  let at: number | null = null
  unit.node.descendants((n, p) => {
    if (at != null) return false
    if (n.isTextblock) at = unit.pos + 1 + p + 1
    return at == null
  })
  if (unit.node.isTextblock) at = unit.pos + 1
  return at != null && at <= doc.content.size ? at : null
}

/** Turns a block into another kind, keeping its words (and a container's other blocks, after it). */
export function turnInto(editor: Editor, unit: Unit, kind: BlockKind) {
  const at = textStart(editor.state.doc, unit)
  if (at == null) return
  const chain = () => editor.chain().focus().setTextSelection(at)
  // First flatten to a paragraph: out of any list, quote, callout or toggle.
  const from = kindOf(unit, editor.state.doc)
  if (from === kind) return
  // The caret goes into the block first: the commands below act where it is (from the ⋮⋮ menu it was elsewhere,
  // and Turn into changed nothing, audit L-3).
  editor.commands.setTextSelection(at)
  if (unit.depth === 2) {
    const item = unit.node.type.name
    for (let i = 0; i < 6 && chain().liftListItem(item).run(); i++);
  } else if (from === 'quote' || from === 'callout') {
    chain().lift(from === 'quote' ? 'blockquote' : 'callout').run()
  } else if (from === 'toggle') {
    const { node, pos } = unit
    const blocks = [editor.schema.nodes.paragraph.create(null, node.child(0).content), ...childrenOf(node.child(1))]
    editor.chain().focus().command(({ tr }) => {
      tr.replaceWith(pos, pos + node.nodeSize, Fragment.from(blocks))
      tr.setSelection(TextSelection.create(tr.doc, pos + 1))
      return true
    }).run()
  }
  const c = editor.chain().focus()
  switch (kind) {
    case 'p':
      c.setParagraph()
      break
    case 'h1':
    case 'h2':
    case 'h3':
      c.setParagraph().setHeading({ level: Number(kind[1]) as 1 | 2 | 3 })
      break
    case 'todo':
      c.setParagraph().toggleTaskList()
      break
    case 'ul':
      c.setParagraph().toggleBulletList()
      break
    case 'ol':
      c.setParagraph().toggleOrderedList()
      break
    case 'quote':
      c.setParagraph().wrapIn('blockquote')
      break
    case 'callout':
      c.setParagraph().wrapIn('callout')
      break
    case 'code':
      c.setCodeBlock()
      break
    case 'toggle':
      c.setParagraph().command(({ tr, state }) => {
        const $f = state.selection.$from
        const para = $f.parent
        const { details, detailsSummary, detailsContent, paragraph } = state.schema.nodes
        const node = details.create(null, [
          detailsSummary.create(null, para.content),
          detailsContent.create(null, paragraph.create()),
        ])
        tr.replaceWith($f.before(), $f.after(), node)
        tr.setSelection(TextSelection.create(tr.doc, $f.before() + 2 + para.content.size))
        // A new toggle is open, its body in reach (audit L-4).
        tr.setMeta(toggleKey, $f.before())
        return true
      })
      break
    default:
      return
  }
  c.run()
}

function childrenOf(n: PMNode): PMNode[] {
  const out: PMNode[] = []
  n.forEach((c) => {
    if (!(c.type.name === 'paragraph' && !c.content.size && n.childCount === 1)) out.push(c)
  })
  return out
}

/** The / menu's pick in an empty block (or after one with words): blocks that hold text turn the block; the others
 *  go below it (in place of an empty paragraph). */
export function insertBlock(editor: Editor, unit: Unit, kind: BlockKind) {
  const { schema } = editor
  const empty = unit.node.type.name === 'paragraph' && !unit.node.content.size
  if (!['hr', 'table', 'img', 'link'].includes(kind)) {
    if (empty || unit.depth === 2 || kind === kindOf(unit, editor.state.doc)) return turnInto(editor, unit, kind)
    const pos = unit.pos + unit.node.nodeSize
    editor.chain().focus().insertContentAt(pos, schema.nodes.paragraph.create().toJSON()).setTextSelection(pos + 1).run()
    const added = unitAt(editor.state.doc, pos + 1)
    if (added) turnInto(editor, added, kind)
    return
  }
  const from = empty ? unit.pos : unit.pos + unit.node.nodeSize
  const to = empty ? unit.pos + unit.node.nodeSize : from
  const after = (n: PMNode) =>
    editor.chain().focus().command(({ tr }) => {
      tr.replaceWith(from, to, n)
      return true
    })
  switch (kind) {
    case 'hr': {
      const para = schema.nodes.paragraph.create()
      editor.chain().focus().command(({ tr }) => {
        tr.replaceWith(from, to, [schema.nodes.horizontalRule.create(), para])
        tr.setSelection(TextSelection.create(tr.doc, from + 2))
        return true
      }).run()
      return
    }
    case 'img':
      after(schema.nodes.imageBlock.create()).run()
      // The caret goes to the link field, never into the hidden caption or the title (audit L-18).
      ;(editor.view.nodeDOM(from) as HTMLElement | null)?.querySelector('input')?.focus()
      return
    case 'link':
      editor.chain().focus().command(({ tr }) => {
        tr.replaceWith(from, to, schema.nodes.paragraph.create(null, schema.text('[[')))
        tr.setSelection(TextSelection.create(tr.doc, from + 3))
        return true
      }).run()
      return
    case 'table':
      editor.chain().focus().command(({ tr }) => {
        if (from !== to) tr.delete(from, to)
        tr.insert(from, schema.nodes.paragraph.create())
        tr.setSelection(TextSelection.create(tr.doc, from + 1))
        return true
      }).insertTable({ rows: 3, cols: 3, withHeaderRow: true }).run()
  }
}

export function duplicate(editor: Editor, unit: Unit) {
  const end = unit.pos + unit.node.nodeSize
  editor.view.dispatch(editor.state.tr.insert(end, unit.node.copy(unit.node.content)).scrollIntoView())
}

/** Deletes a block; ⌘Z (the editor's history) brings it back. A note keeps one block at least. */
export function remove(editor: Editor, unit: Unit) {
  const { state } = editor
  const tr = state.tr.delete(unit.pos, unit.pos + unit.node.nodeSize)
  if (tr.doc.childCount < 2) tr.insert(tr.doc.content.size, state.schema.nodes.paragraph.create())
  editor.view.dispatch(tr)
}

/** Moves a block to before `target` (a block of the same level), or to the end when there's none. */
export function move(editor: Editor, unit: Unit, target: Unit | null, after: boolean) {
  const { state } = editor
  const node = unit.node
  let to = target ? (after ? target.pos + target.node.nodeSize : target.pos) : state.doc.content.size
  if (to >= unit.pos && to <= unit.pos + node.nodeSize) return
  const tr = state.tr.delete(unit.pos, unit.pos + node.nodeSize)
  to = tr.mapping.map(to)
  tr.insert(to, node)
  tr.setSelection(NodeSelection.create(tr.doc, to))
  editor.view.dispatch(tr.scrollIntoView())
}
