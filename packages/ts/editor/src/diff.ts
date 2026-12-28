// History's diff in the page: a version's Markdown read-only, with the blocks it added on green wells and the ones it
// removed struck through on red ones. The note's own editor state waits aside and comes back on Done.
import type { Editor } from '@tiptap/core'
import { EditorState, Plugin } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { parseMarkdown } from './markdown'

export class DiffView {
  private saved: EditorState | null = null

  constructor(private editor: Editor) {}

  get showing() {
    return this.saved != null
  }

  /** The note's own document, under the diff while it shows. */
  get noteDoc() {
    return (this.saved ?? this.editor.state).doc
  }

  /** `added` and `removed` are line numbers (from 0) in `markdown`, front-matter included. */
  show(markdown: string, added: number[], removed: number[]) {
    const { editor } = this
    if (!this.saved) this.saved = editor.state
    const note = parseMarkdown(editor.schema, markdown)
    const skip = note.front ? note.front.split('\n').length - 1 : 0
    const add = new Set(added.map((n) => n - skip))
    const del = new Set(removed.map((n) => n - skip))
    const kind = ([from, to]: [number, number]): string | null => {
      let any = false
      let all = true
      let some = false
      for (let l = from; l < to; l++) {
        if (add.has(l)) any = true
        if (del.has(l)) some = true
        else all = false
      }
      return any ? 'dadd' : some && all ? 'ddel' : null
    }
    const decos: Decoration[] = []
    note.doc.forEach((block, offset) => {
      const origin = note.origins.get(block)
      if (!origin) return
      if (origin.items.length && block.childCount === origin.items.length) {
        let pos = offset + 1
        block.forEach((item, _, i) => {
          const k = kind(origin.items[i])
          if (k) decos.push(Decoration.node(pos, pos + item.nodeSize, { class: k }))
          pos += item.nodeSize
        })
        return
      }
      const k = kind(origin.lines)
      if (k) decos.push(Decoration.node(offset, offset + block.nodeSize, { class: k }))
    })
    const marks = new Plugin({ props: { decorations: (state) => DecorationSet.create(state.doc, decos) } })
    editor.setEditable(false, false)
    editor.view.updateState(EditorState.create({ doc: note.doc, plugins: [...this.saved.plugins, marks] }))
    document.body.classList.add('diffing')
  }

  /** Back to the note as it was being written. */
  clear() {
    if (!this.saved) return
    this.editor.view.updateState(this.saved)
    this.saved = null
    this.editor.setEditable(true, false)
    document.body.classList.remove('diffing')
  }
}
