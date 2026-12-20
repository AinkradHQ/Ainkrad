// The editor's lists, as the mockup has them (js/editor.js): blocks for the / menu and Turn into, colours, code
// languages and callout emoji.
import type { Icon } from './icons'

export type BlockKind =
  | 'p' | 'h1' | 'h2' | 'h3' | 'todo' | 'ul' | 'ol' | 'toggle' | 'quote' | 'callout' | 'code' | 'hr' | 'table' | 'img' | 'link'

const BLOCKS: [BlockKind, string, string, Icon][] = [
  ['p', 'Text', 'Just start writing', 'text'],
  ['h1', 'Heading 1', 'Big section heading', 'heading'],
  ['h2', 'Heading 2', 'Medium section heading', 'heading'],
  ['h3', 'Heading 3', 'Small section heading', 'heading'],
  ['todo', 'To-do list', 'Track tasks with a checkbox', 'checklist'],
  ['ul', 'Bulleted list', 'A simple list', 'bullets'],
  ['ol', 'Numbered list', 'A list with numbers', 'numbers'],
  ['toggle', 'Toggle list', 'Hide details inside', 'toggle'],
  ['quote', 'Quote', 'Capture a quote', 'quote'],
  ['callout', 'Callout', 'Make a line stand out', 'callout'],
  ['code', 'Code', 'A code block with a language', 'code'],
  ['hr', 'Divider', 'Space between sections', 'divider'],
  ['table', 'Table', 'Rows and columns', 'table'],
  ['img', 'Image', 'Upload or embed with a link', 'image'],
  ['link', 'Link to note', 'A chip that opens a note', 'link'],
]

/** What a block can turn into: the text-like kinds. */
export const TURN = BLOCKS.filter(([k]) => !['hr', 'table', 'img', 'link'].includes(k))

export const blockName = (kind: BlockKind) => BLOCKS.find(([k]) => k === kind)?.[1] ?? 'Block'

/** The / menu's filter: the name or the kind contains the typed words (`/to` → To-do, Toggle, Link to note). */
export const matchBlocks = (query: string) => {
  const q = query.toLowerCase()
  return BLOCKS.filter(([k, name]) => !q || name.toLowerCase().includes(q) || k.includes(q))
}

/** Notion's ten colours on the six house tones. */
export const COLORS: [string, string][] = [
  ['default', 'Default'],
  ['grey', 'Grey'],
  ['amber', 'Amber'],
  ['green', 'Green'],
  ['blue', 'Blue'],
  ['red', 'Red'],
]

const houseNames = new Set(COLORS.map(([k]) => k).filter((k) => k !== 'default'))
/** Notion's other names, on the house tones. */
const colorAliases: Record<string, string> = {
  gray: 'grey',
  brown: 'amber',
  orange: 'amber',
  yellow: 'amber',
  purple: 'blue',
  pink: 'red',
}

/** A colour from a note or a mark, as a house colour name; anything else is grey. Never markup. */
export function houseColor(name: unknown): string {
  const n = String(name ?? '').toLowerCase()
  return houseNames.has(n) ? n : (colorAliases[n] ?? 'grey')
}

/** A fence's info as a language name, or nothing: letters, digits and `+#.-`, up to 32 (`c++`, `objective-c`). */
export const fenceLanguage = (info: string): string | null => (/^[\w+#.-]{1,32}$/.test(info) ? info : null)

/** A link a person may follow from a note: no scripts, no files, no data (a picture's data is `pictureSource`). */
export const safeLink = (url: string): boolean => !/^\s*(javascript|vbscript|file|data):/i.test(url)

/** A picture the page may load: https, or a data image. */
export const pictureSource = (url: string): boolean => /^(https:\/\/|data:image\/)/i.test(url.trim())

/** Code languages: the picker's name, and the fence tag stored in Markdown. */
export const LANGS: [string, string][] = [
  ['Shell', 'sh'],
  ['Swift', 'swift'],
  ['Rust', 'rust'],
  ['TypeScript', 'ts'],
  ['SQL', 'sql'],
  ['JSON', 'json'],
  ['YAML', 'yaml'],
  ['Plain text', ''],
]

const aliases: Record<string, string> = { bash: 'sh', zsh: 'sh', shell: 'sh', typescript: 'ts', yml: 'yaml' }

/** A fence tag's name in the picker: `sh` → Shell; a tag the list lacks shows as written. */
export function languageName(tag: string | null): string {
  const t = (tag ?? '').toLowerCase()
  const found = LANGS.find(([, k]) => k === (aliases[t] ?? t))
  return found ? found[0] : (tag ?? '')
}

export const EMOJI: [string, string][] = [
  ['🚢', 'ship release'], ['✅', 'check done'], ['📅', 'calendar date'], ['🛠️', 'tools build'], ['⏪', 'rewind back'],
  ['🗓️', 'calendar plan'], ['🍲', 'food pot'], ['💡', 'idea light bulb'], ['📌', 'pin'], ['🧭', 'compass direction'],
  ['🧪', 'test lab'], ['📈', 'chart up graph'], ['🔒', 'lock secure'], ['🧰', 'toolbox'], ['🗂️', 'folders files'],
  ['📝', 'note memo write'], ['🌱', 'seed grow plant'], ['🍋', 'lemon'], ['☕', 'coffee'], ['🎯', 'target goal'],
  ['🚀', 'rocket launch'], ['🧱', 'brick wall'], ['🔧', 'wrench fix'], ['📦', 'package box'],
]

export const DEFAULT_CALLOUT_ICON = '💡'
