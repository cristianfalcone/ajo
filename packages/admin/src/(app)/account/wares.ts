import type { Middleware, Request } from 'ajo-kit'
import * as auth from 'ajo-kit-auth'

// Page routes carry only the session cookie; bearers authenticate `/api` alone.
export const browser = (req: Request) => {
	auth.authorize(req)
	return req.user!.id
}

export default [((req, _res, next) => { browser(req); return next() }) satisfies Middleware]
