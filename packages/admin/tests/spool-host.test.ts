import { afterEach, beforeEach, describe, expect, test } from 'vitest'
import { mkdtempSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { listDirectory, makeDirectory, readBytes, removeFile, sha256Files, writeBytesCreate } from 'ajo-admin-host'

let root: string
beforeEach(() => { root = mkdtempSync(join(tmpdir(), 'ajo-spool-host-')) })
afterEach(() => { rmSync(root, { recursive: true, force: true }) })
const path = (name: string) => join(root, name)
const digest = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex')

describe('the binary spool host contract', () => {
	test('exclusive writes preserve binary subarrays, modes and the prior file on collision', () => {
		const input = new Uint8Array([99, 0, 255, 128, 10, 88]).subarray(1, 5)
		writeBytesCreate(path('chunk'), input)
		expect(statSync(path('chunk')).mode & 0o777).toBe(0o600)
		expect(readBytes(path('chunk'), 0, 100)).toEqual(new Uint8Array([0, 255, 128, 10]))
		expect(() => writeBytesCreate(path('chunk'), new Uint8Array([1]))).toThrow()
		expect(readBytes(path('chunk'), 0, 100)).toEqual(input)
		expect(listDirectory(root)).toEqual(['chunk'])
	})

	test('binary windows stop at EOF and reject invalid bounds or non-files', () => {
		writeBytesCreate(path('chunk'), new Uint8Array([0, 10, 255, 13]))
		expect(readBytes(path('chunk'), 1, 2)).toEqual(new Uint8Array([10, 255]))
		expect(readBytes(path('chunk'), 3, 4)).toEqual(new Uint8Array([13]))
		expect(readBytes(path('chunk'), 10, 1)).toHaveLength(0)
		expect(readBytes(path('chunk'), 0, 0)).toHaveLength(0)
		for (const offset of [-1, 0.5, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1]) {
			expect(() => readBytes(path('chunk'), offset, 1)).toThrow()
		}
		for (const length of [-1, 0.5, NaN, 8 * 1024 * 1024 + 1]) {
			expect(() => readBytes(path('chunk'), 0, length)).toThrow()
		}
		expect(() => readBytes(root, 0, 1)).toThrow()
		execFileSync('mkfifo', [path('fifo')])
		expect(() => readBytes(path('fifo'), 0, 1)).toThrow()
	})

	test.skipIf(process.platform !== 'linux')('binary windows read regular procfs files whose reported size is zero', () => {
		expect(statSync('/proc/version').size).toBe(0)
		expect(readBytes('/proc/version', 0, 32)).toHaveLength(32)
	})

	test('oversized writes leave no file and symlink collisions preserve the target', () => {
		expect(() => writeBytesCreate(path('large'), new Uint8Array(8 * 1024 * 1024 + 1))).toThrow()
		writeBytesCreate(path('target'), new Uint8Array([42]))
		symlinkSync('target', path('link'))
		expect(() => writeBytesCreate(path('link'), new Uint8Array([0]))).toThrow()
		expect(readBytes(path('target'), 0, 1)).toEqual(new Uint8Array([42]))
		expect(listDirectory(root)).toEqual(['link', 'target'])
	})

	test('directories are private, nonrecursive and bounded when listing', () => {
		makeDirectory(path('spool'))
		expect(statSync(path('spool')).mode & 0o777).toBe(0o700)
		expect(() => makeDirectory(path('spool'))).toThrow()
		expect(() => makeDirectory(path('missing/child'))).toThrow()
		writeFileSync(path('spool/z'), '')
		writeFileSync(path('spool/a'), '')
		expect(listDirectory(path('spool'))).toEqual(['a', 'z'])
		for (let i = 0; i < 4095; i++) writeFileSync(path(`spool/item${i}`), '')
		expect(() => listDirectory(path('spool'))).toThrow('entry limit')
	})

	test('removal accepts only regular existing files', () => {
		writeBytesCreate(path('target'), new Uint8Array([42]))
		symlinkSync('target', path('link'))
		expect(() => removeFile(path('link'))).toThrow()
		expect(() => removeFile(root)).toThrow()
		expect(() => removeFile(path('missing'))).toThrow()
		expect(readBytes(path('target'), 0, 1)).toEqual(new Uint8Array([42]))
		removeFile(path('target'))
		expect(listDirectory(root)).toEqual(['link'])
	})

	test('ordered digest spans read windows, includes all bytes and validates declared file sizes', () => {
		const first = Uint8Array.from({ length: 65539 }, (_, i) => i % 256)
		const second = new Uint8Array([255, 0, 7])
		writeBytesCreate(path('first'), first)
		writeBytesCreate(path('second'), second)
		writeBytesCreate(path('empty'), new Uint8Array())
		const parts = [{ path: path('first'), size: first.length }, { path: path('second'), size: second.length }]
		const expected = new Uint8Array(first.length + second.length)
		expected.set(first); expected.set(second, first.length)
		expect(sha256Files(parts)).toBe(digest(expected))
		expect(sha256Files([...parts].reverse())).not.toBe(digest(expected))
		expect(sha256Files([{ path: path('empty'), size: 0 }])).toBe(digest(new Uint8Array()))
		for (const size of [first.length - 1, first.length + 1, -1, Infinity]) {
			expect(() => sha256Files([{ path: path('first'), size }])).toThrow()
		}
		expect(() => sha256Files([{ path: root, size: statSync(root).size }])).toThrow()
	})
})
