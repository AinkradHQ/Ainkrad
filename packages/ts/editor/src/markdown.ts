// Markdown <-> ProseMirror for Lore notes, with an explicit mapping per block (the parser and serializer tables below).
// Lossless by construction for what the person didn't touch: every top-level block remembers the exact source
// it was parsed from, and is written back byte for byte while it is the same node. Only edited blocks are serialized,
// in the canonical form the tests pin.
import MarkdownIt from 'markdown-it'
import type Token from 'markdown-it/lib/token.mjs'
import type StateCore from 'markdown-it/lib/rules_core/state_core.mjs'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'
import { MarkdownParser, MarkdownSerializer, type MarkdownSerializerState } from 'prosemirror-markdown'
import type { Node as PMNode, Schema } from '@tiptap/pm/model'

// --- tokenizer --------------------------------------------------------------------------------------------------

/** `[[Title]]`: one token, before markdown-it's own `[` link rule sees it. */
function noteLinkRule(state: StateInline, silent: boolean): boolean {
  const src = state.src
  const start = state.pos
  if (src.charCodeAt(start) !== 0x5b || src.charCodeAt(start + 1) !== 0x5b) return false
  const end = src.indexOf(']]', start + 2)
  if (end < 0) return false
  const title = src.slice(start + 2, end)
  if (!title.trim() || /[[\]\n]/.test(title)) return false
  if (!silent) state.push('noteLink', '', 0).attrSet('title', title)
  state.pos = end + 2
  return true
}

const detailsOpen = /^<details(\s[^>]*)?>\s*<summary>([\s\S]*?)<\/summary>[ \t]*\n?([\s\S]*)$/
const detailsClose = /^<\/details>\s*$/

function tok(state: StateCore, type: string, nesting: 1 | 0 | -1, map: [number, number] | null, block = true) {
  const t = new state.Token(type, '', nesting)
  t.block = block
  t.map = map
  return t
}

/** `<details><summary>…</summary>` … `</details>` HTML blocks become a toggle when they pair up. */
function detailsRule(state: StateCore) {
  const out: Token[] = []
  const open: number[] = []
  for (const t of state.tokens) {
    const m = t.type === 'html_block' ? detailsOpen.exec(t.content) : null
    if (m) {
      open.push(out.length)
      const summary = tok(state, 'inline', 0, t.map)
      summary.content = m[2].trim()
      summary.children = []
      out.push(
        tok(state, 'details_open', 1, t.map),
        tok(state, 'detailsSummary_open', 1, t.map),
        summary,
        tok(state, 'detailsSummary_close', -1, null),
        tok(state, 'detailsContent_open', 1, null),
      )
      // The body written in the same HTML block (no blank line after the summary), up to its `</details>`.
      let body = m[3].replace(/\s+$/, '')
      const closed = /(^|\n)<\/details>$/.test(body)
      if (closed) body = body.replace(/(^|\n)<\/details>$/, '')
      if (body.trim()) {
        const inner: Token[] = []
        state.md.block.parse(body, state.md, state.env, inner)
        for (const i of inner) i.map = null
        out.push(...inner)
      }
      if (closed) {
        open.pop()
        out.push(tok(state, 'detailsContent_close', -1, null), tok(state, 'details_close', -1, t.map))
      }
    } else if (t.type === 'html_block' && detailsClose.test(t.content) && open.length) {
      open.pop()
      out.push(tok(state, 'detailsContent_close', -1, null), tok(state, 'details_close', -1, t.map))
    } else out.push(t)
  }
  // An unclosed toggle stays the HTML it was.
  for (const at of open.reverse()) {
    const first = out[at]
    const raw = tok(state, 'html_block', 0, first.map)
    raw.content = state.src.split('\n').slice(first.map![0], first.map![1]).join('\n')
    let end = at + 5
    while (end < out.length && !out[end].map) end++
    out.splice(at, end - at, raw)
  }
  state.tokens = out
}

