import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

// The JSX runtime comes from tsconfig's jsxImportSource alone: the built SSR
// chunks import ajo/jsx-runtime, and tests/budget.test.ts asserts exactly that.
//
// Playa is served to the browser unbundled in dev, so UnoCSS reads a family's
// classes when the browser imports it too, not only when a page that imports it
// is server-rendered: the command search's dialog loads on first use and is
// never server-rendered.
export default defineConfig({
	plugins: [...kit({ css: ['/src/app.css', 'virtual:uno.css'] }), unocss()],
	optimizeDeps: { exclude: ['ajo-ui-playa'] },
})
