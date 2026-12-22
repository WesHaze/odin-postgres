import {execFileSync} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {mkdtempSync, rmSync, existsSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {setTimeout as sleep} from 'node:timers/promises'

const run = (cmd, args, opts = {}) => execFileSync(cmd, args, {encoding: 'utf8', ...opts}).trim()
const docker = (...args) => run('docker', args)
const flags = ['-strict-style', '-vet', '-warnings-as-errors', '-collection:postgres=.']
const dir = mkdtempSync(join(tmpdir(), 'odin-postgres-'))
const test = env => run('odin', ['test', 'tests', ...flags, '-define:PG_INTEGRATION='+Boolean(env.PG_TEST_PORT), '-out:' + join(dir, 'tests.bin' + (process.platform === 'win32' ? '.exe' : ''))], {stdio: ['inherit','pipe','inherit'], env, timeout: 120000})
try {
  run('odin', ['check', 'examples/basic', ...flags], {stdio: ['inherit','pipe','inherit']})
  if (!process.argv[2]) test({...process.env, PG_TEST_PORT: ''})
  for (const version of process.argv.slice(2)) {
    if (!/^\d+$/.test(version)) throw Error('Expected PostgreSQL major version')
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
      const port = docker('port',name,'5432/tcp').split(':').pop()
      test({...process.env, PG_TEST_PORT: port, PG_TEST_PASSWORD: password, PG_TEST_CERT: cert})
    } finally { docker('rm','-fv',name) }
  }
} finally { rmSync(dir, {recursive:true, force:true}) }
