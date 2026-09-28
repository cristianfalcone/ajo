# ajo-kit-server

The deployment plugin for an ajo-kit App on an ajo-server host. The package
contains the `kit deploy` command and its SSH helper; it does not include a
HostImage, the admin App, the engine or the compiler.

## Install in an App

Use `ajo-kit` 0.4.0 or a later 0.4 release and install `ajo-kit-server` as a
devDependency in the App that will run the command:

~~~sh
pnpm add ajo@0.2.0 ajo-kit@0.4.0
pnpm add -D ajo-kit-server@0.2.0
pnpm exec kit deploy --help
~~~

Run these commands from the App root, where `package.json`, `Containerfile`
and the installed plugin's `node_modules` entry live. The App must already
consume `ajo` and `ajo-kit`, with Vite available for kit's CLI. Include
devDependencies when installing the build environment. No plugin configuration
is needed: kit discovers it from the App's installed packages.

The plugin's `kit.engine` metadata declares the optional `AJO_ORIGINS_FILE`
environment variable, which makes kit build pass the engine's file reader to
the origin check, and adds the `/ajo/origin` filesystem root to the App's
compiler descriptor. The host mounts a read-only directory there for every
App, including Apps without custom domains. This supplies current request
origins without changing the App's canonical `APP_URL`. Rebuild the App after
updating the plugin and use a host release that provides this mount. Running
that artifact directly on the engine requires providing the same directory
mount; ordinary `kit dev` does not.

Use Node 22.18 or newer, Git with a named branch, and a working Podman build
and save installation.

~~~sh
pnpm exec kit deploy https://panel.example.com --token /path/to/deployment-token
pnpm exec kit deploy ajo-ops@panel.example.com --key /path/to/ssh-key
~~~

Both modes build the App's Containerfile with Podman and save an OCI archive.
Choose one credential: an App-scoped token for the admin HTTPS API, or an SSH
identity for the bundled `deploy.sh`. Token mode uses Node and Podman. SSH mode
also needs SSH and a POSIX shell; Windows users run SSH deployment from a Linux
environment.

## Prepare the App image

`kit deploy` runs Podman build and save; it does not run `kit build` or
compile the App. On a Linux x64 build host, install the engine and compiler as
one exact-pinned pair, commit the lockfile from that installation, and build
the production artifact:

~~~sh
pnpm add -D --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0
pnpm exec kit build --compiler "$PWD/node_modules/.bin/ajo-engine-compiler"
~~~

The compiler writes `dist/ajo` and creates its parent directory on the first
run. A workspace App builds from the enclosing `pnpm-workspace.yaml` root, so
its COPY paths are relative to that workspace. A standalone App builds from its
own directory.

For a standalone App, stage the matching engine and its license notices under
`runtime/`. An App that makes outbound HTTPS requests, such as mail, also needs
a CA bundle the operator has verified:

~~~sh
mkdir -p runtime/notices/licenses
cp node_modules/ajo-engine/bin/ajo-engine runtime/ajo-engine
cp node_modules/ajo-engine/LICENSE node_modules/ajo-engine/THIRD_PARTY.md runtime/notices/
cp -R node_modules/ajo-engine/licenses/. runtime/notices/licenses/
cp /absolute/path/to/verified/ca-certificates.crt runtime/ca-certificates.crt
chmod 755 runtime/ajo-engine
chmod 644 runtime/ca-certificates.crt
chmod -R a+rX dist/ajo
~~~

A minimal `Containerfile` is:

~~~dockerfile
FROM scratch
COPY runtime/ajo-engine /bin/ajo-engine
COPY runtime/notices /usr/share/licenses/ajo-engine
COPY runtime/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY dist/ajo /app
USER 1000:1000
ENV NODE_ENV=production
EXPOSE 8080
ENTRYPOINT ["/bin/ajo-engine"]
CMD ["/app"]
~~~

Every image keeps these conditions:

- The engine and compiler are the same exact-pinned version, installed from
  the committed lockfile.
- The engine is mode 755, and `chmod -R a+rX` only makes App files readable by
  the container user; do not widen write permissions.
