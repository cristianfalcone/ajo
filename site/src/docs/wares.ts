import { ajax, api, Missing, type Middleware } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import { docs } from './nav'

/** Existing package READMEs and saved links still use the old paths. */
const bookmarks = new Map([['/docs', '/']])
for (const { href } of docs) {
  const path = href.replace(/^\/technology\/\w+\/packages\//, '/docs/packages/')
    .replace('/technology/kit/start', '/docs/start')
    .replace('/technology/server/start', '/docs/start/deploy')
    .replace('/technology/', '/docs/')
  bookmarks.set(path, href)
}

const redirect: Middleware = (req, res, next) => {
  if (api(req)) return next()
  const target = bookmarks.get(req.path.replace(/\/$/, ''))
  if (!target) throw new Missing()

  const location = target + req.originalUrl.slice(req.path.length)
  res.setHeader('Vary', 'Accept')
  if (ajax(req)) return send(res, 200, { redirect: location })
  res.writeHead(308, { Location: location }).end()
}

export default redirect
