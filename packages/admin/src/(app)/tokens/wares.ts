import type { Middleware } from 'ajo-kit'
import { browser } from './handler'

export default [((req, _res, next) => {
	browser(req)
	return next()
}) satisfies Middleware]
