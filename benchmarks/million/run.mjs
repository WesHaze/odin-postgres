import {compare} from '../../scripts/comparison.mjs'

const count = process.argv[2] ?? '1000000'
if (!/^\d+$/.test(count) || count < 3200 || count > 1000000 || count % 32 !== 0) {
  throw Error('Expected 3200 to 1000000 lookups per driver, divisible by 32')
}

await compare({
  source: 'benchmarks/million', goSource: 'benchmarks/million/go',
  image: process.env.BENCH_IMAGE, benchmark: true
}, inside => {
  const sql = query => inside('psql','-XAt','-v','ON_ERROR_STOP=1','-d','postgres','-c',query)
  console.log(inside('postgres','-V'))
  inside('pgbench','-i','-s','10','postgres')
  if (sql('SELECT count(*) FROM pgbench_accounts') !== '1000000') throw Error('Missing fixture')
  const scans = () => Number(sql("SELECT idx_scan FROM pg_stat_user_tables WHERE relname='pgbench_accounts'"))
  console.log('driver,queries,seconds,queries_per_second,p50_us,p95_us,p99_us,server_index_scans,libpq_version')
  const drivers = process.env.LOOPS_ONLY === '1' ? ['loop','pq-loop'] :
    ['libpq','async','pgx','loop','pq-loop','go-pq','sync']
  if (process.env.REVERSE === '1') drivers.reverse()
  for (const name of drivers) {
    const before = scans()
    const exe = ['pgx','go-pq'].includes(name) ? 'pgx-compare' : 'compare'
    const line = inside(exe, name, count)
    const [driver, n, ns, p50, p95, p99, version] = line.split(',')
    if (driver !== name || n !== count || ![ns,p50,p95,p99].every(x => Number(x)>0)) throw Error(line)
    const delta = scans()-before
    console.log([name,n,(ns/1e9).toFixed(3),Math.round(n*1e9/ns),
      ...[p50,p95,p99].map(x => (x/1000).toFixed(1)),delta,version].join(','))
    if (delta !== Number(count)+3200) throw Error('Unexpected server index scan count: '+delta)
  }
})
