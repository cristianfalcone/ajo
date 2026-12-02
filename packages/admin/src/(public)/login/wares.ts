import { guest } from 'ajo-kit-auth'
import type { Middleware } from 'ajo-kit'

export default [guest('/')] satisfies Middleware[]
