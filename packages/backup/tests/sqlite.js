const MAGIC = new Uint8Array([
	0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66,
	0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00,
])

/**
 * Return proof-only canonical SQLite bytes without changing logical content.
 *
 * SQLite database file-format offsets are zero-based:
 * - 24-27: the file change counter increments after a modified database is unlocked.
 * - 92-95: version-valid-for records the change-counter value for the write-version field.
 * - 96-99: SQLITE_VERSION_NUMBER identifies the library that last modified the file.
 *
 * @param {Uint8Array} image
 */
export const canonicalizeSqliteImage = image => {
	if (!(image instanceof Uint8Array) || image.length < 100) {
		throw new Error('SQLite image must contain its 100-byte database header')
	}
	for (let offset = 0; offset < MAGIC.length; offset++) {
		if (image[offset] !== MAGIC[offset]) throw new Error('SQLite image header is invalid')
	}
	const canonical = image.slice()
	canonical.fill(0, 24, 28)
	canonical.fill(0, 92, 100)
	return canonical
}
