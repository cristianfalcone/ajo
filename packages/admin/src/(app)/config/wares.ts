import * as auth from 'ajo-kit-auth'
import type { Middleware } from 'ajo-kit'

export default [auth.ability('config:manage')] satisfies Middleware[]
