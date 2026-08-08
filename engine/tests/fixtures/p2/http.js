import { serve } from 'runtime:http'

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
	if (request.path === '/boom') throw new Error('fixture boom')
	if (request.path === '/__quit') {
		server.close()
		return { body: 'bye' }
	}
	return { status: 404, body: 'Not Found' }
})

console.log('listening')
