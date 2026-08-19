// Single-use invitations, molded on the demo's registration module but
// credential-agnostic: accepting creates the account, and the passkey ceremony
// that follows attaches the credential. Deliberately local to the admin — the
// invite-then-passkey dance has design tension the demo's invite-then-password
// flow never faced (two round trips instead of one atomic accept), and the
// package should not generalize from a single consumer.
//
// The bootstrap calls this same module, so every invitation has one token
// protocol: 32 random bytes, base64url on the wire, stored as the sha256 hex.

import { randomBase64Url, sha256Hex } from 'ajo-kit/platform'
import { db } from './data'

const day = 24 * 60 * 60 * 1000

const stamp = (at = Date.now()) => new Date(at).toISOString()

/**
 * Mints a plaintext invitation token. Shown once; only its hash is stored.
 * The prefix is recognition, not secrecy: a pasted `ajoinv_…` names itself in
 * a log or a chat the way a bare base64url blob never would, and the hash
 * covers the whole string, prefix included.
 */
export const generate = () => 'ajoinv_' + randomBase64Url(32)

/** The stored identity of a token: sha256 hex of the exact wire string. */
export const identity = (token: string) => sha256Hex(token)

export type Invitation = {
	role: string
	name: string
	/** Set when the invitation was accepted but the account has no credential
	 * yet — the re-entry window for a ceremony that failed halfway. */
	user: number | null
}

/**
 * Creates a single-use invitation and returns its plaintext token. `team`
 * names the team the account joins on acceptance; without one the account is
 * attached globally — that is where the invited role's reach is decided.
 */
export async function create(input: { role: string; name?: string; team?: number; ttl?: number }): Promise<string> {
	const plain = generate()

	await db()
		.insertInto('invitations')
		.values({
			id: identity(plain),
			role: input.role,
			name: input.name ?? '',
			team: input.team ?? null,
			expiry: stamp(Date.now() + (input.ttl ?? day)),
			accepted: null,
			acceptor: null,
			revoked: null,
		})
		.execute()

	return plain
}

// An accepted invitation stays presentable while its account has no
// credential: accept and register are two requests, and a ceremony that dies
// between them must not strand the account forever. The window closes with the
// first credential — after that the token is inert — and it never re-opens: a
// credential holder who loses it goes through recovery, not through the
// invitation that created the account.
const presentable = async (id: string): Promise<{ role: string; name: string; acceptor: number | null } | null> => {
	const now = stamp()
	const invite = await db()
		.selectFrom('invitations')
		.select(['role', 'name', 'accepted', 'acceptor'])
		.where('id', '=', id)
		.where('revoked', 'is', null)
		.where('expiry', '>=', now)
		.executeTakeFirst()

	if (!invite) return null
	if (invite.accepted === null) return { role: invite.role, name: invite.name, acceptor: null }
	if (invite.acceptor === null) return null

	const credential = await db()
		.selectFrom('credentials')
		.select('id')
		.where('user', '=', invite.acceptor)
		.executeTakeFirst()

	return credential ? null : { role: invite.role, name: invite.name, acceptor: invite.acceptor }
}

/** Resolves a presentable invitation without exposing the stored hash. */
export async function get(token: string): Promise<Invitation | null> {
	const invite = await presentable(identity(token))
	return invite && { role: invite.role, name: invite.name, user: invite.acceptor }
}

/**
 * Accepts an invitation once, creating its account, or returns the account a
 * previous half-finished claim already created. The UPDATE is the claim: two
 * concurrent first-time callers both read the row, one of them updates it.
 */
export async function accept(token: string, input: { name: string; email: string }): Promise<number | null> {
	const id = identity(token)
	const now = stamp()

	return db().transaction().execute(async trx => {
		const invite = await trx
			.selectFrom('invitations')
			.select(['role', 'team', 'accepted', 'acceptor'])
			.where('id', '=', id)
			.where('revoked', 'is', null)
			.where('expiry', '>=', now)
			.executeTakeFirst()

		if (!invite) return null

		// The re-entry path: the account exists, the ceremony gets another run.
		if (invite.accepted !== null) {
			if (invite.acceptor === null) return null
			const credential = await trx
				.selectFrom('credentials')
				.select('id')
				.where('user', '=', invite.acceptor)
				.executeTakeFirst()
			return credential ? null : invite.acceptor
		}

		const claimed = await trx
			.updateTable('invitations')
			.set({ accepted: now })
			.where('id', '=', id)
			.where('accepted', 'is', null)
			.where('revoked', 'is', null)
			.where('expiry', '>=', now)
			.executeTakeFirst()

		if (claimed.numUpdatedRows !== 1n) return null

		const created = await trx
			.insertInto('users')
			.values({
				email: input.email.trim().toLowerCase(),
				name: input.name.trim(),
				password: null,
				verified: null,
			})
			.returning('id')
			.executeTakeFirstOrThrow()

		const role = await trx
			.selectFrom('roles')
			.select('id')
			.where('name', '=', invite.role)
			.executeTakeFirst()

		// The attachment point IS the scope: a team invitation joins the team
		// (the role applies only to the Apps the team claims), a global one
		// joins members (the role applies everywhere).
		if (role && invite.team !== null) {
			await trx
				.insertInto('teammates')
				.values({ team: invite.team, user: created.id, role: role.id })
				.execute()
		} else if (role) {
			await trx
				.insertInto('members')
				.values({ user: created.id, role: role.id })
				.execute()
		}

		await trx
			.updateTable('invitations')
			.set({ acceptor: created.id })
			.where('id', '=', id)
			.execute()

		return created.id
	})
}

/** Marks a pending invitation revoked, keeping its audit row. */
export async function revoke(id: string): Promise<void> {
	await db()
		.updateTable('invitations')
		.set({ revoked: stamp() })
		.where('id', '=', id)
		.where('accepted', 'is', null)
		.where('revoked', 'is', null)
		.execute()
}
