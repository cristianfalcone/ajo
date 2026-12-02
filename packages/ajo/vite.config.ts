/// <reference types="vitest/config" />
import { defineConfig } from 'vite'

export default defineConfig({
	test: {
		environment: 'happy-dom',
		include: ['tests/**/*.test.{ts,tsx}'],
	},
	oxc: {
		jsx: {
			importSource: 'ajo',
		},
	},
})
