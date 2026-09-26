import app from 'runtime:app'
import { randomUUID } from 'runtime:crypto'
import { request } from 'runtime:net'

const timer = setInterval(() => {}, 1000)
app.onShutdown(() => clearInterval(timer))
console.log('idle', typeof randomUUID === 'function' && typeof request === 'function')