/** The note's first block, when it is a `# ` heading, is its title. */
function titleRule(state: StateCore) {
  const [open] = state.tokens
  if (open?.type !== 'heading_open' || open.tag !== 'h1') return
  open.type = 'title_open'
  state.tokens[closing(state.tokens, 0)].type = 'title_close'
}

/** A picture alone in a paragraph is an image block, its alt text the caption. */
function imageBlockRule(state: StateCore) {
  const ts = state.tokens
  for (let i = 0; i + 2 < ts.length; i++) {
    const kids = ts[i + 1].children
    if (ts[i].type !== 'paragraph_open' || ts[i].level !== 0 || kids?.length !== 1 || kids[0].type !== 'image') continue
    const image = kids[0]
    ts[i].type = 'imageBlock_open'
    ts[i].attrSet('src', image.attrGet('src') ?? '')
    if (image.attrGet('title')) ts[i].attrSet('title', image.attrGet('title')!)
    ts[i + 1].children = image.children ?? []
    ts[i + 2].type = 'imageBlock_close'
  }
}

/** Table cells hold paragraphs in ProseMirror: wrap each cell's inline token in one. */
function tableCellRule(state: StateCore) {
  const out: Token[] = []
  for (const t of state.tokens) {
    if (t.type === 'inline' && (out.at(-1)?.type === 'th_open' || out.at(-1)?.type === 'td_open')) {
      out.push(tok(state, 'paragraph_open', 1, null), t, tok(state, 'paragraph_close', -1, null))
    } else out.push(t)
  }
  state.tokens = out
}

/** Strips a leading marker (`[ ] `, `[!note]`) from an inline token's first text. */
function stripLead(inline: Token, re: RegExp): RegExpExecArray | null {
  const first = inline.children?.[0]
  if (!first || first.type !== 'text') return null
  const m = re.exec(first.content)
  if (!m) return null
  first.content = first.content.slice(m[0].length)
  inline.content = inline.content.slice(m[0].length)
  if (!first.content) {
    inline.children!.shift()
    if (inline.children![0]?.type === 'softbreak') inline.children!.shift()
  }
  return m
}

/** Finds the token closing the one at `i`. */
function closing(tokens: Token[], i: number): number {
  let depth = 0
  for (let j = i; j < tokens.length; j++) {
    depth += tokens[j].nesting
    if (depth === 0) return j
  }
  return tokens.length - 1
}

/** `- [ ] x` lists (every item a task) become task lists; `> [!kind]` quotes become callouts. */
function taskAndCalloutRule(state: StateCore) {
  const ts = state.tokens
  for (let i = 0; i < ts.length; i++) {
    const t = ts[i]
    if (t.type === 'bullet_list_open') {
      const end = closing(ts, i)
      const items: number[] = []
      for (let j = i + 1; j < end; j = closing(ts, j) + 1) if (ts[j].type === 'list_item_open') items.push(j)
      const task = /^\[([ xX])\][ \t]/
      const isTask = (j: number) =>
        ts[j + 1]?.type === 'paragraph_open' && task.test(ts[j + 2]?.children?.[0]?.content ?? '')
      const tasks = items.filter(isTask)
      if (!tasks.length) continue
      // Every item a to-do: a to-do list. Some: a bulleted list holding those to-dos among its plain items.
      if (tasks.length === items.length) {
        t.type = 'taskList_open'
        ts[end].type = 'taskList_close'
      }
      for (const j of tasks) {
        const m = stripLead(ts[j + 2], task)!
        ts[j].type = 'taskItem_open'
        ts[j].attrSet('checked', m[1] === ' ' ? '' : 'x')
        ts[closing(ts, j)].type = 'taskItem_close'
      }
    } else if (t.type === 'blockquote_open' && ts[i + 1]?.type === 'paragraph_open') {
      // `[!note]`, then an emoji for the callout's icon if the line has one.
      const m = stripLead(ts[i + 2], /^\[!(\w+)\](?:[ \t]*(\p{Extended_Pictographic}[\p{Extended_Pictographic}\u200d\ufe0f\p{Emoji_Modifier}]*)(?=[ \t]*(?:\n|$)))?[ \t]*/u)
      if (!m) continue
      t.type = 'callout_open'
      t.attrSet('kind', m[1].toLowerCase())
      if (m[2]) t.attrSet('icon', m[2])
      ts[closing(ts, i)].type = 'callout_close'
      // `> [!note]` alone on its line, body below: the now-empty first paragraph goes.
      if (!ts[i + 2].children!.length) ts.splice(i + 1, 3)
    }
  }
}

