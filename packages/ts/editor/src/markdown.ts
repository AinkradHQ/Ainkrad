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

const detailsOpen = /^<details(\s[^>]*)?>\s*<summary>([\s\S]*?)<\/summary>\s*$/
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
    out.splice(at, 5, raw)
  }
  state.tokens = out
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
      const ok = items.every((j) => ts[j + 1]?.type === 'paragraph_open' && task.test(ts[j + 2]?.children?.[0]?.content ?? ''))
      if (!items.length || !ok) continue
      t.type = 'taskList_open'
      ts[end].type = 'taskList_close'
      for (const j of items) {
        const m = stripLead(ts[j + 2], task)!
        ts[j].type = 'taskItem_open'
        ts[j].attrSet('checked', m[1] === ' ' ? '' : 'x')
        ts[closing(ts, j)].type = 'taskItem_close'
      }
    } else if (t.type === 'blockquote_open' && ts[i + 1]?.type === 'paragraph_open') {
      const m = stripLead(ts[i + 2], /^\[!(\w+)\][ \t]*(?=\n|$)/)
      if (!m) continue
      t.type = 'callout_open'
      t.attrSet('kind', m[1].toLowerCase())
      ts[closing(ts, i)].type = 'callout_close'
      // `> [!note]` alone on its line, body below: the now-empty first paragraph goes.
      if (!ts[i + 2].children!.length) ts.splice(i + 1, 3)
    }
  }
}

/** `<span data-color="x">…</span>` is a colour mark; any other inline HTML stays raw. */
function inlineHtmlRule(state: StateCore) {
  const colourOpen = /^<span data-color="([a-z]+)">$/
  for (const t of state.tokens) {
    if (t.type !== 'inline' || !t.children) continue
    const kids = t.children
    for (let i = 0; i < kids.length; i++) {
      const k = kids[i]
      if (k.type !== 'html_inline') continue
      const m = colourOpen.exec(k.content)
      const close = m ? kids.findIndex((c, j) => j > i && c.type === 'html_inline' && c.content === '</span>') : -1
      if (m && close > 0) {
        k.type = 'textColor_open'
        k.attrSet('color', m[1])
        kids[close].type = 'textColor_close'
      } else {
        k.type = 'rawInline'
        k.attrSet('source', k.content)
      }
    }
  }
}

function tokenizer(): MarkdownIt {
  const md = new MarkdownIt('default', { html: true, linkify: false })
  md.inline.ruler.before('link', 'noteLink', noteLinkRule)
  md.core.ruler.after('block', 'details', detailsRule)
  md.core.ruler.after('details', 'tableCells', tableCellRule)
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
    heading: { block: 'heading', getAttrs: (t) => ({ level: Number(t.tag.slice(1)) }) },
    blockquote: { block: 'blockquote' },
    callout: { block: 'callout', getAttrs: (t) => ({ kind: t.attrGet('kind') }) },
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
  self = new MarkdownSerializer(
    {
      doc: (state, node) => state.renderContent(node),
      paragraph: (state, node) => {
        state.renderInline(node)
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
          state.write(`[!${node.attrs.kind}]`)
          state.ensureNewLine()
          state.renderContent(node)
        }),
      bulletList: list(() => '- '),
      orderedList: list((i, node) => `${(node.attrs.start ?? 1) + i}. `),
      taskList: list(() => '- '),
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
      image: (state, node) => {
        const alt = state.esc(node.attrs.alt ?? '')
        const title = node.attrs.title ? ` "${node.attrs.title.replace(/"/g, '\\"')}"` : ''
        state.write(`![${alt}](${(node.attrs.src ?? '').replace(/[()\s]/g, '\\$&')}${title})`)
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
    },
    // `<` would read back as HTML, and `|` would split a table cell.
    { escapeExtraCharacters: /[<]/g, hardBreakNodeName: 'hardBreak', strict: true },
  )
  return self
}

