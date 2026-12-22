// Validate a whole run before including any of its latency samples.
const sizes = new Map([
  ['Connect + close', 20], ['SELECT 1', 200], ['Indexed lookup', 200],
  ['Lookup + reset', 200], ['100 rows', 200], ['1000 rows', 50],
  ['64 KiB text', 200], ['Update + rollback', 200], ['Pipeline 8', 30],
  ['Batch 8', 30], ['Binary int4', 30], ['COPY OUT 100', 30], ['COPY IN 3', 30]
])
const drivers = ['odin', 'libpq', 'pgx']

export function samples(raw) {
  const [header, ...lines] = raw.trim().split(/\r?\n/)
  const groups = new Map()
  for (const line of lines) {
    const [name, round, driver, ns, hash, extra] = line.split(',')
    if (!sizes.has(name) || !drivers.includes(driver) || !Number.isSafeInteger(+ns) ||
        +ns <= 0 || !/^\d+$/.test(hash) || extra !== undefined) throw Error('Bad sample '+line)
    if (!groups.has(name)) groups.set(name, {odin: [], libpq: [], pgx: []})
    const list = groups.get(name)[driver]
    if (round !== String(Math.floor(list.length/sizes.get(name)))) throw Error('Unexpected round for '+name)
    list.push({us: Number(ns)/1000, hash})
  }
  for (const [name, block] of sizes) {
    const group = groups.get(name)
    if (!group || drivers.some(key => group[key].length !== block*6)) throw Error('Missing samples for '+name)
    if (group.odin.some((v, i) => v.hash !== group.libpq[i].hash || v.hash !== group.pgx[i].hash)) {
      throw Error('Mismatched results for '+name)
    }
  }
  return {header, lines, groups}
}

export function summarize(runs, version) {
  if (!runs.length || runs.some(run => run.header !== runs[0].header)) throw Error('Missing runs or inconsistent libpq version')
  const rows = [version+' · '+runs[0].header+' · '+runs.length+(runs.length === 1 ? ' run' : ' runs'), '',
    '| Scenario | Samples each | Odin p50 µs | libpq p50 µs | pgx p50 µs | Odin p95 µs | libpq p95 µs | pgx p95 µs | Odin / libpq p50 |',
    '| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
  for (const name of sizes.keys()) {
    const lists = drivers.map(key => runs.flatMap(run => run.groups.get(name)[key].map(v => v.us)).sort((a,b) => a-b))
    const p = (list,q) => list[Math.ceil(q*list.length)-1]
    const values = [0.50, 0.95].flatMap(q => lists.map(list => p(list,q).toFixed(1)))
    const ratio = (p(lists[0],0.5)/p(lists[1],0.5)).toFixed(2)+'×'
    rows.push('| '+[name,lists[0].length,...values,ratio].join(' | ')+' |')
  }
  return rows.join('\n')
}

export function csv(runs) {
  const header = 'scenario,round,driver,latency_ns,checksum'
  if (runs.length === 1) return [header,...runs[0].lines].join('\n')+'\n'
  const lines = runs.flatMap((run, i) => run.lines.map(line => (i+1)+','+line))
  return ['run,'+header,...lines].join('\n')+'\n'
}
