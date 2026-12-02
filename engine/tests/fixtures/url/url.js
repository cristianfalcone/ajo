const throws = (callback, Constructor = TypeError, message) => {
	try { callback(); return false } catch (error) {
		return error instanceof Constructor && (message === undefined || error.message === message)
	}
}

const parsed = new URL('HTTPS://Example.COM:8443/a/b?x=1#top')
console.log('1', parsed.href === 'https://example.com:8443/a/b?x=1#top',
	parsed.protocol === 'https:', parsed.host === 'example.com:8443', parsed.hostname === 'example.com',
	parsed.port === '8443', parsed.pathname === '/a/b', parsed.search === '?x=1', parsed.hash === '#top',
	parsed.origin === 'https://example.com:8443', parsed.toString() === parsed.toJSON())

const base = new URL('https://base.test/a/b/c?old=1#old')
console.log('2', new URL('../x', base).href === 'https://base.test/a/x',
	new URL('./x', base).href === 'https://base.test/a/b/x',
	new URL('/x', base).href === 'https://base.test/x')
console.log('3', new URL('//other.test/p', base).href === 'https://other.test/p',
	new URL('?q', base).href === 'https://base.test/a/b/c?q',
	new URL('#f', base).href === 'https://base.test/a/b/c?old=1#f')
console.log('4', new URL('http://x.test:80').href === 'http://x.test/',
	new URL('https://x.test:443').port === '', new URL('http://x.test:81').port === '81')

const encoded = new URL('https://x.test/café?q=hé llo#é x')
console.log('5', encoded.pathname === '/caf%C3%A9', encoded.search === '?q=h%C3%A9%20llo',
	encoded.hash === '#%C3%A9%20x')
const live = new URL('https://x.test/?a=hello%20world')
const held = live.searchParams
held.append('b', 'x y')
console.log('6', live.href === 'https://x.test/?a=hello+world&b=x+y', live.search === '?a=hello+world&b=x+y')
live.search = '?z=%E2%9C%93&z=two'
console.log('7', live.searchParams === held, held.getAll('z').join(',') === '✓,two',
	live.href === 'https://x.test/?z=%E2%9C%93&z=two')

const params = new URLSearchParams([['b', '2'], ['a', '1'], ['b', '3']])
params.append('c', '4'); params.set('a', '9'); params.sort()
console.log('8', params.size === 4, params.get('a') === '9', params.getAll('b').join(',') === '2,3',
	params.has('b'), params.toString() === 'a=9&b=2&b=3&c=4')
params.delete('b', '2')
console.log('9', !params.has('b', '2'), params.has('b', '3'), params.size === 3)
const seen = []
params.forEach((value, name, owner) => seen.push(`${name}:${value}:${owner === params}`))
console.log('10', [...params.entries()].length === 3, [...params.keys()].join(',') === 'a,b,c',
	[...params.values()].join(',') === '9,3,4', [...params].length === 3,
	seen.join('|') === 'a:9:true|b:3:true|c:4:true')
const objectParams = new URLSearchParams({ a: 1, b: 'two' })
console.log('11', objectParams.toString() === 'a=1&b=two', new URLSearchParams(objectParams).toString() === 'a=1&b=two')
const form = new URLSearchParams('?plus=a+b&percent=a%20b&snow=%E2%98%83&reserved=!~\'()')
console.log('12', form.get('plus') === 'a b', form.get('percent') === 'a b', form.get('snow') === '☃',
	form.toString() === 'plus=a+b&percent=a+b&snow=%E2%98%83&reserved=%21%7E%27%28%29',
	new URLSearchParams('bad=%FF').get('bad') === '�')

const encoder = new TextEncoder()
const text = encoder.encode('Aé☃')
console.log('13', encoder.encoding === 'utf-8', encoder.encode().length === 0,
	[...text].join(',') === '65,195,169,226,152,131', encoder.encodeInto === undefined)
const decoder = new TextDecoder(' UTF8 ')
console.log('14', decoder.encoding === 'utf-8', decoder.decode(text) === 'Aé☃',
	decoder.decode(new Uint8Array([65, 66]).buffer) === 'AB')
const bom = new Uint8Array([0xef, 0xbb, 0xbf, 65])
console.log('15', new TextDecoder().decode(bom) === 'A',
	new TextDecoder('unicode-1-1-utf-8', { ignoreBOM: true }).decode(bom) === '\ufeffA', decoder.decode() === '')
const view = new DataView(new Uint8Array([0, 65, 66, 0]).buffer, 1, 2)
console.log('16', decoder.decode(view) === 'AB', throws(() => decoder.decode(view, { stream: true })))

