import { kit } from 'ajo-kit/vite'
import { defineConfig } from 'vitest/config'

// The kit plugin, alone and bare: a vitest.config that exists SILENCES
// vite.config, and the plugin's resolveId is the only thing that can answer
// for the virtual:ajo/* modules the kit's client graph imports — the shell
// suite renders the layout, which reaches that graph. Bare on purpose: the
// css option would inject virtual:uno.css into the client entry, and neither
// UnoCSS nor a stylesheet belongs in a node test run.
export default defineConfig({
	plugins: [...kit()],
	test: {
		environment: 'node',
		include: ['tests/**/*.test.{ts,tsx}'],
		restoreMocks: true,
		server: {
			deps: {
				// Externalized, the kit's dist files bypass vite and their
				// virtual imports reach node raw. Inlined, they resolve through
				// the plugin above.
				inline: [/ajo-kit/],
			},
		},
	},
})
