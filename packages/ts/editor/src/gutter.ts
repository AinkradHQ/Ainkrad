// Block handles: hovering a block shows + and ⋮⋮ in the left gutter. + adds a block below and opens the / menu
// (⌥-click: above). ⋮⋮ drags the block (it dims, a ghost follows, a thin blue line shows where it lands) or, clicked,
// opens its menu: Turn into, Duplicate, Copy Link to Block, Delete. A hovered table also gets its + row and + column.
import type { Editor } from '@tiptap/core'
import { Plugin, PluginKey, TextSelection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { duplicate, kindOf, move, remove, turnInto, unitAt, type Unit } from './blocks'
import { blockName, TURN } from './catalog'
import { hooks } from './hooks'
import { el, icon } from './icons'
import { Pop, rectOf, Rows } from './pop'
import type { SlashMenu } from './slash'

/** The block being dragged, dimmed: a decoration, since a class set on ProseMirror's own DOM goes at its next redraw. */
const dragKey = new PluginKey<number | null>('dragging')
const dragDim = new Plugin<number | null>({
  key: dragKey,
  state: {
    init: () => null,
    apply: (tr, pos) => {
      const meta = tr.getMeta(dragKey) as number | null | undefined
      if (meta !== undefined) return meta
      return pos == null ? null : tr.mapping.map(pos)
    },
  },
  props: {
    decorations: (state) => {
      const pos = dragKey.getState(state)
      const node = pos == null ? null : state.doc.nodeAt(pos)
      return node ? DecorationSet.create(state.doc, [Decoration.node(pos!, pos! + node.nodeSize, { class: 'dragging' })]) : null
    },
  },
})

export class Gutter {
  private handles = el('div', 'gut')
  private plus = el('button', 'bh', icon('plus'))
  private grip = el('button', 'bh', icon('grip'))
  private addRow = el('button', 'tadd r', icon('plus'))
  private addCol = el('button', 'tadd c', icon('plus'))
  private line = el('div', 'dropline')
  private unit: Unit | null = null
  private menu: Pop | null = null
  private sub: Pop | null = null
  private drag: { unit: Unit; x: number; y: number; moved: boolean; ghost?: HTMLElement; target?: [Unit | null, boolean] } | null =
    null

  constructor(
    private editor: Editor,
    private column: HTMLElement,
    private slash: SlashMenu,
  ) {
    this.plus.title = 'Click to add a block below · ⌥-click above'
    this.grip.title = 'Drag to move · Click for the menu'
    this.addRow.title = 'Add a row'
    this.addCol.title = 'Add a column'
    this.handles.append(this.plus, this.grip)
    column.append(this.handles, this.addRow, this.addCol, this.line)
    for (const b of [this.plus, this.grip, this.addRow, this.addCol]) b.addEventListener('mousedown', (e) => e.preventDefault())
    this.plus.addEventListener('click', (e) => this.add(e.altKey))
    this.grip.addEventListener('mousedown', (e) => this.startDrag(e))
    this.addRow.addEventListener('click', () => this.grow('row'))
    this.addCol.addEventListener('click', () => this.grow('column'))
    editor.registerPlugin(dragDim)
    document.addEventListener('mousemove', (e) => this.hover(e))
    document.addEventListener('mouseup', (e) => this.endDrag(e))
    this.hide()
  }

  /** The block under the pointer, by its height on the page (the gutter counts as the block's row). */
  private hover(e: MouseEvent) {
    if (this.drag) return this.dragMove(e)
    if (this.menu?.open || !this.editor.isEditable) return
    const box = this.editor.view.dom.getBoundingClientRect()
    if (e.clientY < box.top || e.clientY > box.bottom || e.clientX < box.left - 64 || e.clientX > box.right + 40)
      return this.hide()
    // Inside the text column (left of it lands on a checkbox or a marker, between blocks).
    const hit = this.editor.view.posAtCoords({ left: box.left + Math.min(80, box.width / 3), top: e.clientY })
    const unit = hit && unitAt(this.editor.state.doc, hit.inside >= 0 ? hit.inside : hit.pos)
    if (!unit) return this.hide()
    this.show(unit)
  }

  show(unit: Unit) {
    const dom = this.editor.view.nodeDOM(unit.pos) as HTMLElement | null
    if (!dom?.getBoundingClientRect) return this.hide()
    this.unit = unit
    const col = this.column.getBoundingClientRect()
    const r = dom.getBoundingClientRect()
    const text = dom.matches('p,h1,h2,h3,li') ? dom : (dom.querySelector('p,h1,h2,h3,pre,.tsum') ?? dom)
    const lh = Math.min(parseFloat(getComputedStyle(text).lineHeight) || 24, 40)
    const top = (text as HTMLElement).getBoundingClientRect().top - col.top + (lh - 26) / 2
    this.handles.style.top = `${Math.max(r.top - col.top, top)}px`
    this.handles.style.left = `${r.left - col.left - 56}px`
    this.handles.classList.add('on')
    const table = unit.node.type.name === 'table' ? (dom.querySelector('table') ?? dom) : null
    for (const b of [this.addRow, this.addCol]) b.classList.toggle('on', !!table)
    if (table) {
      const t = table.getBoundingClientRect()
      Object.assign(this.addCol.style, { left: `${t.right - col.left + 4}px`, top: `${t.top - col.top + 2}px`, height: `${t.height - 4}px` })
      Object.assign(this.addRow.style, { left: `${t.left - col.left + 2}px`, top: `${t.bottom - col.top + 4}px`, width: `${t.width - 4}px` })
    }
  }

  hide() {
    if (this.menu?.open || this.drag) return
    this.unit = null
    this.handles.classList.remove('on')
    this.addRow.classList.remove('on')
    this.addCol.classList.remove('on')
  }

  /** + : an empty block below (⌥: above), with the / menu open in it. */
  private add(above: boolean) {
    const unit = this.unit
    if (!unit) return
    const at = above ? unit.pos : unit.pos + unit.node.nodeSize
    const { state } = this.editor
    const node = unit.depth === 2 ? unit.node.type.createAndFill()! : state.schema.nodes.paragraph.create()
    const tr = state.tr.insert(at, node)
    tr.setSelection(TextSelection.near(tr.doc.resolve(at + 1)))
    this.editor.view.dispatch(tr)
    this.slash.openAt(this.editor.state.selection.from)
  }

  // --- drag ---

  private startDrag(e: MouseEvent) {
    if (!this.unit) return
    this.drag = { unit: this.unit, x: e.clientX, y: e.clientY, moved: false }
  }

  private siblings(unit: Unit): Unit[] {
    const doc = this.editor.state.doc
    const out: Unit[] = []
    const parentPos = unit.depth === 2 ? doc.resolve(unit.pos).before() : -1
    const parent = unit.depth === 2 ? doc.nodeAt(parentPos)! : doc
    const base = unit.depth === 2 ? parentPos + 1 : 0
    parent.forEach((node, offset) => {
      if (node.type.name !== 'title') out.push({ pos: base + offset, node, depth: unit.depth })
    })
    return out
  }

  private dragMove(e: MouseEvent) {
    const d = this.drag!
    if (!d.moved && Math.hypot(e.clientX - d.x, e.clientY - d.y) < 4) return
    const view = this.editor.view
    if (!d.moved) {
      d.moved = true
      view.dispatch(view.state.tr.setMeta(dragKey, d.unit.pos))
      d.ghost = el('div', 'bghost popg', icon('grip'))
      d.ghost.append(document.createTextNode(d.unit.node.textContent.slice(0, 80) || blockName(kindOf(d.unit, view.state.doc))))
      document.getElementById('pops')!.append(d.ghost)
      document.body.classList.add('dragging-block')
    }
    d.ghost!.style.left = `${e.clientX + window.scrollX + 12}px`
    d.ghost!.style.top = `${e.clientY + window.scrollY - 16}px`
    const col = this.column.getBoundingClientRect()
    const list = this.siblings(d.unit)
    let target: [Unit | null, boolean] = [list.at(-1) ?? null, true]
    for (const u of list) {
      const r = (view.nodeDOM(u.pos) as HTMLElement).getBoundingClientRect()
      if (e.clientY < r.top + r.height / 2) {
        target = [u, false]
        break
      }
    }
    d.target = target
    const [u, after] = target
    if (!u) return
    const r = (view.nodeDOM(u.pos) as HTMLElement).getBoundingClientRect()
    this.line.classList.add('on')
    this.line.style.top = `${(after ? r.bottom : r.top) - col.top - 2}px`
    this.line.style.left = `${r.left - col.left}px`
    this.line.style.width = `${r.width}px`
  }

  private endDrag(_e: MouseEvent) {
    const d = this.drag
    if (!d) return
    this.drag = null
    this.line.classList.remove('on')
    d.ghost?.remove()
    document.body.classList.remove('dragging-block')
    this.editor.view.dispatch(this.editor.state.tr.setMeta(dragKey, null))
    if (!d.moved) return this.openMenu(d.unit)
    if (d.target) move(this.editor, d.unit, d.target[0], d.target[1])
  }

  // --- the ⋮⋮ menu ---

  openMenu(unit: Unit) {
    const doc = this.editor.state.doc
    const kind = kindOf(unit, doc)
    // A click in the Turn into submenu is no click outside this menu (closing both before it landed, audit L-3).
    this.menu = new Pop('menu blockmenu', () => {
      this.sub?.close()
      this.menu = null
    }, (t) => this.grip.contains(t) || !!this.sub?.box.contains(t))
    const box = this.menu.box
    const items: [string, string, string, string, () => void][] = [
      ['turn', icon('retry'), 'Turn into', `<span class="k">${icon('chevR')}</span>`, () => this.openTurn(unit)],
      ['dup', icon('copy'), 'Duplicate', '<span class="k">⌘D</span>', () => (duplicate(this.editor, unit), this.menu?.close())],
      ['link', icon('link'), 'Copy Link to Block', '', () => {
        const link = this.blockLink(unit)
        hooks.copy(link, `Copied ${link}`)
        this.menu?.close()
      }],
      ['del', icon('trash'), 'Delete', '<span class="k">⌫</span>', () => {
        remove(this.editor, unit)
        this.menu?.close()
        hooks.toast('Deleted the block', true)
      }],
    ]
    box.innerHTML =
      `<div class="mh">${blockName(kind)}</div>` +
      items
        .map(
          ([id, ic, name, k], i) =>
            `${id === 'del' ? '<div class="msep"></div>' : ''}<button class="mi${id === 'del' ? ' dz' : ''}" data-i="${i}">${ic}<span class="g">${name}</span>${k}</button>`,
        )
        .join('')
    const rows = new Rows(box, () => items.length, (i) => items[i][4]())
    box.querySelector('[data-i="0"]')!.addEventListener('mouseenter', () => this.openTurn(unit))
    this.menuKeys = (e) => {
      // In the submenu: ↑↓ ↩ there, ← or Esc back.
      if (this.sub?.open && this.subKeys) {
        if (e.key === 'ArrowLeft' || e.key === 'Escape') return (this.sub.close(), true)
        return this.subKeys(e)
      }
      if (e.key === 'Escape') return (this.menu?.close(), true)
      // ⌫ is Delete's key, as the menu shows.
      if (e.key === 'Backspace' || e.key === 'Delete') return (items[3][4](), true)
      if ((e.key === 'ArrowRight' || e.key === 'Enter') && rows.active === 0) return (this.openTurn(unit), true)
      return rows.key(e)
    }
    const g = rectOf(this.grip)
    // A DOMRect's sides are getters: spelled out, not spread.
    this.menu.place({ left: g.left - 4, top: g.top, right: g.right, bottom: g.bottom }, 4)
  }

  menuKeys: ((e: KeyboardEvent) => boolean) | null = null
  private subKeys: ((e: KeyboardEvent) => boolean) | null = null

  /** Closes the ⋮⋮ menu (another note came). */
  closeMenu() {
    this.menu?.close()
  }

  key(e: KeyboardEvent): boolean {
    if (!this.menu?.open || !this.menuKeys) return false
    return this.menuKeys(e)
  }

  private openTurn(unit: Unit) {
    if (this.sub?.open) return
    const kind = kindOf(unit, this.editor.state.doc)
    this.sub = new Pop('menu', () => (this.sub = null), (t) => !!this.menu?.box.contains(t))
    this.sub.box.innerHTML = TURN.map(
      ([k, name, , ic], i) =>
        `<button class="mi${k === kind ? ' on' : ''}" data-i="${i}">${icon(ic)}<span class="g">${name}</span>${
          k === kind ? `<span class="ck">${icon('check')}</span>` : ''
        }</button>`,
    ).join('')
    const rows = new Rows(this.sub.box, () => TURN.length, (i) => {
      this.menu?.close()
      turnInto(this.editor, unit, TURN[i][0])
    })
    rows.set(0)
    this.subKeys = (e) => rows.key(e)
    const m = this.menu!.box.getBoundingClientRect()
    this.sub.place({ left: m.right + 4, top: m.top + 30, right: m.right, bottom: m.top + 30 }, 0)
  }

  /** `[[Note title]]`: a link that opens the note. Heading links come once a link can open a heading (audit L-19:
   *  `[[Note#Heading]]` read as a missing note of that name). */
  private blockLink(_unit: Unit): string {
    return `[[${this.editor.state.doc.firstChild?.textContent || 'Untitled'}]]`
  }

  // --- tables ---

  private grow(what: 'row' | 'column') {
    const unit = this.unit
    if (!unit || unit.node.type.name !== 'table') return
    const table = unit.node
    // The last cell (a new row goes under it, a new column right of it).
    const lastRow = table.lastChild!
    let cellPos = unit.pos + 1
    for (let i = 0; i < table.childCount - 1; i++) cellPos += table.child(i).nodeSize
    cellPos += 1
    for (let i = 0; i < lastRow.childCount - 1; i++) cellPos += lastRow.child(i).nodeSize
    const c = this.editor.chain().focus().setTextSelection(cellPos + 2)
    if (what === 'row') c.addRowAfter().run()
    else c.addColumnAfter().run()
    requestAnimationFrame(() => this.unit && this.show(unitAt(this.editor.state.doc, unit.pos + 1) ?? unit))
  }
}

