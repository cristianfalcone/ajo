import { defineConfig, type Plugin } from 'vite'
import { kit } from 'ajo-kit/vite'
import { llms } from './src/docs/llms.ts'

// The stylesheets belong to the client entry, so the document head links them
// and the first paint is already styled, in development and in the build.
const css = ['base', 'site', 'code', 'landing', 'docs'].map(name => `/src/styles/${name}.css`)

// /llms.txt comes from the documentation registry: served in development, a client asset in the build.
const agents: Plugin = {
  name: 'ajo-site:llms',
  configureServer(server) {
    server.middlewares.use((req, res, next) => {
      if (req.url !== '/llms.txt') return next()
      res.setHeader('Content-Type', 'text/plain; charset=utf-8')
      res.end(llms)
    })
  },
  generateBundle() {
    if (this.environment.name === 'client') this.emitFile({ type: 'asset', fileName: 'llms.txt', source: llms })
  },
}

export default defineConfig({
  plugins: [...kit({ css }), agents],
})
