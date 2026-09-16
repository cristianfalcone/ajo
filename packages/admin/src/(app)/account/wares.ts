import type { Middleware, Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import * as auth from 'ajo-kit-auth'

export const browser = (req: Request) => {
	auth.authorize(req)
	if (!req.session || req.token || /^\s*Bearer(?:\s|$)/i.test(req.headers.authorization ?? ''))
		throw new Failure(403, 'Use your browser session to manage your account')
	return req.user!.id
}

export default [((req, _res, next) => { browser(req); return next() }) satisfies Middleware]
