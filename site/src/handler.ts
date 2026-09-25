import type { Request } from 'ajo-kit'
import { metadata } from './head'

export const layout = (req: Request) => ({ path: req.path })
export const head = (req: Request) => metadata(
  'Ajo · Small pieces, a whole application',
  'A UI library built on JavaScript generators, and a small platform around it: Ajo Kit for routes and data, Ajo Engine for sealed applications and Ajo Server for your own host.',
  req.path,
)
