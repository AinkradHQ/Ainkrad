// Tokens -> ProseMirror, one explicit mapping per token.
import type MarkdownIt from 'markdown-it'
import type Token from 'markdown-it/lib/token.mjs'
import { MarkdownParser } from 'prosemirror-markdown'
import type { Schema } from '@tiptap/pm/model'
import { fenceLanguage } from '../catalog'

/** A column's alignment (`:---`, `---:`, `:---:`), which markdown-it gives as the cell's style. */
const align = (t: Token) => ({ align: /text-align:(left|center|right)/.exec(t.attrGet('style') ?? '')?.[1] ?? null })

const tight = (_t: Token, ts: Token[], i: number) => ({ tight: ts[i + 2]?.hidden === true })

/** A parser fed tokens made beforehand (`feed`), so a note is tokenized once and its groups line up with the blocks. */
export function parser(schema: Schema, feed: { tokens: Token[] }): MarkdownParser {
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
    // A fence's info is a language name or nothing: it is drawn as text, but never trusted as one.
    fence: { block: 'codeBlock', getAttrs: (t) => ({ language: fenceLanguage(t.info.trim()) }), noCloseToken: true },
    code_block: { block: 'codeBlock', noCloseToken: true },
    hr: { node: 'horizontalRule' },
    table: { block: 'table' },
    thead: { ignore: true },
    tbody: { ignore: true },
    tr: { block: 'tableRow' },
    th: { block: 'tableHeader', getAttrs: align },
    td: { block: 'tableCell', getAttrs: align },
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

