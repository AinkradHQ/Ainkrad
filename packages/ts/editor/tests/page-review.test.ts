// @vitest-environment jsdom
// The senior review's page items: no markup from a note or the bridge, malformed messages ignored, edits made
// elsewhere kept on the open note, input methods across a note switch, Redo, the toolbar built once.
import { beforeAll, describe, expect, test, vi } from 'vitest'

/* eslint-disable @typescript-eslint/no-explicit-any */
let L: any
let E: any
const posted: any[] = []
const send = (m: unknown) => L.receive(JSON.stringify(m))
const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms))
let n = 0
const load = (markdown: string, id = `n${++n}`, version = 1) => send({ type: 'setDocument', noteId: id, markdown, version })
const markdown = () => send({ type: 'getMarkdown' }) as string
const at = (text: string) => {
  let p = -1
  E.state.doc.descendants((node: any, pos: number) => {
    if (p < 0 && node.isText && node.text.includes(text)) p = pos + node.text.indexOf(text)
  })
  return p
}

beforeAll(async () => {
  document.body.innerHTML =
    '<main id="page"><div id="column"><div id="editor"></div></div><div id="end"></div></main><div id="pops"></div>'
  const rect = () => ({ x: 0, y: 0, top: 0, left: 0, right: 10, bottom: 10, width: 10, height: 10, toJSON() {} })
  Range.prototype.getBoundingClientRect = rect as any
  Range.prototype.getClientRects = (() => [rect()]) as any
  document.elementFromPoint = () => null
  window.scrollTo = () => {}
  Element.prototype.scrollIntoView = () => {}
  ;(window as any).webkit = { messageHandlers: { lore: { postMessage: (m: unknown) => posted.push(m) } } }
  await import('../src/main')
  L = (window as any).lore
  E = L.editor
})

describe('no markup from a note (review 1, 2)', () => {
  test('a code block’s language is drawn as text', () => {
    E.commands.setContent({
      type: 'doc',
      content: [{ type: 'title' }, { type: 'codeBlock', attrs: { language: '<img src=x onerror=alert(1)>' } }],
    })
    expect(document.querySelector('.cbk img')).toBeNull()
  })
  test('a colour name is a house colour, never markup', () => {
    load('# T\n\nwords\n')
    E.chain().setTextSelection({ from: at('words'), to: at('words') + 5 }).setMark('textColor', { color: '"><img src=x>' }).run()
    expect(document.querySelector('.doc img, .seltb img')).toBeNull()
    expect(document.querySelector('.doc span[data-color]')!.getAttribute('data-color')).toBe('grey')
  })
})

describe('the bridge (review 9, Mac round)', () => {
  test('a malformed message is ignored, and said so', () => {
    load('# Kept\n')
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    for (const bad of [{ type: 'setDocument', noteId: 3 }, { type: 'nope' }, { type: 'setTheme', tokens: 'x' }, 'x', null])
      expect(() => L.receive(JSON.stringify(bad))).not.toThrow()
    expect(L.receive('{not json')).toBeUndefined()
    expect(warn).toHaveBeenCalled()
    warn.mockRestore()
    expect(markdown()).toBe('# Kept\n')
  })
  test('Redo comes back through the bridge', () => {
    load('# T\n\nx\n')
    E.chain().focus().setTextSelection(at('x') + 1).insertContent('y').run()
    send({ type: 'undo' })
    expect(markdown()).toBe('# T\n\nx\n')
    send({ type: 'redo' })
    expect(markdown()).toContain('xy')
  })
  test('the insert command and focus’s `at` are gone (protocol 3, now 4)', () => {
    load('# T\n\nx\n')
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    send({ type: 'insert', text: 'z' })
    warn.mockRestore()
    expect(markdown()).toBe('# T\n\nx\n')
    expect(posted.find((m) => m.type === 'ready')?.protocol).toBe(4)
  })
})

describe('the open note changed elsewhere (review 4)', () => {
  test('a formatting-only change from Core is what the page writes next', async () => {
    load('# T\n\nSome *words* here.\n', 'same')
    load('# T\n\nSome _words_ here.\n', 'same')
    expect(markdown()).toBe('# T\n\nSome _words_ here.\n')
  })
  test('an edit elsewhere in another block stays when this Mac types', async () => {
    load('# T\n\nOne\n\nTwo\n', 'same2')
    load('# T\n\nOne\n\nTwo changed\n', 'same2')
    E.chain().focus().setTextSelection(at('One') + 3).insertContent('!').run()
    expect(markdown()).toBe('# T\n\nOne!\n\nTwo changed\n')
  })
})

describe('Undo after a change from another device (Mac lane)', () => {
  /** Types as the keyboard does: one text input per character, through ProseMirror's input path. */
  const type = (text: string) => {
    for (const ch of text) {
      const { from, to } = E.state.selection
      if (!E.view.someProp('handleTextInput', (f: any) => f(E.view, from, to, ch)))
        E.view.dispatch(E.state.tr.insertText(ch, from, to))
    }
  }
  test('Undo takes back only the typing; the block from the other device stays', async () => {
    load('# T\n\nMine\n', 'undo-sent')
    E.chain().focus().setTextSelection(at('Mine') + 4).run()
    type(' typed here')
    await tick(300)
    // Core merged this Mac's save with the other device's: the text comes back with both.
    send({ type: 'setDocument', noteId: 'undo-sent', markdown: markdown() + '\nFrom the other Mac\n', version: 2 })
    send({ type: 'undo' })
    expect(markdown()).toBe('# T\n\nMine\n\nFrom the other Mac\n')
  })
  test('while the typing is still waiting to be sent: both kept, the merge sent at once, Undo only the typing', async () => {
    load('# T\n\nMine\n', 'undo-pending')
    E.chain().focus().setTextSelection(at('Mine') + 4).run()
    type(' typed here')
    posted.length = 0
    // The other device's change, made on the text Swift has (without this Mac's unsent typing).
    send({ type: 'setDocument', noteId: 'undo-pending', markdown: '# T\n\nMine\n\nFrom the other Mac\n', version: 2 })
    expect(markdown()).toBe('# T\n\nMine typed here\n\nFrom the other Mac\n')
    expect(posted.filter((m) => m.type === 'changed').at(-1)?.markdown).toBe(markdown())
    send({ type: 'undo' })
    expect(markdown()).toBe('# T\n\nMine\n\nFrom the other Mac\n')
  })
})

