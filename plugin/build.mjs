// Bundles the Host half (with ws and uqr inside, so the installed plug-in has no
// runtime dependencies) and the settings page in DSH's client-module format.
import { build } from 'esbuild'
import { mkdir, rm } from 'node:fs/promises'

await rm('lib', { recursive: true, force: true })
await mkdir('lib', { recursive: true })
await build({
  entryPoints: ['src/index.ts', 'src/x509.ts'], outdir: 'lib', bundle: true, splitting: false,
  platform: 'node', format: 'esm', target: 'node22', legalComments: 'inline',
  external: ['bufferutil', 'utf-8-validate'],
  banner: { js: "import { createRequire as __createRequire } from 'node:module'; const require = __createRequire(import.meta.url);" },
})
await build({
  entryPoints: ['src/client.jsx'], outfile: 'lib/client.js', bundle: true,
  platform: 'browser', format: 'cjs', target: 'es2022', jsx: 'automatic',
  external: ['react', 'react/jsx-runtime', '@deepseek-ai/*'],
  banner: { js: 'window.__ModuleLoader__.load({ id: "dsh-remote-bridge", factory: (require) => { var module = { exports: {} }; var exports = module.exports;' },
  footer: { js: 'return module.exports; } });' },
})
