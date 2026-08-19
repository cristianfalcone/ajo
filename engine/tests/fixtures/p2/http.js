import app from 'runtime:app'
import { files, serve } from 'runtime:http'

const staticFiles = files(`${app.root}/client`)
files('/work/ajo-js/tests/fixtures/p2/static')
const refused = ['/', '/etc', app.argv[0]].map(root => {
	try { files(root) } catch (error) {
		return error instanceof ReferenceError &&
			error.message.includes('outside declared filesystem roots and artifact root')
	}
	return false
})
if (refused.some(result => !result)) {
	throw new Error('static root confinement did not name the authority deviation')
}
console.log('static-confine', refused.every(Boolean))

const server = serve({ port: 8123, host: '127.0.0.1' }, async request => {
	if (request.path === '/echo') {
		const body = await request.body(65536)
		return {
			headers: {
				'x-method': request.method,
				'x-target': request.target,
				'x-repeat': request.headers['x-repeat'] ?? []
			},
			body: request.method === 'GET' ? 'GET /echo' : body
		}
	}
	if (request.path === '/big') {
		try {
			await request.body(16)
			return { body: 'accepted' }
		} catch (error) {
			return { status: error.status, body: error.message }
		}
	}
	if (request.path === '/cookies') return {
		headers: { 'set-cookie': ['one=1; Path=/', 'two=2; Path=/'] },
		body: 'cookies'
	}
	if (request.path === '/nobody204') return { status: 204, body: 'ignored' }
	if (request.path === '/head-me') return { body: 'hello head' }
	if (request.path === '/events') return { sse(writer) {
		let event = 0
		const timer = setInterval(() => {
			writer.send(`data: ${++event}\n\n`)
			if (event === 3) { clearInterval(timer); writer.close() }
		}, 20)
		writer.closed.then(() => clearInterval(timer))
	} }
	if (request.path === '/slow-events') return { sse(writer) {
		writer.closed.then(() => console.log('slow-events closed'))
	} }
	if (request.path.startsWith('/static/')) {
		const response = staticFiles({ ...request, path: request.path.slice(7) })
		return response ?? { status: 404, body: 'Not Found' }
	}
	if (request.path === '/stall') return new Promise(() => {})
	if (request.path === '/out-of-range') return { status: 700, body: 'nope' }
	if (request.path === '/boom') throw new Error('fixture boom')
	if (request.path === '/__quit') {
		server.close()
		return { body: 'bye' }
	}
	return { status: 404, body: 'Not Found' }
})

console.log('listening')