/** `<span data-color="x">…</span>` is a colour mark; any other inline HTML stays raw. */
function inlineHtmlRule(state: StateCore) {
  const colourOpen = /^<span data-(color|bg)="([a-z]+)">$/
  for (const t of state.tokens) {
    if (t.type !== 'inline' || !t.children) continue
    const kids = t.children
    for (let i = 0; i < kids.length; i++) {
      const k = kids[i]
      if (k.type !== 'html_inline') continue
      const m = colourOpen.exec(k.content)
      const close = m ? kids.findIndex((c, j) => j > i && c.type === 'html_inline' && c.content === '</span>') : -1
      if (m && close > 0) {
        const mark = m[1] === 'bg' ? 'bgColor' : 'textColor'
        k.type = `${mark}_open`
        k.attrSet('color', m[2])
        kids[close].type = `${mark}_close`
      } else {
        k.type = 'rawInline'
        k.attrSet('source', k.content)
      }
    }
  }
}

function tokenizer(): MarkdownIt {
  const md = new MarkdownIt('default', { html: true, linkify: false })
  // markdown-it refuses `file:` and most `data:` links; a note's own pictures may be either (an SVG, a local file).
  // Scripts stay out: the page's CSP is the second wall.
  md.validateLink = (url) => !/^\s*(javascript|vbscript):/i.test(url) && !/^\s*data:(?!image\/)/i.test(url)
  md.inline.ruler.before('link', 'noteLink', noteLinkRule)
  md.core.ruler.after('block', 'details', detailsRule)
  md.core.ruler.after('details', 'tableCells', tableCellRule)
  md.core.ruler.after('tableCells', 'title', titleRule)
  md.core.ruler.push('imageBlock', imageBlockRule)
  md.core.ruler.push('taskAndCallout', taskAndCalloutRule)
  md.core.ruler.push('inlineHtml', inlineHtmlRule)
  return md
}

// --- parser -----------------------------------------------------------------------------------------------------

const tight = (_t: Token, ts: Token[], i: number) => ({ tight: ts[i + 2]?.hidden === true })

