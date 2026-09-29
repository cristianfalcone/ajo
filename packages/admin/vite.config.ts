import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

// The JSX runtime comes from tsconfig's jsxImportSource alone: the built SSR
// chunks import ajo/jsx-runtime, and tests/budget.test.ts asserts exactly that.
export default defineConfig({
	plugins: [...kit({ css: ['/src/app.css', 'virtual:uno.css'] }), unocss()],
})
