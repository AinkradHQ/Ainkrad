import { Node } from '@tiptap/core'
import { pictureSource } from '../catalog'
import { hooks } from '../hooks'
import { el, icon } from '../icons'

// --- image ---------------------------------------------------------------------------------------------------------

/** `![caption](url)` alone on a line: the picture and its caption; with no link yet, the drop zone. */
export const ImageBlock = Node.create({
  name: 'imageBlock',
  group: 'block',
  content: 'text*',
  marks: '',
  defining: true,
  // The caption is plain words: no Markdown shortcuts, chips or menus run in it (audit L-16).
  code: true,
  addAttributes() {
    return { src: { default: '' }, title: { default: null } }
  },
  addKeyboardShortcuts() {
    return {
      // ↩ in a caption goes on below the picture, never a line break in the caption.
      Enter: ({ editor }) => {
        const { $from } = editor.state.selection
        if ($from.parent.type.name !== 'imageBlock') return false
        const after = $from.after()
        return editor.chain().insertContentAt(after, { type: 'paragraph' }).setTextSelection(after + 1).run()
      },
    }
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
        if (current.attrs.src && !pictureSource(current.attrs.src)) {
          // A link the page won't load (http, a file, a script): the quiet well, never a request.
          caption.hidden = false
          caption.dataset.ph = 'Write a caption'
          caption.classList.toggle('empty', !current.content.size)
          dom.append(unloaded(current.attrs.src), caption)
        } else if (current.attrs.src) {
          const img = el('img')
          img.src = current.attrs.src
          img.alt = current.textContent
          img.draggable = false
          // A picture that can't load (gone, or an http link the page refuses) is a calm word, never a broken box.
          img.addEventListener('error', () => img.replaceWith(unloaded(current.attrs.src)), { once: true })
          caption.hidden = false
          caption.dataset.ph = 'Write a caption'
          caption.classList.toggle('empty', !current.content.size)
          dom.append(img, caption)
        } else {
          caption.hidden = true
          dom.append(dropZone(pos))
        }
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

/** In place of a picture that didn't load: a quiet well with the link. */
function unloaded(src: string): HTMLElement {
  const box = el('div', 'imgerr', `${icon('image')}<b>Couldn’t load the picture</b><small></small>`)
  box.contentEditable = 'false'
  box.querySelector('small')!.textContent = src.startsWith('data:') ? 'The picture in this note is damaged.' : src
  return box
}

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
  const say = (words: string) => {
    let line = box.querySelector<HTMLElement>('.derr')
    if (!line) box.append((line = el('small', 'derr')))
    line.textContent = words
  }
  const embed = () => {
    const url = input.value.trim()
    if (url.length <= 8) return
    // Only https pictures load in the page (audit L-10): an http link would be an empty box.
    if (!/^https:\/\/\S+$/i.test(url)) return say('Only https links load here. Use the picture’s https:// link.')
    hooks.embedImage(pos(), url)
  }
  box.querySelector('.btn.pro')!.addEventListener('click', embed)
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') embed()
  })
  box.querySelector('[data-tab=up]')!.addEventListener('click', () => hooks.uploadImage())
  box.addEventListener('dragover', (e) => e.preventDefault())
  box.addEventListener('drop', (e) => {
    e.preventDefault()
    const url = e.dataTransfer?.getData('text/uri-list') || e.dataTransfer?.getData('text/plain') || ''
    if (/^https:\/\//.test(url.trim())) hooks.embedImage(pos(), url.trim())
    else hooks.uploadImage()
  })
  return box
}
