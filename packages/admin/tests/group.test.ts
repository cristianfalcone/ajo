// The grouping fold: environments land under their App, production leads,
// and a name outside the host's composed shape stays its own App instead of
// polluting someone else's.

import { expect, test } from 'vitest'
import type { AppRow } from '../src/apps'
import { baseOf, groupApps, trackOf } from '../src/group'

const row = (name: string): AppRow => ({
	name, image: `localhost/${name}:v1`, state: 'running', created: '2026-08-19', status: 'Up 2 hours',
})

test('tracks and bases follow the composed-name convention', () => {
	expect(trackOf('blog')).toBe('production')
	expect(trackOf('staging.blog')).toBe('staging')
	expect(trackOf('df7c7a.blog')).toBe('preview')
	expect(baseOf('blog')).toBe('blog')
	expect(baseOf('staging.blog')).toBe('blog')
	expect(baseOf('df7c7a.blog')).toBe('blog')
})

test('environments fold under their App with production first', () => {
	const groups = groupApps([
		row('df7c7a.blog'), row('shop'), row('blog'), row('staging.blog'), row('aa11bb.blog'),
	])

	expect(groups.map(group => group.app)).toEqual(['blog', 'shop'])

	const blog = groups[0]
	expect(blog.production?.name).toBe('blog')
	expect(blog.environments.map(environment => environment.name))
		.toEqual(['blog', 'staging.blog', 'aa11bb.blog', 'df7c7a.blog'])
	expect(blog.environments.map(environment => environment.track))
		.toEqual(['production', 'staging', 'preview', 'preview'])

	const shop = groups[1]
	expect(shop.production?.name).toBe('shop')
	expect(shop.environments).toHaveLength(1)
})

test('a group without production still forms, and says so', () => {
	const groups = groupApps([row('staging.blog'), row('df7c7a.blog')])

	expect(groups).toHaveLength(1)
	expect(groups[0].app).toBe('blog')
	expect(groups[0].production).toBeUndefined()
	expect(groups[0].environments.map(environment => environment.name))
		.toEqual(['staging.blog', 'df7c7a.blog'])
})

test('a name outside the composed shape is its own App, never absorbed', () => {
	const groups = groupApps([row('blog'), row('a.b.c'), row('Weird_One'), row('.dot')])

	expect(groups.map(group => group.app)).toEqual(['blog', 'a.b.c', 'Weird_One', '.dot'])
	for (const group of groups.slice(1)) {
		expect(group.environments).toHaveLength(1)
		expect(group.environments[0].track).toBe('production')
		expect(group.production).toBeDefined()
	}
})
