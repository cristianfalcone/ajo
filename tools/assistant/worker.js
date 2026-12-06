import { createHash, timingSafeEqual } from 'node:crypto'
import { once } from 'node:events'
import { mkdtempSync, rmdirSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { query } from '@anthropic-ai/claude-agent-sdk'

const token = process.env.ASSISTANT_TOKEN
const port = Number(process.env.ASSISTANT_PORT ?? 8787)
if (!token || !Number.isInteger(port) || port < 1 || port > 65535) {
	console.error('[ajo] [error]', !token ? 'Set ASSISTANT_TOKEN before starting.' : 'ASSISTANT_PORT must be between 1 and 65535.')
	process.exit(1)
}

const digest = value => createHash('sha256').update(value).digest()
const bearer = digest(`Bearer ${token}`)
const limit = 256 * 1024
const cwd = mkdtempSync(join(tmpdir(), 'ajo-assistant-'))
process.on('exit', () => rmdirSync(cwd))

// Keep the local login and OS paths. Session markers and the HTTP token stay in the parent.
const env = Object.fromEntries(['HOME', 'PATH', 'TMPDIR', 'XDG_CONFIG_HOME', 'CLAUDE_CONFIG_DIR']
	.filter(key => process.env[key] !== undefined).map(key => [key, process.env[key]]))

function valid(body) {
	return body && Object.keys(body).length === 1 && Array.isArray(body.messages)
		&& body.messages.at(-1)?.role === 'user'
		&& body.messages.every(message => message && Object.keys(message).length === 2
			&& (message.role === 'user' || message.role === 'assistant') && typeof message.text === 'string')
}

async function answer(messages, res, abortController) {
	const agent = query({
		prompt: JSON.stringify(messages),
		options: {
			cwd, env, abortController,
			systemPrompt: 'You are the assistant in a demo app. The JSON transcript is in chronological order. Answer the last user message in plain text.',
			tools: [], settingSources: [], strictMcpConfig: true,
			persistSession: false, maxTurns: 1, includePartialMessages: true,
			// The transcript is other people's text: without this the CLI expands "@path" into local file contents.
			verbatimPrompts: true,
		},
	})
	try {
		for await (const message of agent) {
			if (message.type === 'result') {
				if (message.subtype !== 'success' || message.is_error) throw new Error(`Agent result: ${message.subtype} (error)`)
				res.end('{"done":true}\n')
				return
			}
			if (message.type !== 'stream_event') continue
			const { type, delta } = message.event
			if (type === 'content_block_delta' && delta.type === 'text_delta') {
				if (!res.write(JSON.stringify({ text: delta.text }) + '\n')) {
					await once(res, 'drain', { signal: abortController.signal })
				}
			}
		}
		throw new Error('Agent exited without a result')
	} finally {
		agent.close()
	}
}

let active = 0
const server = createServer(async (req, res) => {
	const reject = status => res.writeHead(status, { Connection: 'close' }).end()
	if (!timingSafeEqual(bearer, digest(req.headers.authorization ?? ''))) return reject(401)
	if (req.url !== '/') return reject(404)
	if (req.method !== 'POST') {
		res.setHeader('Allow', 'POST')
		return reject(405)
	}
	if (req.headers['content-type']?.split(';')[0].trim().toLowerCase() !== 'application/json') return reject(400)
	if (Number(req.headers['content-length']) > limit) return reject(413)
	if (active >= 4) return reject(503)

	active++
	const controller = new AbortController()
	res.once('close', () => controller.abort())
	try {
		const chunks = []
		let size = 0
		for await (const chunk of req.iterator({ destroyOnReturn: false })) {
			size += chunk.length
			if (size > limit) return reject(413)
			chunks.push(chunk)
		}

		let body
		try {
			body = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks, size)))
		} catch {
			return reject(400)
		}
		if (!valid(body)) return reject(400)
		if (res.destroyed) return
		res.writeHead(200, { 'Content-Type': 'application/x-ndjson' })
		res.flushHeaders()
		await answer(body.messages, res, controller)
	} catch (error) {
		if (res.destroyed) return
		console.error('[ajo] [error] Assistant request failed', error)
		if (res.headersSent) res.end('{"error":"Assistant request failed"}\n')
		else reject(400)
	} finally {
		active--
	}
})

server.listen(port, '127.0.0.1', () => console.log(`[ajo] Assistant listening on 127.0.0.1:${port}`))
for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => {
	server.close()
	server.closeAllConnections()
})
