import { defineConfig, type Plugin } from 'vite'
import { kit } from 'ajo-kit/vite'
import { llms } from './src/docs/llms.ts'
import { buildLlmsFull } from './src/docs/llms-full.ts'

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
          // Ajo identifies JSX nodes by a module-local symbol. Render with the same runtime as the pages.
          const guides = await server.ssrLoadModule('/src/docs/llms-full.ts') as typeof import('./src/docs/llms-full')
          const full = await guides.buildLlmsFull(async href => (await server.ssrLoadModule(`/src${href}/page.tsx`)).default)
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
  // Kit runs Vite in middleware mode. Keep live reload separate from other local Kit apps.
  server: { ws: { port: 24694 } },
  plugins: [...kit(), agents],
})
