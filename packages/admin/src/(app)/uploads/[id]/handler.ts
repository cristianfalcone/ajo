import type { Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import * as uploads from '../../../uploads'

export default {
	get: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); send(res, 200, await uploads.get(req)) },
	put: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); send(res, 200, await uploads.put(req, res)) },
	post: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); send(res, 200, await uploads.complete(req)) },
	delete: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); await uploads.cancel(req); send(res, 204) },
}
