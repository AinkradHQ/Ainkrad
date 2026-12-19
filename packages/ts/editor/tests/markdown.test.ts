import { describe, expect, test } from 'vitest'
import { getSchema } from '@tiptap/core'
import { extensions } from '../src/extensions'
import { canonicalMarkdown, parseMarkdown, serializeMarkdown } from '../src/markdown'

const schema = getSchema(extensions())
const parse = (md: string) => parseMarkdown(schema, md)
/** Parse, then write every block from the document alone: the canonical mapping, with no source to fall back on. */
const canonical = (md: string) => canonicalMarkdown(parse(md).doc)
const types = (md: string) => {
  const out: string[] = []
  parse(md).doc.descendants((n) => {
    out.push(n.type.name)
  })
  return out
}

// Each block in its canonical form: parse -> doc -> Markdown gives the same text back, with no source kept.
const blocks: Record<string, string> = {
  paragraph: 'Plain text with **bold**, *italic*, ~~strike~~, `code` and a [link](https://example.com "Title").\n',
  'soft line break': 'one line\nthe next line\n',
  headings: '# One\n\n## Two\n\n### Three\n',
  'to-do': '- [ ] open\n- [x] done\n',
  'bullet list': '- one\n- two\n',
  'numbered list': '3. three\n4. four\n',
  'nested lists': '- one\n  - inner\n    1. deep\n- two\n  - [ ] task inside\n',
  'loose list': '- one\n\n- two\n',
  toggle: '<details>\n<summary>Click me</summary>\n\nHidden **body**\n\n- a list\n\n</details>\n',
  quote: '> quoted\n>\n> second paragraph\n',
  callout: '> [!warning]\n> Mind the gap\n',
  'callout with two paragraphs': '> [!tip]\n> First\n>\n> Second\n',
  'code with language': '```swift\nlet x = 1\n\nprint(x)\n```\n',
  'code without language': '```\nplain\n```\n',
  'code holding a fence': '````md\n```js\nx\n```\n````\n',
  divider: 'above\n\n---\n\nbelow\n',
  table: '| Name | Kind |\n| --- | --- |\n| Lore | **notes** |\n| Raven | a \\| pipe |\n',
  image: '![A cat](cat.png "Cat")\n',
  'note link': 'See [[Release plan]] and [[Ideas 2027]].\n',
  colour: 'Some <span data-color="red">red *words*</span> here.\n',
  'raw html block': '<div align="center">\n  <b>kept</b>\n</div>\n',
  'raw inline html': 'a <kbd>⌘</kbd> key\n',
  'hard break': 'line\\\nbreak\n',
  'escaped markdown': 'not \\*bold\\*, not \\[\\[a link\\]\\], not \\<b>\n',
  'arabic and japanese': 'مرحبا بالعالم\n\n日本語のテキスト\n',
}

describe('canonical round-trip', () => {
  for (const [name, md] of Object.entries(blocks)) test(name, () => expect(canonical(md)).toBe(md))
})

