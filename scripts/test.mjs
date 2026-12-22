import {execFileSync} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {writeFileSync, mkdtempSync, rmSync, existsSync, readFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {setTimeout as sleep} from 'node:timers/promises'

const run = (cmd, args, opts = {}) => execFileSync(cmd, args, {encoding: 'utf8', ...opts}).trim()
const docker = (...args) => run('docker', args)
const flags = ['-strict-style', '-vet', '-warnings-as-errors', '-collection:postgres=.']
const sanitizer = process.env.PG_SANITIZER
if (sanitizer && !['address', 'thread'].includes(sanitizer)) throw Error('Expected address or thread')
const instrumentation = sanitizer ? ['-debug', '-sanitize:'+sanitizer, '-define:ODIN_TEST_INLINE=true'] : ['-define:ODIN_TEST_THREADS=4']
const matrix = readFileSync('COVERAGE.md', 'utf8').split(/\r?\n/)
function test(suite, env) {
  const name = suite === 'tests' ? 'Offline' : suite === 'tests/mtls' ? 'mTLS' : 'Docker'
  const expected = matrix.filter(row => row.startsWith('| ' + name + ' |'))
    .map(row => row.split('`')[1]).sort()
  const report = join(dir, 'report.json')
  const bin = join(dir, 'tests.bin' + (process.platform === 'win32' ? '.exe' : ''))
  run('odin', ['test', suite, ...flags, ...instrumentation,
    '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-define:ODIN_TEST_JSON_REPORT='+report,
    '-out:'+bin], {stdio: ['inherit','pipe','inherit'], env, timeout: 120000})
  const results = JSON.parse(readFileSync(report, 'utf8'))
  const names = Object.values(results.packages).flat().map(t => t.name).sort()
  console.log(name, names.join(', '))
  if (!names.length || results.total !== results.success || names.join() !== expected.join()) {
    throw Error('Check COVERAGE.md against ' + suite + '. Expected ' + expected.join(', '))
  }
}
const soak = Number(process.env.PG_SOAK_SECONDS ?? 0)
if (!Number.isInteger(soak) || soak < 0 || soak > 86400 || (soak && process.argv.length !== 3)) {
  throw Error('PG_SOAK_SECONDS requires a duration of 1–86400 seconds and one PostgreSQL version')
}
const dir = mkdtempSync(join(tmpdir(), 'odin-postgres-'))
const soakBin = join(dir, process.platform === 'win32' ? 'soak.exe' : 'soak')
try {
  run('odin', [soak ? 'build' : 'check', 'tests/soak', ...flags, ...(soak && sanitizer ? ['-sanitize:'+sanitizer, '-debug'] : []), ...(soak ? ['-out:'+soakBin] : [])])
  const examples = new Map([
    ['basic', '42 postgres'],
    ['features', 'rows 2\nlookup 2 updated\n1,one\n2,updated']
  ])
  const exe = name => join(dir, name + (process.platform === 'win32' ? '.exe' : ''))
  const online = process.argv.length > 2
  for (const [name] of examples) {
    run('odin', [online ? 'build' : 'check', 'examples/'+name, ...flags,
      ...(online ? ['-out:'+exe(name)] : [])], {stdio: ['inherit','pipe','inherit']})
  }
  test('tests', process.env)
  for (const version of process.argv.slice(2)) {
    if (!/^\d+(?:\.\d+)?$/.test(version)) throw Error('Expected a PostgreSQL major or major.minor version')
    const name = 'odin-pg-' + randomBytes(8).toString('hex')
    const password = randomBytes(24).toString('hex')
    const cert = join(dir, 'server.crt')
    const key = join(dir, 'server.key')
    const clientCert = join(dir, 'client.crt')
    const clientKey = join(dir, 'client.key')
    const hba = join(dir, 'pg_hba.conf')
    const gitSSL = 'C:/Program Files/Git/ucrt64/bin/openssl.exe'
    run(existsSync(gitSSL) ? gitSSL : 'openssl', ['req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN=db.example.test','-addext','subjectAltName=DNS:db.example.test','-addext','basicConstraints=critical,CA:FALSE','-keyout',key,'-out',cert], {stdio: ['ignore','pipe','ignore']})
    run(existsSync(gitSSL) ? gitSSL : 'openssl', ['req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN=fixture_cert','-addext','basicConstraints=critical,CA:TRUE','-addext','extendedKeyUsage=clientAuth','-keyout',clientKey,'-out',clientCert], {stdio: ['ignore','pipe','ignore']})
    writeFileSync(hba, [
      'local all all trust',
      'hostssl postgres fixture_clear all password',
      'hostssl postgres fixture_md5 all md5',
      'host all all all scram-sha-256', ''
    ].join('\n'))
    console.log('PostgreSQL ' + version)
    docker('create','--name',name,'-p','127.0.0.1::5432','-e','POSTGRES_PASSWORD='+password,'-e','POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256','--entrypoint','sh','postgres:'+version+'-alpine','-ec',
      'chown postgres /tmp/server.key && chmod 600 /tmp/server.key && exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/tmp/server.crt -c ssl_key_file=/tmp/server.key -c hba_file=/tmp/pg_hba.conf')
    try {
      docker('cp',cert,name+':/tmp/server.crt')
      docker('cp',key,name+':/tmp/server.key')
      docker('cp',clientCert,name+':/tmp/client.crt')
      docker('cp',hba,name+':/tmp/pg_hba.conf')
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
      execFileSync('docker', ['exec','-i',name,'psql','-X','-v','ON_ERROR_STOP=1','-U','postgres'], {
        input: "CREATE ROLE fixture_cert LOGIN;\nCREATE ROLE fixture_clear LOGIN PASSWORD '" + password + "';\n" +
          "CREATE ROLE fixture_unicode LOGIN PASSWORD 'ab" + password + "';\n" +
          "SET password_encryption = 'md5'; CREATE ROLE fixture_md5 LOGIN PASSWORD '" + password + "';\n"
      })
      const win = process.platform === 'win32'
      const env = {...process.env, PG_TEST_CLIENT_CERT: clientCert, PG_TEST_CLIENT_KEY: clientKey,
        PG_TEST_SSL: process.env.PG_TEST_SSL || (win ? 'C:/Program Files/Git/ucrt64/bin/libssl-3-x64.dll' : 'libssl.so.3'),
        PG_TEST_CRYPTO: process.env.PG_TEST_CRYPTO || (win ? 'C:/Program Files/Git/ucrt64/bin/libcrypto-3-x64.dll' : 'libcrypto.so.3'),
        PG_TEST_MAJOR: version.split('.')[0], PG_TEST_PORT: port, PG_TEST_PASSWORD: password, PG_TEST_CERT: cert}
      // Exercise exactly the documented environment path against this fixture.
      // Keep user-specific PG service, password, and TLS defaults out of it.
      const clean = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^PG/i.test(key)))
      const exampleEnv = {...clean, PGHOST: 'db.example.test', PGHOSTADDR: '127.0.0.1',
        PGPORT: port, PGUSER: 'postgres', PGDATABASE: 'postgres', PGPASSWORD: password,
        PGSSLMODE: 'verify-full', PGSSLROOTCERT: cert, PGMAXPROTOCOLVERSION: 'latest',
        PGSSLNEGOTIATION: Number(env.PG_TEST_MAJOR) >= 17 ? 'direct' : 'postgres', PGREQUIREAUTH: 'scram-sha-256'}
      for (const [example, expected] of examples) {
        const output = run(exe(example), [], {env: exampleEnv, timeout: 30000})
        if (output.replaceAll('\r\n', '\n') !== expected) throw Error('Unexpected output from examples/'+example)
      }
      console.log('Verified both examples over TLS')
      test('tests/integration', env)
      if (soak) execFileSync(soakBin, [], {env, stdio:'inherit', timeout:(soak+90)*1000})
      // CertificateRequest requires the optional OpenSSL client. Activate it
      // only after the core TLS and soak suites finish on this same database.
      const psql = sql => docker('exec', name, 'psql', '-XAt', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-c', sql)
      writeFileSync(hba, 'local all all trust\nhostssl postgres fixture_cert all cert\n')
      docker('cp', hba, name+':/tmp/pg_hba.conf')
      psql("ALTER SYSTEM SET ssl_ca_file = '/tmp/client.crt'")
      psql('SELECT pg_reload_conf()')
      for (let i=0; psql('SHOW ssl_ca_file') !== '/tmp/client.crt'; i++) {
        if (i === 30) throw Error('PostgreSQL did not load the client CA')
        await sleep(100)
      }
      test('tests/mtls', env)
    } finally { docker('rm','-fv',name) }
  }
} finally { rmSync(dir, {recursive:true, force:true}) }
