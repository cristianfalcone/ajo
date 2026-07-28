import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

// No `esbuild: jsx` here, unlike the ajo-kit template. Vite 8 transforms with
// oxc and prints "esbuild options will be ignored" when both are set; the JSX
// runtime comes from tsconfig's jsxImportSource, and the built SSR chunks import
// ajo/jsx-runtime either way. tests/budget.test.ts asserts exactly that.
export default defineConfig({
	plugins: [...kit({ css: ['virtual:uno.css'] }), unocss()],
})
