import { value } from './child.js'

const shared = new SharedArrayBuffer(4)
const words = new Int32Array(shared)
const atomics = globalThis['Atomics']
if (false) await import('./lazy.js')
if (false) await import('runtime:sqlite')
console.log('scan', atomics.add(words, 0, value), [value].map(item => item + 1)[0])
