import type { Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import * as uploads from '../../../uploads'

export default {
	put: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); send(res, 200, await uploads.put(req, res)) },
	delete: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); await uploads.cancel(req); send(res, 204) },
}
