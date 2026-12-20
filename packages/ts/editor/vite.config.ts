import { defineConfig } from 'vitest/config'
import { inline } from './build/inline'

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
  // The page tests read real styles: jsdom gets the stylesheets main.ts imports.
  test: { include: ['tests/**/*.test.ts'], css: { include: /.+/ } },
})
