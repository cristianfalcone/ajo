# Backup

A private ajo-engine workload for SQLite capture, encryption and remote
verification. It is deployed separately from the admin.

## Entries and modules

| Entry | Responsibility |
| --- | --- |
| [coordinator.ajo.js](runtime/coordinator.ajo.js) | Discover databases, capture snapshots/deltas, encrypt and upload units |
| [connect.ajo.js](runtime/connect.ajo.js) | Authorize and verify the remote Drive connection |

The adjacent descriptor JSON files declare each entry's modules, environment,
filesystem roots and network capabilities. Compile each descriptor with the
pinned ajo-engine-compiler; the engine executes the resulting artifact.

Pure protocol and format logic lives in logic.js, descriptor.js, drive.js and
records.js. remote.js owns the effectful Drive adapter, and engine.js the engine
effects and bounded record reads both entries share. The coordinator owns
scheduling and durable state.

These runtime sources are JavaScript because they are compiler inputs without
a TypeScript emission step. Tests are TypeScript. The
[tsconfig](tsconfig.json) checks selected JavaScript logic modules; it does not
claim full static coverage of every runtime entry.

## Privilege and data model

The coordinator mounts all App data plus its private /ajo/bkp tree. That private
tree holds the spool, signing material and remote connection state; it must not
be exposed through the shared state mount. The admin reads the coordinator's
projection at /ajo/state/bkp/last.tsv.

SQLite connections read source databases, but the data mount is writable so
SQLite can create required WAL sidecars. Filesystem statistics and watches wake
work; SQLite data_version determines whether a source changed.

Capture uses consistent SQLite snapshots and page deltas. Units are encrypted
for the configured recipient, signed and stored with verifiable descriptors.
Remote protection advances only after readback verification.

Transport verification and successful restoration are distinct evidence.
Local App-data archives and the admin accounts export are separate backup
facilities; see [Operations](../../docs/operations.md).

## Configuration

The coordinator requires AJO_BKP_RECIPIENT. Its descriptor lists optional
cadence, generation and retention settings. The connection entry requires
AJO_BKP_CLIENT_ID and AJO_BKP_CLIENT_SECRET.

On the host, `backup-connect localhost/bkp:<version>` runs the one-shot /connect
artifact from the local coordinator image and never pulls. Configuration comes
from the host-owned bkp.env file, not command arguments. Authorization codes are
shown only in the owner's SSH session; the sealed connection belongs under the
private backup mount.

The adapter requests Google's drive.file scope. This is per-file access, not
access to every personal Drive file and not a generic filesystem permission on
a folder. Follow Google's current [scope documentation](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
and [device authorization documentation](https://developers.google.com/identity/protocols/oauth2/limited-input-device)
when configuring the OAuth client. Do not store client credentials or refresh
tokens in this repository.

Recorded Drive access/recovery and seven-day refresh probes, plus canonical-VM
memory and writer-durability experiments, are complete for their tested scope.
The [roadmap](../../docs/roadmap.md#recorded-backup-evidence) preserves those results
and separates them from [remaining backup work](../../docs/roadmap.md#backup-completion):
supported coordinator packaging, the full deployed-system recovery drill and
operator recovery controls. A local fake Drive cannot close live end-to-end acceptance.

## Tests

~~~sh
pnpm --filter backup typecheck
pnpm --filter backup test
~~~

[harness.sh](harness.sh) uses actual engine/compiler binaries with isolated
SQLite fixtures and a local fake Drive. Its restore tooling lives under tests:
[verify-chain.mjs](tests/verify-chain.mjs) verifies a generation's signed chain
and [restore-proof.ajo.js](tests/restore-proof.ajo.js) applies and checks each
delta. Run it on the disposable Alpine builder with AJO_BKP_ENGINE and
AJO_BKP_COMPILER set to the pinned binaries.
It requires Node, PHP, age, sqlite3 and namespace tools in addition to the shell tools checked by
its preflight. AJO_HARNESS_KEEP=1 retains its test directory for diagnosis.

The harness never authorizes a real account. AJO_BKP_TEST_DRIVE_ORIGIN accepts
only 127.0.0.1 or 192.0.3.1 with a port. The latter is bound locally inside the
harness's private network namespace so the engine's egress rules stay enabled.
The address itself is not isolation: never configure it outside an isolated test.
