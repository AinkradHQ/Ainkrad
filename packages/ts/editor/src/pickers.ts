// The small pickers blocks open: a callout's emoji, a code block's language, the `[[` note picker, and the popover on
// a link to a note that doesn't exist yet (Create Note).
import type { Editor } from '@tiptap/core'
import { EMOJI, LANGS, languageName } from './catalog'
import { hooks } from './hooks'
import { escapeHTML, icon } from './icons'
import { foot, Pop, rectOf, Rows } from './pop'
import { matchNotes } from './toolbar'

type Post = (m: { type: 'openNote' | 'createNote'; title: string }) => void

export class Pickers {
  private pop: Pop | null = null
  private keys: ((e: KeyboardEvent) => boolean) | null = null
  private query: { from: number; to: number; q: string } | null = null
  private dismissed: number | null = null

  constructor(
    private editor: Editor,
    private post: Post,
  ) {}

  key(e: KeyboardEvent): boolean {
    return !!(this.pop?.open && this.keys?.(e))
  }

  close() {
    this.pop?.close()
  }

  private open(className: string, anchor: DOMRect | { left: number; top: number; right: number; bottom: number }) {
    this.pop?.close()
    const pop = new Pop(className, () => {
      if (this.pop === pop) {
        this.pop = null
        this.keys = null
        this.query = null
      }
    })
    this.pop = pop
    return () => pop.place(anchor)
  }

  // --- callout emoji ---