- `USER 1000:1000` names both halves: a scratch image has no /etc/passwd, so
  `USER 1000` alone runs with group 0, outside the group the host grants on the
  App's log.
- The build copies local files only; no image step fetches tools or packages.
- `runtime/` and all of `dist/ajo`, including its manifest, are in the build
  context. Credentials stay outside it.
- The notices stay under `/usr/share/licenses/ajo-engine` in any redistributed
  image.

The App must listen on `0.0.0.0:8080` and serve a successful `GET /` response
for readiness. The host mounts its data at `/ajo/data` and sets `APP_URL` to
the App's generated address unless the host environment file configures
another. Secrets are managed on the host or in the admin's Secrets tab; token
deployment does not change them or grant host administration access.

## Token deployment

Create an App-scoped deployment credential in the admin's Tokens tab
(`/account/tokens`) and store its one-time value in a private file outside the
build context. `--token` takes that file's path, not the credential itself. On
POSIX systems restrict the file to its owner, for example with
`chmod 600 /path/to/deployment-token`. The CLI refuses group/other access on
POSIX and refuses a token inside the build context, including a parent
workspace, before invoking Podman.

The destination is the admin's HTTPS origin, optionally with a port, without a
path, query, fragment or embedded credentials. Certificate verification is
required and redirects are refused. The token must belong to the selected App
and retain current `apps:deploy` permission. Token deployment cannot replace the
admin or an App with privileged host mounts.

The client hashes the archive, reserves an upload, sends ordered chunks and
submits deployment. The admin refuses an archive over 128 MiB before any chunk
is sent, and verifies the full digest before recording it; a mismatch fails with
nothing submitted. The client prints the deployment ID before submission and reports
success only after the host's terminal receipt confirms it. Failed readiness
and a successful rollback still produce a deployment failure.

If observation is interrupted, use the same credential, App name and Git branch
to resume waiting for that ID:

~~~sh
pnpm exec kit deploy https://panel.example.com --token /path/to/deployment-token --resume <id>
~~~

`--resume` observes the existing deployment receipt and can clean up its upload
after a verified terminal result. It does not build, upload or submit another
deployment. Observation is bounded to 15 minutes; a timeout means the result is
unconfirmed. Keep the ID and consult it again. An intent that never reached the
host may require operator reconciliation.

A lost reservation response cannot be resumed because its ID is unknown; the
client does not create another reservation automatically. Before submission it
attempts to remove its known upload after a failure. After submission it
preserves an uncertain source and removes it only after a verified terminal
result. A cleanup error is reported separately from the known deployment outcome.

## Target selection

| Git branch | Deployment |
| --- | --- |
| main, master, production | Production App |
| staging | staging.<app> |
| Any other named branch | Preview label derived from the branch-name hash |

The App name defaults to `package.json#name`; `--name <app>` overrides it.
Use a base name of at most 32 characters, starting with a lowercase letter,
ending with a letter or digit, and containing only lowercase letters, digits
and dashes. Use the same base name covered by the token. A scoped npm
package name needs an explicit simple `--name`.

A detached HEAD is rejected. The derivation is printed before building.
The host port registry supplies each App's loopback port; the first App
normally serves the host's own name.

Previews are private by default. The operator supplies their access link;
opening the URL without its preview grant returns 403. Each deployment rotates
that grant, so obtain the new link after an update. The deployment token and
the preview access grant serve separate purposes.

## Replacement and recovery

Every arrival gets a named version. Before replacing a running App, deployment
records its image id. If the new version does not answer HTTP, it attempts to
restore that image and still reports deployment failure. Successful deployment
retains the newest three named versions.

SSH host identity must already be trusted. The script does not accept a new
host key. Loading an OCI archive avoids requiring a remote image registry. The
host imports it like a token upload: at most 128 MiB, one linux/amd64 image
running as USER 1000:1000.

## Direct helper

~~~sh
sh deploy.sh <archive.oci> <ssh-key> <user@host> <unit> [--ops]
~~~

The unit is the App name or an environment label and the App name joined by a
dot, such as `staging.blog`; the host validates it. --ops grants the typed
host-operations capability and is intended for the admin. The host refuses it
for an environment. The generic kit deploy command does not expose --ops; use
the helper for the internal admin deployment.
