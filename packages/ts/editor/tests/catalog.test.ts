import { expect, test } from 'vitest'
import { languageName, matchBlocks, TURN } from '../src/catalog'

test('/to filters to To-do, Toggle and Link to note, as the spec has it', () =>
  expect(matchBlocks('to').map(([, name]) => name)).toEqual(['To-do list', 'Toggle list', 'Link to note']))
test('an empty / lists every block', () => expect(matchBlocks('')).toHaveLength(15))
test('Turn into lists the blocks that hold text', () =>
  expect(TURN.map(([k]) => k)).toEqual(['p', 'h1', 'h2', 'h3', 'todo', 'ul', 'ol', 'toggle', 'quote', 'callout', 'code']))
test('fence tags read as names; unknown ones as written', () =>
  expect(['sh', 'bash', 'ts', '', 'zig'].map(languageName)).toEqual(['Shell', 'Shell', 'TypeScript', 'Plain text', 'zig']))
