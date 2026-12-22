import {writeFileSync} from 'node:fs'
import {compare} from '../scripts/comparison.mjs'
import {samples, summarize, csv} from './samples.mjs'

const args = process.argv.slice(2)
let count = 1
if (args[0] === '--runs') {
  args.shift()
  count = Number(args.shift())
}
if (!Number.isSafeInteger(count) || count < 1 || args.length > 2 || args.some(s => s.startsWith('--'))) {
  throw Error('Usage: node benchmarks/run.mjs [--runs N] [report.md] [samples.csv]')
}
let image = process.env.BENCH_IMAGE
let version
const runs = []
for (let i = 0; i < count; i++) {
  await compare({
    image,
    source: 'benchmarks',
    benchmark: true
  }, (inside, builtImage) => {
    image = builtImage
    inside('pgbench','-i','-s','1','postgres')
    const server = inside('postgres','-V')
    if (version && version !== server) throw Error('PostgreSQL version changed between runs')
    version = server
    const first = process.env.PGX_FIRST === undefined ? count > 1 && i%2 === 0 : process.env.PGX_FIRST === '1'
    const early = first ? inside('pgx-compare') : null
    runs.push(samples(inside('compare')+'\n'+(early ?? inside('pgx-compare'))))
  })
}
const report = summarize(runs, version)
console.log(report)
if (args[0]) writeFileSync(args[0], report+'\n', {flag:'wx'})
if (args[1]) writeFileSync(args[1], csv(runs), {flag:'wx'})
