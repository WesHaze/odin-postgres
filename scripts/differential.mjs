import {compare} from './comparison.mjs'

const service = `[ignored]
port=1
[comparison]
host=127.0.0.1
dbname=service_default
application_name=service app
application_name=unused
options=-c search_path=pg_catalog
max_protocol_version=latest
`

await compare({
  image: process.env.DIFF_IMAGE,
  source: 'tests/differential'
}, inside => {
  const path = '/tmp/pg_service.conf'
  inside('sh', '-ec', 'printf "%s" "$1" > "$2"', 'fixture', service, path)
  console.log(inside('env', 'PGSERVICE=comparison', 'PGSERVICEFILE='+path, 'PGAPPNAME=environment', 'compare'))
})
