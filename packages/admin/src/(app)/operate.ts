// Authorize and submit one typed operation; the host answers in its receipt.

import * as auth from 'ajo-kit-auth'
import type { Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import { maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import { baseOf, reserved } from '../group'
import * as ops from '../ops'

// A composed name is two 32-char labels and a dot.
const Operate = object({
	verb: pipe(string(), trim(), maxLength(16)),
	app: pipe(string(), trim(), maxLength(65)),
	confirm: optional(pipe(string(), trim(), maxLength(65))),
	arg: optional(pipe(string(), trim(), maxLength(32))),
})

export const operate = async (req: Request) => {
	auth.authorize(req)

	const input = parse(Operate, req.body)

	// update is host-scoped: applying security fixes is the operator's act,
	// so the check is the GLOBAL authorize, never the subject-scoped admit —
	// a team claiming an App named `host` must not reach the host itself.
	if (input.verb === 'update') {
		if (input.app !== 'host') throw new Failure(400, 'update targets the host')
		auth.authorize(req, 'apps:operate')
	} else if (reserved.includes(baseOf(input.app))) {
		// The host's own Apps (the admin itself among them) stay global even
		// when a team holds a claim on the name.
		auth.authorize(req, 'apps:operate')
	} else {
		// The subject is the App, never the environment: a team that holds
		// app:blog operates blog, staging.blog and every preview of it. Global
		// grants (the owner's *) pass without touching teams.
		await auth.admit(req, `app:${baseOf(input.app)}`, 'apps:operate')
	}

	// remove is the first irreversible verb, so it alone demands the typed
	// name — enforced here, where no client rendering its own button can
	// skip it. The other verbs must not grow this friction.
	if (input.verb === 'remove' && input.confirm !== input.app) {
		throw new Failure(400, 'Type the App name to confirm removal')
	}

	return { id: ops.request(input.verb, input.app, input.arg) }
}
