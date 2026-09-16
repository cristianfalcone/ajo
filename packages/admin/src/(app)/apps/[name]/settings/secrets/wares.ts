import type { Middleware } from 'ajo-kit'
import { browser } from '../handler'
export default [((req,res,next)=>{browser(req);res.setHeader('Cache-Control','no-store');next()}) satisfies Middleware]
