// The admin has one production runtime: the ajo engine. Node remains only the
// dev, build, and test host, so every Node production surface must stay gone.
// These are shape guards; behavior belongs to the Vitest dev suite and the
// sealed-artifact engine harnesses.

import { existsSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { expect, test } from 'vitest'

const app = fileURLToPath(new URL('../', import.meta.url))
const root = fileURLToPath(new URL('../../../', import.meta.url))
const read = (path: string) => readFileSync(path, 'utf8')
const legacyDatabase = ['AJO', 'DB'].join('_')

const cases: [string, () => void][] = [
	['the Node production server launcher is absent', () => {
		expect(existsSync(`${app}runtime/server.mjs`)).toBe(false)
	}],
	['the Node backup launcher is absent', () => {
		expect(existsSync(`${app}runtime/backup.mjs`)).toBe(false)
	}],
	['the Node production Containerfile is absent', () => {
		expect(existsSync(`${app}Containerfile`)).toBe(false)
	}],
	['the obsolete root container-build context filter is absent', () => {
		expect(existsSync(`${root}.containerignore`)).toBe(false)
	}],
	['the Node production dependency closure is absent', () => {
		expect(existsSync(`${app}runtime/package.json`)).toBe(false)
	}],
	['the admin keeps only dev, build, typecheck, and test scripts', () => {
		const metadata = JSON.parse(read(`${app}package.json`)) as { scripts: Record<string, string> }
		expect(Object.keys(metadata.scripts).sort()).toEqual(['build', 'dev', 'test', 'typecheck'])
	}],
	['the workspace keeps only dev, build, typecheck, and test scripts', () => {
		const metadata = JSON.parse(read(`${root}package.json`)) as { scripts: Record<string, string> }
		expect(Object.keys(metadata.scripts).sort()).toEqual(['build', 'dev', 'test', 'typecheck'])
	}],
	['the sealed backup descriptor exposes the single database contract', () => {
		const descriptor = JSON.parse(read(`${app}runtime/backup.descriptor.json`)) as {
			env: { optional: string[] }
		}
		expect(descriptor.env.optional).toEqual(['AJO_BACKUP_RECEIPT', 'DATABASE_PATH'])
		expect(descriptor.env.optional).not.toContain(legacyDatabase)
	}],
	['the sealed backup artifact reads the single database contract', () => {
		const source = read(`${app}runtime/backup.ajo.js`)
		expect(source).toContain("app.env('DATABASE_PATH')")
		expect(source).not.toContain(legacyDatabase)
	}],
	['the sealed backup artifact imports only declared engine capabilities', () => {
		const source = read(`${app}runtime/backup.ajo.js`)
		const imports = [...source.matchAll(/from '([^']+)'/g)].map(match => match[1]).sort()
		expect(imports).toEqual(['runtime:app', 'runtime:fs', 'runtime:sqlite'])
	}],
	['both admin-host faces remain exported', () => {
		const metadata = JSON.parse(read(`${root}packages/admin-host/package.json`)) as {
			exports: { '.': { ajo: string; default: string } }
		}
		expect(metadata.exports['.']).toMatchObject({ ajo: './src/ajo.js', default: './src/node.js' })
	}],
	['the admin-host default face is marked as a dev-time shim', () => {
		expect(read(`${root}packages/admin-host/src/node.js`)).toContain(
			'Dev-time shim: the engine face is the only production path.',
		)
	}],
	['the admin runbook names the sealed backup and no Node production command', () => {
		const guide = read(`${app}README.md`)
		expect(guide).toContain('sealed ajo artifact')
		expect(guide).not.toMatch(/node\s+(?:server|backup)\.mjs/)
	}],
]

test.each(cases)('%s', (_name, assertion) => assertion())
