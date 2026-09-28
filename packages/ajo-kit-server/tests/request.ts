import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

/** A PKCS#10 request from OpenSSL, DER, with the SAN `san`; its key is left in `work`. */
export function request(work: string, san: string, key = ['-newkey', 'rsa:2048']) {
	const out = join(work, 'request.der')
	const run = spawnSync('openssl', ['req', '-new', ...key, '-nodes', '-keyout', join(work, 'request.key'), '-subj', '/CN=request',
		'-addext', 'subjectAltName=' + san, '-outform', 'DER', '-out', out], { encoding: 'utf8' })
	if (run.status !== 0) throw new Error('openssl req: ' + run.stderr)
	return readFileSync(out)
}
