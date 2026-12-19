// The editor's schema: the title, TipTap's blocks, and Lore's own (toggle, callout, code with a language, divider,
// image, note link, colours, raw Markdown), with their views. Shared by the page (main.ts) and the serializer tests.
import { Extension, InputRule, Mark, Node, mergeAttributes, type AnyExtension } from '@tiptap/core'
import { Plugin, PluginKey } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import StarterKit from '@tiptap/starter-kit'
import CodeBlock from '@tiptap/extension-code-block'
import { TaskItem, TaskList } from '@tiptap/extension-list'
import { TableKit } from '@tiptap/extension-table'
import Image from '@tiptap/extension-image'
import { Placeholder } from '@tiptap/extensions'
import { DEFAULT_CALLOUT_ICON, languageName } from './catalog'
import { hooks } from './hooks'
import { el, icon } from './icons'

/** The note: its title, then at least one block. */
const Doc = Node.create({ name: 'doc', topNode: true, content: 'title block+' })

/** The first `# ` line, shown as the page's title. */
export const Title = Node.create({
  name: 'title',
  content: 'inline*',
  defining: true,
  parseHTML: () => [{ tag: 'h1.title' }],
  renderHTML: () => ['h1', { class: 'title' }, 0],
  // "Untitled" whenever the title is empty, wherever the caret is (other blocks hint only under the caret).
  addProseMirrorPlugins: () => [
    new Plugin({
      props: {
        // And an empty note's one block hints at the / menu, wherever the caret is.
        decorations: (state) => {
          const doc = state.doc
          const title = doc.firstChild!
          const decos: Decoration[] = []
          if (!title.content.size)
            decos.push(Decoration.node(0, title.nodeSize, { class: 'is-empty', 'data-placeholder': 'Untitled' }))
          const first = doc.childCount === 2 ? doc.child(1) : null
          if (first?.type.name === 'paragraph' && !first.content.size)
            decos.push(
              Decoration.node(title.nodeSize, title.nodeSize + first.nodeSize, {
                class: 'is-empty',
                'data-placeholder': 'Type ‘/’ for commands',
              }),
            )
          return DecorationSet.create(doc, decos)
        },
      },
    }),
  ],
})

// --- toggle --------------------------------------------------------------------------------------------------------

/** Which toggles are open: view state, never in the note (opening one is no edit). */
export const toggleKey = new PluginKey<DecorationSet>('toggles')

export const Details = Node.create({
  name: 'details',
  group: 'block',
  content: 'detailsSummary detailsContent',
  defining: true,
  parseHTML: () => [{ tag: 'div[data-toggle]' }],
  renderHTML: () => ['div', { 'data-toggle': '' }, 0],
  addNodeView() {
    return ({ getPos, editor, decorations }) => {
      const dom = el('div', 'tg')
      const button = el('button', 'tgl', icon('toggle'))
      button.contentEditable = 'false'
      button.title = 'Open or close'
      const body = el('div', 'tw')
      dom.append(button, body)
      const paint = (decos: readonly Decoration[]) =>
        dom.classList.toggle('open', decos.some((d) => (d as unknown as { type: { attrs: { class?: string } } }).type.attrs.class === 'open'))
      paint(decorations)
      button.addEventListener('mousedown', (e) => {
        e.preventDefault()
        const pos = getPos()
        if (typeof pos === 'number') editor.view.dispatch(editor.state.tr.setMeta(toggleKey, pos))
      })
      return {
        dom,
        contentDOM: body,
        update: (node, decos) => node.type.name === 'details' && (paint(decos), true),
        ignoreMutation: (m) => m.type !== 'characterData' && !body.contains(m.target as globalThis.Node),
      }
    }
  },
  addProseMirrorPlugins() {
    return [
      new Plugin<DecorationSet>({
        key: toggleKey,
        state: {
          init: () => DecorationSet.empty,
          apply(tr, set) {
            set = set.map(tr.mapping, tr.doc)
            const pos = tr.getMeta(toggleKey) as number | undefined
            if (pos == null) return set
            const found = set.find(pos, pos + 1).filter((d) => d.from === pos)
            if (found.length) return set.remove(found)
            const node = tr.doc.nodeAt(pos)
            return node ? set.add(tr.doc, [Decoration.node(pos, pos + node.nodeSize, { class: 'open' })]) : set
          },
        },
        props: { decorations: (state) => toggleKey.getState(state) },
      }),
    ]
  },
})

