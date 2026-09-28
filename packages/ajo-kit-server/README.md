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

Run these commands from the App root, where `package.json` and the installed
plugin's `node_modules` entry live. The App must already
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

Use Node 22.18 or newer and Git with a named branch.

~~~sh
pnpm exec kit deploy https://panel.example.com --token /path/to/deployment-token
pnpm exec kit deploy ajo-ops@panel.example.com --key /path/to/ssh-key
~~~

Both modes package the sealed App as an OCI archive in Node. Choose one
credential: an App-scoped token for the admin HTTPS API, or an SSH identity for
the bundled `deploy.sh`. Token mode needs only Node. SSH mode also needs SSH and
a POSIX shell; Windows users run SSH deployment from a Linux environment.

## Prepare the App image

`kit deploy` does not run `kit build` or compile the App. On a Linux x64 build
host, install the engine and compiler as one exact-pinned pair, commit the
lockfile from that installation, and build the production artifact:

~~~sh
pnpm add -D --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0
pnpm exec kit build --compiler "$PWD/node_modules/.bin/ajo-engine-compiler"
~~~

The compiler writes `dist/ajo` and creates its parent directory on the first
run. `kit deploy` then writes the image itself, with no Podman or
Containerfile: a `FROM scratch` image with one layer that holds

- the engine from the App's `node_modules/ajo-engine` at `/bin/ajo-engine`,
  mode 755, and its notices (`LICENSE`, `THIRD_PARTY.md`, `licenses/`) under
  `/usr/share/licenses/ajo-engine`;
- all of `dist/ajo`, its manifest included, at `/app`, with files mode 644 and
  directories mode 755;
- an empty directory owned by 1000:1000 for each filesystem root the sealed
  manifest declares, where the host mounts `/ajo/data` and `/ajo/origin`;
- when the sealed manifest holds `runtime:net`, the bundled Mozilla CA store
  of the Node.js release that runs `kit deploy` at
  `/etc/ssl/certs/ca-certificates.crt`, the file the engine reads for
  outbound TLS.

Everything but the root directories belongs to root, so the App cannot rewrite
its own code: a root the image already holds, such as `/app` or `/bin`, stops
the deploy, while a root below one, such as `/app/data`, is added. The image runs `/bin/ajo-engine /app` as `USER 1000:1000` with
`NODE_ENV=production`, and with `AJO_DATA=/ajo/data` when `/ajo/data` is a
declared root. The same input gives the same bytes. Only regular files and
directories are packaged: a symbolic link, or a name starting with `.wh.` (an
OCI layer whiteout), stops the deploy before anything is sent.

Every image keeps these conditions:

- The engine and compiler are the same exact-pinned version, installed from
  the committed lockfile.
- The notices stay under `/usr/share/licenses/ajo-engine` in any redistributed
  image.

The App must listen on `0.0.0.0:8080` and serve a successful `GET /` response
for readiness. The host mounts its data at `/ajo/data` and sets `APP_URL` to
the App's generated address unless the host environment file configures
another, and it writes a random `APP_SECRET` to that file when it has none.
Other secrets are managed on the host or in the admin's Secrets tab, also
before the first deployment; token deployment does not change them or grant
host administration access. A deployment whose sealed descriptor requires a
name the host environment lacks is refused with `env_missing` before
replacement.

## Token deployment

Create an App-scoped deployment credential in the admin's Tokens tab
(`/account/tokens`) and store its one-time value in a private file outside the
App's repository. `--token` takes that file's path, not the credential itself.
On POSIX systems restrict the file to its owner, for example with
`chmod 600 /path/to/deployment-token`. The CLI refuses group/other access on
POSIX before packaging the App.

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
The host's own name always serves the admin. Every other App, including the
first one deployed, is served at `<app>.<host>`, and its staging or preview
deployment at `<label>.<app>.<host>`.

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