function backticks(text: string, open: boolean): string {
  const runs = text.match(/`+/g) ?? []
  const len = runs.reduce((n, r) => Math.max(n, r.length), 0) + 1
  const pad = text.startsWith('`') || text.endsWith('`') || /^ .* $/.test(text) ? ' ' : ''
  const fence = '`'.repeat(len)
  return open ? fence + pad : pad + fence
}

// --- front-matter -----------------------------------------------------------------------------------------------

const frontRe = /^---\n([\s\S]*?)\n?---(?:\n|$)/

export interface PageMeta {
  icon: string | null
  cover: string | null
}

function unquote(v: string): string {
  const s = v.trim()
  if (s.startsWith('"') && s.endsWith('"')) {
    try {
      return JSON.parse(s)
    } catch {
      return s.slice(1, -1)
    }
  }
  if (s.startsWith("'") && s.endsWith("'")) return s.slice(1, -1).replace(/''/g, "'")
  return s
}

// ponytail: reads and writes only top-level `key: value` lines; the rest of the YAML is kept verbatim, never parsed.
// A YAML library comes in when Lore needs nested front-matter.
export function readMeta(front: string | null): PageMeta {
  const get = (key: string) => {
    const m = front?.match(new RegExp(`^${key}:(.*)$`, 'm'))
    return m && m[1].trim() ? unquote(m[1]) : null
  }
  return { icon: get('icon'), cover: get('cover') }
}

/** A value YAML reads back as the same string without quotes. */
const plainYaml = (v: string) =>
  v === v.trim() && !/^[-?:,[\]{}#&*!|>'"%@`]/.test(v) && !/: | #|:$/.test(v) && !/^(true|false|null|~|[\d.+-]+)$/i.test(v)

export function writeMeta(front: string | null, meta: Partial<PageMeta>): string | null {
  let lines = front ? front.split('\n') : []
  for (const key of ['icon', 'cover'] as const) {
    if (!(key in meta)) continue
    const value = meta[key]
    const at = lines.findIndex((l) => l.startsWith(`${key}:`))
    const line = value == null ? null : `${key}: ${plainYaml(value) ? value : JSON.stringify(value)}`
    if (at >= 0) lines = line ? lines.map((l, i) => (i === at ? line : l)) : lines.filter((_, i) => i !== at)
    else if (line) lines.push(line)
  }
  return lines.length ? lines.join('\n') : null
}

// --- whole notes ------------------------------------------------------------------------------------------------

/** Where a top-level block came from: the lines before it (blank lines, link definitions) and its own source. */
export interface Origin {
  gap: string[]
  source: string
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

/** Top-level token groups, each with its source line range: one per top-level ProseMirror block. */
function groups(tokens: Token[]): [number, number][] {
  const out: [number, number][] = []
  let depth = 0
  let range: [number, number] | null = null
  for (const t of tokens) {
    if (depth === 0) range = null
    if (t.map) range = range ? [Math.min(range[0], t.map[0]), Math.max(range[1], t.map[1])] : [t.map[0], t.map[1]]
    depth += t.nesting
    if (depth === 0 && range) out.push(range)
  }
  return out
}

export function parseMarkdown(schema: Schema, markdown: string, origins = new WeakMap<PMNode, Origin>()): Note {
  const text = markdown.replace(/\r\n?/g, '\n')
  const fm = frontRe.exec(text)
  const front = fm ? fm[1] : null
  const body = fm ? text.slice(fm[0].length) : text
  const t = tools(schema)
  const tokens = (t.feed.tokens = t.md.parse(body, {}))
  const doc = t.parser.parse(body)
  const lines = body.split('\n')
  const ranges = groups(tokens)
  let end = 0
  if (ranges.length === doc.childCount) {
    ranges.forEach(([from, to], i) => {
      while (to > from && !lines[to - 1].trim()) to--
      origins.set(doc.child(i), { gap: lines.slice(end, from), source: lines.slice(from, to).join('\n') })
      end = to
    })
  }
  return { doc, front, tail: ranges.length === doc.childCount ? lines.slice(end) : [''], origins }
}

export function serializeMarkdown(note: Note): string {
  const { serializer } = tools(note.doc.type.schema)
  const empty = note.doc.childCount === 1 && note.doc.firstChild!.isTextblock && !note.doc.firstChild!.content.size
  const pieces: string[] = []
  if (!empty)
    note.doc.forEach((block, _, i) => {
      const origin = note.origins.get(block)
      if (origin) pieces.push([...origin.gap, origin.source].join('\n'))
      else {
        const text = serializer.serialize(note.doc.type.create(null, block)).replace(/\n+$/, '')
        pieces.push(i ? '\n' + text : text)
      }
    })
  const out = [...pieces, ...note.tail].join('\n')
  return note.front == null ? out : `---\n${note.front}\n---\n${out}`
}

/** The canonical Markdown of a document, ignoring where it came from: what an edited block is written as. */
export function canonicalMarkdown(doc: PMNode): string {
  return serializeMarkdown({ doc, front: null, tail: [''], origins: new WeakMap() })
}
