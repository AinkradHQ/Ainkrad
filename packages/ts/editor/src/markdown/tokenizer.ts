// Markdown -> tokens: markdown-it, plus Lore's rules (note links, toggles, the title, image blocks, to-dos, callouts,
// colours, footnotes kept as written).
import MarkdownIt from 'markdown-it'
import type Token from 'markdown-it/lib/token.mjs'
import type StateBlock from 'markdown-it/lib/rules_block/state_block.mjs'
import type StateCore from 'markdown-it/lib/rules_core/state_core.mjs'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'
import { houseColor, pictureSource, safeLink } from '../catalog'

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
        k.attrSet('color', houseColor(m[2]))
        kids[close].type = `${mark}_close`
      } else {
        k.type = 'rawInline'
        k.attrSet('source', k.content)
      }
    }
  }
}

/** `[^1]` in text: the footnote's mark, kept as written (raw), never a link or escaped text. */
function footnoteRefRule(state: StateInline, silent: boolean): boolean {
  const m = /^\[\^[^\]\s]+\]/.exec(state.src.slice(state.pos))
  if (!m || state.src.charCodeAt(state.pos + m[0].length) === 0x3a /* `:` starts a definition */) return false
  if (!silent) state.push('rawInline', '', 0).attrSet('source', m[0])
  state.pos += m[0].length
  return true
}

/** `[^1]: …` and its indented lines: a footnote, kept as written (markdown-it read it as a link's definition, and
 *  every `[^1]` became a link). */
function footnoteDefRule(state: StateBlock, start: number, end: number, silent: boolean): boolean {
  const line = (n: number) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n])
  if (state.sCount[start] - state.blkIndent >= 4 || !/^\[\^[^\]\s]+\]:/.test(line(start))) return false
  if (silent) return true
  let next = start + 1
  while (next < end && !state.isEmpty(next) && state.sCount[next] - state.blkIndent >= 2) next++
  const t = state.push('html_block', '', 0)
  t.map = [start, next]
  t.content = state.getLines(start, next, state.blkIndent, true)
  state.line = next
  return true
}

export function tokenizer(): MarkdownIt {
  const md = new MarkdownIt('default', { html: true, linkify: false })
  // No scripts, files or non-picture data, as links or pictures: a picture may be https or a data image.
  md.validateLink = (url) => safeLink(url) || pictureSource(url)
  md.block.ruler.before('reference', 'footnoteDef', footnoteDefRule, { alt: ['paragraph'] })
  md.inline.ruler.before('link', 'footnoteRef', footnoteRefRule)
  md.inline.ruler.before('link', 'noteLink', noteLinkRule)
  md.core.ruler.after('block', 'details', detailsRule)
  md.core.ruler.after('details', 'tableCells', tableCellRule)
  md.core.ruler.after('tableCells', 'title', titleRule)
  md.core.ruler.push('imageBlock', imageBlockRule)
  md.core.ruler.push('taskAndCallout', taskAndCalloutRule)
  md.core.ruler.push('inlineHtml', inlineHtmlRule)
  return md
}

