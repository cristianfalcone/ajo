import { expect, test } from 'vitest'
import { lines } from '../src'

const bytes = (text: string) => new TextEncoder().encode(text)

test('reads complete UTF-8 lines from an async byte iterator', async () => {
	const face = bytes('🌊')
	const body = (async function* () {
		yield bytes('first\r\n\nsec')
		yield bytes('ond ')
		yield face.subarray(0, 2)
		yield face.subarray(2)
		yield bytes('\n\uFEFFtail')
	})()
	expect(await Array.fromAsync(lines({ body } as unknown as Response)))
		.toEqual(['first\r', '', 'second 🌊', '\uFEFFtail'])
})

test('reads Node fetch bodies and yields nothing after a final LF', async () => {
	expect(await Array.fromAsync(lines(new Response(bytes('one\ntwo\n'))))).toEqual(['one', 'two'])
	expect(await Array.fromAsync(lines(new Response(null)))).toEqual([])
})

test('rejects incomplete UTF-8 at the end of a line or the body', async () => {
	for (const bytes of [[0xc3, 10], [0xc3]]) {
		await expect(Array.fromAsync(lines(new Response(Uint8Array.from(bytes))))).rejects.toThrow()
	}
	expect(await Array.fromAsync(lines(new Response('�\n')))).toEqual(['�'])
})
