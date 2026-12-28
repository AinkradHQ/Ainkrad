import { execFileSync } from 'node:child_process'
import { expect, test } from 'vitest'

const allowed = new Set(['MIT', 'Apache-2.0', 'BSD-2-Clause', 'BSD-3-Clause', 'ISC'])
// markdown-it's command line reads its arguments with argparse (Python-2.0); the editor never imports the CLI, so it
// is not in the bundle.
const notBundled = new Set(['argparse'])

test('every shipped dependency is MIT, Apache, BSD or ISC', () => {
  const out = execFileSync('pnpm', ['licenses', 'list', '--prod', '--json'], { cwd: new URL('..', import.meta.url) }).toString()
  const byLicence = JSON.parse(out) as Record<string, { name: string }[]>
  const bad = Object.entries(byLicence).flatMap(([licence, pkgs]) =>
    allowed.has(licence) ? [] : pkgs.filter((p) => !notBundled.has(p.name)).map((p) => `${p.name}: ${licence}`),
  )
  expect(bad).toEqual([])
})