/** A parser fed tokens made beforehand (`feed`), so a note is tokenized once and its groups line up with the blocks. */
function parser(schema: Schema, feed: { tokens: Token[] }): MarkdownParser {
  const p = new MarkdownParser(schema, { parse: () => feed.tokens } as unknown as MarkdownIt, {
    paragraph: { block: 'paragraph' },
    title: { block: 'title' },
    imageBlock: { block: 'imageBlock', getAttrs: (t) => ({ src: t.attrGet('src'), title: t.attrGet('title') }) },
    heading: { block: 'heading', getAttrs: (t) => ({ level: Number(t.tag.slice(1)) }) },
    blockquote: { block: 'blockquote' },
    callout: { block: 'callout', getAttrs: (t) => ({ kind: t.attrGet('kind'), icon: t.attrGet('icon') }) },
    bullet_list: { block: 'bulletList', getAttrs: tight },
    ordered_list: {
      block: 'orderedList',
      getAttrs: (t, ts, i) => ({ start: Number(t.attrGet('start') ?? 1), ...tight(t, ts, i) }),
    },
    list_item: { block: 'listItem' },
    taskList: { block: 'taskList', getAttrs: tight },
    taskItem: { block: 'taskItem', getAttrs: (t) => ({ checked: t.attrGet('checked') === 'x' }) },
    fence: { block: 'codeBlock', getAttrs: (t) => ({ language: t.info.trim() || null }), noCloseToken: true },
    code_block: { block: 'codeBlock', noCloseToken: true },
    hr: { node: 'horizontalRule' },
    table: { block: 'table' },
    thead: { ignore: true },
    tbody: { ignore: true },
    tr: { block: 'tableRow' },
    th: { block: 'tableHeader' },
    td: { block: 'tableCell' },
    details: { block: 'details' },
    detailsSummary: { block: 'detailsSummary' },
    detailsContent: { block: 'detailsContent' },
    html_block: { node: 'rawBlock', getAttrs: (t) => ({ source: t.content.replace(/\n+$/, '') }) },
    rawInline: { node: 'rawInline', getAttrs: (t) => ({ source: t.attrGet('source') }) },
    noteLink: { node: 'noteLink', getAttrs: (t) => ({ title: t.attrGet('title') }) },
    image: {
      node: 'image',
      getAttrs: (t) => ({ src: t.attrGet('src'), alt: t.children?.[0]?.content || null, title: t.attrGet('title') }),
    },
    hardbreak: { node: 'hardBreak' },
    em: { mark: 'italic' },
    strong: { mark: 'bold' },
    s: { mark: 'strike' },
    code_inline: { mark: 'code', noCloseToken: true },
    link: { mark: 'link', getAttrs: (t) => ({ href: t.attrGet('href'), title: t.attrGet('title') || null }) },
    textColor: { mark: 'textColor', getAttrs: (t) => ({ color: t.attrGet('color') }) },
    bgColor: { mark: 'bgColor', getAttrs: (t) => ({ color: t.attrGet('color') }) },
  })
  // A soft line break stays a line break in the text, so it is written back where it was.
  ;(p as unknown as { tokenHandlers: Record<string, (s: { addText(t: string): void }) => void> }).tokenHandlers.softbreak =
    (s) => s.addText('\n')
  return p
}

// --- serializer -------------------------------------------------------------------------------------------------

type S = MarkdownSerializerState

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

function table(serializer: () => MarkdownSerializer) {
  return (state: S, node: PMNode) => {
    const rows: string[][] = []
    node.forEach((row) => {
      const cells: string[] = []
      row.forEach((cell) => cells.push(inlineToString(serializer(), node.type.schema, cell)))
      rows.push(cells)
    })
    const line = (cells: string[]) => '| ' + cells.join(' | ') + ' |'
    const width = rows[0]?.length ?? 0
    const out = [line(rows[0] ?? []), line(Array(width).fill('---')), ...rows.slice(1).map(line)]
    out.forEach((l, i) => {
      if (i) state.ensureNewLine()
      state.write(l)
    })
    state.closeBlock(node)
  }
}

function serializer(): MarkdownSerializer {
  let self: MarkdownSerializer
  const list = (marker: (i: number, node: PMNode) => string) => (state: S, node: PMNode) => {
    const width = marker(node.childCount - 1, node).length
    state.renderList(node, ' '.repeat(width), (i) => marker(i, node))
  }
  // A list at the page's top level takes the marker `markers` picked (nested ones keep the usual).
  const top = (state: S) => (state as unknown as { delim: string }).delim === ''
  const bullet = (state: S) => (top(state) ? markers.bullet : '-')
  const ordered = (state: S) => (top(state) ? markers.ordered : '.')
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
      bulletList: (state, node) => list(() => `${bullet(state)} `)(state, node),
      orderedList: (state, node) => list((i, n) => `${(n.attrs.start ?? 1) + i}${ordered(state)} `)(state, node),
      taskList: (state, node) => list(() => `${bullet(state)} `)(state, node),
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
      textColor: { open: (_s, mark) => `<span data-color="${mark.attrs.color}">`, close: '</span>' },
      bgColor: { open: (_s, mark) => `<span data-bg="${mark.attrs.color}">`, close: '</span>' },
    },
    // `<` would read back as HTML, and `|` would split a table cell.
    { escapeExtraCharacters: /[<]/g, hardBreakNodeName: 'hardBreak', strict: true },
  )
  return self
}

