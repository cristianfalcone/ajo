import { Missing, type Request } from 'ajo-kit'
import { guides } from '../../content'
import { metadata } from '../../head'

const find = (req: Request) => {
  const guide = guides.find(item => item.slug === req.params.slug)
  if (!guide) throw new Missing()
  return guide
}
export const page = (req: Request) => ({ guide: find(req) })
export const head = (req: Request) => {
  const guide = find(req)
  return metadata(`${guide.title} · Ajo Docs`, guide.description, `/docs/${guide.slug}`)
}
