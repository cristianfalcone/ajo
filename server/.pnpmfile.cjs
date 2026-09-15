module.exports = {
	hooks: {
		beforePacking(manifest) {
			if (manifest.name !== 'ajo-kit-server') return manifest
			// Workspace commands use source; installed plugins must load JavaScript.
			return { ...manifest, kit: { ...manifest.kit, commands: 'dist/commands.js' } }
		},
	},
}
