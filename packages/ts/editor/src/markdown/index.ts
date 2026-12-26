// Markdown <-> ProseMirror for Lore notes: the tokenizer, the parser and the writer, with an explicit mapping per block.
// Lossless by construction for what the person didn't touch: every top-level block remembers the exact source it was
// parsed from, and is written back byte for byte while it is the same node. Only edited blocks are written fresh, in
// the canonical form the tests pin. Line endings are read as LF (CRLF comes back as LF), and the note's last newline,
// or its lack of one, is kept.
import type MarkdownIt from 'markdown-it'
import type Token from 'markdown-it/lib/token.mjs'
import type { MarkdownParser } from 'prosemirror-markdown'
import { Fragment, Slice, type Node as PMNode, type Schema } from '@tiptap/pm/model'
import { tokenizer } from './tokenizer'
import { parser } from './parser'
import { createWriter, type BlockWriter, type ListMarkers } from './serializer'

// A note's YAML front-matter, if it has any, is the editor's to keep, not to read: held as text and written back as is.
const frontRe = /^---\n[\s\S]*?\n?---(?:\n|$)/

/** Where a top-level block came from: the lines before it (blank lines, link definitions) and its own source. */
export interface Origin {
  gap: string[]
  source: string
  /** Its lines in the note's body (after any front-matter), from and to (exclusive): History marks changes by them. */
  lines: [number, number]
  /** A list's items' lines, in order. */
  items: [number, number][]
  /** The block before it in the source: while that is still its neighbour, its gap (even none) is safe to keep. */
  prev: Origin | null
}

/** A note as loaded: its blocks, plus what lives around them. `origins` is filled by every parse into it. */
export interface Note {
  doc: PMNode
  front: string | null
  tail: string[]
  origins: WeakMap<PMNode, Origin>
}

interface Tools {
  md: MarkdownIt
  feed: { tokens: Token[] }
  parser: MarkdownParser
  write: BlockWriter
}
const cache = new WeakMap<Schema, Tools>()
function tools(schema: Schema): Tools {
  let t = cache.get(schema)
  if (!t) {
    const feed = { tokens: [] as Token[] }
    t = { md: tokenizer(), feed, parser: parser(schema, feed), write: createWriter() }
    cache.set(schema, t)
  }
  return t
}

/** Top-level token groups, each with its source line range (one per top-level ProseMirror block), and a list's
 *  items' ranges. */
function groups(tokens: Token[]): { range: [number, number]; items: [number, number][] }[] {
  const out: { range: [number, number]; items: [number, number][] }[] = []
  let depth = 0
  let range: [number, number] | null = null
  let items: [number, number][] = []
  for (const t of tokens) {
    if (depth === 0) {
      range = null
      items = []
    }
    if (t.map) range = range ? [Math.min(range[0], t.map[0]), Math.max(range[1], t.map[1])] : [t.map[0], t.map[1]]
    if (depth === 1 && t.nesting === 1 && t.type.endsWith('tem_open') && t.map) items.push([t.map[0], t.map[1]])
    depth += t.nesting
    if (depth === 0 && range) out.push({ range, items })
  }
  return out
}

/// Marks that make pasted text Markdown on their own: a heading, a task, a quote, a code fence, a note link.
const markdownMark = /^(#{1,6} |\s*[-*+] \[[ xX]\] |> |```)|\[\[[^\]]+\]\]/m
/// A list line counts only with a second one: one line that starts "- " or "2026. " is prose.
const listLine = /^\s*([-*+]|\d{1,3}[.)]) /gm
export function looksLikeMarkdown(text: string): boolean {
  return markdownMark.test(text) || (text.match(listLine)?.length ?? 0) >= 2
}

/// Pasted Markdown as blocks. Its own `# ` line is a heading here, not a second title.
export function markdownSlice(schema: Schema, text: string): Slice {
  const doc = parseMarkdown(schema, text).doc
  const blocks: PMNode[] = []
  doc.forEach((b) => blocks.push(b.type.name === 'title' ? schema.nodes.heading.create({ level: 1 }, b.content) : b))
  const content = blocks[0]?.type.name === 'heading' && !blocks[0].content.size ? blocks.slice(1) : blocks
  return Slice.maxOpen(Fragment.from(content))
}

