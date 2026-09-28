import { EventEmitter } from 'node:events'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { Readable } from 'node:stream'

type Answer = { status: number; body: string } | undefined

/** A host's HTTPS answers: `answer`, or what it gives for a request's options (none: it does not answer); `requests` holds each request's options. */
export const web = { answer: undefined as Answer | ((options: any) => Answer), requests: [] as any[] }

/** `node:https` whose `get` answers from `web`, for `vi.mock`. */
export function https(original: object) {
	return {
		...original,
		get: (options: object, callback: (response: Readable) => void) => {
			web.requests.push(options)
			const request = Object.assign(new EventEmitter(), { destroy() {} })
			setImmediate(() => {
				const answer = typeof web.answer === 'function' ? web.answer(options) : web.answer
				if (!answer) return request.emit('error', Object.assign(new Error('ECONNREFUSED'), { code: 'ECONNREFUSED' }))
				const response = Object.assign(new Readable({ read() {} }), { statusCode: answer.status, complete: true })
				callback(response)
				response.push(answer.body)
				response.push(null)
			})
			return request
		},
	}
}

/** Puts `tool` in `bin`: it records its arguments, one per line, in `<tool>.args` beside it, prints `output` and exits with `status`. */
export function fake(bin: string, tool: string, output: string, status = 0) {
	const file = join(bin, tool)
	writeFileSync(file, `#!/bin/sh\nprintf '%s\\n' "$@" > '${file}.args'\nprintf '%s' '${output}'\nexit ${status}\n`, { mode: 0o755 })
	return () => existsSync(file + '.args') ? readFileSync(file + '.args', 'utf8').split('\n').slice(0, -1) : undefined
}
