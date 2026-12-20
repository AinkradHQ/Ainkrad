// The selection toolbar: selecting text shows a small glass bar above it — Turn into ⌄ · Bold · Italic · Strike ·
// Code · Link · Colour. Link searches notes (a pick inserts a note chip) or takes a web link; Colour has six text
// and six background tones.
import type { Editor } from '@tiptap/core'
import { TextSelection } from '@tiptap/pm/state'
import { kindOf, turnInto, unitAt } from './blocks'
import { blockName, COLORS, houseColor, TURN } from './catalog'
import { hooks } from './hooks'
import { el, escapeHTML, icon, type Icon } from './icons'
import { Pop, Rows } from './pop'

const tools: [string, Icon, string][] = [
  ['bold', 'bold', 'Bold (⌘B)'],
  ['italic', 'italic', 'Italic (⌘I)'],
  ['strike', 'strike', 'Strikethrough (⇧⌘X)'],
  ['code', 'code', 'Inline code (⌘E)'],
  ['link', 'link', 'Link (⌘K)'],
]

const isURL = (s: string) => /^(https?:\/\/|mailto:)\S+$|^www\.\S+\.\S+$/i.test(s.trim())

/** Notes whose titles hold the words, best first: starts-with, then contains; `<mark>`s the match. */
export function matchNotes(query: string, limit = 6, open = '') {
  const q = query.trim().toLowerCase()
  // Never the note being written (a link to itself, audit L-17).
  const all = [...hooks.notes.values()].filter((n) => n.title.toLowerCase() !== open.toLowerCase())
  const hits = q ? all.filter((n) => n.title.toLowerCase().includes(q)) : all
  hits.sort((a, b) => Number(!a.title.toLowerCase().startsWith(q)) - Number(!b.title.toLowerCase().startsWith(q)))
  return hits.slice(0, limit).map((n) => {
    const i = q ? n.title.toLowerCase().indexOf(q) : -1
    const html =
      i < 0
        ? escapeHTML(n.title)
        : escapeHTML(n.title.slice(0, i)) +
          `<mark>${escapeHTML(n.title.slice(i, i + q.length))}</mark>` +
          escapeHTML(n.title.slice(i + q.length))
    return { ...n, html }
  })
}

export class SelectionToolbar {
  private bar = el('div', 'popg seltb')
  private pop: Pop | null = null
  private mode: string | null = null
  private keys: ((e: KeyboardEvent) => boolean) | null = null

  private turn: HTMLElement
  private turnName = document.createTextNode('Text')
  private buttons = new Map<string, HTMLElement>()
  private dot = el('span', 'cdot tc-default')

  // Built once; each paint only sets words and classes.
  constructor(private editor: Editor) {
    this.bar.hidden = true
    this.turn = el('button', 'btn plain sm')
    this.turn.dataset.t = 'turn'
    this.turn.append(this.turnName, el('span', '', icon('chev')).firstChild!)
    this.bar.append(this.turn, el('span', 'gap'))
    for (const [k, ic, help] of [...tools, ['color', 'color', 'Colour'] as const]) {
      const b = el('button', k === 'color' ? 'ib cbtn' : 'ib', icon(ic))
      b.dataset.t = k
      b.title = help
      if (k === 'color') b.append(this.dot)
      this.buttons.set(k, b)
      this.bar.append(b)
    }
    this.bar.addEventListener('mousedown', (e) => e.preventDefault())
    this.bar.addEventListener('click', (e) => {
      const b = (e.target as HTMLElement).closest<HTMLElement>('[data-t]')
      if (b) this.tool(b.dataset.t!)
    })
    document.getElementById('pops')!.append(this.bar)
  }

