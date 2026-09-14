import type { Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import * as uploads from '../../uploads'

export default {
	post: async (req: Request, res: Response) => { res.setHeader('Cache-Control', 'no-store'); send(res, 201, await uploads.create(req)) },
}
