import { serve } from 'runtime:http'
import { argon2Hash } from 'runtime:crypto'

const server = serve({ host: '127.0.0.1', port: 18948 }, () => ({ body: 'ok' }))
await argon2Hash('shared pool')
await (await fetch('http://127.0.0.1:18948/')).text()
console.log('ready')
await new Promise(resolve => setTimeout(resolve, 2000))
server.close()
