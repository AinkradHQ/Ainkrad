// The build step that makes editor.html one offline file: the script and the stylesheet folded in, and the page's
// Content-Security-Policy allowing that one script by its hash (no 'unsafe-inline' for scripts, no <base>).
import { createHash } from 'node:crypto'
import type { Plugin } from 'vite'

/** Where editor.html's CSP takes the script's hash. */
export const SCRIPT_SLOT = "'script-hash'"

/** The page with its script and styles inline, and the script's hash in the CSP's slot. */
export function inlinePage(html: string, script: string, styles: string[]): string {
  const code = script.replace(/<\/script/gi, '<\\/script')
  if (!html.includes(SCRIPT_SLOT)) throw new Error(`editor.html's CSP has no ${SCRIPT_SLOT} slot for the script's hash`)
  const hash = createHash('sha256').update(code, 'utf8').digest('base64')
  return html
    .replace(SCRIPT_SLOT, `'sha256-${hash}'`)
    .replace(/<script[^>]*src="[^"]*"[^>]*><\/script>/, () => `<script type="module">${code}</script>`)
    .replace(/<link[^>]*rel="stylesheet"[^>]*>/, () => styles.map((css) => `<style>${css}</style>`).join(''))
}

/** Folds the bundle's one script and its stylesheet into editor.html. */
export function inline(): Plugin {
  return {
    name: 'inline-into-html',
    enforce: 'post',
    generateBundle(_, bundle) {
      const page = Object.values(bundle).find((f) => f.type === 'asset' && f.fileName.endsWith('.html'))
      if (!page || page.type !== 'asset') return
      const chunks = Object.values(bundle).filter((f) => f.type === 'chunk')
      if (chunks.length !== 1) throw new Error(`the editor page must build to one script, not ${chunks.length}`)
      const styles = Object.values(bundle).filter((f) => f.type === 'asset' && f.fileName.endsWith('.css'))
      page.source = inlinePage(
        String(page.source),
        chunks[0].type === 'chunk' ? chunks[0].code : '',
        styles.map((f) => (f.type === 'asset' ? String(f.source) : '')),
      )
      for (const f of [...chunks, ...styles]) delete bundle[f.fileName]
    },
  }
}
