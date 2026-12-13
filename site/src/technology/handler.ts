import { Missing, type Request } from 'ajo-kit'
import { locate } from '../docs/nav'
import { metadata } from '../head'

export const layout = (req: Request) => ({ path: req.path })

export const head = (req: Request) => {
  const here = locate(req.path)
  if (!here) throw new Missing()
  const { doc, section: { tech } } = here
  const title = doc.href === tech.docs ? `${tech.name} · ${tech.role}` : `${doc.title} · ${tech.name}`
  return metadata(title, doc.description, doc.href)
}
