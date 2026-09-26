import { writeFile } from 'node:fs/promises'

if (process.env.TZ !== 'UTC') throw new Error('TZ=UTC is required to generate Intl fixtures')

const fixtures = { schema: 1, cases: [], errors: [] }
// Every admitted locale shape resolves to en-US by definition of the profile,
// so expected output is always generated under 'en-US' — passing undefined or
// [] through would leak the generating host's locale into the fixtures. The
// fixture keeps the original shape so the ajo-side test exercises it.
const locale = () => 'en-US'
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

const add = fixture => {
	const expected = run(fixture)
	if (typeof expected !== 'string' || !expected.length)
		throw new Error(`Empty Intl fixture: ${JSON.stringify(fixture)}`)
	fixtures.cases.push({ ...fixture, expected })
}
const reject = (fixture, expected, messageIncludes) => {
	fixtures.errors.push({ ...fixture, expected, ...(messageIncludes ? { messageIncludes } : {}) })
}
const rejectFromNode = (fixture, messageIncludes) => {
	try { run(fixture) } catch (error) {
		return reject(fixture, error.constructor.name, messageIncludes)
	}
	throw new Error(`Node did not reject Intl fixture: ${JSON.stringify(fixture)}`)
}

const bags = [
	null,
	{ weekday: 'short' },
	{ month: 'short', day: 'numeric', year: 'numeric' },
	{ month: 'numeric', day: 'numeric', year: 'numeric' },
	{ month: 'short', day: 'numeric' },
	{ hour: '2-digit', minute: '2-digit' },
	{ hour: 'numeric', minute: '2-digit' },
	{ month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' },
	{ dateStyle: 'medium' },
	{ timeStyle: 'short' },
	{ dateStyle: 'medium', timeStyle: 'short' },
	{ weekday: 'short', year: 'numeric', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }
]
const dates = [
	'2026-08-09T00:05:09.000Z',
	'2026-08-09T03:05:09.000Z',
	'2026-08-09T12:05:09.000Z',
	'2026-08-09T15:05:09.000Z',
	'2026-08-09T23:05:09.000Z',
	'2026-08-09T15:07:09.000Z',
	'2026-01-01T03:05:09.000Z',
	'2026-12-31T23:05:09.000Z'
]
for (const selectedOptions of bags)
	for (const input of dates)
		add({ constructor: 'DateTimeFormat', locale: null, options: selectedOptions, input })

const locales = ['en-US', ['en-US'], ['en-US', 'en-US'], []]
for (const selectedLocale of locales)
	add({ constructor: 'DateTimeFormat', locale: selectedLocale,
		options: { month: 'short', day: 'numeric', year: 'numeric' }, input: dates[5] })

for (const numeric of ['auto', 'always'])
	for (const unit of ['second', 'minute', 'hour', 'day'])
		for (const value of [-2, -1, 0, 1, 2])
			add({ constructor: 'RelativeTimeFormat', locale: null,
				options: { numeric, style: 'long' }, input: { value, unit } })
for (const selectedLocale of locales)
	add({ constructor: 'RelativeTimeFormat', locale: selectedLocale,
		options: { numeric: 'auto' }, input: { value: 0, unit: 'day' } })
for (const unit of ['seconds', 'minutes', 'hours', 'days'])
	add({ constructor: 'RelativeTimeFormat', locale: null,
		options: { numeric: 'always' }, input: { value: 2, unit } })
add({ constructor: 'RelativeTimeFormat', locale: null, options: null,
	input: { value: -1, unit: 'minute' } })
add({ constructor: 'RelativeTimeFormat', locale: null, options: {},
	input: { value: 1, unit: 'hour' } })
add({ constructor: 'RelativeTimeFormat', locale: null, options: { style: 'long' },
	input: { value: 2, unit: 'day' } })

for (const constructor of ['Date.toLocaleDateString', 'Date.toLocaleTimeString', 'Date.toLocaleString'])
	for (const input of dates)
		add({ constructor, locale: null, options: null, input })
for (const constructor of ['Date.toLocaleDateString', 'Date.toLocaleTimeString', 'Date.toLocaleString'])
	for (const selectedLocale of locales)
		add({ constructor, locale: selectedLocale, options: null, input: dates[5] })
add({ constructor: 'Date.toLocaleDateString', locale: null,
	options: { month: 'short', day: 'numeric', year: 'numeric' }, input: dates[5] })
add({ constructor: 'Date.toLocaleDateString', locale: null,
	options: { dateStyle: 'medium' }, input: dates[5] })
add({ constructor: 'Date.toLocaleTimeString', locale: null,
	options: { hour: '2-digit', minute: '2-digit' }, input: dates[5] })
add({ constructor: 'Date.toLocaleTimeString', locale: null,
	options: { timeStyle: 'short' }, input: dates[5] })
add({ constructor: 'Date.toLocaleString', locale: null,
	options: { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' }, input: dates[5] })
add({ constructor: 'Date.toLocaleString', locale: null,
	options: { dateStyle: 'medium', timeStyle: 'short' }, input: dates[5] })
for (const constructor of ['Date.toLocaleDateString', 'Date.toLocaleTimeString', 'Date.toLocaleString'])
	add({ constructor, locale: null, options: null, input: 'Invalid Date' })

reject({ constructor: 'DateTimeFormat', locale: 'en-CA', options: null, input: dates[0] }, 'RangeError', 'en-CA')
reject({ constructor: 'DateTimeFormat', locale: ['en-US', 'es'], options: null, input: dates[0] }, 'RangeError', 'es')
reject({ constructor: 'DateTimeFormat', locale: null, options: { calendar: 'gregory' }, input: dates[0] }, 'RangeError', "calendar='gregory'")
reject({ constructor: 'DateTimeFormat', locale: null, options: { month: 'long' }, input: dates[0] }, 'RangeError', "month='long'")
reject({ constructor: 'DateTimeFormat', locale: null, options: { timeZone: 'UTC' }, input: dates[0] }, 'RangeError', "timeZone='UTC'")
rejectFromNode({ constructor: 'DateTimeFormat', locale: null,
	options: { dateStyle: 'medium', year: 'numeric' }, input: dates[0] }, "year='numeric'")
rejectFromNode({ constructor: 'DateTimeFormat', locale: null, options: null, input: 'Invalid Date' })
reject({ constructor: 'RelativeTimeFormat', locale: 'en', options: null,
	input: { value: 0, unit: 'day' } }, 'RangeError', 'en')
reject({ constructor: 'RelativeTimeFormat', locale: null, options: { localeMatcher: 'lookup' },
	input: { value: 0, unit: 'day' } }, 'RangeError', "localeMatcher='lookup'")
rejectFromNode({ constructor: 'RelativeTimeFormat', locale: null, options: { numeric: 'sometimes' },
	input: { value: 0, unit: 'day' } }, "numeric='sometimes'")
reject({ constructor: 'RelativeTimeFormat', locale: null, options: { style: 'short' },
	input: { value: 0, unit: 'day' } }, 'RangeError', "style='short'")
reject({ constructor: 'RelativeTimeFormat', locale: null, options: null,
	input: { value: 1, unit: 'week' } }, 'RangeError', 'week')
rejectFromNode({ constructor: 'RelativeTimeFormat', locale: null, options: null,
	input: { value: 'NaN', unit: 'day' } }, 'NaN')
reject({ constructor: 'Date.toLocaleDateString', locale: 'fr', options: null, input: dates[0] }, 'RangeError', 'fr')
reject({ constructor: 'Date.toLocaleDateString', locale: null,
	options: { hour: 'numeric' }, input: dates[0] }, 'RangeError', "hour='numeric'")
rejectFromNode({ constructor: 'Date.toLocaleDateString', locale: null,
	options: { timeStyle: 'short' }, input: dates[0] }, "timeStyle='short'")
reject({ constructor: 'Date.toLocaleTimeString', locale: null,
	options: { year: 'numeric' }, input: dates[0] }, 'RangeError', "year='numeric'")
rejectFromNode({ constructor: 'Date.toLocaleTimeString', locale: null,
	options: { dateStyle: 'medium' }, input: dates[0] }, "dateStyle='medium'")
reject({ constructor: 'Date.toLocaleString', locale: null,
	options: { timeZone: 'America/New_York' }, input: dates[0] }, 'RangeError', "timeZone='America/New_York'")

const output = new URL('./intl-fixtures.js', import.meta.url)
await writeFile(output, `export default ${JSON.stringify(fixtures, null, '\t')}\n`)
console.log(`[ajo] wrote ${fixtures.cases.length} Intl cases and ${fixtures.errors.length} errors`)
