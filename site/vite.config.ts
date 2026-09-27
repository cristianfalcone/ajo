import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'

// The stylesheets belong to the client entry, so the document head links them
// and the first paint is already styled, in development and in the build.
const css = ['base', 'site', 'code', 'landing', 'docs'].map(name => `/src/styles/${name}.css`)

export default defineConfig({
  plugins: [...kit({ css })],
})
