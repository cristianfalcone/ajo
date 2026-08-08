import app from 'runtime:app'
import { serve } from 'runtime:http'

console.log('root', typeof app.root === 'string' && app.root.length > 0)
console.log('env', app.env('AJO_TEST_VAR'))
console.log('argv', app.argv.join(','))
console.log('data', app.data === undefined)
app.onShutdown(() => console.log('shutdown ok'))

serve({ port: 8124, host: '127.0.0.1' }, async request => {
	if (request.path === '/slow') {
		console.log('slow start')
		await new Promise(resolve => setTimeout(resolve, 300))
		return { body: 'slow ok' }
	}
	if (request.path === '/stuck') return { sse() {
		console.log('stuck start')
	} }
	if (request.path === '/__quit') return { body: 'still running' }
	return { body: 'ok' }
})

console.log('listening')