test('both changed the same paragraph while typing waits: this Mac’s words are sent, nothing typed is replaced', () => {
  load('# T\n\nShared line\n', 'overlap')
  E.chain().focus().setTextSelection(at('line') + 4).insertContent(' mine').run()
  posted.length = 0
  send({ type: 'setDocument', noteId: 'overlap', markdown: '# T\n\nShared line theirs\n', version: 2 })
  expect(markdown()).toBe('# T\n\nShared line mine\n')
  expect(posted.filter((m) => m.type === 'changed').at(-1)?.markdown).toBe('# T\n\nShared line mine\n')
})

describe('the version this Mac’s text derives from (baseVersion, protocol 4)', () => {
  const lastChanged = () => posted.filter((m) => m.type === 'changed').at(-1)
  const typeAt = (text: string, after: string) =>
    E.chain().focus().setTextSelection(at(after) + after.length).insertContent(text).run()

  test('a change from elsewhere taken in cleanly: the next save is based on its version', () => {
    load('# T\n\nMine\n', 'bv-clean', 4)
    typeAt(' typed', 'Mine')
    posted.length = 0
    send({ type: 'setDocument', noteId: 'bv-clean', markdown: '# T\n\nMine\n\nTheirs\n', version: 5 })
    expect(lastChanged()).toMatchObject({ noteId: 'bv-clean', markdown: '# T\n\nMine typed\n\nTheirs\n', baseVersion: 5 })
  })

  test('both changed the same place: the save keeps the version this Mac started from, so Core flags it', () => {
    load('# T\n\nShared line\n', 'bv-overlap', 4)
    typeAt(' mine', 'line')
    posted.length = 0
    send({ type: 'setDocument', noteId: 'bv-overlap', markdown: '# T\n\nShared line theirs\n', version: 5 })
    expect(lastChanged()).toMatchObject({ markdown: '# T\n\nShared line mine\n', baseVersion: 4 })
  })

  test('another note: its saves are based on its own version', async () => {
    load('# One\n\na\n', 'bv-one', 9)
    load('# Two\n\nb\n', 'bv-two', 7)
    typeAt('c', 'b')
    posted.length = 0
    await tick(300)
    expect(lastChanged()).toMatchObject({ noteId: 'bv-two', baseVersion: 7 })
  })

  test('this Mac’s own save coming back at a new version moves the base too', async () => {
    load('# T\n\nx\n', 'bv-echo', 1)
    typeAt('y', 'x')
    await tick(300)
    const saved = lastChanged()!.markdown
    send({ type: 'setDocument', noteId: 'bv-echo', markdown: saved, version: 2 })
    typeAt('z', 'xy')
    posted.length = 0
    await tick(300)
    expect(lastChanged()).toMatchObject({ baseVersion: 2 })
  })

  test('this Mac’s own save coming back while more is typed moves the base as well', async () => {
    load('# T\n\nx\n', 'bv-typing', 1)
    typeAt('y', 'x')
    await tick(300)
    const saved = lastChanged()!.markdown
    typeAt('z', 'xy')
    send({ type: 'setDocument', noteId: 'bv-typing', markdown: saved, version: 2 })
    posted.length = 0
    await tick(300)
    expect(lastChanged()).toMatchObject({ markdown: '# T\n\nxyz\n', baseVersion: 2 })
  })

  test('a setDocument without its version is refused', () => {
    load('# Kept\n', 'bv-none', 1)
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    L.receive(JSON.stringify({ type: 'setDocument', noteId: 'other', markdown: '# Gone\n' }))
    warn.mockRestore()
    expect(markdown()).toBe('# Kept\n')
  })
})

describe('an input method across a note switch (Mac round)', () => {
  test('the old note’s composing words are sent for the old note, at once', () => {
    load('# Old\n\nx\n', 'old')
    E.chain().focus().setTextSelection(at('x') + 1).run()
    E.view.dom.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
    E.commands.insertContent('日本')
    posted.length = 0
    load('# New\n', 'new')
    const sent = posted.find((m) => m.type === 'changed')
    expect(sent?.noteId).toBe('old')
    expect(sent?.markdown).toContain('x日本')
  })
})

describe('the toolbar (review 11)', () => {
  test('is built once: its buttons stay the same elements across selections', () => {
    load('# T\n\nalpha beta\n')
    E.chain().setTextSelection({ from: at('alpha'), to: at('alpha') + 5 }).run()
    const bold = document.querySelector('.seltb [data-t=bold]')
    E.chain().setTextSelection({ from: at('beta'), to: at('beta') + 4 }).toggleBold().run()
    expect(document.querySelector('.seltb [data-t=bold]')).toBe(bold)
    expect(bold!.classList.contains('on')).toBe(true)
  })
})