/** The markers the next top-level list is written with. Two lists in a row with the same marker are one list to
 *  CommonMark (a to-do list after a bulleted one would merge, and its boxes turn to text), so a list right after
 *  another of its kind takes the other marker: `-`/`*`, `.`/`)`. */
const markers = { bullet: '-', ordered: '.' }

const bulletKinds = new Set(['bulletList', 'taskList'])

/** The marker a top-level list was written with: from its source, or the one picked for it. */
function markerOf(block: PMNode, source: string | null): string | null {
  if (bulletKinds.has(block.type.name)) return source ? (/^\s*([-*+])\s/.exec(source)?.[1] ?? '-') : markers.bullet
  if (block.type.name === 'orderedList') return source ? (/^\s*\d+([.)])/.exec(source)?.[1] ?? '.') : markers.ordered
  return null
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

// --- front-matter -----------------------------------------------------------------------------------------------

// A note's YAML front-matter, if it has any, is the editor's to keep, not to read: held as text and written back as is.
const frontRe = /^---\n[\s\S]*?\n?---(?:\n|$)/

// --- whole notes ------------------------------------------------------------------------------------------------

/** Where a top-level block came from: the lines before it (blank lines, link definitions) and its own source. */
export interface Origin {
  gap: string[]
  source: string
  /** Its lines in the note's body (after any front-matter), from and to (exclusive): History marks changes by them. */
  lines: [number, number]
  /** A list's items' lines, in order. */
  items: [number, number][]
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
  serializer: MarkdownSerializer
}
const cache = new WeakMap<Schema, Tools>()
function tools(schema: Schema): Tools {
  let t = cache.get(schema)
  if (!t) {
    const feed = { tokens: [] as Token[] }
    t = { md: tokenizer(), feed, parser: parser(schema, feed), serializer: serializer() }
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
  if (lined) {
    ranges.forEach(({ range: [from, to], items }, i) => {
      while (to > from && !lines[to - 1].trim()) to--
      origins.set(doc.child(i + skip), {
        gap: lines.slice(end, from),
        source: lines.slice(from, to).join('\n'),
        lines: [from, to],
        items,
      })
      end = to
    })
  }
  return { doc, front, tail: lined ? lines.slice(end) : [''], origins }
}

export function serializeMarkdown(note: Note): string {
  const { serializer } = tools(note.doc.type.schema)
  const pieces: string[] = []
  let written = false
  let fromSource = false
  let previous: { kind: string; marker: string } | null = null
  note.doc.forEach((block) => {
    const origin = note.origins.get(block)
    // An empty block written fresh is nothing: the empty title of a note with none, a new note's first paragraph.
    if (!origin && (block.type.name === 'title' || block.type.name === 'paragraph') && !block.content.size) return
    const kind = bulletKinds.has(block.type.name) ? 'bullet' : block.type.name === 'orderedList' ? 'ordered' : null
    const follows = kind && previous?.kind === kind ? previous.marker : null
    markers.bullet = follows === '-' ? '*' : '-'
    markers.ordered = follows === '.' ? ')' : '.'
    const marker = markerOf(block, origin?.source ?? null)
    previous = kind && marker ? { kind, marker } : null
    if (origin) {
      // A block from the source after a new one keeps a blank line between them, whatever its own gap was.
      const gap = written && !fromSource && !origin.gap.length ? [''] : origin.gap
      pieces.push([...gap, origin.source].join('\n'))
      written = fromSource = true
      return
    }
    const text = serializer.serialize(note.doc.type.create(null, block)).replace(/\n+$/, '')
    pieces.push(written ? '\n' + text : text)
    written = true
    fromSource = false
  })
  markers.bullet = '-'
  markers.ordered = '.'
  const out = [...pieces, ...note.tail].join('\n')
  return (note.front ?? '') + out
}

/** The canonical Markdown of a document, ignoring where it came from: what an edited block is written as. */
export function canonicalMarkdown(doc: PMNode): string {
  return serializeMarkdown({ doc, front: null, tail: [''], origins: new WeakMap() })
}
