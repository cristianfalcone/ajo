import * as filesystem from 'runtime:fs'
import * as ipc from 'runtime:ipc'

console.log('authority', typeof filesystem.readText, typeof ipc.writePipe)
