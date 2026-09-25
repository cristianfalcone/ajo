import { Missing, type Request } from 'ajo-kit'
import { technologies } from '../../platform'
import { metadata } from '../../head'

const find = (req: Request) => {
  const tech = technologies.find(item => item.slug === req.params.name)
  if (!tech) throw new Missing()
  return tech
}

export const page = (req: Request) => ({ slug: find(req).slug })
export const head = (req: Request) => {
  const tech = find(req)
  return metadata(`${tech.name} · ${tech.role}`, tech.summary, `/technology/${tech.slug}`)
}