describe('mapping', () => {
  test('to-do list', () => expect(types(blocks['to-do'])).toContain('taskItem'))
  test('a list mixing tasks and bullets stays a bullet list', () =>
    expect(types('- [ ] task\n- bullet\n')).not.toContain('taskList'))
  test('toggle', () => expect(types(blocks.toggle)).toEqual(expect.arrayContaining(['details', 'detailsSummary'])))
  test('callout kind', () => {
    const c = parse(blocks.callout).doc.firstChild!
    expect([c.type.name, c.attrs.kind, c.textContent]).toEqual(['callout', 'warning', 'Mind the gap'])
  })
  test('a plain quote is not a callout', () => expect(types('> [x] no\n')).not.toContain('callout'))
  test('note link is one inline node', () => {
    const links: string[] = []
    parse(blocks['note link']).doc.descendants((n) => {
      if (n.type.name === 'noteLink') links.push(n.attrs.title)
    })
    expect(links).toEqual(['Release plan', 'Ideas 2027'])
  })
  test('colour mark', () => {
    let colour = ''
    parse(blocks.colour).doc.descendants((n) => {
      colour ||= n.marks.find((m) => m.type.name === 'textColor')?.attrs.color ?? ''
    })
    expect(colour).toBe('red')
  })
  test('a note\'s own pictures load: data and file URLs, never scripts', () => {
    const srcs: string[] = []
    parse('![a](data:image/svg+xml;base64,PHN2Zy8+) ![b](file:///tmp/b.png) ![c](javascript:alert(1))\n').doc.descendants((n) => {
      if (n.type.name === 'image') srcs.push(n.attrs.src)
    })
    expect(srcs).toEqual(['data:image/svg+xml;base64,PHN2Zy8+', 'file:///tmp/b.png'])
  })
  test('code language', () => expect(parse(blocks['code with language']).doc.firstChild!.attrs.language).toBe('swift'))
  test('table shape', () => {
    const t = parse(blocks.table).doc.firstChild!
    expect([t.type.name, t.childCount, t.firstChild!.firstChild!.type.name]).toEqual(['table', 3, 'tableHeader'])
  })
  test('an unclosed toggle stays raw HTML', () => {
    const md = '<details>\n<summary>Open</summary>\n\nbody\n'
    expect(types(md)).not.toContain('details')
    expect(canonical(md)).toBe(md)
  })
})

// A whole note, as Core would store it, comes back byte for byte when nothing was edited, even the parts the editor
// has no block for, odd spacing, and non-canonical spellings.
const note = `---
title: Spike
aliases:
  - spike note
pinned: true # a comment
tags: [lore, spike]
---
# Every block

Intro with __underscored bold__ and * a lone star.
Second line, no blank above.

* star bullets
* tight

1) paren numbers
2) too

- [X] capital X task
- [ ] open task
    - nested deeper than usual

<details>
<summary>Toggle</summary>

Inside the toggle.

</details>

> [!NOTE]
> GitHub's own spelling.

    indented code

~~~ts
const tilde = true
~~~

| Left | Right |
|:-----|------:|
| a    |     b |

***

Footnote reference[^1] and $math$ and ==highlight==.

[^1]: A footnote the editor doesn't know.

Reference [link][ref].


[ref]: https://example.com
`

describe('lossless note', () => {
  test('untouched note is byte for byte', () => expect(serializeMarkdown(parse(note))).toBe(note))
  test('without a trailing newline too', () => {
    const md = '# Title\n\ntext'
    expect(serializeMarkdown(parse(md))).toBe(md)
  })
  test('empty note', () => expect(serializeMarkdown(parse(''))).toBe(''))
  test('CRLF is read as LF', () => expect(serializeMarkdown(parse('a\r\n\r\nb\r\n'))).toBe('a\n\nb\n'))

  test('editing one block rewrites only that block', () => {
    const n = parse(note)
    // Change the intro paragraph (second block) the way the editor would: a new node in its place.
    const intro = n.doc.child(1)
    const edited = intro.type.create(intro.attrs, schema.text('Edited intro.'))
    const doc = n.doc.copy(n.doc.content.replaceChild(1, edited))
    const out = serializeMarkdown({ ...n, doc })
    const before = note.replace(
      'Intro with __underscored bold__ and * a lone star.\nSecond line, no blank above.',
      'Edited intro.',
    )
    expect(out).toBe(before)
  })
})

describe('front-matter', () => {
  test('is kept as text', () => expect(parse(note).front).toBe('---\ntitle: Spike\naliases:\n  - spike note\npinned: true # a comment\ntags: [lore, spike]\n---\n'))
  test('survives an edit to the body', () => {
    const n = parse('---\nkey: value\n---\ntext\n')
    const doc = n.doc.copy(n.doc.content.replaceChild(0, schema.nodes.paragraph.create(null, schema.text('new'))))
    expect(serializeMarkdown({ ...n, doc })).toBe('---\nkey: value\n---\nnew\n')
  })
  test('an empty block', () => expect(serializeMarkdown(parse('---\n---\ntext\n'))).toBe('---\n---\ntext\n'))
})
