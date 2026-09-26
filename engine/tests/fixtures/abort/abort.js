const controller = new AbortController()
let listeners = 0
let handled = 0
const listener = () => listeners++
const removed = () => listeners += 10
controller.signal.addEventListener('abort', listener, { once: true })
controller.signal.addEventListener('abort', removed)
controller.signal.removeEventListener('abort', removed)
controller.signal.onabort = () => handled++
const handler = controller.signal.onabort
console.log('1', controller.signal.aborted === false)
const reason = new Error('stop')
controller.abort(reason)
controller.signal.addEventListener('abort', () => listeners += 100)
controller.abort(new Error('ignored'))
console.log('2', controller.signal.aborted, controller.signal.reason === reason,
	listeners === 1, handled === 1, controller.signal.onabort === handler)
let threw = false
try {
	controller.signal.throwIfAborted()
} catch (error) {
	threw = error === reason
}
console.log('3', threw)

const aborted = AbortSignal.abort()
console.log('4', aborted.aborted, aborted.reason.name === 'AbortError')
const timed = AbortSignal.timeout(10)
await new Promise(resolve => timed.addEventListener('abort', resolve, { once: true }))
console.log('5', timed.aborted, timed.reason.name === 'TimeoutError')

const first = new AbortController()
const second = new AbortController()
const combined = AbortSignal.any([first.signal, second.signal])
let combinedCalls = 0
combined.addEventListener('abort', () => combinedCalls++)
second.abort('winner')
first.abort('late')
console.log('6', combined.aborted, combined.reason === 'winner', combinedCalls === 1)