  emoji(pos: number, anchor: HTMLElement) {
    const node = this.editor.state.doc.nodeAt(pos)
    if (!node) return
    const place = this.open('emo', rectOf(anchor))
    const box = this.pop!.box
    box.innerHTML =
      `<div class="emh"><div class="tabs"><button class="on">Callout icon</button></div></div>` +
      `<label class="field">${icon('search')}<input placeholder="Search emoji"></label><div class="mh">Recent</div><div class="eg"></div>`
    const grid = box.querySelector<HTMLElement>('.eg')!
    const input = box.querySelector('input')!
    let shown = EMOJI
    const set = (e: string) => {
      this.editor.view.dispatch(this.editor.state.tr.setNodeAttribute(pos, 'icon', e))
      this.pop?.close()
      this.editor.commands.focus()
    }
    const rows = new Rows(grid, () => shown.length, (i) => set(shown[i][0]))
    const render = () => {
      const q = input.value.trim().toLowerCase()
      shown = EMOJI.filter(([, words]) => !q || words.includes(q))
      grid.innerHTML = shown
        .map(([e], i) => `<button class="eb${e === (node.attrs.icon ?? '💡') ? ' on' : ''}" data-i="${i}">${e}</button>`)
        .join('')
    }
    input.addEventListener('input', render)
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') this.pop?.close()
      else if (rows.key(e)) e.preventDefault()
    })
    render()
    place()
    setTimeout(() => input.focus())
  }

  // --- code language ---

  language(pos: number, anchor: HTMLElement) {
    const node = this.editor.state.doc.nodeAt(pos)
    if (!node) return
    const place = this.open('menu', rectOf(anchor))
    const box = this.pop!.box
    box.style.width = '200px'
    box.innerHTML = `<label class="field" style="margin:2px 2px 6px">${icon('search')}<input placeholder="Search languages"></label><div class="lrows"></div>`
    const input = box.querySelector('input')!
    const list = box.querySelector<HTMLElement>('.lrows')!
    const current = languageName(node.attrs.language)
    let shown = LANGS
    const set = (tag: string) => {
      this.editor.view.dispatch(this.editor.state.tr.setNodeAttribute(pos, 'language', tag || null))
      this.pop?.close()
      this.editor.commands.focus()
    }
    const rows = new Rows(list, () => shown.length, (i) => set(shown[i][1]))
    const render = () => {
      const q = input.value.trim().toLowerCase()
      shown = LANGS.filter(([name, tag]) => !q || name.toLowerCase().includes(q) || tag.includes(q))
      // A language the list lacks can still be typed: it becomes the fence tag as written.
      if (q && !shown.length) shown = [[input.value.trim(), input.value.trim()]]
      list.innerHTML = shown
        .map(
          ([name], i) =>
            `<button class="mi${name === current ? ' on' : ''}" data-i="${i}"><span class="g">${escapeHTML(name)}</span>${
              name === current ? `<span class="ck">${icon('check')}</span>` : ''
            }</button>`,
        )
        .join('')
      rows.set(0)
    }
    input.addEventListener('input', render)
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') this.pop?.close()
      else if (rows.key(e)) e.preventDefault()
    })
    render()
    place()
    setTimeout(() => input.focus())
  }

  // --- a link to a note ---

  /** A chip was clicked: open its note, or offer Create Note when there is none. */
  noteLink(title: string, anchor: HTMLElement) {
    if (hooks.notes.size === 0 || hooks.notes.has(title.toLowerCase())) return this.post({ type: 'openNote', title })
    const place = this.open('menu missing', rectOf(anchor))
    const box = this.pop!.box
    box.style.width = '260px'
    box.innerHTML =
      `<div class="mh">No note called “${escapeHTML(title)}” yet</div>` +
      `<button class="mi" data-i="0">${icon('plus')}<span class="g">Create Note<small>In the open note’s folder</small></span></button>`
    const rows = new Rows(box, () => 1, () => {
      this.post({ type: 'createNote', title })
      this.pop?.close()
    })
    rows.set(0)
    this.keys = (e) => (e.key === 'Escape' ? (this.pop?.close(), true) : rows.key(e))
    place()
  }

  // --- `[[` ---

  /** After every transaction: `[[words` before the caret opens the picker and filters it. */
  update() {
    const { $from, empty } = this.editor.state.selection
    const before = empty && $from.parent.isTextblock && !$from.parent.type.spec.code
      ? $from.parent.textBetween(Math.max(0, $from.parentOffset - 80), $from.parentOffset, '', '￼')
      : ''
    const m = /\[\[([^[\]\n￼]*)$/.exec(before)
    if (!m) {
      this.dismissed = null
      if (this.query) this.pop?.close()
      return
    }
    const from = $from.pos - m[0].length
    if (this.dismissed === from) return
    this.linkPicker({ from, to: $from.pos, q: m[1] })
  }

  private linkPicker(query: { from: number; to: number; q: string }) {
    const at = this.editor.view.coordsAtPos(query.from)
    if (!this.query || !this.pop?.open) this.open('menu linkpick', at)
    this.query = query
    const box = this.pop!.box
    box.style.width = '340px'
    const notes = matchNotes(query.q, 5, this.editor.state.doc.firstChild?.textContent ?? '')
    const picks: (() => void)[] = notes.map((n) => () => this.insertLink(n.title))
    let html = '<div class="mh">Link to a note</div>'
    html += notes
      .map((n, i) => `<button class="kr" data-i="${i}">${icon('note')}<span class="g"><b>${n.html}</b></span><span class="k">${escapeHTML(n.folder ?? '')}</span></button>`)
      .join('')
    const words = query.q.trim()
    if (words && !notes.some((n) => n.title.toLowerCase() === words.toLowerCase())) {
      const i = picks.push(() => this.insertLink(words, true)) - 1
      html += `<button class="kr" data-i="${i}">${icon('plus')}<span class="g"><b>Create “${escapeHTML(words)}”</b></span><span class="k">⌘↩</span></button>`
    }
    if (!picks.length) html += '<div class="knone">Type a note’s title.</div>'
    box.innerHTML = html + foot([[['↩'], 'link'], [['esc'], 'keep typing']])
    const rows = new Rows(box, () => picks.length, (i) => picks[i]())
    rows.set(0)
    this.keys = (e) => {
      if (e.key === 'Escape') {
        this.dismissed = query.from
        this.pop?.close()
        return true
      }
      if (e.key === 'Enter' && e.metaKey && words) {
        this.insertLink(words, true)
        return true
      }
      return rows.key(e)
    }
    this.pop!.place({ left: at.left, top: at.top, right: at.right, bottom: at.bottom })
  }

  private insertLink(title: string, create = false) {
    const q = this.query
    if (!q) return
    this.pop?.close()
    const node = this.editor.schema.nodes.noteLink.create({ title })
    this.editor.chain().focus().command(({ tr }) => (tr.replaceWith(q.from, q.to, node), true)).run()
    if (create) this.post({ type: 'createNote', title })
  }
}
