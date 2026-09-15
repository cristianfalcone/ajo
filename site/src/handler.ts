import type { Request } from 'ajo-kit'
import { technologies } from './content'
import { metadata } from './head'

export const layout = (req: Request) => ({ path: req.path })
export const page = () => ({ technologies })
export const head = () => metadata('Ajo · Small pieces. Complete applications.', 'A lightweight stack for building, running and shipping web applications. Explore Ajo, Kit, Engine and Server.', '/')
