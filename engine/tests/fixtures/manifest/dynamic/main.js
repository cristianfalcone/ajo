const name = 'Atomics'
const target = './child.js'
const result = globalThis[name]
const reflected = Reflect.get(globalThis, name)

if (false) await import(target)
console.log('dynamic', typeof result, typeof reflected)
