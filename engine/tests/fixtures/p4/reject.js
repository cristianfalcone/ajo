import { serve } from 'runtime:http'

const server = serve({ host: '127.0.0.1', port: 18947 }, () => ({ body: 'ok' }))
Promise.reject(new Error('boom'))
await new Promise(() => setTimeout(() => {}, 50))
server.close()
