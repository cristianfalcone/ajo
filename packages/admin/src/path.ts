// The runtime filesystem accepts normalized absolute POSIX paths. The Node
// face also runs the unit suite on Windows, so these two small operations keep
// the separator already present in the configured root without importing a
// host path module into the server graph.

const separator = (path: string) => path.includes('\\') && !path.includes('/') ? '\\' : '/'

export const dirname = (path: string): string => {
	const trimmed = path.replace(/[\\/]+$/, '')
	const index = Math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf('\\'))
	if (index < 0) return '.'
	if (index === 0) return trimmed[0]
	if (index === 2 && /^[A-Za-z]:/.test(trimmed)) return trimmed.slice(0, 3)
	return trimmed.slice(0, index)
}

export const join = (root: string, ...parts: string[]): string => {
	const slash = separator(root)
	return [root.replace(/[\\/]+$/, ''), ...parts.map(part => part.replace(/^[\\/]+|[\\/]+$/g, ''))]
		.filter(Boolean)
		.join(slash)
}

export const databaseFile = (configured: string): string => {
	if (configured === ':memory:' || configured.startsWith('/') || configured.startsWith('\\') || /^[A-Za-z]:[\\/]/.test(configured)) {
		return configured
	}
	return join('/ajo/data', configured.replace(/^\.\//, ''))
}
