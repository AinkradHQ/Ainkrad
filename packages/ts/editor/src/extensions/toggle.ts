// The toggle: a chevron that opens and closes it (view state, never in the note), its title and its body.
import { Node } from '@tiptap/core'
import { Plugin, PluginKey, TextSelection, type EditorState } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { el, icon } from '../icons'

// --- toggle --------------------------------------------------------------------------------------------------------

/** Which toggles are open: view state, never in the note (opening one is no edit). */
export const toggleKey = new PluginKey<DecorationSet>('toggles')

/** Whether the toggle at `pos` is open. */
export const isOpen = (state: EditorState, pos: number) =>
  !!toggleKey.getState(state)?.find(pos, pos + 1).some((d) => d.from === pos)

export const Details = Node.create({
  name: 'details',
  group: 'block',
  content: 'detailsSummary detailsContent',
  defining: true,
  parseHTML: () => [{ tag: 'div[data-toggle]' }],
  renderHTML: () => ['div', { 'data-toggle': '' }, 0],
  addNodeView() {
    return ({ getPos, editor, decorations }) => {
      const dom = el('div', 'tg')
      const button = el('button', 'tgl', icon('toggle'))
      button.contentEditable = 'false'
      button.title = 'Open or close'
      const body = el('div', 'tw')
      dom.append(button, body)
      const paint = (decos: readonly Decoration[]) =>
        dom.classList.toggle('open', decos.some((d) => (d as unknown as { type: { attrs: { class?: string } } }).type.attrs.class === 'open'))
      paint(decorations)
      button.addEventListener('mousedown', (e) => {
        e.preventDefault()
        const pos = getPos()
        if (typeof pos === 'number') editor.view.dispatch(editor.state.tr.setMeta(toggleKey, pos))
      })
      return {
        dom,
        contentDOM: body,
        update: (node, decos) => node.type.name === 'details' && (paint(decos), true),
        ignoreMutation: (m) => m.type !== 'characterData' && !body.contains(m.target as globalThis.Node),
      }
    }
  },
  addKeyboardShortcuts() {
    return {
      // ↩ in a toggle's title opens it and goes inside, to its first line (audit L-4).
      Enter: ({ editor }) => {
        const { state } = editor
        const { $from } = state.selection
        if ($from.parent.type.name !== 'detailsSummary') return false
        const at = $from.before($from.depth - 1)
        const details = state.doc.nodeAt(at)!
        const tr = state.tr
        if (!isOpen(state, at)) tr.setMeta(toggleKey, at)
        tr.setSelection(TextSelection.near(tr.doc.resolve(at + 1 + details.child(0).nodeSize + 1)))
        editor.view.dispatch(tr.scrollIntoView())
        return true
      },
    }
  },
  addProseMirrorPlugins() {
    return [
      new Plugin<DecorationSet>({
        key: toggleKey,
        state: {
          init: () => DecorationSet.empty,
          apply(tr, set) {
            set = set.map(tr.mapping, tr.doc)
            const pos = tr.getMeta(toggleKey) as number | undefined
            if (pos == null) return set
            const found = set.find(pos, pos + 1).filter((d) => d.from === pos)
            if (found.length) return set.remove(found)
            const node = tr.doc.nodeAt(pos)
            return node ? set.add(tr.doc, [Decoration.node(pos, pos + node.nodeSize, { class: 'open' })]) : set
          },
        },
        props: { decorations: (state) => toggleKey.getState(state) },
      }),
    ]
  },
})

export const DetailsSummary = Node.create({
  name: 'detailsSummary',
  content: 'inline*',
  defining: true,
  parseHTML: () => [{ tag: 'div[data-summary]' }],
  renderHTML: () => ['div', { 'data-summary': '', class: 'tsum' }, 0],
})

export const DetailsContent = Node.create({
  name: 'detailsContent',
  content: 'block+',
  defining: true,
  parseHTML: () => [{ tag: 'div[data-toggle-body]' }],
  renderHTML: () => ['div', { 'data-toggle-body': '', class: 'tch' }, 0],
})
