import {strict as assert} from 'node:assert'
import {test} from 'node:test'
import {csv, samples, summarize} from './samples.mjs'

function fixture() {
  const lines = ['libpq test']
  const groups = [
    [20, ['Connect + close']],
    [50, ['1000 rows']],
    [30, ['Pipeline 8', 'Batch 8', 'Binary int4', 'COPY OUT 100', 'COPY IN 3']],
    [200, ['SELECT 1', 'Indexed lookup', 'Lookup + reset', '100 rows', '64 KiB text', 'Update + rollback']]
  ]
  for (const [size, names] of groups) {
    for (const name of names) {
      for (let round = 0; round < 6; round++) {
        for (const [i, driver] of ['odin', 'libpq', 'pgx'].entries()) {
          for (let j = 0; j < size; j++) lines.push([name,round,driver,1000*(i+1),j].join(','))
        }
      }
    }
  }
  return lines.join('\n')
}

const raw = fixture()
test('pool samples from separate runs and preserve original CSV for one run', () => {
  const run = samples(raw)
  assert.match(summarize([run,run], 'PostgreSQL'), /Connect \+ close \| 240 \| 1\.0 \| 2\.0 \| 3\.0 /)
  assert.ok(csv([run]).startsWith('scenario,round,driver,latency_ns,checksum\nConnect + close,0,odin,1000,0\n'))
  assert.ok(csv([run,run]).includes('\n2,Connect + close,0,odin,1000,0\n'))
})

test('reject inconsistent results, missing samples, malformed latencies and rounds', () => {
  assert.throws(() => samples(raw.replace('odin,1000,0', 'odin,1000,1')), /Mismatched/)
  assert.throws(() => samples(raw.slice(0, raw.lastIndexOf('\n'))), /Missing/)
  assert.throws(() => samples(raw.replace('odin,1000,0', 'odin,NaN,0')), /Bad sample/)
  assert.throws(() => samples(raw.replace(',0,pgx,', ',1,pgx,')), /Unexpected round/)
})
