import type { Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import * as deployments from '../../../../deployments'

export default {
	post: async (req: Request, res: Response) => {
		res.setHeader('Cache-Control', 'no-store')
		const result = await deployments.submit(req, res)
		send(res, result.status, result.receipt)
	},
	get: async (req: Request, res: Response) => {
		res.setHeader('Cache-Control', 'no-store')
		send(res, 200, await deployments.get(req))
	},
}
