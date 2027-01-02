// @vitest-environment jsdom
// The page as a person drives it: the second Lore audit's editor rows (Docs/Audits/2026-12-20-lore-e2e-audit.md),
// each pinned by the behaviour it asks for. jsdom has no layout: rectangles are stubbed, so positions are tested
// only where the rule is arithmetic (the toolbar stays inside the page).
import { beforeAll, describe, expect, test } from 'vitest'
import { insertBlock, unitAt } from '../src/blocks'
import { hooks } from '../src/hooks'

/* eslint-disable @typescript-eslint/no-explicit-any */
let L: any
let E: any
const posted: any[] = []
const send = (m: unknown) => L.receive(JSON.stringify(m))
const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms))
let n = 0
const load = (markdown: string) => send({ type: 'setDocument', noteId: `n${++n}`, markdown, version: 1 })
const markdown = () => send({ type: 'getMarkdown' }) as string
const at = (text: string) => {
  let p = -1
  E.state.doc.descendants((node: any, pos: number) => {
    if (p < 0 && node.isText && node.text.includes(text)) p = pos + node.text.indexOf(text)
  })
  return p
}
const mod = () => (/Mac/.test(navigator.platform) ? { metaKey: true } : { ctrlKey: true })
const key = (k: string, extra: KeyboardEventInit = {}) =>
  E.view.dom.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true, ...extra }))
const caret = (pos: number) => E.chain().focus().setTextSelection(pos).run()
const ui = () => L.ui

beforeAll(async () => {
  document.body.innerHTML =
    '<main id="page"><div id="column"><div id="editor"></div></div><div id="end"></div></main><div id="pops"></div>'
  const rect = () => ({ x: 0, y: 0, top: 0, left: 0, right: 10, bottom: 10, width: 10, height: 10, toJSON() {} })
  Range.prototype.getBoundingClientRect = rect as any
  Range.prototype.getClientRects = (() => [rect()]) as any
  document.elementFromPoint = () => null
  window.scrollTo = () => {}
  window.scrollBy = () => {}
  Element.prototype.scrollIntoView = () => {}
  ;(window as any).webkit = { messageHandlers: { lore: { postMessage: (m: unknown) => posted.push(m) } } }
  await import('../src/main')
  L = (window as any).lore
  E = L.editor
})

describe('the block menu', () => {
  const open = (text: string) => {
    const unit = unitAt(E.state.doc, at(text))
    ui().gutter.show(unit)
    ui().gutter.openMenu(unit)
  }

  test('L-3: Turn into works with the mouse', async () => {
    load('# T\n\nTurn me\n')
    open('Turn me')
    await tick()
    document.querySelector('.blockmenu .mi')!.dispatchEvent(new MouseEvent('mouseenter'))
    const h2 = [...document.querySelectorAll('.menu:not(.blockmenu) .mi')].find((b) => b.textContent === 'Heading 2')!
    h2.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))
    h2.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    expect(markdown()).toBe('# T\n\n## Turn me\n')
  })

  test('L-3: and with the keys: → opens it, ↑↓ move, ↩ turns', async () => {
    load('# T\n\nTurn me\n')
    open('Turn me')
    await tick()
    key('ArrowRight')
    key('ArrowDown')
    key('ArrowDown')
    key('Enter')
    expect(markdown()).toBe('# T\n\n## Turn me\n')
  })

  test('L-22: ⌫ runs Delete', async () => {
    load('# T\n\nKeep\n\nGone\n')
    open('Gone')
    await tick()
    key('Backspace')
    expect(markdown()).toBe('# T\n\nKeep\n')
    expect(document.querySelector('.blockmenu')).toBeNull()
  })

  test('L-19: Copy Link to Block copies a link to the note, never a heading link no note answers', async () => {
    load('# Harbor notes\n\n## Goals\n')
    let copied = ''
    const was = hooks.copy
    hooks.copy = (text) => (copied = text)
    open('Goals')
    await tick()
    ;[...document.querySelectorAll('.blockmenu .mi')].find((b) => b.textContent?.includes('Copy Link'))!
      .dispatchEvent(new MouseEvent('click', { bubbles: true }))
    hooks.copy = was
    expect(copied).toBe('[[Harbor notes]]')
  })

  test('L-13: another note closes the menu and the toolbar’s pop-up', async () => {
    load('# T\n\nSome words here\n')
    open('Some words')
    load('# Other\n')
    expect(document.querySelector('.blockmenu')).toBeNull()
    load('# T\n\nSome words here\n')
    E.chain().setTextSelection({ from: at('Some'), to: at('Some') + 4 }).run()
    ;(document.querySelector('.seltb [data-t=color]') as HTMLElement).click()
    expect(document.querySelector('.tbpop')).not.toBeNull()
    load('# Other\n')
    expect(document.querySelector('.tbpop')).toBeNull()
  })

  test('L-23: the dragged block stays dimmed while the page redraws', async () => {
    load('# T\n\nOne\n\nTwo\n')
    const unit = unitAt(E.state.doc, at('One'))
    ui().gutter.show(unit)
    const grip = document.querySelectorAll('.gut .bh')[1]
    grip.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: 0, clientY: 0 }))
    document.dispatchEvent(new MouseEvent('mousemove', { clientX: 40, clientY: 40 }))
    E.view.dispatch(E.state.tr.setMeta('any', 1))
    await tick(10)
    expect(E.view.nodeDOM(unit!.pos).classList.contains('dragging')).toBe(true)
    document.dispatchEvent(new MouseEvent('mouseup', { clientX: 0, clientY: 0 }))
  })
})

