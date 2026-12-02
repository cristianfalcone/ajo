import app from 'runtime:app'
import { value } from './chunks/a.js'
import './migrations/0001.js'

let code
try { await fetch('http://127.0.0.1:1/') }
catch (error) {
	code = error.code
	if (code !== 'ECONNECT') throw error
}
if (code !== 'ECONNECT') throw new Error('closed port accepted')
console.log('app', value, typeof app.root === 'string')