  /** After every transaction and focus change. */
  update() {
    const { state, view } = this.editor
    const sel = state.selection
    const show =
      this.editor.isEditable &&
      sel instanceof TextSelection &&
      !sel.empty &&
      !sel.$from.parent.type.spec.code &&
      sel.$from.parent.type.name !== 'title' &&
      !document.body.classList.contains('dragging-block')
    if (!show) return this.hide()
    this.paint()
    const a = view.coordsAtPos(sel.from)
    const b = view.coordsAtPos(sel.to)
    const w = this.bar.offsetWidth
    const left = Math.max(8, Math.min((a.left + b.right) / 2 - w / 2, document.documentElement.clientWidth - w - 8))
    this.bar.style.left = `${left + window.scrollX}px`
    // Above the words; under them when the page's top edge leaves no room (it was cut off there, audit L-14).
    const above = Math.min(a.top, b.top) - 46
    const top = above >= 8 ? above : Math.max(a.bottom, b.bottom) + 8
    this.bar.style.top = `${top + window.scrollY}px`
  }

  private paint() {
    const e = this.editor
    const unit = unitAt(e.state.doc, e.state.selection.from)
    const colour = e.getAttributes('textColor').color
    this.bar.hidden = false
    this.turnName.data = unit ? blockName(kindOf(unit, e.state.doc)) : 'Text'
    for (const [k, b] of this.buttons) b.classList.toggle('on', (k !== 'color' && e.isActive(k)) || this.mode === k)
    this.dot.className = `cdot tc-${colour ? houseColor(colour) : 'default'}`
  }

  hide() {
    if (this.pop?.open) return
    this.bar.hidden = true
    this.mode = null
  }

  /** Another note: the toolbar and its pop-up go, whatever was open. */
  reset() {
    this.pop?.close()
    this.bar.hidden = true
    this.mode = null
  }

  get isOpen() {
    return !this.bar.hidden
  }

  key(e: KeyboardEvent): boolean {
    if (this.keys && this.pop?.open) return this.keys(e)
    // ⌘K with words selected is Link; with none it goes on to the app (⌘K: go to a note).
    if (e.key === 'k' && e.metaKey && this.isOpen) {
      this.tool('link')
      return true
    }
    return false
  }

  private tool(name: string) {
    const c = this.editor.chain().focus()
    switch (name) {
      case 'bold':
        return c.toggleBold().run()
      case 'italic':
        return c.toggleItalic().run()
      case 'strike':
        return c.toggleStrike().run()
      case 'code':
        return c.toggleCode().run()
      default:
        return this.openPop(name)
    }
  }

  private openPop(mode: string) {
    const again = this.mode === mode
    this.pop?.close()
    if (again) return
    this.mode = mode
    this.pop = new Pop('tbpop', () => {
      this.pop = null
      this.keys = null
      this.mode = null
      this.update()
    }, (t) => this.bar.contains(t))
    if (mode === 'link') this.linkPop(this.pop)
    else if (mode === 'color') this.colourPop(this.pop)
    else this.turnPop(this.pop)
    this.paint()
    const b = this.bar.getBoundingClientRect()
    const btn = this.bar.querySelector<HTMLElement>(`[data-t="${mode}"]`)!.getBoundingClientRect()
    this.pop.place({ left: mode === 'color' ? btn.left - 8 : b.left, top: b.top, right: b.right, bottom: b.bottom })
  }

  private close() {
    this.pop?.close()
    this.editor.commands.focus()
  }

  private turnPop(pop: Pop) {
    const doc = this.editor.state.doc
    const unit = unitAt(doc, this.editor.state.selection.from)
    const kind = unit && kindOf(unit, doc)
    pop.box.style.width = '220px'
    pop.box.innerHTML =
      '<div class="mh">Turn into</div>' +
      TURN.map(
        ([k, name, , ic], i) =>
          `<button class="mi${k === kind ? ' on' : ''}" data-i="${i}">${icon(ic)}<span class="g">${name}</span></button>`,
      ).join('')
    const rows = new Rows(pop.box, () => TURN.length, (i) => {
      this.close()
      if (unit) turnInto(this.editor, unit, TURN[i][0])
    })
    this.keys = (e) => (e.key === 'Escape' ? (this.close(), true) : rows.key(e))
  }

