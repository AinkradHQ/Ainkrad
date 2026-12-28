import { InputRule, Node } from '@tiptap/core'
import CodeBlock from '@tiptap/extension-code-block'
import { languageName } from '../catalog'
import { hooks } from '../hooks'
import { el, icon } from '../icons'

// --- code ----------------------------------------------------------------------------------------------------------

/** A dark well: the language picker and Copy above monospaced text that scrolls sideways. */
export const Code = CodeBlock.extend({
  addNodeView() {
    return ({ node, getPos }) => {
      const dom = el('div', 'cbk')
      const head = el('div', 'cbh')
      head.contentEditable = 'false'
      const lang = el('button', 'btn plain sm lng')
      const copy = el('button', 'btn plain sm', `${icon('copy')}Copy`)
      head.append(lang, el('span', 'sp'), copy)
      const pre = el('pre', 'code')
      const code = el('code')
      pre.append(code)
      dom.append(head, pre)
      let current = node
      // The language comes from the note: drawn as text, never as markup.
      const chevron = el('span', '', icon('chev'))
      const paint = () => lang.replaceChildren(languageName(current.attrs.language) || 'Plain text', chevron.firstChild!)
      paint()
      lang.addEventListener('mousedown', (e) => {
        e.preventDefault()
        const pos = getPos()
        if (typeof pos === 'number') hooks.openLanguage(pos, lang)
      })
      copy.addEventListener('mousedown', (e) => {
        e.preventDefault()
        hooks.copy(current.textContent, 'Copied the code')
      })
      return {
        dom,
        contentDOM: code,
        update: (n) => {
          if (n.type.name !== 'codeBlock') return false
          current = n
          paint()
          return true
        },
        ignoreMutation: (m) => head.contains(m.target as globalThis.Node),
      }
    }
  },
})

/** Three small squares: space between sections, not a line. */
export const Divider = Node.create({
  name: 'horizontalRule',
  group: 'block',
  atom: true,
  parseHTML: () => [{ tag: 'hr' }, { tag: 'div[data-divider]' }],
  renderHTML: () => ['div', { 'data-divider': '', class: 'hr' }],
  addInputRules() {
    return [
      new InputRule({
        find: /^(?:---|___|\*\*\*)$/,
        handler: ({ state, range }) => {
          const $from = state.doc.resolve(range.from)
          state.tr.replaceRangeWith($from.before(), $from.after(), this.type.create())
        },
      }),
    ]
  },
})
