// Root middleware: every request resolves its session, and unsafe cookie-auth
// writes pass CSRF. Both configure() calls are pure assignment — nothing here
// opens the database or the network.

import * as auth from 'ajo-kit-auth'
import type { Middleware } from 'ajo-kit'
import { db } from './data'

auth.configure(() => db())

// Explicit, never derived from a request header: the ceremony compares the
// origin the browser really saw against this list. Tunnel-first per D20 —
// localhost is the relying party until the panel is served on its durable
// name, and the passkeys registered against it will not migrate (an rpId is
// for life), so tunnel credentials are disposable by design.
auth.passkey.configure({
	rpId: process.env.AJO_RP_ID ?? 'localhost',
	origins: (process.env.AJO_ORIGINS ?? 'http://localhost:8080').split(','),
	name: 'ajo-server admin',
})

export default [auth.wares.session(), auth.wares.csrf] satisfies Middleware[]
