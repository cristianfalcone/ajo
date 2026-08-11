import { argon2Hash } from 'runtime:crypto'

await argon2Hash('shared pool')
try { await fetch('http://127.0.0.1:18948/') } catch (error) {
	if (error.code !== 'ECONNECT' || !error.message.includes('not global unicast')) throw error
}
console.log('ready')
await new Promise(resolve => setTimeout(resolve, 2000))
