# Native admin checks

Run these harnesses sequentially on a disposable Alpine builder. They create an
isolated /ajo test tree and refuse an existing one. Do not run them on a live host.

Compile fresh artifacts with the pinned engine/compiler pair before testing:

~~~sh
pnpm --filter admin exec kit build --compiler /path/to/ajo-engine-compiler
ajo-engine-compiler --input packages/admin/runtime/backup.descriptor.json --output packages/admin/dist/backup
ajo-engine-compiler --input packages/admin/tests/engine/backup-inspect.descriptor.json --output packages/admin/dist/backup-inspect
ajo-engine-compiler --input packages/admin/tests/engine/auth-session.descriptor.json --output packages/admin/dist/auth-session
~~~

The defaults are relative to the admin package. Override them when staging
artifacts elsewhere:

| Variable | Artifact |
| --- | --- |
| AJO_ENGINE | Engine executable; otherwise resolved from PATH |
| AJO_ADMIN_ARTIFACT | Admin bytecode, default dist/ajo |
| AJO_SESSION_ARTIFACT | Session helper, default dist/auth-session |
| AJO_BACKUP_ARTIFACT | Account backup, default dist/backup |
| AJO_INSPECT_ARTIFACT | Backup inspector, default dist/backup-inspect |

~~~sh
doas env AJO_ENGINE=/path/to/ajo-engine sh packages/admin/tests/engine/function.sh
doas env AJO_ENGINE=/path/to/ajo-engine sh packages/admin/tests/engine/backup.sh
~~~

Both scripts accept --help and check their prerequisites. The function harness
covers rendering, headers, typed operations, mail and SSE. It creates a test-only
session through [auth-session.js](auth-session.js); it does not automate a browser
passkey ceremony. The backup harness verifies exported SQLite state, receipts,
hashes and failure cleanup.

Every assertion reports its own outcome. A passing local harness is not evidence
of a configured live host or remote backup destination.
