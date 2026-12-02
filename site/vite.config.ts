import { defineConfig, type Plugin } from 'vite'
import { kit } from 'ajo-kit/vite'
import { llms } from './src/docs/llms.ts'
import { buildLlmsFull } from './src/docs/llms-full.ts'

// The stylesheets belong to the client entry, so the document head links them
// and the first paint is already styled, in development and in the build.
const css = ['base', 'site', 'code', 'landing', 'docs'].map(name => `/src/styles/${name}.css`)

// /llms.txt and /llms-full.txt come from the live documentation pages: served in dev, emitted as client assets in build.
const agents: Plugin = {
  name: 'ajo-site:llms',
  configureServer(server) {
    server.middlewares.use(async (req, res, next) => {
      if (req.url === '/llms.txt') {
        res.setHeader('Content-Type', 'text/plain; charset=utf-8')
        return res.end(llms)
      }
      if (req.url === '/llms-full.txt') {
        try {
          const full = await buildLlmsFull(async href => (await server.ssrLoadModule(`/src${href}/page.tsx`)).default)
          res.setHeader('Content-Type', 'text/plain; charset=utf-8')
          return res.end(full)
        } catch (error) {
          return next(error)
        }
      }
      next()
    })
  },
  async generateBundle() {
    if (this.environment.name !== 'client') return
    this.emitFile({ type: 'asset', fileName: 'llms.txt', source: llms })
    this.emitFile({ type: 'asset', fileName: 'llms-full.txt', source: await buildLlmsFull() })
  },
}

export default defineConfig({
  plugins: [...kit({ css }), agents],
})