describe('blocks', () => {
  test('L-4: ↩ in a toggle’s title opens it and goes inside', () => {
    load('# T\n\n<details>\n<summary>Why</summary>\n\nBecause\n\n</details>\n')
    caret(at('Why') + 3)
    key('Enter')
    expect(E.state.selection.$from.parent.textContent).toBe('Because')
    expect(document.querySelector('.tg')!.classList.contains('open')).toBe(true)
  })

  test('L-4: a toggle made with / is open, its body reachable', () => {
    load('# T\n\nWhy\n')
    insertBlock(E, unitAt(E.state.doc, at('Why'))!, 'toggle')
    expect(document.querySelector('.tg')!.classList.contains('open')).toBe(true)
  })

  test('L-5, L-18: a new image takes the caret in its link field, and its caption shows once embedded', () => {
    load('# T\n\nx\n')
    insertBlock(E, unitAt(E.state.doc, at('x'))!, 'img')
    const input = document.querySelector('.drop input') as HTMLInputElement
    expect(document.activeElement).toBe(input)
    input.value = 'https://example.com/a.png'
    ;(document.querySelector('.drop .btn.pro') as HTMLElement).click()
    const caption = document.querySelector('.imgb figcaption') as HTMLElement
    expect(caption.hidden).toBe(false)
  })

  test('L-10: an http link is refused with a word; a picture that fails shows a calm placeholder', () => {
    load('# T\n\nx\n')
    insertBlock(E, unitAt(E.state.doc, at('x'))!, 'img')
    const input = document.querySelector('.drop input') as HTMLInputElement
    input.value = 'http://example.com/a.png'
    ;(document.querySelector('.drop .btn.pro') as HTMLElement).click()
    expect(document.querySelector('.drop .derr')?.textContent).toMatch(/https/)
    expect(markdown()).not.toContain('http://')
    load('# T\n\n![web](https://example.com/missing.png)\n')
    document.querySelector('.imgb img')!.dispatchEvent(new Event('error'))
    expect(document.querySelector('.imgb .imgerr')?.textContent).toMatch(/Couldn’t load the picture/)
    expect((document.querySelector('.imgb img') as HTMLElement | null)?.isConnected ?? false).toBe(false)
  })

  test('L-16: a caption keeps what is typed, Markdown and [[ included', () => {
    load('# T\n\n![](https://example.com/a.png)\n')
    const view = E.view
    const type = (text: string) => {
      const { from, to } = view.state.selection
      if (!view.someProp('handleTextInput', (f: any) => f(view, from, to, text)))
        view.dispatch(view.state.tr.insertText(text, from, to))
    }
    let caption = -1
    E.state.doc.descendants((node: any, pos: number) => {
      if (node.type.name === 'imageBlock') caption = pos + 1
    })
    caret(caption)
    for (const ch of '**b** [[x]]') type(ch)
    expect(markdown()).toBe('# T\n\n![\\*\\*b\\*\\* \\[\\[x\\]\\]](https://example.com/a.png)\n')
  })

  test('L-12: each callout kind draws its own tone and icon', () => {
    load('# T\n\n> [!note]\n> a\n\n> [!warning]\n> b\n\n> [!tip]\n> c\n')
    const calls = [...document.querySelectorAll('.cal')] as HTMLElement[]
    expect(calls.map((c) => c.dataset.kind)).toEqual(['note', 'warning', 'tip'])
    expect(new Set(calls.map((c) => c.querySelector('.calic')!.textContent)).size).toBe(3)
  })

  test('L-26: a missing chip’s hint quotes the title', () => {
    hooks.notes = new Map([['other', { title: 'Other', folder: null }]])
    load('# T\n\nSee [[Not a note yet]]\n')
    expect((document.querySelector('.pchip') as HTMLElement).title).toBe('No note called “Not a note yet” yet: click to create it')
    hooks.notes = new Map()
  })

  test('L-15: an Arabic list item runs right to left, so its marker sits on the line’s start side', () => {
    load('# T\n\n- مرحبا\n- [ ] مهمة\n- English\n')
    const items = [...document.querySelectorAll('.doc li')]
    expect(items.map((li) => li.getAttribute('dir'))).toEqual(['rtl', 'rtl', null])
  })
})

