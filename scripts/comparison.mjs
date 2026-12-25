// Shared by the correctness and latency harnesses. Only these test builds
// import the C adapter. Keep application credentials out of the container.
import {execFileSync} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {copyFileSync, cpSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {setTimeout as sleep} from 'node:timers/promises'

const root = resolve(import.meta.dirname, '..')
const docker = (...args) => execFileSync('docker', args, {
  encoding: 'utf8', maxBuffer: 32*1024*1024, timeout: 600000
}).trim()

async function toolchain(dir) {
  const archive = join(dir, 'odin.tar.gz')
  if (process.env.ODIN_LINUX_TAR) copyFileSync(process.env.ODIN_LINUX_TAR, archive)
  else {
    const url = 'https://f001.backblazeb2.com/file/odin-binaries/nightly/odin-linux-amd64-nightly%2B2026-12-20.tar.gz'
    const response = await fetch(url)
    if (!response.ok) throw Error('Odin download failed: ' + response.status)
    writeFileSync(archive, Buffer.from(await response.arrayBuffer()))
  }
  copyFileSync(join(root, 'benchmarks/Dockerfile'), join(dir, 'Dockerfile'))
  return docker('build', '--platform=linux/amd64', '--quiet', dir).split('\n').at(-1)
}

export async function compare({image, source, benchmark = false, goSource = 'benchmarks/pgx'}, run) {
  const dir = mkdtempSync(join(tmpdir(), 'odin-compare-'))
  const name = 'odin-compare-' + randomBytes(8).toString('hex')
  const inside = (...args) => docker('exec', '-u', 'postgres', name, ...args)
  let started = false
  try {
    image ||= await toolchain(dir)
    const code = join(dir, 'src')
    for (const pkg of ['async', 'client', 'codec', 'conninfo', 'protocol', 'quote', 'saslprep', 'transport', 'tests/libpq']) {
      cpSync(join(root, pkg), join(code, pkg), {
        recursive: true, filter: path => path.endsWith('.odin') || statSync(path).isDirectory()
      })
    }
    for (const file of readdirSync(join(root, source))) {
      if (file.endsWith('.odin')) copyFileSync(join(root, source, file), join(code, file))
    }
    if (benchmark) {
      execFileSync('go', ['build', '-mod=readonly', '-trimpath', '-o', join(dir, 'pgx-compare'), '.'], {
        cwd: join(root, goSource), env: {...process.env, CGO_ENABLED: '0', GOOS: 'linux', GOARCH: 'amd64'}
      })
    }
    const password = randomBytes(24).toString('hex')
    docker('run', '--name', name, '--network=none', '-d', '-e', 'POSTGRES_PASSWORD='+password,
      '-e', 'PGPASSWORD='+password, '-e', 'POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256', image)
    started = true
    docker('cp', code, name+':/tmp/compare-src')
    if (benchmark) docker('cp', join(dir, 'pgx-compare'), name+':/usr/local/bin/pgx-compare')
    docker('exec', name, '/odin/odin', 'build', '/tmp/compare-src', '-collection:postgres=/tmp/compare-src',
      '-strict-style', '-vet', '-warnings-as-errors', ...(benchmark ? ['-o:speed'] : []), '-out:/usr/local/bin/compare')
    for (let i=0;; i++) {
      try { inside('pg_isready', '-h', '127.0.0.1', '-U', 'postgres'); break }
      catch (err) {
        if (i >= 60) throw err
        await sleep(500)
      }
    }
    return await run(inside, image)
  } finally {
    try { if (started) docker('rm', '-fv', name) }
    finally { rmSync(dir, {recursive: true, force: true}) }
  }
}
