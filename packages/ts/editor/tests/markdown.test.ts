import { describe, expect, test } from 'vitest'
import { getSchema } from '@tiptap/core'
import { extensions } from '../src/extensions'
import { canonicalMarkdown, looksLikeMarkdown, markdownSlice, parseMarkdown, serializeMarkdown } from '../src/markdown'

const schema = getSchema(extensions())
const parse = (md: string) => parseMarkdown(schema, md)
/** Parse, then write every block from the document alone: the canonical mapping, with no source to fall back on. */
const canonical = (md: string) => canonicalMarkdown(parse(md).doc)
/** The first block after the (empty) title. */
const body = (md: string) => parse(md).doc.child(1)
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
  title: '# Harbor 2.5 kickoff\n\nPlan for the release.\n\n# A later heading 1\n',
  'callout with an icon': '> [!note] 💡\n> The dashboards moved.\n',
  'background colour': 'A <span data-bg="amber">highlighted</span> word and <span data-color="green">green</span>.\n',
  'image block with a caption': '![p95 latency during the 2.4 release](https://example.com/p95.png)\n',
  'empty image block': '![]()\n',
  'link to a note on its own line': '[[Rollback runbook]]\n',
}

describe('canonical round-trip', () => {
  for (const [name, md] of Object.entries(blocks)) test(name, () => expect(canonical(md)).toBe(md))
})

describe('to-do boxes survive (audit L-6, L-7)', () => {
  const edited = (md: string) => {
    // Every block written fresh, as after an edit: no source to fall back on.
    const n = parse(md)
    return serializeMarkdown({ ...n, origins: new WeakMap() })
  }
  test('L-6: a list mixing to-dos and plain items keeps its boxes', () => {
    const md = '# T\n\n- [ ] a\n- b\n- [x] c\n'
    const list = body(md)
    expect([list.type.name, ...list.content.content.map((i) => i.type.name)]).toEqual([
      'bulletList',
      'taskItem',
      'listItem',
      'taskItem',
    ])
    expect(edited(md)).toBe(md)
  })
  test('L-7: a to-do list right after a bullet list stays two lists', () => {
    const doc = schema.topNodeType.create(null, [
      schema.nodes.title.create(null, schema.text('T')),
      schema.nodes.bulletList.create(null, schema.nodes.listItem.create(null, schema.nodes.paragraph.create(null, schema.text('b')))),
      schema.nodes.taskList.create(null, schema.nodes.taskItem.create({ checked: false }, schema.nodes.paragraph.create(null, schema.text('t')))),
    ])
    const md = canonicalMarkdown(doc)
    expect(parse(md).doc.childCount).toBe(3)
    expect(parse(md).doc.child(2).type.name).toBe('taskList')
  })
  test('L-7: a to-do list then a bullet list, saved and reloaded twice, keeps both', () => {
    const md = '# T\n\n- [ ] t\n\n* b\n'
    expect(edited(md)).toBe(md)
    expect(parse(edited(md)).doc.childCount).toBe(3)
  })
  test('two numbered lists in a row stay two lists', () => {
    const md = '# T\n\n1. a\n\n1) b\n'
    expect(edited(md)).toBe(md)
  })
})

