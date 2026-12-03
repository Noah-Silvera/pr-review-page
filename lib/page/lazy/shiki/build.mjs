import { build } from 'esbuild'
import { fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'

const here = dirname(fileURLToPath(import.meta.url))

await build({
  entryPoints: [resolve(here, 'entry.js')],
  outfile: resolve(here, '../shiki.js'),
  bundle: true,
  minify: true,
  format: 'iife'
})
