// The / menu: typing `/` at the start of a block or after a space opens it at the caret; the words after it filter;
// ↑↓ move, ↩ inserts, Esc closes and keeps the text.
import type { Editor } from '@tiptap/core'
import { insertBlock, unitAt } from './blocks'
import { matchBlocks, type BlockKind } from './catalog'
import { escapeHTML, icon } from './icons'
import { foot, Pop, Rows } from './pop'

export class SlashMenu {
  private pop: Pop | null = null
  private rows: Rows | null = null
  private range: { from: number; to: number; query: string } | null = null
  /** Esc closed it here: it stays closed until the caret leaves this `/`. */
  private dismissed: number | null = null
  private list: ReturnType<typeof matchBlocks> = []

  constructor(private editor: Editor) {}

  /** After every transaction: open, filter or close by the text before the caret. */
  update() {
    const { state } = this.editor
    const { $from, empty } = state.selection
    if (!empty || !$from.parent.isTextblock || $from.parent.type.spec.code || $from.parent.type.name === 'title')
      return this.close()
    const before = $from.parent.textBetween(Math.max(0, $from.parentOffset - 40), $from.parentOffset, '', '￼')
    const m = /(?:^|\s)\/([\w-]*)$/.exec(before)
    if (!m) {
      this.dismissed = null
      return this.close()
    }
    const from = $from.pos - m[1].length - 1
    if (this.dismissed === from) return
    this.range = { from, to: $from.pos, query: m[1] }
    this.render()
  }

  get isOpen() {
    return !!this.pop?.open
  }

  /** Opens it under a block that has none typed (the + handle): a `/` is put in for it. */
  openAt(pos: number) {
    this.editor.chain().focus().setTextSelection(pos).insertContent('/').run()
  }

  private render() {
    const { query } = this.range!
    this.list = matchBlocks(query)
    if (!this.pop?.open) {
      this.pop = new Pop('slash', () => {
        // Closed by a click outside (the range is still here): it stays closed for this `/`.
        if (this.range) this.dismissed = this.range.from
        this.pop = null
        this.rows = null
      })
      this.rows = new Rows(this.pop.box, () => this.list.length, (i) => this.pick(this.list[i][0]))
    }
    const box = this.pop.box
    box.innerHTML =
      `<div class="mh">${query ? `Blocks matching “${escapeHTML(query)}”` : 'Basic blocks'}</div>` +
      (this.list.length
        ? this.list
            .map(
              ([, name, line, ic], i) =>
                `<button class="sr" data-i="${i}"><span class="btile">${icon(ic)}</span>` +
                `<span class="g"><b>${name}</b><small>${line}</small></span></button>`,
            )
            .join('')
        : '<div class="knone">No blocks match. Press esc to keep typing.</div>') +
      foot([[['↑', '↓'], 'move'], [['↩'], 'insert'], [['esc'], 'close']])
    this.rows!.set(Math.min(this.rows!.active, Math.max(0, this.list.length - 1)))
    if (!query) this.rows!.set(0)
    const at = this.editor.view.coordsAtPos(this.range!.from)
    this.pop.place({ left: at.left, top: at.top, right: at.right, bottom: at.bottom })
  }

  private pick(kind: BlockKind) {
    const range = this.range
    this.close()
    if (!range) return
    const { editor } = this
    editor.chain().focus().deleteRange({ from: range.from, to: range.to }).run()
    const unit = unitAt(editor.state.doc, range.from)
    if (unit) insertBlock(editor, unit, kind)
  }

  key(e: KeyboardEvent): boolean {
    if (!this.isOpen) return false
    if (e.key === 'Escape') {
      this.dismissed = this.range?.from ?? null
      this.close()
      return true
    }
    return this.rows!.key(e)
  }

  close() {
    this.range = null
    this.pop?.close()
  }

  /** The page lost focus: closed, and stays closed for this `/`. */
  dismiss() {
    if (this.range) this.dismissed = this.range.from
    this.close()
  }
}
