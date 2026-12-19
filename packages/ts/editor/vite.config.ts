import type { Plugin } from 'vite'
import { defineConfig } from 'vitest/config'

/** Folds the script and the stylesheet into editor.html: one file the app loads offline, with nothing beside it. */
function inline(): Plugin {
  return {
    name: 'inline-into-html',
    enforce: 'post',
    generateBundle(_, bundle) {
      const page = Object.values(bundle).find((f) => f.type === 'asset' && f.fileName.endsWith('.html'))
      if (!page || page.type !== 'asset') return
      let html = String(page.source)
      for (const [name, file] of Object.entries(bundle)) {
        const at = new RegExp(`<(script|link)[^>]*(src|href)="[^"]*${file.fileName.replace(/\./g, '\\.')}"[^>]*>(</script>)?`)
        if (file.type === 'chunk') {
          const code = file.code.replace(/<\/script/gi, '<\\/script')
          html = html.replace(at, () => `<script type="module">${code}</script>`)
        } else if (file.fileName.endsWith('.css')) html = html.replace(at, () => `<style>${String(file.source)}</style>`)
        else continue
        delete bundle[name]
      }
      page.source = html
    },
  }
}

export default defineConfig({
  base: './',
  plugins: [inline()],
  build: {
    outDir: 'dist/LoreEditor',
    emptyOutDir: true,
    target: 'safari17',
    modulePreload: false,
    cssCodeSplit: false,
    assetsInlineLimit: Number.MAX_SAFE_INTEGER,
    rollupOptions: { input: 'editor.html' },
  },
  test: { include: ['tests/**/*.test.ts'] },
})
