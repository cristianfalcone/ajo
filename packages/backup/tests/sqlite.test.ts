import { describe, expect, it } from 'vitest'
import { canonicalizeSqliteImage } from '../runtime/sqlite.js'

const MAGIC = new TextEncoder().encode('SQLite format 3\0')

describe('restore-proof SQLite canonicalization', () => {
	it('zeros only the three volatile page-one fields', () => {
		const image = new Uint8Array(128).fill(0xa5)
		image.set(MAGIC)
		const canonical = canonicalizeSqliteImage(image)

		expect([...canonical.slice(24, 28)]).toEqual([0, 0, 0, 0])
		expect([...canonical.slice(92, 100)]).toEqual([0, 0, 0, 0, 0, 0, 0, 0])
		for (let offset = 0; offset < image.length; offset++) {
			if (offset >= 24 && offset < 28 || offset >= 92 && offset < 100) continue
			expect(canonical[offset]).toBe(image[offset])
		}
		expect(image[24]).toBe(0xa5)
	})

	it('rejects truncated and non-SQLite inputs', () => {
		expect(() => canonicalizeSqliteImage(new Uint8Array(99))).toThrow('100-byte database header')
		expect(() => canonicalizeSqliteImage(new Uint8Array(100))).toThrow('header is invalid')
	})
})
