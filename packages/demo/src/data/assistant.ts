import { Failure, lines, type ActionContext } from 'ajo-kit'
import { emit } from 'ajo-kit/server'
import { instructions, read, type Part } from './catalog'

type Message = { id: number; role: 'user' | 'assistant'; text: string; parts: Part[]; failed?: true }
type Pending = { text: string; controller: AbortController }
type Conversation = { messages: Message[]; pending: Pending | null }
const conversations = new Map<number, Conversation>()
export const topic = (user: number) => `assistant:${user}`

export function history(user: number) {
	const chat = conversations.get(user)
	return {
		messages: chat?.messages.map(({ text: _, ...message }) => message) ?? [],
		pending: chat?.pending ? read(chat.pending.text, false).parts : null,
	}
}

export function forget(user: number) {
	const chat = conversations.get(user)
	conversations.delete(user)
	chat?.pending?.controller.abort()
}

function append(chat: Conversation, role: Message['role'], text: string, failed?: true) {
	// Randomize the start so an old form is unlikely to match the new conversation's last message.
	const id = (chat.messages.at(-1)?.id ?? Math.floor(Math.random() * 2 ** 32)) + 1
	let parts: Part[]
	if (role === 'user') parts = [{ text }]
	else {
		const reply = read(text, true)
		parts = reply.parts
		const first = reply.errors[0]
		if (first) console.error(`[ajo] [error] Assistant UI blocks failed: ${reply.errors.length}. First error on line ${first.line}: ${first.reason}`)
	}
	chat.messages = [...chat.messages.slice(-39), { id, role, text, parts, ...(failed && { failed }) }]
}

const system = 'You are the assistant in a demo app. The JSON transcript is in chronological order. Answer the last user message.\n' + instructions
const envelope = `{"system":${JSON.stringify(system)},"messages":[`

// Keep the newest complete messages that fit the worker's JSON body, including escaping.
function transcript(messages: Message[]) {
	const entries: string[] = []
	const encoder = new TextEncoder()
	let size = encoder.encode(envelope).length + 2
	for (let i = messages.length - 1; i >= 0; i--) {
		const { role, text, failed } = messages[i]
		if (failed) continue
		const entry = JSON.stringify({ role, text })
		size += encoder.encode(entry).length + Number(entries.length > 0)
		if (size > 256 * 1024) break
		entries.push(entry)
	}
	return `${envelope}${entries.reverse().join(',')}]}`
}

const timeout = 120_000
const maxBody = 1024 * 1024

async function* reply(url: string, token: string, messages: Message[], signal: AbortSignal) {
	// Some fetch implementations include an invalid header in their exception, and all trim its spaces.
	if (/[^\x21-\x7e]/.test(token)) throw new Error('ASSISTANT_TOKEN must be printable ASCII without spaces')
	// The engine reads stream and maxBody; Node's fetch streams every body and ignores both.
	const init: RequestInit & { stream: true; maxBody: number } = {
		method: 'POST',
		headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
		body: transcript(messages),
		redirect: 'error',
		signal,
		stream: true, maxBody,
	}
	const response = await fetch(url, init)
	if (response.status !== 200) throw new Error(`Assistant returned HTTP ${response.status}`)

	for await (const line of lines(response)) {
		const event = JSON.parse(line)
		if (event && Object.keys(event).length === 1) {
			if (event.done === true) return
			if (typeof event.error === 'string') throw new Error(event.error)
			if (typeof event.text === 'string') {
				yield event.text
				continue
			}
		}
		throw new Error('Invalid assistant response line')
	}
	throw new Error('Assistant response ended without done')
}

async function respond(user: number, chat: Conversation, pending: Pending, url: string, token: string) {
	const timer = setTimeout(() => pending.controller.abort(), timeout)
	let update: ReturnType<typeof setTimeout> | undefined
	try {
		for await (const text of reply(url, token, chat.messages, pending.controller.signal)) {
			if (pending.text.length + text.length > 32_000) throw new Error('Assistant reply exceeds 32000 characters')
			pending.text += text
			if (update === undefined) update = setTimeout(() => {
				update = undefined
				emit(topic(user))
			}, 100)
		}
		append(chat, 'assistant', pending.text)
	} catch (error) {
		if (conversations.get(user) !== chat) return
		const detail = error instanceof Error ? error.message : 'Unknown transport error'
		// Log only the message. Transport errors can carry credentials in their causes.
		console.error('[ajo] [error] Assistant reply failed', new Error(detail.replaceAll(token, '[redacted]')))
		append(chat, 'assistant', '', true)
	} finally {
		clearTimeout(update)
		clearTimeout(timer)
		pending.controller.abort()
	}
	chat.pending = null
	emit(topic(user))
}

export function start(user: number, text: string, url: string, token: string, action: ActionContext, after?: number) {
	const chat = conversations.get(user) ?? { messages: [], pending: null }
	if (chat.pending !== null) throw new Failure(409, 'Wait for the current reply to finish.')
	if (after !== undefined && after !== chat.messages.at(-1)?.id) throw new Failure(409, 'This form was already answered.')

	// Map order follows sends. Evict only idle conversations, and refresh their open tabs.
	if (!conversations.has(user) && conversations.size >= 32) {
		const oldest = [...conversations].find(([, item]) => item.pending === null)
		if (!oldest) throw new Failure(503, 'The assistant is busy. Try again shortly.')
		conversations.delete(oldest[0])
		emit(topic(oldest[0]))
	}
	conversations.delete(user)
	conversations.set(user, chat)
	append(chat, 'user', text)
	const pending = chat.pending = { text: '', controller: new AbortController() }
	action.emit(topic(user))
	respond(user, chat, pending, url, token).catch(error => console.error('[ajo] [error] Assistant update failed', error))
}
