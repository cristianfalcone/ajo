// App settings belong to the Owner: every page, layout and action below needs
// global `config:manage` and names a production App. The kit already sends
// every page, data and action response with `Cache-Control: no-store`.

import * as auth from 'ajo-kit-auth'
import { Failure, type Middleware } from 'ajo-kit'
import { domainApp } from '../../../../domains'

export default [((req, _res, next) => {
	auth.authorize(req, 'config:manage')
	if (!domainApp(req.params.name)) throw new Failure(404, 'No such App')
	next()
}) satisfies Middleware]
