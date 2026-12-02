const KIT = new Set([
	'ajo-kit',
	'ajo-kit-auth',
	'ajo-kit-mail',
	'ajo-cloves',
	'ajo-ui',
	'ajo-ui-playa',
	'create-ajo',
])

module.exports = {
	hooks: {
		beforePacking(manifest) {
			if (manifest.private) return manifest

			if (manifest.name === 'ajo-kit-server') {
				// Workspace commands use source; installed plugins must load JavaScript.
				return { ...manifest, kit: { ...manifest.kit, commands: 'dist/commands.js' } }
			}

			if (!KIT.has(manifest.name)) return manifest

			if (manifest.exports) manifest.exports = Object.fromEntries(Object.entries(manifest.exports).map(([subpath, entry]) => {
				// A string export is a plain file that scripts/package-build.ts copies.
				if (typeof entry === 'string') return [subpath, entry.replace(/^\.\/src\//, './dist/')]
				// The same `base` names scripts/package-build.ts compiles; client-safe
				// *.client.* sources keep their marker so the server-only guard
				// exempts the published face too.
				const base = subpath === '.' ? 'index' : subpath.slice(2)
				const marked = /\.client\.[jt]sx?$/.test(entry.types || '') ? `${base}.client` : base
				const runtime = `./dist/${marked}.js`
				const types = entry.types.replace(/^\.\/src\//, './dist/').replace(/\.[jt]sx?$/, '.d.ts')
				const packed = { ...entry, types, import: runtime, default: runtime }
				// Host-conditioned subpaths ship their ajo/browser builds too (the
				// spread keeps both conditions ahead of default in resolution order).
				if (entry.ajo) packed.ajo = `./dist/${marked}.ajo.js`
				if (entry.browser) packed.browser = `./dist/${marked}.client.js`
				return [subpath, packed]
			}))
			// Private `#` imports point at the compiled face of each condition.
			if (manifest.imports) manifest.imports = Object.fromEntries(Object.entries(manifest.imports).map(([name, conditions]) => [
				name,
				Object.fromEntries(Object.entries(conditions).map(([condition, source]) => [
					condition,
					source.replace(/^\.\/src\//, './dist/').replace(/\.[jt]sx?$/, condition === 'types' ? '.d.ts' : '.js'),
				])),
			]))
			if (manifest.exports?.['.']) manifest.types = manifest.exports['.'].types
			// The same names scripts/package-build.ts compiles each bin to.
			if (manifest.bin) manifest.bin = Object.fromEntries(Object.entries(manifest.bin).map(([command, path]) => [
				command,
				path.replace(/^\.\/(?:src\/)?/, './dist/').replace(/\.ts$/, '.js'),
			]))
			if (manifest.kit?.migrations) {
				manifest.kit = { ...manifest.kit, migrations: './dist/migrations/' }
			}
			return manifest
		},
	},
}
