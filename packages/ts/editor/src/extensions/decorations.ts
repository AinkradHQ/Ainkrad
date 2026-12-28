// Decorations a block earns by what it holds (a list item's direction, a link alone on its line), kept in plugin state
// and mapped through each change: only the top-level blocks a change touched are looked at again, never the whole note.
import type { Node as PMNode } from '@tiptap/pm/model'
import { Plugin, PluginKey } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'

export function blockDecorations(name: string, build: (node: PMNode, pos: number) => Decoration | null): Plugin {
  const key = new PluginKey<DecorationSet>(name)
  const collect = (doc: PMNode, from: number, to: number) => {
    const out: Decoration[] = []
    doc.nodesBetween(from, to, (node, pos) => {
      const deco = build(node, pos)
      if (deco) out.push(deco)
      return !node.isTextblock
    })
    return out
  }
  return new Plugin<DecorationSet>({
    key,
    state: {
      init: (_, state) => DecorationSet.create(state.doc, collect(state.doc, 0, state.doc.content.size)),
      apply: (tr, set) => {
        if (!tr.docChanged) return set
        let next = set.map(tr.mapping, tr.doc)
        tr.mapping.maps.forEach((map, i) =>
          map.forEach((_a, _b, start, end) => {
            const after = tr.mapping.slice(i + 1)
            const $from = tr.doc.resolve(after.map(start, -1))
            const $to = tr.doc.resolve(after.map(end, 1))
            // Widened to the top-level blocks around the change: a list item's words decide its whole item.
            const from = $from.depth ? $from.before(1) : $from.pos
            const to = $to.depth ? $to.after(1) : $to.pos
            next = next.remove(next.find(from, to)).add(tr.doc, collect(tr.doc, from, to))
          }),
        )
        return next
      },
    },
    props: { decorations: (state) => key.getState(state) },
  })
}