export const DetailsSummary = Node.create({
  name: 'detailsSummary',
  content: 'inline*',
  defining: true,
  parseHTML: () => [{ tag: 'div[data-summary]' }],
  renderHTML: () => ['div', { 'data-summary': '', class: 'tsum' }, 0],
})

export const DetailsContent = Node.create({
  name: 'detailsContent',
  content: 'block+',
  defining: true,
  parseHTML: () => [{ tag: 'div[data-toggle-body]' }],
  renderHTML: () => ['div', { 'data-toggle-body': '', class: 'tch' }, 0],
})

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
      const paint = (icon: string | null) => (button.textContent = icon || DEFAULT_CALLOUT_ICON)
      paint(node.attrs.icon)
      button.addEventListener('mousedown', (e) => {
        e.preventDefault()
        const pos = getPos()
        if (typeof pos === 'number') hooks.openEmoji(pos, button)
      })
      return {
        dom,
        contentDOM: body,
        update: (n) => n.type.name === 'callout' && (paint(n.attrs.icon), true),
        ignoreMutation: (m) => !body.contains(m.target as globalThis.Node),
      }
    }
  },
})

// --- code ----------------------------------------------------------------------------------------------------------

/** A dark well: the language picker and Copy above monospaced text that scrolls sideways. */
const Code = CodeBlock.extend({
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
      const paint = () => (lang.innerHTML = `${languageName(current.attrs.language) || 'Plain text'}${icon('chev')}`)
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
const Divider = Node.create({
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

// --- image ---------------------------------------------------------------------------------------------------------

/** `![caption](url)` alone on a line: the picture and its caption; with no link yet, the drop zone. */
export const ImageBlock = Node.create({
  name: 'imageBlock',
  group: 'block',
  content: 'text*',
  marks: '',
  defining: true,
  addAttributes() {
    return { src: { default: '' }, title: { default: null } }
  },
  parseHTML: () => [{ tag: 'figure[data-image]', contentElement: 'figcaption' }],
  renderHTML: ({ node }) => ['figure', { 'data-image': node.attrs.src }, ['img', { src: node.attrs.src }], ['figcaption', 0]],
  addNodeView() {
    return ({ node, getPos }) => {
      const dom = el('figure', 'imgb')
      const caption = el('figcaption')
      let current = node
      const pos = () => getPos() as number
      const paint = () => {
        dom.replaceChildren()
        if (current.attrs.src) {
          const img = el('img')
          img.src = current.attrs.src
          img.alt = current.textContent
          img.draggable = false
          caption.dataset.ph = 'Write a caption'
          caption.classList.toggle('empty', !current.content.size)
          dom.append(img, caption)
        } else dom.append(dropZone(pos), Object.assign(caption, { hidden: true }))
      }
      paint()
      return {
        dom,
        contentDOM: caption,
        update: (n) => {
          if (n.type.name !== 'imageBlock') return false
          const redraw = n.attrs.src !== current.attrs.src
          current = n
          if (redraw) paint()
          else caption.classList.toggle('empty', !n.content.size)
          return true
        },
        stopEvent: (e) => !current.attrs.src && !(e.target as HTMLElement).closest('figcaption'),
        ignoreMutation: (m) => !caption.contains(m.target as globalThis.Node),
      }
    }
  },
})

function dropZone(pos: () => number): HTMLElement {
  const box = el('div', 'drop')
  box.contentEditable = 'false'
  box.innerHTML =
    `<span class="dropz">${icon('image')}<b>Drop an image here</b><small>PNG, JPEG, GIF or SVG from a link. ` +
    `Uploads come when Core keeps attachments.</small></span>` +
    `<div class="tabs"><button data-tab="up">Upload</button><button data-tab="url" class="on">Embed link</button></div>` +
    `<div class="drow"><label class="field">${icon('link')}<input placeholder="Paste the image link" value="https://"></label>` +
    `<button class="btn pro">Embed Image</button></div><small class="k">Works with any image link. The note keeps the link.</small>`
  const input = box.querySelector('input')!
  const embed = () => input.value.trim().length > 8 && hooks.embedImage(pos(), input.value.trim())
  box.querySelector('.btn.pro')!.addEventListener('click', embed)
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') embed()
  })
  box.querySelector('[data-tab=up]')!.addEventListener('click', () => hooks.uploadImage(pos()))
  box.addEventListener('dragover', (e) => e.preventDefault())
  box.addEventListener('drop', (e) => {
    e.preventDefault()
    const url = e.dataTransfer?.getData('text/uri-list') || e.dataTransfer?.getData('text/plain') || ''
    if (/^https:\/\//.test(url.trim())) hooks.embedImage(pos(), url.trim())
    else hooks.uploadImage(pos())
  })
  return box
}

// --- inline --------------------------------------------------------------------------------------------------------

/** `[[Title]]` — a chip that opens the note; dimmed and outlined when no note has that title. */
export const NoteLink = Node.create({
  name: 'noteLink',
  group: 'inline',
  inline: true,
  atom: true,
  selectable: true,
  addAttributes() {
    return { title: { default: '', parseHTML: (e) => e.getAttribute('data-note-link') ?? '' } }
  },
  parseHTML: () => [{ tag: 'a[data-note-link]' }, { tag: 'span[data-note-link]' }],
  renderHTML: ({ node }) => ['a', { 'data-note-link': node.attrs.title }, node.attrs.title],
  renderText: ({ node }) => `[[${node.attrs.title}]]`,
  addNodeView() {
    return ({ node }) => {
      const dom = el('span', 'pchip')
      dom.contentEditable = 'false'
      dom.dataset.noteLink = node.attrs.title
      paintNoteLink(dom)
      return { dom, ignoreMutation: () => true }
    }
  },
  // A link alone on its line is the block: a full-width row with the folder and an open glyph.
  addProseMirrorPlugins: () => [
    new Plugin({
      props: {
        decorations: (state) => {
          const rows: Decoration[] = []
          state.doc.descendants((n, pos) => {
            if (n.type.name === 'paragraph' && n.childCount === 1 && n.firstChild!.type.name === 'noteLink')
              rows.push(Decoration.node(pos, pos + n.nodeSize, { class: 'linkrow' }))
            return !n.isTextblock
          })
          return DecorationSet.create(state.doc, rows)
        },
      },
    }),
  ],
  addInputRules() {
    return [
      new InputRule({
        find: /\[\[([^[\]\n]+)\]\]$/,
        handler: ({ state, range, match }) => {
          state.tr.replaceWith(range.from, range.to, this.type.create({ title: match[1].trim() }))
        },
      }),
    ]
  },
})

/** Draws a chip from its title and what the app knows: solid (note icon, folder for a link row) or missing. */
export function paintNoteLink(dom: HTMLElement) {
  const title = dom.dataset.noteLink ?? ''
  const info = hooks.notes.get(title.toLowerCase())
  const missing = hooks.notes.size > 0 && !info
  dom.classList.toggle('miss', missing)
  dom.title = missing ? `No note called ${title} yet: click to create it` : `Open ${title}`
  dom.innerHTML = `${icon(missing ? 'plus' : 'note')}<b></b><span class="k"></span>${icon('open')}`
  dom.querySelector('b')!.textContent = title
  dom.querySelector('.k')!.textContent = info?.folder ?? ''
}

const colourMark = (name: string, attr: string, priority: number) =>
  Mark.create({
    name,
    // Text colour outside bold and italic (so `<span>` wraps `*…*` as written), inside a link.
    priority,
    addAttributes() {
      return { color: { default: 'grey', parseHTML: (e) => e.getAttribute(attr) ?? 'grey' } }
    },
    parseHTML: () => [{ tag: `span[${attr}]` }],
    renderHTML: ({ mark }) => ['span', { [attr]: mark.attrs.color }, 0],
  })

/** Text colour by name, stored as `<span data-color="green">`. */
export const TextColor = colourMark('textColor', 'data-color', 200)
/** A highlight behind the text, stored as `<span data-bg="amber">`. */
export const BgColor = colourMark('bgColor', 'data-bg', 210)

/** Markdown the editor has no block for (raw HTML, say): kept byte for byte and shown as its source. */
export const RawBlock = Node.create({
  name: 'rawBlock',
  group: 'block',
  atom: true,
  code: true,
  addAttributes() {
    return { source: { default: '' } }
  },
  parseHTML: () => [{ tag: 'pre[data-raw]', getAttrs: (e) => ({ source: e.textContent ?? '' }) }],
  renderHTML: ({ node }) => ['pre', { 'data-raw': '', class: 'raw' }, node.attrs.source],
})

/** Inline HTML the editor doesn't know, kept as is. */
export const RawInline = Node.create({
  name: 'rawInline',
  group: 'inline',
  inline: true,
  atom: true,
  addAttributes() {
    return { source: { default: '' } }
  },
  parseHTML: () => [{ tag: 'code[data-raw]', getAttrs: (e) => ({ source: e.textContent ?? '' }) }],
  renderHTML: ({ node }) => ['code', { 'data-raw': '', class: 'raw' }, node.attrs.source],
})

/** Lists remember whether Markdown wrote them tight (no blank lines between items). New lists are tight. */
const ListTightness = Extension.create({
  name: 'listTightness',
  addGlobalAttributes: () => [
    {
      types: ['bulletList', 'orderedList', 'taskList'],
      attributes: { tight: { default: true, rendered: false, keepOnSplit: true } },
    },
  ],
})

/** The spec's keys beyond TipTap's own: ⌘1–⌘3, ⇧⌘7 list, ⇧⌘X strike; Tab never leaves the page. */
const Keys = Extension.create({
  name: 'loreKeys',
  priority: 50,
  addKeyboardShortcuts() {
    const c = () => this.editor.commands
    return {
      'Mod-1': () => c().setHeading({ level: 1 }),
      'Mod-2': () => c().setHeading({ level: 2 }),
      'Mod-3': () => c().setHeading({ level: 3 }),
      'Mod-Shift-7': () => c().toggleBulletList(),
      'Mod-Shift-8': () => c().toggleOrderedList(),
      'Mod-Shift-x': () => c().toggleStrike(),
      Tab: () => true,
      'Shift-Tab': () => true,
    }
  },
})

const placeholders: Record<string, string> = {
  title: 'Untitled',
  callout: '',
  paragraph: 'Type ‘/’ for commands',
  heading: 'Heading',
  detailsSummary: 'Toggle',
}

export function extensions(): AnyExtension[] {
  return [
    Doc,
    Title,
    StarterKit.configure({
      document: false,
      codeBlock: false,
      horizontalRule: false,
      // No Markdown for underline: ⌘U would make text the file can't keep.
      underline: false,
      heading: { levels: [1, 2, 3] },
      link: { openOnClick: false, autolink: true },
      trailingNode: false,
    }),
    Code,
    Divider,
    TaskList,
    TaskItem.configure({ nested: true }),
    TableKit.configure({ table: { resizable: false } }),
    Details,
    DetailsSummary,
    DetailsContent,
    Image.configure({ inline: true, allowBase64: true }),
    ImageBlock,
    Callout,
    NoteLink,
    TextColor,
    BgColor,
    RawBlock,
    RawInline,
    ListTightness,
    Keys,
    Placeholder.configure({
      includeChildren: true,
      showOnlyCurrent: true,
      placeholder: ({ node }) =>
        node.type.name === 'heading' ? `Heading ${node.attrs.level}` : (placeholders[node.type.name] ?? ''),
    }),
  ]
}
