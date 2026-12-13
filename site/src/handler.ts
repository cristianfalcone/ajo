import type { Request } from 'ajo-kit'
import { metadata, summary } from './head'

export const layout = (req: Request) => ({ path: req.path })
export const head = (req: Request) => metadata(
  'Ajo · Small pieces, one web stack',
  summary,
  req.path,
)
