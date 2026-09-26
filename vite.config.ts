/// <reference types="vitest/config" />
import { defineConfig } from 'vite'

export default defineConfig({
	test: {
		environment: 'happy-dom',
	},
	oxc: {
		jsx: {
			importSource: 'ajo',
		},
	},
})
