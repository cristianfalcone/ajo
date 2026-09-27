// The operator's side of the panel: everything under this group belongs to an
// authenticated account. Browser requests are redirected to the ceremony; API
// requests get the honest 401.

import * as auth from 'ajo-kit-auth'
import type { Middleware } from 'ajo-kit'

export default [auth.protect()] satisfies Middleware[]
