// Glass pop-ups the page draws over the note (the / menu, the block menu, the toolbar's pickers): one layer, placed by
// a rectangle, kept inside the window, closed by Esc or a click outside.
import { el } from './icons'

export interface Rect {
  left: number
  top: number
  right: number
  bottom: number
}

const layer = () => document.getElementById('pops') ?? document.body

export class Pop {
  readonly box: HTMLElement
  private outside = (e: MouseEvent) => {
    if (!this.box.contains(e.target as Node) && !this.keep?.(e.target as Node)) this.close()
  }

  constructor(
    className: string,
    private onClose: () => void = () => {},
    /** Clicks on these don't close it (the button that opened it). */
    private keep?: (target: Node) => boolean,
  ) {
    this.box = el('div', `popg ${className}`)
    this.box.addEventListener('mousedown', (e) => {
      // Clicks in a pop-up keep the editor's selection, except in its own fields.
      if (!(e.target as HTMLElement).closest('input')) e.preventDefault()
    })
    layer().append(this.box)
    // Only while still open: a pop-up closed in the same turn never leaves a listener behind.
    setTimeout(() => this.box.isConnected && document.addEventListener('mousedown', this.outside, true))
  }

  /** Below `at` (or above it when there's no room), its left edge at `at.left`, inside the window. */
  place(at: Rect, gap = 6, above = false) {
    const b = this.box
    b.style.left = '0px'
    b.style.top = '0px'
    const w = b.offsetWidth
    const h = b.offsetHeight
    const vw = document.documentElement.clientWidth
    const vh = window.innerHeight
    const sx = window.scrollX
    const sy = window.scrollY
    let top = above || (at.bottom + gap + h > vh && at.top - gap - h > 0) ? at.top - gap - h : at.bottom + gap
    top = Math.max(8, Math.min(top, vh - h - 8))
    const left = Math.max(8, Math.min(at.left, vw - w - 8))
    b.style.left = `${left + sx}px`
    b.style.top = `${top + sy}px`
  }

  close() {
    if (!this.box.isConnected) return
    document.removeEventListener('mousedown', this.outside, true)
    this.box.remove()
    this.onClose()
  }

  get open() {
    return this.box.isConnected
  }
}

/** A keyboard-driven list: ↑↓ move, ↩ picks; rows are buttons with `data-i`. */
export class Rows {
  active = 0
  constructor(
    private box: HTMLElement,
    private count: () => number,
    private pick: (i: number) => void,
  ) {
    box.addEventListener('mousemove', (e) => {
      const row = (e.target as HTMLElement).closest<HTMLElement>('[data-i]')
      if (row && Number(row.dataset.i) !== this.active) this.set(Number(row.dataset.i))
    })
    box.addEventListener('click', (e) => {
      const row = (e.target as HTMLElement).closest<HTMLElement>('[data-i]')
      if (row) this.pick(Number(row.dataset.i))
    })
  }

  set(i: number) {
    this.active = i
    this.box.querySelectorAll<HTMLElement>('[data-i]').forEach((r) => r.classList.toggle('on', Number(r.dataset.i) === i))
    this.box.querySelector<HTMLElement>(`[data-i="${i}"]`)?.scrollIntoView({ block: 'nearest' })
  }

  /** Handles ↑ ↓ ↩; true when it took the key. */
  key(e: KeyboardEvent): boolean {
    const n = this.count()
    if (!n) return false
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      this.set((this.active + (e.key === 'ArrowDown' ? 1 : n - 1)) % n)
      return true
    }
    if (e.key === 'Enter') {
      this.pick(this.active)
      return true
    }
    return false
  }
}

export const rectOf = (e: Element): Rect => e.getBoundingClientRect()

/** The keycap hints at a menu's foot: `[['↑', '↓'], 'move']`… */
export const foot = (parts: [string[], string][]) =>
  `<div class="kf">${parts
    .map(([keys, word]) => `<span>${keys.map((k) => `<span class="keycap">${k}</span>`).join('')} ${word}</span>`)
    .join('')}</div>`
