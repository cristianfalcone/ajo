// Node loader hooks for Vite's `?raw` imports, so tests can render modules that use them.
import { readFile } from 'node:fs/promises'

export async function resolve(specifier, context, next) {
  if (!specifier.endsWith('?raw')) return next(specifier, context)
  const { url } = await next(specifier.slice(0, -4), context)
  return { url: url + '?raw', shortCircuit: true }
}

export async function load(url, context, next) {
  if (!url.endsWith('?raw')) return next(url, context)
  const text = await readFile(new URL(url.slice(0, -4)), 'utf8')
  return { format: 'module', source: `export default ${JSON.stringify(text)}`, shortCircuit: true }
}
