// From the Web checkout: node scripts/contracts.mjs [--sync]
// Both commands require a sibling (or NOTIFAI_BACKEND) checkout with uv sync completed.
import { execFileSync } from 'node:child_process'
import { copyFileSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'

const backend = resolve(process.env.NOTIFAI_BACKEND || '../backend')
const exported = resolve(backend, 'contracts/examples.json')
const pinned = 'tests/fixtures/examples.json'
const sync = process.argv.includes('--sync')
execFileSync(
  'uv',
  [
    'run',
    '--offline',
    '--no-sync',
    'python',
    'scripts/export_examples.py',
    ...(sync ? [] : ['--check']),
  ],
  {
    cwd: backend,
    stdio: 'inherit',
  },
)
if (sync) copyFileSync(exported, pinned)
if (!readFileSync(exported).equals(readFileSync(pinned))) {
  throw new Error('Backend contract changed. Review and run node scripts/contracts.mjs --sync')
}