test('L-6: a to-do among a bulleted list’s items is drawn as a to-do (its box, no bullet)', () => {
  load('# T\n\n- [ ] a\n- b\n')
  const [todo, bullet] = [...document.querySelectorAll('.doc li')] as HTMLElement[]
  expect(todo.querySelector('input[type=checkbox]')).not.toBeNull()
  // The to-do is laid out as one (box beside words), the plain item as a bullet (room for its marker).
  expect(getComputedStyle(todo).display).toBe('flex')
  expect(getComputedStyle(bullet).paddingInlineStart || getComputedStyle(bullet).paddingLeft).toBe('24px')
  expect(getComputedStyle(todo).paddingLeft).not.toBe('24px')
})

describe('keys', () => {
  test('L-11: ⇧⌘7 is a bulleted list, ⇧⌘8 a numbered one', () => {
    load('# T\n\none\n\ntwo\n')
    caret(at('one'))
    key('&', { ...mod(), shiftKey: true, keyCode: 55 })
    caret(at('two'))
    key('*', { ...mod(), shiftKey: true, keyCode: 56 })
    expect(markdown()).toBe('# T\n\n- one\n\n1. two\n')
  })

  test('L-39: Tab in a code block indents', () => {
    load('# T\n\n```sh\nls\n```\n')
    caret(at('ls'))
    key('Tab', { keyCode: 9 })
    expect(markdown()).toContain('\tls')
  })

  test('L-35: ⌫ in an empty heading turns it into text', () => {
    load('# T\n\n## \n\nmore\n')
    let pos = -1
    E.state.doc.forEach((node: any, offset: number) => {
      if (node.type.name === 'heading') pos = offset + 1
    })
    caret(pos)
    key('Backspace', { keyCode: 8 })
    expect(E.state.selection.$from.parent.type.name).toBe('paragraph')
  })
})

describe('pop-ups and the bridge', () => {
  test('L-14: the toolbar stays inside the page at its top edge', () => {
    load('# T\n\nWords on the first line\n')
    E.chain().setTextSelection({ from: at('Words'), to: at('Words') + 5 }).run()
    expect(parseFloat((document.querySelector('.seltb') as HTMLElement).style.top)).toBeGreaterThanOrEqual(8)
  })

  test('L-17: [[ never offers the open note', () => {
    hooks.notes = new Map(
      ['Harbor deploy', 'Harbor standup'].map((title) => [title.toLowerCase(), { title, folder: 'Harbor' }]),
    )
    load('# Harbor deploy\n\nx\n')
    caret(at('x') + 1)
    E.commands.insertContent(' [[Harbor')
    const rows = [...document.querySelectorAll('.linkpick .kr b')].map((b) => b.textContent)
    expect(rows).toContain('Harbor standup')
    expect(rows).not.toContain('Harbor deploy')
    hooks.notes = new Map()
  })

  test('L-24: the / menu closes when the page loses focus', () => {
    load('# T\n\nx\n')
    caret(at('x') + 1)
    E.commands.insertContent(' /')
    expect(document.querySelector('.slash')).not.toBeNull()
    E.view.dom.dispatchEvent(new FocusEvent('blur'))
    expect(document.querySelector('.slash')).toBeNull()
  })

  test('L-21: no save is sent while an input method is composing', async () => {
    load('# T\n\nx\n')
    caret(at('x') + 1)
    posted.length = 0
    E.view.dom.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
    E.commands.insertContent('にほ')
    await tick(400)
    expect(posted.some((m) => m.type === 'changed')).toBe(false)
    E.view.dom.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: 'にほ' }))
    await tick(400)
    expect(posted.some((m) => m.type === 'changed')).toBe(true)
  })

  test('the page says while it holds typing, once per pause, so the app asks for it only then on quit', async () => {
    load('# T\n\nx\n')
    caret(at('x') + 1)
    posted.length = 0
    E.commands.insertContent('a')
    E.commands.insertContent('b')
    const typing = () => posted.filter((m) => m.type === 'typing')
    expect(typing()).toEqual([{ type: 'typing', holding: true }])
    await tick(400)
    expect(posted.at(-1).type).toBe('changed')
    // Typed and taken back within the pause: nothing to send, and the pause ends with holding: false.
    posted.length = 0
    E.commands.insertContent('c')
    const p = E.state.selection.from
    E.commands.deleteRange({ from: p - 1, to: p })
    await tick(400)
    expect(typing()).toEqual([
      { type: 'typing', holding: true },
      { type: 'typing', holding: false },
    ])
  })

  test('L-34: the Outline’s jump flashes the heading, and a redraw keeps the flash', async () => {
    load('# T\n\n## Goals\n\ntext\n')
    send({ type: 'jumpToHeading', text: 'Goals', nth: 0 })
    E.view.dispatch(E.state.tr.setMeta('any', 1))
    await tick(10)
    expect(document.querySelector('.doc h2')!.classList.contains('jump')).toBe(true)
  })
})

