# Native admin checks

Run this harness on a disposable Alpine builder. It creates an isolated /ajo
test tree and refuses an existing one. Do not run it on a live host.

Compile fresh artifacts with the engine/compiler pair pinned in the root
package.json before testing, from the repository root:

~~~sh
pnpm --filter admin exec kit build --compiler "$PWD/node_modules/.bin/ajo-engine-compiler"
node_modules/ajo-engine-compiler/bin/ajo-engine-compiler --input packages/admin/tests/engine/auth-session.descriptor.json --output packages/admin/dist/auth-session
~~~

The defaults are relative to the admin package. Override them when staging
artifacts elsewhere:

| Variable | Artifact |
| --- | --- |
| AJO_ENGINE | Engine executable; otherwise resolved from PATH |
| AJO_ADMIN_ARTIFACT | Admin bytecode, default dist/ajo |
| AJO_SESSION_ARTIFACT | Session helper, default dist/auth-session |

~~~sh
doas env AJO_ENGINE="$PWD/node_modules/ajo-engine/bin/ajo-engine" sh packages/admin/tests/engine/function.sh
~~~

The script accepts --help and checks its prerequisites. It covers rendering,
headers, typed operations, mail and SSE. It creates a test-only session through
[auth-session.js](auth-session.js); it does not automate a browser passkey
ceremony.

Every assertion reports its own outcome. A passing local harness is not evidence
of a configured live host or remote backup destination.
