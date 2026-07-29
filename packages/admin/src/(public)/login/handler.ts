// The sign-in ceremony as two named actions. `challenge` hands the browser
// what navigator.credentials.get() needs; `verify` consumes the assertion and
// ends exactly where a password login ends: session.create + cookie.write.
// Both inherit the root wares — the session resolves first, and the POSTs pass
// CSRF by same-origin.

import * as auth from 'ajo-kit-auth'
import type { Head, Request, Response } from 'ajo-kit'
import { Denied, Failure, ip } from 'ajo-kit'

export async function head(): Promise<Head> {
	return { title: 'Sign in' }
}

export const actions = {

	// A challenge is free to mint and every one writes a row, so the mint path
	// is rate-limited by address before it touches the database.
	challenge: async (req: Request) => {
		const key = `passkey:challenge:${ip(req)}`

		if (!auth.limit.check(key)) throw new Failure(429, 'Too many attempts. Try again later.')
		auth.limit.hit(key)

		return await auth.passkey.authentication()
	},

	verify: async (req: Request, res: Response) => {
		const key = `passkey:verify:${ip(req)}`

		if (!auth.limit.check(key)) throw new Failure(429, 'Too many attempts. Try again later.')
		auth.limit.hit(key)

		// authenticate() validates every field of the assertion itself and each
		// refusal names a different check. None of that may reach the caller:
		// which check refused is information about credentials that exist, so
		// every failure is the same failure out here.
		let user: number
		try {
			user = await auth.passkey.authenticate(req.body as auth.passkey.Assertion)
		} catch {
			throw new Denied('Sign-in failed')
		}

		auth.limit.clear(key)

		const session = await auth.session.create(user, false, ip(req), req.headers['user-agent'])
		auth.cookie.write(res, session)

		return { redirect: '/' }
	},
}
