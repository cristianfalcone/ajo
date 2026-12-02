// Owner ground: the ability, not the role name, is the gate — a Developer's
// merged abilities simply do not contain it, and the refusal is the kit's own
// 403, not a hidden nav item pretending the section does not exist.

import * as auth from 'ajo-kit-auth'
import type { Middleware } from 'ajo-kit'

export default [auth.ability('people:manage')] satisfies Middleware[]
