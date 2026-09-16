import type { Middleware } from 'ajo-kit'
import { browser } from '../wares'

export default [((req, _res, next) => {
	browser(req)
	return next()
}) satisfies Middleware]
