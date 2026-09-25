import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'

// The stylesheets belong to the client entry, so the build links them in the
// document head and the first paint is already styled.
const css = ['base', 'site', 'code', 'landing', 'docs'].map(name => `/src/styles/${name}.css`)

export default defineConfig({
  plugins: [...kit({ css })],
  optimizeDeps: { exclude: ['ajo-kit/client'] },
})
