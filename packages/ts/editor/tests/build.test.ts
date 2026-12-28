import { createHash } from 'node:crypto'
import { expect, test } from 'vitest'
import { inlinePage, SCRIPT_SLOT } from '../build/inline'

const page = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; script-src ${SCRIPT_SLOT}">
<link rel="stylesheet" href="./a.css"><script type="module" crossorigin src="./a.js"></script>`

test('the page allows its one script by its hash, never inline scripts at large (review 3)', () => {
  const html = inlinePage(page, 'console.log("</script>")', ['b{}'])
  const code = html.match(/<script type="module">([\s\S]*?)<\/script>/)![1]
  expect(code).toBe('console.log("<\\/script>")')
  const hash = createHash('sha256').update(code, 'utf8').digest('base64')
  expect(html).toContain(`script-src 'sha256-${hash}'`)
  expect(html).not.toContain('unsafe-inline')
  expect(html).toContain("base-uri 'none'")
  expect(html).toContain('<style>b{}</style>')
})

test('a page without the slot fails the build', () =>
  expect(() => inlinePage('<script src="a.js"></script>', 'x', [])).toThrow(/slot/))
