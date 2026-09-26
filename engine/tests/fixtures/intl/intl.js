import fixtures from './intl-fixtures.js'

const fail = message => { throw new Error(message) }
const locale = value => value === null ? undefined : value
const options = value => value === null ? undefined : value
const date = value => value === 'Invalid Date' ? new Date(NaN) : new Date(value)
const run = fixture => {
	const selectedLocale = locale(fixture.locale)
	const selectedOptions = options(fixture.options)
	if (fixture.constructor === 'DateTimeFormat')
		return new Intl.DateTimeFormat(selectedLocale, selectedOptions).format(date(fixture.input))
	if (fixture.constructor === 'RelativeTimeFormat')
		return new Intl.RelativeTimeFormat(selectedLocale, selectedOptions)
			.format(fixture.input.value, fixture.input.unit)
	const method = fixture.constructor.slice('Date.'.length)
	return date(fixture.input)[method](selectedLocale, selectedOptions)
}

if (fixtures.schema !== 1 || !Array.isArray(fixtures.cases) || !fixtures.cases.length ||
	!Array.isArray(fixtures.errors) || !fixtures.errors.length)
	fail('Intl fixtures have an invalid shape')
for (let index = 0; index < fixtures.cases.length; index++) {
	const fixture = fixtures.cases[index]
	const actual = run(fixture)
	if (typeof actual !== 'string' || !actual.length ||
		typeof fixture.expected !== 'string' || !fixture.expected.length || actual !== fixture.expected)
		fail(`Intl case ${index} mismatch: expected ${JSON.stringify(fixture.expected)}, got ${JSON.stringify(actual)}`)
}
for (let index = 0; index < fixtures.errors.length; index++) {
	const fixture = fixtures.errors[index]
	let error
	try { run(fixture) } catch (caught) { error = caught }
	if (!error || typeof fixture.expected !== 'string' || !fixture.expected.length ||
		error.constructor.name !== fixture.expected)
		fail(`Intl error ${index} expected ${fixture.expected}, got ${error?.constructor?.name ?? 'no error'}`)
	if (fixture.messageIncludes && !error.message.includes(fixture.messageIncludes))
		fail(`Intl error ${index} did not name ${fixture.messageIncludes}: ${error.message}`)
}

const names = Reflect.ownKeys(Intl)
if (names.length !== 2 || names[0] !== 'DateTimeFormat' || names[1] !== 'RelativeTimeFormat')
	fail(`Unexpected Intl surface: ${names.join(',')}`)
for (const name of ['NumberFormat', 'Collator', 'DisplayNames', 'PluralRules', 'Segmenter',
	'getCanonicalLocales', 'supportedLocalesOf'])
	if (Intl[name] !== undefined) fail(`Intl.${name} must be undefined`)
if (Intl.DateTimeFormat.supportedLocalesOf !== undefined || Intl.RelativeTimeFormat.supportedLocalesOf !== undefined)
	fail('Intl constructor supportedLocalesOf must be undefined')
const format = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric' })
if (Reflect.ownKeys(format).join(',') !== 'format,formatToParts,resolvedOptions')
	fail('DateTimeFormat instance exposes an unexpected surface')
for (const method of ['formatToParts', 'resolvedOptions']) {
	let error
	try { format[method]() } catch (caught) { error = caught }
	if (!(error instanceof Error) || !error.message.includes('not in the ajo Intl profile'))
		fail(`DateTimeFormat.${method} did not reject clearly`)
}
if (Reflect.ownKeys(new Intl.RelativeTimeFormat()).join(',') !== 'format')
	fail('RelativeTimeFormat instance exposes more than format')

console.log('intl true')
