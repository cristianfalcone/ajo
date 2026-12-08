import { Failure, type ActionContext, type Request, type Response } from 'ajo-kit'
import { env } from 'ajo-kit/platform'
import { integer, maxLength, minLength, number, object, optional, parse, pipe } from 'ajo-kit/validate'
import * as assistant from '/src/data/assistant'
import { trimmed } from '/src/data/fields'

const Send = object({
	text: pipe(trimmed, minLength(1, 'Message cannot be empty'), maxLength(4000)),
	after: optional(pipe(number(), integer())),
})

export function page(req: Request) {
	const user = req.user!.id
	req.track?.(assistant.topic(user))
	return {
		available: Boolean(env('ASSISTANT_URL') && env('ASSISTANT_TOKEN')),
		...assistant.history(user),
	}
}

export const actions = {
	async send(req: Request, _res: Response, action: ActionContext) {
		const { text, after } = parse(Send, req.body)
		const url = env('ASSISTANT_URL')
		const token = env('ASSISTANT_TOKEN')
		if (!url || !token) throw new Failure(503, 'Configure the assistant before sending a message.')

		assistant.start(req.user!.id, text, url, token, action, after)
	},
}
