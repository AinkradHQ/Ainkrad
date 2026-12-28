// The senior review's Markdown items: safe names in the source, edits made elsewhere kept, moved blocks and lists
// that don't merge, table alignment, footnotes, headings 4–6.
import { describe, expect, test } from 'vitest'
import { getSchema } from '@tiptap/core'
import { extensions } from '../src/extensions'
import { adoptOrigins, parseMarkdown, serializeMarkdown } from '../src/markdown'

const schema = getSchema(extensions())
const parse = (md: string) => parseMarkdown(schema, md)
const written = (md: string) => serializeMarkdown(parse(md))
const attrsOf = (md: string, type: string) => {
  const out: Record<string, unknown>[] = []
  parse(md).doc.descendants((n) => {
    if (n.type.name === type) out.push(n.attrs)
    n.marks.forEach((m) => m.type.name === type && out.push(m.attrs))
  })
  return out
}

describe('names from a note are never markup (review 1, 2)', () => {
  test('a fence language is a language name or nothing', () => {
    expect(attrsOf('```"><img src=x onerror=alert(1)>\nx\n```\n', 'codeBlock')[0].language).toBeNull()
    expect(attrsOf('```c++\nx\n```\n', 'codeBlock')[0].language).toBe('c++')
    expect(attrsOf('```objective-c\nx\n```\n', 'codeBlock')[0].language).toBe('objective-c')
  })
  test('a colour is a house colour name, else grey', () => {
    expect(attrsOf('<span data-color="red">a</span>\n', 'textColor')[0].color).toBe('red')
    expect(attrsOf('<span data-bg="x&quot;><b>">a</span>\n', 'bgColor')).toEqual([])
  })
  test('script links and file links stay text', () => {
    expect(attrsOf('[a](javascript:alert(1))\n', 'link')).toEqual([])
    expect(attrsOf('[a](file:///etc/passwd)\n', 'link')).toEqual([])
    expect(attrsOf('[a](data:text/html,x)\n', 'link')).toEqual([])
    expect(attrsOf('[a](https://example.com)\n', 'link')[0].href).toBe('https://example.com')
  })
})

describe('the same note changed elsewhere (review 4)', () => {
  test('a formatting-only change elsewhere is kept, not reverted to this Mac’s source', () => {
    const mine = parse('# T\n\nSome *words* here.\n')
    const theirs = parseMarkdown(schema, "# T\n\nSome _words_ here.\n", mine.origins)
    // The page keeps its own nodes where the content is equal (they are), so their origins must be the fresh ones.
    adoptOrigins(mine.doc, theirs, mine.origins)
    expect(serializeMarkdown({ ...theirs, doc: mine.doc, origins: mine.origins })).toBe('# T\n\nSome _words_ here.\n')
  })
})

describe('blocks that move or lose a neighbour stay apart (review 5, 6)', () => {
  test('a paragraph moved right under another keeps its own paragraph', () => {
    const n = parse('# T\n\nFirst\n\n## Heading\nAttached\n')
    // Move "Attached" (written straight under the heading) to after "First".
    const [heading, attached] = [2, 3].map((i) => n.doc.child(i))
    const doc = n.doc.copy(n.doc.content.replaceChild(2, attached).replaceChild(3, heading))
    const again = parse(serializeMarkdown({ ...n, doc })).doc
    expect(again.childCount).toBe(4)
    expect(again.child(2).textContent).toBe('Attached')
  })
  test('two lists with one marker stay two when the block between them is deleted', () => {
    const n = parse('# T\n\n- a\n\nBetween\n\n- [ ] b\n')
    const doc = n.doc.copy(n.doc.content.cut(0, n.doc.child(0).nodeSize + n.doc.child(1).nodeSize).append(n.doc.content.cut(n.doc.content.size - n.doc.lastChild!.nodeSize)))
    const out = serializeMarkdown({ ...n, doc })
    const again = parse(out).doc
    expect(again.childCount).toBe(3)
    expect(again.child(2).type.name).toBe('taskList')
  })
})

describe('tables, footnotes, headings (review 7, 8, nits)', () => {
  test('a column’s alignment is kept on its header and written back', () => {
    const md = '# T\n\n| L | C | R |\n|:--|:-:|--:|\n| a | b | c |\n'
    expect(attrsOf(md, 'tableHeader').map((a) => a.align)).toEqual(['left', 'center', 'right'])
    const n = parse(md)
    const edited = serializeMarkdown({ ...n, origins: new WeakMap() })
    expect(edited).toContain('| :--- | :---: | ---: |')
  })
  test('a footnote stays a footnote, never a link', () => {
    const md = '# T\n\nSee the note[^1].\n\n[^1]: The footnote.\n'
    expect(attrsOf(md, 'link')).toEqual([])
    const n = parse(md)
    expect(serializeMarkdown({ ...n, origins: new WeakMap() })).toBe(md)
  })
  test('headings 4 to 6 keep their level', () => {
    expect(written('# T\n\n#### Four\n\n###### Six\n')).toBe('# T\n\n#### Four\n\n###### Six\n')
    expect(attrsOf('# T\n\n#### Four\n', 'heading')[0].level).toBe(4)
  })
})