describe('mapping', () => {
  test('the first # line is the title; a later one is a heading', () => {
    const doc = parse(blocks.title).doc
    expect([doc.child(0).type.name, doc.child(0).textContent, doc.child(2).type.name]).toEqual([
      'title',
      'Harbor 2.5 kickoff',
      'heading',
    ])
  })
  test('a note without a # line gets an empty title, written as nothing', () => {
    const n = parse('Just text.\n')
    expect([n.doc.child(0).type.name, n.doc.child(0).content.size]).toEqual(['title', 0])
  })
  test('a new title goes first, a blank line before what was there', () => {
    const n = parse('Just text.\n')
    const doc = n.doc.copy(n.doc.content.replaceChild(0, schema.nodes.title.create(null, schema.text('New'))))
    expect(serializeMarkdown({ ...n, doc })).toBe('# New\n\nJust text.\n')
  })
  test('callout icon', () => {
    const c = body(blocks['callout with an icon'])
    expect([c.attrs.kind, c.attrs.icon, c.textContent]).toEqual(['note', '💡', 'The dashboards moved.'])
  })
  test('a callout\'s text after the marker that is not an emoji stays text', () =>
    expect(body('> [!note] Heads up\n').attrs.icon).toBeNull())
  test('background colour mark', () => {
    let bg = ''
    parse(blocks['background colour']).doc.descendants((n) => {
      bg ||= n.marks.find((m) => m.type.name === 'bgColor')?.attrs.color ?? ''
    })
    expect(bg).toBe('amber')
  })
  test('image block', () => {
    const img = body(blocks['image block with a caption'])
    expect([img.type.name, img.attrs.src, img.textContent]).toEqual([
      'imageBlock',
      'https://example.com/p95.png',
      'p95 latency during the 2.4 release',
    ])
  })
  test('an inline picture beside text stays inline', () => expect(types('See ![a](https://x.io/a.png) here\n')).toContain('image'))
  test('a toggle written in one HTML block, as the mockup has it', () => {
    const md = '<details><summary>Why not December?</summary>\nThe holiday freeze runs until 4 Jan.\n</details>\n'
    const t = body(md)
    expect([t.type.name, t.child(0).textContent, t.child(1).textContent]).toEqual([
      'details',
      'Why not December?',
      'The holiday freeze runs until 4 Jan.',
    ])
    expect(serializeMarkdown(parse(md))).toBe(md)
  })
  test('origins know their lines, for History', () => {
    const n = parse('# T\n\nOne\n\n- a\n- b\n')
    expect([1, 2].map((i) => n.origins.get(n.doc.child(i))!.lines)).toEqual([
      [2, 3],
      [4, 6],
    ])
  })
  test('to-do list', () => expect(types(blocks['to-do'])).toContain('taskItem'))
  test('a list mixing tasks and bullets stays a bullet list', () =>
    expect(types('- [ ] task\n- bullet\n')).not.toContain('taskList'))
  test('toggle', () => expect(types(blocks.toggle)).toEqual(expect.arrayContaining(['details', 'detailsSummary'])))
  test('callout kind', () => {
    const c = body(blocks.callout)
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
  test('a note\'s own pictures: data images and https, never files or scripts (review 3)', () => {
    const srcs: string[] = []
    parse('![a](data:image/svg+xml;base64,PHN2Zy8+) ![b](file:///tmp/b.png) ![c](javascript:alert(1)) ![d](https://x.io/d.png)\n').doc.descendants((n) => {
      if (n.type.name === 'image') srcs.push(n.attrs.src)
    })
    expect(srcs).toEqual(['data:image/svg+xml;base64,PHN2Zy8+', 'https://x.io/d.png'])
  })
  test('code language', () => expect(body(blocks['code with language']).attrs.language).toBe('swift'))
  test('table shape', () => {
    const t = body(blocks.table)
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
    const doc = n.doc.copy(n.doc.content.replaceChild(1, schema.nodes.paragraph.create(null, schema.text('new'))))
    expect(serializeMarkdown({ ...n, doc })).toBe('---\nkey: value\n---\nnew\n')
  })
  test('an empty block', () => expect(serializeMarkdown(parse('---\n---\ntext\n'))).toBe('---\n---\ntext\n'))
})

describe('pasting', () => {
  test('Markdown is told from plain prose', () => {
    expect(looksLikeMarkdown('# Today\n- [ ] milk')).toBe(true)
    expect(looksLikeMarkdown('see [[Today]]')).toBe(true)
    expect(looksLikeMarkdown('Just a sentence, nothing more.')).toBe(false)
    expect(looksLikeMarkdown('- milk\n- eggs')).toBe(true)
    expect(looksLikeMarkdown('1. Plan\n2. Build')).toBe(true)
  })
  test('one list-like line of prose is not Markdown', () => {
    expect(looksLikeMarkdown('- and then it rained')).toBe(false)
    expect(looksLikeMarkdown('2026. was good')).toBe(false)
    expect(looksLikeMarkdown('2026. was good\n2027. will be better')).toBe(false)
  })
  test("pasted Markdown's own title is a heading, not a second title", () => {
    const slice = markdownSlice(schema, '# Groceries\n\n- milk\n')
    const names: string[] = []
    slice.content.forEach((b) => names.push(b.type.name))
    expect(names[0]).toBe('heading')
    expect(slice.content.firstChild?.attrs.level).toBe(1)
    expect(slice.content.firstChild?.textContent).toBe('Groceries')
    expect(names).not.toContain('title')
  })
})
