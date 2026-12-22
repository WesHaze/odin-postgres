import {execFileSync} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {copyFileSync, cpSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {setTimeout as sleep} from 'node:timers/promises'

const dir = mkdtempSync(join(tmpdir(), 'odin-compare-'))
const name = 'odin-compare-' + randomBytes(6).toString('hex')
const docker = (...args) => execFileSync('docker', args, {
  encoding:'utf8', maxBuffer: 32*1024*1024, timeout: 600000
}).trim()
const inside = (...args) => docker('exec', '-u', 'postgres', name, ...args)
const archive = join(dir, 'odin.tar.gz')
try {
  if (process.env.ODIN_LINUX_TAR) copyFileSync(process.env.ODIN_LINUX_TAR, archive)
  else {
    const url = 'https://f001.backblazeb2.com/file/odin-binaries/nightly/odin-linux-amd64-nightly%2B2026-12-20.tar.gz'
    const res = await fetch(url)
    if (!res.ok) throw Error('Odin download failed: ' + res.status)
    writeFileSync(archive, Buffer.from(await res.arrayBuffer()))
  }
  for (const pkg of ['client','protocol','transport']) {
    cpSync(pkg, join(dir, pkg), {recursive:true, filter: path => !path.includes('.') || path.endsWith('.odin')})
  }
  for (const file of ['Dockerfile','main.odin']) copyFileSync('benchmarks/'+file, join(dir,file))
  execFileSync('go', ['build','-mod=readonly','-trimpath','-o',join(dir,'pgx-compare'),'.'], {
    cwd:'benchmarks/pgx', env:{...process.env,CGO_ENABLED:'0',GOOS:'linux',GOARCH:'amd64'}
  })
  const image = docker('build', '--platform=linux/amd64', '--quiet', dir).split('\n').at(-1)
  const password = randomBytes(24).toString('hex')
  docker('run','--name',name,'--network=none','-d','-e','POSTGRES_PASSWORD='+password,
    '-e','PGPASSWORD='+password,'-e','POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256',image)
  try {
    for (let i=0; ; i++) {
      try { inside('pg_isready','-h','127.0.0.1','-U','postgres'); break }
      catch (err) {
        if (i >= 60) throw err
        await sleep(500)
      }
    }
    inside('pgbench','-i','-s','1','postgres')
    const version = inside('postgres','-V')
    const first = process.env.PGX_FIRST === '1'
    const early = first ? inside('pgx-compare') : null
    const raw = inside('compare')+'\n'+(early ?? inside('pgx-compare'))
    const report = summarize(raw,version)
    console.log(report)
    if (process.argv[2]) writeFileSync(process.argv[2], report+'\n', {flag:'wx'})
    if (process.argv[3]) writeFileSync(process.argv[3], 'scenario,round,driver,latency_ns,checksum\n'+raw.slice(raw.indexOf('\n')+1)+'\n', {flag:'wx'})
  } finally { docker('rm','-fv',name) }
} finally { rmSync(dir,{recursive:true,force:true}) }

function summarize(raw, version) {
  const [header,...lines] = raw.split(/\r?\n/)
  const groups = new Map()
  for (const line of lines) {
    const [name,round,driver,ns,hash] = line.split(',')
    if (!groups.has(name)) groups.set(name, {odin:[],libpq:[],pgx:[]})
    const samples = groups.get(name)[driver]
    if (!(Number(ns)>0) || !hash) throw Error('Bad sample '+line)
    samples.push({us:Number(ns)/1000,hash,round})
  }
  if (groups.size !== 8) throw Error('Missing scenario')
  const rows = [version+' · '+header,'',
    '| Scenario | Samples each | Odin p50 µs | libpq p50 µs | pgx p50 µs | Odin p95 µs | libpq p95 µs | pgx p95 µs | Odin / libpq p50 |',
    '| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
  for (const [name,{odin,libpq,pgx}] of groups) {
    const count = name === 'Connect + close' ? 120 : name === '1000 rows' ? 300 : 1200
    if (odin.length !== count || odin.length !== libpq.length || pgx.length !== count ||
        odin.some((v,i)=>v.hash!==libpq[i].hash || v.round!==libpq[i].round || v.hash!==pgx[i].hash || v.round!==pgx[i].round)) {
      throw Error('Mismatched results for '+name)
    }
    for (const list of [odin,libpq,pgx]) list.sort((a,b)=>a.us-b.us)
    const p = (list,q) => list[Math.ceil(q*list.length)-1].us
    const values = [.50,.95].flatMap(q=>[odin,libpq,pgx].map(list=>p(list,q).toFixed(1)))
    rows.push('| '+[name,odin.length,...values,(p(odin,.5)/p(libpq,.5)).toFixed(2)+'×'].join(' | ')+' |')
  }
  return rows.join('\n')
}