console.log('17', throws(() => new URL('ftp://x.test/')), throws(() => new URL('https://a:b@x.test/')),
	throws(() => new URL('https://é.test/')), throws(() => new URL('https://x.test:0/')))
console.log('18', throws(() => new TextDecoder('latin1'), RangeError),
	new TextDecoder('utf-8', { fatal: true }).fatal === true && new TextDecoder().fatal === false)
const changed = new URL('http://old.test:443/a?q=1')
changed.protocol = 'https:'; changed.host = 'edge.test:8443'; changed.hostname = 'new.test'; changed.port = '443'
changed.pathname = '/a b'; changed.hash = '#c d'
console.log('19', changed.href === 'https://new.test/a%20b?q=1#c%20d', changed.port === '')
const cached = changed.searchParams
changed.href = 'http://last.test:80/p?x=1'
console.log('20', changed.href === 'http://last.test/p?x=1', changed.searchParams === cached, cached.get('x') === '1',
	throws(() => URL.prototype.toString.call({})), throws(() => URLSearchParams.prototype.get.call({}, 'x')))
console.log('21', throws(() => { changed.origin = 'https://no.test' }), throws(() => { changed.searchParams = params }),
	throws(() => TextEncoder.prototype.encode.call({})), throws(() => TextDecoder.prototype.decode.call({})))
// Lone surrogates round-trip as U+FFFD (WHATWG), not WTF-8, in both
// directions; valid astral pairs are untouched.
const sameText = (actual, expected) => actual.length > 0 && expected.length > 0 && actual === expected
console.log('22',
	[...new TextEncoder().encode('a\uD800b')].join(',') === '97,239,191,189,98',
	sameText(new TextDecoder().decode(new Uint8Array([0x61, 0xED, 0xA0, 0x80, 0x62])),
		'a\uFFFD\uFFFD\uFFFDb'),
	sameText(new TextDecoder().decode(new Uint8Array([0xED, 0xA0, 0x80, 0xED, 0xA0, 0x80])),
		'\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD'),
	sameText(new TextDecoder().decode(new Uint8Array([0xC0, 0x80])), '\uFFFD\uFFFD'),
	sameText(new TextDecoder().decode(new Uint8Array([0xF0, 0x28])), '\uFFFD('),
	sameText(new TextDecoder().decode(new Uint8Array([0xE2, 0x82])), '\uFFFD'),
	[...new TextEncoder().encode('😀')].join(',') === '240,159,152,128')
// WHATWG input preprocessing: trim leading/trailing controls and space, and
// remove every tab, LF and CR anywhere in the input.
console.log('23',
	new URL('  https://x.test/a\tb  ').href === 'https://x.test/ab',
	new URL('https://x.test/p\n?q\r=1').href === 'https://x.test/p?q=1')
// Fatal decoding throws at every point where replacement would apply:
// overlongs, surrogates, values above U+10FFFF, stray continuations and
// truncated tails; valid input decodes as in replacement mode.
const fatal = new TextDecoder('utf-8', { fatal: true })
const invalidUtf8 = [
	[0x80], [0xff], [0xf5, 0x80, 0x80, 0x80], [0xc0, 0x80], [0xc1, 0xbf],
	[0xe0, 0x9f, 0xbf], [0xf0, 0x8f, 0xbf, 0xbf], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80],
	[0xc2], [0xe1, 0x80], [0xf1, 0x80, 0x80], [0xc2, 0x20], [0xe1, 0x80, 0x20], [0xf1, 0x80, 0x80, 0x20],
]
console.log('24', ...invalidUtf8.map(bytes =>
	throws(() => fatal.decode(new Uint8Array(bytes)), TypeError, 'The encoded data was not valid UTF-8')))
const validUtf8 = [
	[[], ''],
	[[0x00, 0x7f], '\u0000\u007f'],
	[[0xc2, 0x80, 0xdf, 0xbf], '\u0080\u07ff'],
	[[0xe0, 0xa0, 0x80, 0xed, 0x9f, 0xbf, 0xee, 0x80, 0x80, 0xef, 0xbf, 0xbf], '\u0800\ud7ff\ue000\uffff'],
	[[0xf0, 0x90, 0x80, 0x80, 0xf4, 0x8f, 0xbf, 0xbf], '\ud800\udc00\udbff\udfff'],
	[[0xef, 0xbb, 0xbf, 0x61], 'a'],
]
console.log('25', ...validUtf8.map(([bytes, expected]) => fatal.decode(new Uint8Array(bytes)) === expected))
