// Group the flat host inventory by App and environment without hiding unknown names.

import type { AppRow } from './apps'

export type Track = 'production' | 'staging' | 'preview'

/** One deployment of an App: the composed name the host knows it by. */
export type Environment = {
	name: string
	track: Track
	row: AppRow
}

/** One App as the operator thinks of it: every environment under one name. */
export type Group = {
	app: string
	/** Ordered production, staging, then previews by name. */
	environments: Environment[]
	/** The production row when one exists; a group may hold only previews. */
	production?: AppRow
}

// One lowercase label with interior hyphens. The host's own name checks put
// no length on it, so projection rows are read with the unbounded form.
const LABEL = '[a-z0-9](?:[a-z0-9-]*[a-z0-9])?'
// The same label within 32 characters: every name the admin authorizes,
// joins into a path or writes to a pipe uses this bounded form.
const BOUNDED = '[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?'

/** A base App: one bounded label. Grants, tokens, domains and env targets. */
export const APP = new RegExp(`^${BOUNDED}$`)
/** An App or one environment of it (`<env>.<app>`), bounded. Deploy and operation targets. */
export const TARGET = new RegExp(`^${BOUNDED}(?:\\.${BOUNDED})?$`)
/** A name as a host projection reports it (`<app>` or `<env>.<app>`). For display only. */
export const LISTED = new RegExp(`^${LABEL}(?:\\.${LABEL})?$`)
/** Names the host itself owns; no team can hold authority over them. */
export const reserved = ['admin', 'host', 'ops', 'backup', 'bkp']

// The composed shape the host mints: exactly two labels joined by one dot.
// Grouping and display only, never authorization. A name outside this shape
// (hand-made container, future convention) groups as itself: mangling it
// into someone else's App would hide a container the projection honestly reported.
export const COMPOSED = new RegExp(`^(${LABEL})\\.(${LABEL})$`)

export const trackOf = (name: string): Track => {
	const parts = COMPOSED.exec(name)
	if (!parts) return 'production'
	return parts[1] === 'staging' ? 'staging' : 'preview'
}

/** The App a composed name belongs to; a non-composed name is its own App. */
export const baseOf = (name: string): string => {
	const parts = COMPOSED.exec(name)
	return parts ? parts[2] : name
}

const ORDER: Record<Track, number> = { production: 0, staging: 1, preview: 2 }

/**
 * Folds the projection rows into one Group per App. Group order follows the
 * projection's row order by first appearance of each App — the projection is
 * already name-sorted at the source, and re-sorting here would silently
 * reorder a projection that was not.
 */
export const groupApps = (rows: AppRow[]): Group[] => {
	const groups = new Map<string, Group>()
	for (const row of rows) {
		const app = baseOf(row.name)
		let group = groups.get(app)
		if (!group) {
			group = { app, environments: [] }
			groups.set(app, group)
		}
		const track = trackOf(row.name)
		group.environments.push({ name: row.name, track, row })
		if (track === 'production') group.production = row
	}
	for (const group of groups.values()) {
		group.environments.sort((first, second) =>
			ORDER[first.track] - ORDER[second.track] || (first.name < second.name ? -1 : 1))
	}
	return [...groups.values()]
}
