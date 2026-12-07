import { serve } from 'runtime:http'
import { request } from 'runtime:net'

const host = '93.184.216.34'
const port = 18931
const base = `http://${host}:${port}`
const options = { stream: true }
let writer, redirectClosed, resume
const resumed = new Promise(resolve => { resume = resolve })
const server = serve({ host, port }, async ({ path, method }) => {
	if (path === '/redirect') return {
		status: 303, headers: { location: '/final' }, sse(w) { redirectClosed = w.closed }
	}
	if (path === '/final') { await redirectClosed; return { body: method } }
	if (path === '/private') return { status: 302, headers: { location: 'http://127.0.0.1/' } }
	if (path === '/resume') { resume(); return { body: 'resumed' } }
	if (path === '/barrier') return { body: 'ok' }
	if (path === '/hold') return { sse(w) { writer = w } }
	if (path === '/events') return { sse(w) { writer = w; w.send('a') } }
	if (path === '/204' || path === '/304') return { status: Number(path.slice(1)) }
	if (path === '/empty') return {}
	return { status: 404, body: '{"error":"missing"}' }
})

const check = (ok, label) => { if (!ok) throw new Error(label) }
const refused = async (call, name, message, code) => {
	try { await call() } catch (error) {
		check(error.name === name && error.message === message && error.code === code,
			`expected ${name} ${code ?? ''} ${message}, got ${error.name} ${error.code ?? ''} ${error.message}`)
		return
	}
	throw new Error(`expected rejection: ${message}`)
}
const used = call => refused(call, 'TypeError', 'Body is already used')
const events = await fetch(`${base}/events`, options)
check(events.status === 200 && events.headers.get('content-type') === 'text/event-stream' &&
	!events.bodyUsed, 'expected unused SSE response headers')
let body = ''
const reader = events.body[Symbol.asyncIterator]()
check(!events.bodyUsed, 'obtaining the iterator consumed the body')
for await (const part of reader) {
	check(events.bodyUsed && part instanceof Uint8Array && part.length === 1, 'expected one requested SSE byte')
	body += String.fromCharCode(part[0])
	if (body === 'a') {
		await used(() => events.text())
		writer.send('b')
		console.log('reader paused')
		await resumed
		writer.close()
	}
}
check(body === 'ab', 'expected the second byte after consuming the first')
await used(() => events.text())
await used(() => events.arrayBuffer())

const early = await fetch(`${base}/events`, options)
let firstByte
for await (const part of early.body) {
	firstByte = part[0]
	break
}
await writer.closed
check(firstByte === 97 && (await early.body.next()).done, 'expected first SSE byte and close after break')

const controller = new AbortController()
const held = await fetch(`${base}/hold`, { ...options, signal: controller.signal })
const pending = held.body.next()
const reason = new Error('cancel this read')
controller.abort(reason)
const caught = await pending.then(() => null, error => error)
check(caught === reason && (await held.body.next()).done, 'expected signal reason once')
await writer.closed

{
	const controller = new AbortController()
	const response = await fetch(`${base}/hold`, { ...options, signal: controller.signal, timeoutMs: 1000 })
	const first = response.body.next()
	await refused(() => response.body.next(), 'TypeError', 'response read already pending')
	const reason = new Error('cancel the pending read')
	controller.abort(reason)
	const caught = await first.then(() => null, error => error)
	check(caught === reason, `expected signal reason after overlapping reads, got ${caught?.code ?? caught}`)
	await writer.closed
}

const expired = await fetch(`${base}/hold`, { ...options, timeoutMs: 500 })
await writer.closed
await refused(() => expired.body.next(), 'TypeError', 'request timed out', 'ETIMEDOUT')
check((await expired.body.next()).done, 'expected EOF after deferred timeout')

const idleController = new AbortController()
const idle = await fetch(`${base}/hold`, { ...options, signal: idleController.signal })
idleController.abort(reason)
await writer.closed
check(await idle.body.next().then(() => null, error => error) === reason && (await idle.body.next()).done,
	'expected deferred signal reason once')
const limited = await fetch(`${base}/events`, { ...options, maxBody: 1 })
check((await limited.body.next()).value[0] === 97, 'expected byte within EOF body limit')
writer.send('b')
await refused(() => limited.body.next(), 'TypeError', 'response body limit exceeded', 'EBODYLIMIT')
await writer.closed

const redirected = await fetch(`${base}/redirect`, { ...options, method: 'POST', body: 'old' })
check(redirected.redirected && redirected.url === `${base}/final` && await redirected.text() === 'GET',
	'expected closed redirect body and GET at final URL')
await refused(() => fetch(`${base}/private`, options), 'TypeError', 'destination address is not global unicast', 'ECONNECT')
await refused(() => fetch(base, { stream: null }), 'TypeError', 'stream must be a boolean')
const buffered = await fetch(base, { stream: false })
check(!('body' in buffered), 'expected buffered response without body iterator')
const missing = await fetch(base, options)
const text = missing.text()
check(missing.status === 404 && missing.bodyUsed && await text === '{"error":"missing"}', 'expected complete 404 text')
await used(() => missing.body.next())
check((await (await fetch(base, options)).json()).error === 'missing', 'expected complete JSON')
check(new TextDecoder().decode(await (await fetch(base, options)).arrayBuffer()) === '{"error":"missing"}',
	'expected exact response ArrayBuffer')
for (const path of ['/204', '/304', '/empty', '/head']) {
	const empty = new AbortController()
	const response = await fetch(base + path, { ...options, signal: empty.signal, method: path === '/head' ? 'HEAD' : 'GET' })
	empty.abort()
	check((await response.body.next()).done, `expected empty body at ${path}`)
}

const endpoint = { host, port, tls: false, method: 'GET', path: '/hold', headers: [] }
await refused(() => request({ ...endpoint, stream: 1 }), 'TypeError', 'stream must be a boolean')
const native = request({ ...endpoint, stream: true })
await refused(native.read, 'TypeError', 'response headers are not ready')
const head = await native.promise
check(head.status === 200 && head.reason === 'OK' && new Headers(head.headers).get('content-type') === 'text/event-stream' &&
	!('body' in head), 'expected native header-only result')
const read = native.read()
await refused(native.read, 'TypeError', 'response read already pending')
native.abort()
await refused(() => read, 'AbortError', 'This operation was aborted')
check(await native.read() === null, 'expected native EOF after abort')
await writer.closed
server.close()
console.log('stream passed')