export function parseMarkdown(schema: Schema, markdown: string, origins = new WeakMap<PMNode, Origin>()): Note {
  const text = markdown.replace(/\r\n?/g, '\n')
  const fm = frontRe.exec(text)
  const front = fm ? fm[0] : null
  const body = fm ? text.slice(fm[0].length) : text
  const t = tools(schema)
  const tokens = (t.feed.tokens = t.md.parse(body, {}))
  const doc = t.parser.parse(body)
  const lines = body.split('\n')
  const ranges = groups(tokens)
  // A note that doesn't open with a `# ` line gets an empty title the schema fills in: not from the source.
  const skip = tokens[0]?.type === 'title_open' ? 0 : 1
  const lined = ranges.length + skip === doc.childCount
  let end = 0
  let prev: Origin | null = null
  if (lined) {
    ranges.forEach(({ range: [from, to], items }, i) => {
      while (to > from && !lines[to - 1].trim()) to--
      const origin: Origin = {
        gap: lines.slice(end, from),
        source: lines.slice(from, to).join('\n'),
        lines: [from, to],
        items,
        prev,
      }
      origins.set(doc.child(i + skip), origin)
      prev = origin
      end = to
    })
  }
  return { doc, front, tail: lined ? lines.slice(end) : [''], origins }
}

/** The page kept its own nodes where a fresh parse of the same note (changed elsewhere) has equal content: those nodes
 *  take the fresh parse's origins, so they are written as the note now reads (a formatting-only change elsewhere, `*`
 *  to `_`, would otherwise be written back over). Matched from the front and from the back. */
export function adoptOrigins(doc: PMNode, fresh: Note, origins: WeakMap<PMNode, Origin>) {
  const a = doc.content
  const b = fresh.doc.content
  const take = (i: number, j: number) => {
    const origin = fresh.origins.get(b.child(j))
    if (origin) origins.set(a.child(i), origin)
    else origins.delete(a.child(i))
  }
  let front = 0
  while (front < a.childCount && front < b.childCount && a.child(front).eq(b.child(front))) take(front, front++)
  for (let i = a.childCount - 1, j = b.childCount - 1; i >= front && j >= front && a.child(i).eq(b.child(j)); i--, j--)
    take(i, j)
}

const bulletKinds = new Set(['bulletList', 'taskList'])
const listKind = (block: PMNode) =>
  bulletKinds.has(block.type.name) ? 'bullet' : block.type.name === 'orderedList' ? 'ordered' : null

/** The marker a list's source opens with. */
const sourceMarker = (kind: string, source: string) =>
  kind === 'bullet' ? (/^\s*([-*+])\s/.exec(source)?.[1] ?? '-') : (/^\s*\d+([.)])/.exec(source)?.[1] ?? '.')

/**
 * The note as Markdown. Two lists in a row with the same marker are one list to CommonMark (a to-do list after a
 * bulleted one would merge and its boxes turn to text), so a list right after another of its kind takes the other
 * marker: `-`/`*`, `.`/`)`; a source list that now meets one with its own marker is written fresh for that.
 */
export function serializeMarkdown(note: Note): string {
  const { write } = tools(note.doc.type.schema)
  const pieces: string[] = []
  let written = false
  /** The origin of the block written last: null before the first, 'fresh' after one written fresh. */
  let last: Origin | null | 'fresh' = null
  let previous: { kind: string; marker: string } | null = null
  note.doc.forEach((block) => {
    let origin = note.origins.get(block)
    // An empty block written fresh is nothing: the empty title of a note with none, a new note's first paragraph.
    if (!origin && (block.type.name === 'title' || block.type.name === 'paragraph') && !block.content.size) return
    const kind = listKind(block)
    const follows = kind && previous?.kind === kind ? previous.marker : null
    if (origin && kind && follows === sourceMarker(kind, origin.source)) origin = undefined
    const markers: ListMarkers = { bullet: follows === '-' ? '*' : '-', ordered: follows === '.' ? ')' : '.' }
    if (origin) {
      // Its gap, while the block before it is still the one it followed in the source; once that changed (a block
      // moved, or the one between deleted), at least a blank line, or it could run into its new neighbour.
      const gap = origin.prev !== last && written && !origin.gap.some((l) => !l.trim()) ? ['', ...origin.gap] : origin.gap
      pieces.push([...gap, origin.source].join('\n'))
      previous = kind ? { kind, marker: sourceMarker(kind, origin.source) } : null
      last = origin
    } else {
      const text = write(note.doc.type.create(null, block), markers).replace(/\n+$/, '')
      pieces.push(written ? '\n' + text : text)
      previous = kind ? { kind, marker: kind === 'bullet' ? markers.bullet : markers.ordered } : null
      last = 'fresh'
    }
    written = true
  })
  const out = [...pieces, ...note.tail].join('\n')
  return (note.front ?? '') + out
}

/** The canonical Markdown of a document, ignoring where it came from: what an edited block is written as. */
export function canonicalMarkdown(doc: PMNode): string {
  return serializeMarkdown({ doc, front: null, tail: [''], origins: new WeakMap() })
}