  private colourPop(pop: Pop) {
    const e = this.editor
    const text = e.getAttributes('textColor').color ?? 'default'
    const bg = e.getAttributes('bgColor').color ?? 'default'
    const all = [...COLORS.map(([k, n]) => ['textColor', k, n] as const), ...COLORS.map(([k, n]) => ['bgColor', k, `${n} background`] as const)]
    pop.box.style.width = '220px'
    const row = ([mark, k, name]: (typeof all)[number], i: number) =>
      `<button class="mi" data-i="${i}"><span class="sw2 ${mark === 'textColor' ? 'tc' : 'bg'}-${k}">A</span><span class="g">${name}</span>${
        (mark === 'textColor' ? text : bg) === k ? `<span class="ck">${icon('check')}</span>` : ''
      }</button>`
    pop.box.innerHTML =
      '<div class="mh">Text colour</div>' +
      all.slice(0, 6).map(row).join('') +
      '<div class="mh">Background</div>' +
      all.slice(6).map((r, i) => row(r, i + 6)).join('')
    const rows = new Rows(pop.box, () => all.length, (i) => {
      const [mark, k] = all[i]
      const c = e.chain().focus()
      ;(k === 'default' ? c.unsetMark(mark) : c.setMark(mark, { color: k })).run()
      this.close()
    })
    this.keys = (ev) => (ev.key === 'Escape' ? (this.close(), true) : rows.key(ev))
  }

  private linkPop(pop: Pop) {
    const e = this.editor
    const had = e.getAttributes('link').href as string | undefined
    pop.box.style.width = '340px'
    pop.box.innerHTML = `<label class="field">${icon('link')}<input placeholder="Paste a link, or search notes"></label><div class="lrows"></div>`
    const input = pop.box.querySelector('input')!
    input.value = had ?? ''
    const list = pop.box.querySelector<HTMLElement>('.lrows')!
    let picks: (() => void)[] = []
    const rows = new Rows(list, () => picks.length, (i) => picks[i]())
    const render = () => {
      const q = input.value.trim()
      const notes = isURL(q) ? [] : matchNotes(q, 5, e.state.doc.firstChild?.textContent ?? '')
      picks = []
      let html = ''
      if (notes.length) {
        html += '<div class="mh">Notes</div>'
        for (const n of notes) {
          const i = picks.push(() => this.linkNote(n.title)) - 1
          html += `<button class="kr" data-i="${i}">${icon('note')}<span class="g"><b>${n.html}</b></span><span class="k">${escapeHTML(n.folder ?? '')}</span></button>`
        }
      }
      html += '<div class="mh">Web</div>'
      if (isURL(q)) {
        const i = picks.push(() => this.linkURL(q)) - 1
        html += `<button class="kr" data-i="${i}">${icon('web')}<span class="g"><b>Link to ${escapeHTML(q)}</b></span></button>`
      } else html += `<div class="kr off">${icon('web')}<span class="g"><b>Paste a URL to link the web</b></span></div>`
      if (had) {
        const i = picks.push(() => (e.chain().focus().extendMarkRange('link').unsetLink().run(), this.close())) - 1
        html += `<button class="kr" data-i="${i}">${icon('trash')}<span class="g"><b>Remove the link</b></span></button>`
      }
      list.innerHTML = html
      rows.set(0)
    }
    input.addEventListener('input', render)
    input.addEventListener('keydown', (ev) => {
      if (ev.key === 'Escape') this.close()
      else if (rows.key(ev)) ev.preventDefault()
    })
    render()
    setTimeout(() => input.focus())
  }

  private linkURL(url: string) {
    const href = /^www\./i.test(url) ? `https://${url}` : url
    this.editor.chain().focus().extendMarkRange('link').setLink({ href }).run()
    this.close()
  }

  private linkNote(title: string) {
    const { state } = this.editor
    const node = state.schema.nodes.noteLink.create({ title })
    this.editor.view.dispatch(state.tr.replaceSelectionWith(node, false))
    this.close()
  }
}
