/** Binds the ordered-file SHA-256 to a face's hash, stat and bounded read primitives. */
export const digestFiles = (createHash, stat, readBytes) => files => {
	const hash = createHash('sha256')
	for (const { path, size } of files) {
		const info = stat(path)
		if (info.type !== 'file' || info.size !== size) throw new Error('file does not match its declared size')
		// A short read changes the digest, so it cannot pass a comparison.
		for (let offset = 0; offset < size; offset += 65536) hash.update(readBytes(path, offset, Math.min(65536, size - offset)))
	}
	return hash.digest().toHex()
}