describe('styles', () => {
  test('L-33: a small picture keeps its own size, up to the column', () => {
    load('# T\n\n![a](https://example.com/a.png)\n')
    const img = document.querySelector('.imgb img') as HTMLElement
    expect(getComputedStyle(img).maxWidth).toBe('100%')
    expect(getComputedStyle(img).width).not.toBe('100%')
  })
  test('L-35: the checkbox follows the text size', () => {
    load('# T\n\n- [ ] a\n')
    const box = () => parseFloat(getComputedStyle(document.querySelector('.doc li input')!).width)
    const medium = box()
    document.documentElement.style.setProperty('--fs', '20px')
    expect(box()).toBeGreaterThan(medium * 1.2)
    document.documentElement.style.setProperty('--fs', '15px')
  })
})

describe('typed lists', () => {
  /** A character at a time, as a keyboard sends them; ↩ at every new line. */
  const type = (text: string) => {
    for (const ch of text) {
      if (ch === '\n') {
        key('Enter')
        continue
      }
      const { from, to } = E.state.selection
      const plain = () => E.state.tr.insertText(ch, from, to)
      if (!E.view.someProp('handleTextInput', (f: any) => f(E.view, from, to, ch, plain))) E.view.dispatch(plain())
    }
  }

  test('a marker typed on every line makes bullets and to-dos, never words', () => {
    load('# T\n\nstart\n')
    caret(at('start') + 'start'.length)
    type('\n- one\n- two\n- [ ] three\n[x] four\n- five')
    expect(markdown()).toBe('# T\n\nstart\n\n- one\n- two\n- [ ] three\n- [x] four\n- five\n')
  })
})

describe('template placeholders', () => {
  test('Tab steps through them and typing replaces one', () => {
    load('# T\n\n- {{first topic}}\n\nOwner {{who}}\n')
    caret(1)
    const selected = () => E.state.doc.textBetween(E.state.selection.from, E.state.selection.to)
    key('Tab')
    expect(selected()).toBe('{{first topic}}')
    key('Tab')
    expect(selected()).toBe('{{who}}')
    E.view.dispatch(E.state.tr.insertText('Ann'))
    expect(markdown()).toBe('# T\n\n- {{first topic}}\n\nOwner Ann\n')
    key('Tab', { shiftKey: true })
    expect(selected()).toBe('{{first topic}}')
  })

  test('in a code block Tab is still a tab', () => {
    load('# T\n\n{{who}}\n\n```\nrun\n```\n')
    caret(at('run'))
    key('Tab')
    expect(markdown()).toBe('# T\n\n{{who}}\n\n```\n\trun\n```\n')
  })

  test('in a table Tab still moves to the next cell', () => {
    load('# T\n\n{{who}}\n\n| a | b |\n| --- | --- |\n| c | d |\n')
    caret(at('c'))
    key('Tab')
    expect(E.state.selection.$from.parent.textContent).toBe('d')
  })

  test('at the start of a list item Tab still indents', () => {
    load('# T\n\n- {{who}}\n- two\n')
    caret(at('two'))
    key('Tab')
    expect(markdown()).toBe('# T\n\n- {{who}}\n  - two\n')
  })

  test('braces in inline code are no field', () => {
    load('# T\n\nWrite `{{ x }}` here\n')
    expect(document.querySelector('.doc .field')).toBeNull()
  })
})
