import { Node, mergeAttributes } from '@tiptap/core'
import { DEFAULT_CALLOUT_ICON } from '../catalog'
import { hooks } from '../hooks'
import { el } from '../icons'

// --- callout -------------------------------------------------------------------------------------------------------

/** `> [!note] 💡` — a well with an emoji you can change, and a kind kept for GitHub and Obsidian. */
export const Callout = Node.create({
  name: 'callout',
  group: 'block',
  content: 'block+',
  defining: true,
  addAttributes() {
    return {
      kind: { default: 'note', parseHTML: (e) => e.getAttribute('data-callout') ?? 'note' },
      icon: { default: null, parseHTML: (e) => e.getAttribute('data-icon') },
    }
  },
  parseHTML: () => [{ tag: 'div[data-callout]' }],
  renderHTML: ({ node, HTMLAttributes }) => [
    'div',
    mergeAttributes(HTMLAttributes, { 'data-callout': node.attrs.kind, 'data-icon': node.attrs.icon }),
    0,
  ],
  addNodeView() {
    return ({ node, getPos }) => {
      const dom = el('div', 'cal')
      const button = el('button', 'calic')
      button.contentEditable = 'false'
      button.title = 'Change the icon'
      const body = el('div', 'calb')
      dom.append(button, body)
      // Each kind its own tone (CSS) and, until one is picked, its own icon (audit L-12).
      const paint = (n: typeof node) => {
        dom.dataset.kind = n.attrs.kind
        button.textContent = n.attrs.icon || calloutIcons[n.attrs.kind] || DEFAULT_CALLOUT_ICON
      }
      paint(node)
      button.addEventListener('mousedown', (e) => {
        e.preventDefault()
        const pos = getPos()
        if (typeof pos === 'number') hooks.openEmoji(pos, button)
      })
      return {
        dom,
        contentDOM: body,
        update: (n) => n.type.name === 'callout' && (paint(n), true),
        ignoreMutation: (m) => !body.contains(m.target as globalThis.Node),
      }
    }
  },
})

/** A callout's icon by its kind (GitHub's five), until the person picks one. */
const calloutIcons: Record<string, string> = { note: '💡', tip: '✅', important: '📌', warning: '⚠️', caution: '🛑' }
