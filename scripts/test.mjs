import {execFileSync} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {mkdtempSync, rmSync, existsSync, readFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {setTimeout as sleep} from 'node:timers/promises'

const run = (cmd, args, opts = {}) => execFileSync(cmd, args, {encoding: 'utf8', ...opts}).trim()
const docker = (...args) => run('docker', args)
const flags = ['-strict-style', '-vet', '-warnings-as-errors', '-collection:postgres=.']
const dir = mkdtempSync(join(tmpdir(), 'odin-postgres-'))
const matrix = readFileSync('COVERAGE.md', 'utf8').split(/\r?\n/)
function test(suite, env) {
  const name = suite === 'tests' ? 'Offline' : 'Docker'
  const expected = matrix.filter(row => row.startsWith('| ' + name + ' |'))
    .map(row => row.split('`')[1]).sort()
  const report = join(dir, 'report.json')
  const bin = join(dir, 'tests.bin' + (process.platform === 'win32' ? '.exe' : ''))
  run('odin', ['test', suite, ...flags, '-define:ODIN_TEST_THREADS=4',
    '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-define:ODIN_TEST_JSON_REPORT='+report,
    '-out:'+bin], {stdio: ['inherit','pipe','inherit'], env, timeout: 120000})
  const results = JSON.parse(readFileSync(report, 'utf8'))
  const names = Object.values(results.packages).flat().map(t => t.name).sort()
  console.log(name, names.join(', '))
  if (!names.length || results.total !== results.success || names.join() !== expected.join()) {
    throw Error('Check COVERAGE.md against ' + suite + '. Expected ' + expected.join(', '))
  }
}
try {
  run('odin', ['check', 'examples/basic', ...flags], {stdio: ['inherit','pipe','inherit']})
  test('tests', process.env)
  for (const version of process.argv.slice(2)) {
    if (!/^\d+(?:\.\d+)?$/.test(version)) throw Error('Expected a PostgreSQL major or major.minor version')
    const name = 'odin-pg-' + randomBytes(8).toString('hex')
    const password = randomBytes(24).toString('hex')
    const cert = join(dir, 'server.crt')
    const key = join(dir, 'server.key')
    const gitSSL = 'C:/Program Files/Git/ucrt64/bin/openssl.exe'
    run(existsSync(gitSSL) ? gitSSL : 'openssl', ['req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN=db.example.test','-addext','subjectAltName=DNS:db.example.test','-addext','basicConstraints=critical,CA:FALSE','-keyout',key,'-out',cert], {stdio: ['ignore','pipe','ignore']})
    console.log('PostgreSQL ' + version)
    docker('create','--name',name,'-p','127.0.0.1::5432','-e','POSTGRES_PASSWORD='+password,'-e','POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256','--entrypoint','sh','postgres:'+version+'-alpine','-ec',
      'chown postgres /tmp/server.key && chmod 600 /tmp/server.key && exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/tmp/server.crt -c ssl_key_file=/tmp/server.key')
    try {
      docker('cp',cert,name+':/tmp/server.crt')
      docker('cp',key,name+':/tmp/server.key')
      docker('start',name)
      for (let i=0; ; i++) {
        try { docker('exec',name,'pg_isready','-h','127.0.0.1','-U','postgres'); break }
        catch (err) {
          if (i >= 45) { console.error(docker('logs',name)); throw err }
          await sleep(500)
        }
      }
      console.log(docker('exec', name, 'postgres', '-V'))
      const port = docker('port',name,'5432/tcp').split(':').pop()
      test('tests/integration', {...process.env, PG_TEST_MAJOR: version.split('.')[0], PG_TEST_PORT: port, PG_TEST_PASSWORD: password, PG_TEST_CERT: cert})
    } finally { docker('rm','-fv',name) }
  }
} finally { rmSync(dir, {recursive:true, force:true}) }
