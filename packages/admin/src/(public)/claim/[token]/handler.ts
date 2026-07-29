// Claiming an invitation, as the same two-action ceremony as the login.
// `challenge` accepts the invitation — the atomic single-use claim — creates
// the account and hands the browser a registration ceremony; `verify` attaches
// the credential and opens the session. The two cannot be one request: the
// authenticator must round-trip between them.
//
// A ceremony that dies between the two does not strand the account: the
// invitation stays presentable while its account has no credential (the
// re-entry window invite.ts owns), and the window closes for good with the
// first credential.

import * as auth from 'ajo-kit-auth'
import type { Head, Request, Response } from 'ajo-kit'
import { Failure, ip } from 'ajo-kit'
import { email, maxLength, object, optional, parse, pipe, string, trim } from 'ajo-kit/validate'
import { db } from '../../../data'
import * as invite from '../../../invite'

const Claim = object({
	name: optional(pipe(string(), trim(), maxLength(128)), ''),
	email: pipe(string(), trim(), email(), maxLength(254)),
})

export async function head(): Promise<Head> {
	return { title: 'Claim invitation' }
}

export async function page(req: Request) {
	const found = await invite.get(req.params.token)

	return { invite: found && { role: found.role, name: found.name } }
}

export const actions = {

	challenge: async (req: Request) => {
		const key = `claim:${ip(req)}`

		if (!auth.limit.check(key)) throw new Failure(429, 'Too many attempts. Try again later.')
		auth.limit.hit(key)

		const input = parse(Claim, req.body)
		const user = await invite.accept(req.params.token, input)

		if (user === null) throw new Failure(400, 'Invalid or expired invitation')

		// The account row, not the submitted fields: on re-entry the account
		// already exists and what was stored then is what the credential must
		// be registered against. WebAuthn's user.name is an identifier, so the
		// email plays it; the display name is the human one.
		const account = await db()
			.selectFrom('users')
			.select(['name', 'email'])
			.where('id', '=', user)
			.executeTakeFirstOrThrow()

		return await auth.passkey.registration({ id: user, name: account.email, label: account.name || undefined })
	},

	verify: async (req: Request, res: Response) => {
		const found = await invite.get(req.params.token)

		// user is set exactly when the invitation was accepted and its account
		// still has no credential — the only state verify makes sense in.
		if (found?.user == null) throw new Failure(400, 'Invalid or expired invitation')

		// register() names a different reason for every refusal. The claim page
		// is less enumerable than the login — the account is minutes old — but
		// the reasons still describe server internals, so they stay inside.
		try {
			await auth.passkey.register(found.user, req.body as auth.passkey.Attestation)
		} catch {
			throw new Failure(400, 'Registration failed')
		}

		const session = await auth.session.create(found.user, false, ip(req), req.headers['user-agent'])
		auth.cookie.write(res, session)

		return { redirect: '/' }
	},
}
