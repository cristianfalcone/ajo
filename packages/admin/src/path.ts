// POSIX path joins for runtime paths, without a host path module in the server graph.

export const dirname = (path: string): string => {
	const trimmed = path.replace(/\/+$/, '')
	const index = trimmed.lastIndexOf('/')
	return index < 0 ? '.' : index === 0 ? '/' : trimmed.slice(0, index)
}

export const join = (root: string, ...parts: string[]): string =>
	[root.replace(/\/+$/, ''), ...parts.map(part => part.replace(/^\/+|\/+$/g, ''))].filter(Boolean).join('/')
