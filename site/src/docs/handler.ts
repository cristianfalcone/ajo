import type { Parent, Request } from 'ajo-kit'
import { documents } from '../content'
import { metadata } from '../head'

export const layout = (req: Request) => ({ documents: documents(), path: req.path })
export const page = async (_req: Request, parent: Parent) => ({ documents: (await parent()).documents })
export const head = () => metadata('Documentation · Ajo', 'Practical guides to Ajo interfaces, Kit applications, the Engine runtime and Server deployment.', '/docs')
