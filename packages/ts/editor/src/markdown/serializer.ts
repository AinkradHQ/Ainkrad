// ProseMirror -> Markdown, one explicit mapping per node and mark. What an edited block is written as; a block the
// person didn't touch is written from its source instead (./index.ts).
import { MarkdownSerializer, type MarkdownSerializerState } from 'prosemirror-markdown'
import type { Node as PMNode, Schema } from '@tiptap/pm/model'
import { houseColor } from '../catalog'

type S = MarkdownSerializerState

/** The markers a top-level list is written with: `-` or `*`, `.` or `)` (see ./index.ts). */
export interface ListMarkers {
  bullet: string
  ordered: string
}

/** Writes one top-level block with the list markers given. */
export type BlockWriter = (doc: PMNode, markers: ListMarkers) => string

function fence(state: S, node: PMNode) {
  const text = node.textContent
  const ticks = '`'.repeat(Math.max(3, ...[...text.matchAll(/`{3,}/g)].map((m) => m[0].length + 1)))
  state.write(ticks + (node.attrs.language ?? '') + '\n')
  state.text(text, false)
  state.ensureNewLine()
  state.write(ticks)
  state.closeBlock(node)
}

function inlineToString(serializer: MarkdownSerializer, schema: Schema, cell: PMNode): string {
  const doc = schema.topNodeType.create(null, cell.content)
  return serializer.serialize(doc).trim().replace(/\n+/g, '<br>').replace(/\|/g, '\\|')
}

/** A column's alignment as GitHub writes it under the header: `:---`, `---:`, `:---:`. */
const rule = (align: string | null) =>
  align === 'center' ? ':---:' : align === 'right' ? '---:' : align === 'left' ? ':---' : '---'

function table(serializer: () => MarkdownSerializer) {
  return (state: S, node: PMNode) => {
    const rows: string[][] = []
    node.forEach((row) => {
      const cells: string[] = []
      row.forEach((cell) => cells.push(inlineToString(serializer(), node.type.schema, cell)))
      rows.push(cells)
    })
    const aligns: (string | null)[] = []
    node.firstChild?.forEach((cell) => aligns.push(cell.attrs.align ?? null))
    const line = (cells: string[]) => '| ' + cells.join(' | ') + ' |'
    const out = [line(rows[0] ?? []), line(aligns.map(rule)), ...rows.slice(1).map(line)]
    out.forEach((l, i) => {
      if (i) state.ensureNewLine()
      state.write(l)
    })
    state.closeBlock(node)
  }
}

export function createWriter(): BlockWriter {
  let markers: ListMarkers = { bullet: '-', ordered: '.' }
  let self: MarkdownSerializer
  const list = (marker: (i: number, node: PMNode) => string) => (state: S, node: PMNode) => {
    const width = marker(node.childCount - 1, node).length
    state.renderList(node, ' '.repeat(width), (i) => marker(i, node))
  }
  // A list straight under the page takes the markers given; a nested one keeps the usual.
  const bullet = (parent: PMNode) => (parent.type.name === 'doc' ? markers.bullet : '-')
  const ordered = (parent: PMNode) => (parent.type.name === 'doc' ? markers.ordered : '.')
  self = new MarkdownSerializer(
    {
      doc: (state, node) => state.renderContent(node),
      paragraph: (state, node) => {
        state.renderInline(node)
        state.closeBlock(node)
      },
      title: (state, node) => {
        state.write('# ')
        state.renderInline(node, false)
        state.closeBlock(node)
      },
      heading: (state, node) => {
        state.write('#'.repeat(node.attrs.level) + ' ')
        state.renderInline(node, false)
        state.closeBlock(node)
      },
      blockquote: (state, node) => state.wrapBlock('> ', null, node, () => state.renderContent(node)),
      callout: (state, node) =>
        state.wrapBlock('> ', null, node, () => {
          state.write(`[!${node.attrs.kind}]${node.attrs.icon ? ` ${node.attrs.icon}` : ''}`)
          state.ensureNewLine()
          state.renderContent(node)
        }),
      bulletList: (state, node, parent) => list(() => `${bullet(parent)} `)(state, node),
      orderedList: (state, node, parent) =>
        list((i, n) => `${(n.attrs.start ?? 1) + i}${ordered(parent)} `)(state, node),
      taskList: (state, node, parent) => list(() => `${bullet(parent)} `)(state, node),
      listItem: (state, node) => state.renderContent(node),
      taskItem: (state, node) => {
        state.write(node.attrs.checked ? '[x] ' : '[ ] ')
        state.renderContent(node)
      },
      codeBlock: fence,
      horizontalRule: (state, node) => {
        state.write('---')
        state.closeBlock(node)
      },
      hardBreak: (state, node, parent, index) => {
        for (let i = index + 1; i < parent.childCount; i++)
          if (parent.child(i).type !== node.type) {
            state.write('\\\n')
            return
          }
      },
      text: (state, node) => state.text(node.text ?? ''),
      image: (state, node) => state.write(picture(state.esc(node.attrs.alt ?? ''), node.attrs.src, node.attrs.title)),
      imageBlock: (state, node) => {
        state.write(picture(state.esc(node.textContent), node.attrs.src, node.attrs.title))
        state.closeBlock(node)
      },
      noteLink: (state, node) => state.write(`[[${node.attrs.title}]]`),
      rawInline: (state, node) => state.write(node.attrs.source),
      rawBlock: (state, node) => {
        state.text(node.attrs.source, false)
        state.closeBlock(node)
      },
      table: table(() => self),
      details: (state, node) => {
        const summary = node.child(0)
        state.write('<details>')
        state.ensureNewLine()
        state.write('<summary>')
        state.renderInline(summary)
        state.write('</summary>')
        state.closeBlock(summary)
        state.renderContent(node.child(1))
        state.write('</details>')
        state.closeBlock(node)
      },
    },
    {
      italic: { open: '*', close: '*', mixable: true, expelEnclosingWhitespace: true },
      bold: { open: '**', close: '**', mixable: true, expelEnclosingWhitespace: true },
      strike: { open: '~~', close: '~~', mixable: true, expelEnclosingWhitespace: true },
      code: {
        open: (_s, _m, parent, index) => backticks(parent.child(index).text ?? '', true),
        close: (_s, _m, parent, index) => backticks(parent.child(index - 1).text ?? '', false),
        escape: false,
      },
      link: {
        open: '[',
        close: (_s, mark) => {
          const title = mark.attrs.title ? ` "${mark.attrs.title.replace(/"/g, '\\"')}"` : ''
          return `](${mark.attrs.href.replace(/[()"]/g, '\\$&')}${title})`
        },
        mixable: false,
      },
      // Only the house colour names are ever written (a name is never markup).
      textColor: { open: (_s, mark) => `<span data-color="${houseColor(mark.attrs.color)}">`, close: '</span>' },
      bgColor: { open: (_s, mark) => `<span data-bg="${houseColor(mark.attrs.color)}">`, close: '</span>' },
    },
    // `<` would read back as HTML, and `|` would split a table cell.
    { escapeExtraCharacters: /[<]/g, hardBreakNodeName: 'hardBreak', strict: true },
  )
  return (doc, given) => {
    markers = given
    try {
      return self.serialize(doc)
    } finally {
      markers = { bullet: '-', ordered: '.' }
    }
  }
}

function picture(alt: string, src: string | null, title: string | null): string {
  const t = title ? ` "${title.replace(/"/g, '\\"')}"` : ''
  return `![${alt}](${(src ?? '').replace(/[()\s]/g, '\\$&')}${t})`
}

function backticks(text: string, open: boolean): string {
  const runs = text.match(/`+/g) ?? []
  const len = runs.reduce((n, r) => Math.max(n, r.length), 0) + 1
  const pad = text.startsWith('`') || text.endsWith('`') || /^ .* $/.test(text) ? ' ' : ''
  const fence = '`'.repeat(len)
  return open ? fence + pad : pad + fence
}
