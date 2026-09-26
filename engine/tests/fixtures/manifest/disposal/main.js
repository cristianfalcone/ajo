export function disposeSync() {
	using resource = null
	return resource
}

export async function disposeAsync() {
	await using resource = null
	return resource
}
