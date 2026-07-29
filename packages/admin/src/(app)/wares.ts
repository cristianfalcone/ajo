// The operator's side of the panel: everything under this group belongs to an
// authenticated account. Browser requests are redirected to the ceremony; API
// requests get the honest 401.

import * as auth from 'ajo-kit-auth'
import { api } from 'ajo-kit'
import type { Middleware } from 'ajo-kit'

export default [auth.when(api, auth.auth(), auth.protect('/login'))] satisfies Middleware[]
