// The one typed write, shared by every screen that renders a control: one
// validated line into the FIFO the deploy mounted. The client refuses what it
// can prove invalid; the host agent refuses everything else. The result
// arrives as a projection push, not as this response — the id correlates the
// two, wherever the button lived.

import * as auth from 'ajo-kit-auth'
import type { Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import * as ops from '../ops'

const Operate = object({
	verb: pipe(string(), trim(), maxLength(16)),
	app: pipe(string(), trim(), maxLength(32)),
	confirm: optional(pipe(string(), trim(), maxLength(32))),
	arg: optional(pipe(string(), trim(), maxLength(32))),
})

export const operate = async (req: Request) => {
	auth.authorize(req, 'apps:operate')

	const input = parse(Operate, req.body)

	// remove is the first irreversible verb, so it alone demands the typed
	// name — enforced here, where no client rendering its own button can
	// skip it. The other verbs must not grow this friction.
	if (input.verb === 'remove' && input.confirm !== input.app) {
		throw new Failure(400, 'Type the App name to confirm removal')
	}

	try {
		return { id: ops.request(input.verb, input.app, input.arg) }
	} catch (error) {
		const code = (error as { code?: string }).code
		const reason = error instanceof Error ? error.message : 'request failed'

		// ENXIO: the FIFO has no reader — the agent is down. That is a
		// host condition, not a caller mistake, and reads as one.
		if (code === 'ENXIO') throw new Failure(503, 'The host agent is not listening')
		if (reason === 'the operations capability is not mounted') throw new Failure(503, reason)
		throw new Failure(400, reason)
	}
}
