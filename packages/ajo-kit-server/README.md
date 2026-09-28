# ajo-kit-server

The deployment plugin for an ajo-kit App on an ajo-server host. The package
contains the `kit deploy` command and its SSH helper; it does not include a
HostImage, the admin App, the engine or the compiler.

## Install in an App

Install `ajo-kit-server` as a devDependency of the App, next to an `ajo-kit`
its peer range allows, and the engine pair as exact optional dependencies:

~~~sh
pnpm add -D ajo-kit-server
pnpm add --save-optional --save-exact ajo-engine ajo-engine-compiler
~~~

Run `pnpm kit deploy` from the App root, where `package.json` and the installed
plugin's `node_modules` entry live. No plugin configuration is needed: kit
discovers it from the App's installed packages.

The plugin's `kit.engine` metadata declares the optional `AJO_ORIGINS_FILE`
environment variable, which makes kit build pass the engine's file reader to
the origin check, and adds the `/ajo/origin` filesystem root to the App's
compiler descriptor. The host mounts a read-only directory there for every
App, including Apps without custom domains. This supplies current request
origins without changing the App's canonical `APP_URL`. Use a host release
that provides this mount. Running the artifact directly on the engine requires
providing the same directory mount; ordinary `kit dev` does not.

## Deploy

Name the host in the App's `package.json`; the App name is `package.json#name`
without its npm scope (`@acme/blog` deploys `blog`):

~~~json
{ "name": "blog", "kit": { "host": "apps.example.com" } }
~~~

~~~sh
pnpm kit deploy
~~~

One command builds and seals the App through `kit build`, writes its OCI
archive, sends it to the host and waits for the host's outcome:

~~~
○ Branch main: production (blog)
○ Build and seal
○ Package blog
○ Send to apps.example.com
✓ blog is live: https://blog.apps.example.com
~~~

Sealing needs Linux x64, where `ajo-engine-compiler` runs; elsewhere the
command stops with `platform_unsupported`. Use Node 22.18 or newer and Git with
a named branch; a repository without commits works.

The output follows kit's contract: progress on stderr and, with `--json`, one
document on stdout. A success returns
`{ app, unit, environment, url, https, version, id }`, where `environment` is
`production`, `staging` or `preview`, `https` is `ready`, `pending <reason>` or
null, and `id` is the token deployment ID (null over SSH). A pending
certificate is still a success: the App answers over HTTP until the host's
periodic run obtains it. A failure carries one of these codes:

| Code | When |
|---|---|
| `name_invalid` | `package.json#name` is not an App name, or `admin` or `host` over a token |
| `host_unknown` | No valid `kit.host`, no directory for it, or an invalid `host.json` |
| `branch_unknown` | No Git repository, or a detached HEAD |
| `credential_missing` | No SSH access or token for the App, or a credential file with the wrong owner, mode or place |
| `platform_unsupported` | Not Linux x64 |
| `build_failed`, `seal_failed` | `kit build` failed or did not seal; its own code passes through |
| `host_unreachable` | The host did not answer over SSH or HTTPS |
| `host_key_untrusted` | The host's SSH key is not the recorded one |
| `credential_rejected` | The host refused the SSH identity or the token |
| `env_missing` | The host lacks a name the App requires; the next step is the App's Secrets page |
| `deploy_refused` | The host refused the deployment; the message holds its detail |
| `deploy_failed` | The deployment failed; `previous_restored` means the previous version runs again |
| `deploy_unconfirmed` | The outcome is unknown; with a token, `pnpm kit deploy --resume <id>` observes it |

## Credentials

Credentials live outside the project, in one directory per host:
`~/.config/ajo/hosts/<host>/`, under `$XDG_CONFIG_HOME` when it is set to an
absolute path. The command picks the transport from what is there:

| File | Holds | Mode |
|---|---|---|
| `host.json` | `{ "ssh": { "address", "port", "identity" } }`: the host's SSH address (a name or IPv4 address), port and the absolute path of the operator's SSH private key | 0600, yours |
| `known_hosts` | The host's SSH key, in OpenSSH form, under that address and port (`[127.0.0.1]:2222` for a port other than 22) | yours, not writable by others |
| `tokens/<app>` | An App-scoped deployment token, as its only line | 0600, yours |

When `host.json` records SSH access, the deploy goes over SSH as `ajo-ops`
with only that identity and no SSH configuration file, trusting only the
`known_hosts` it read before building: an unknown or changed key stops the
deploy with `host_key_untrusted`, and kit never writes the file. Other keys of
`host.json` belong to the command that created the host. Otherwise the token
file is sent, over verified HTTPS, only to `https://<host>`, the admin on the
host's own name. A credential whose real path is inside `dist/ajo`, which the
App image packages, is refused.

Create a token in the admin's Tokens tab (`/account/tokens`) and save its
one-time value:

~~~sh
mkdir -p ~/.config/ajo/hosts/apps.example.com/tokens
(umask 077; cat > ~/.config/ajo/hosts/apps.example.com/tokens/blog)
~~~

The token must belong to the App and retain current `apps:deploy` permission.
Token deployment cannot replace the admin or an App with privileged host
mounts, and it does not change the App's secrets or grant host administration.

## The App image

`kit deploy` runs `kit build` with the same kit, which seals `.ajo` into
`dist/ajo` with the project's own `ajo-engine-compiler`. It then writes the
image itself, with no Podman or Containerfile: a `FROM scratch` image with one
layer that holds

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

The client hashes the archive, reserves an upload, sends ordered chunks and
submits deployment. The admin refuses an archive over 128 MiB before any chunk
is sent, and verifies the full digest before recording it; a mismatch fails with
nothing submitted. The client prints the deployment ID before submission and reports
success only after the host's terminal receipt confirms it. Failed readiness
and a successful rollback still produce a deployment failure. Certificate
verification is required and redirects are refused.

The client and the host's admin move together. Since ajo-kit-server 0.2.0,
the client submits with `POST /api/uploads/:id/deploy` after its last chunk,
with no separate completion request, and the admin that goes with it has
none: ajo-kit-server 0.1.1 cannot deploy to that admin, and this client cannot
deploy to an older admin that still requires completion.

If observation is interrupted, resume waiting for that ID from the same App
and Git branch, with the same token:

~~~sh
pnpm kit deploy --resume <id>
~~~

`--resume` observes the existing deployment receipt with the token, also on a
host with recorded SSH access, and can clean up its upload after a verified
terminal result. It does not build, upload or submit another deployment.
Observation is bounded to 15 minutes; a timeout means the result is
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

Use an App name of at most 32 characters, starting with a lowercase letter,
ending with a letter or digit, and containing only lowercase letters, digits
and dashes; a token covers the same name. A detached HEAD is rejected. The
derivation is printed before building.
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
sh deploy.sh <archive.oci> <ssh-key> <user@host> <unit> [--ops] [--known-hosts <file>] [--port <port>]
~~~

The unit is the App name or an environment label and the App name joined by a
dot, such as `staging.blog`; the host validates it. --ops grants the typed
host-operations capability and is intended for the admin. The host refuses it
for an environment. The generic kit deploy command does not expose --ops; use
the helper for the internal admin deployment. Without `--known-hosts`, SSH
configuration owns trusted host keys and ports; with it, only that file (an
absolute path of letters, digits and `._/+@-`) is trusted, with strict
checking, no SSH configuration file is read, only the given key
authenticates, and `--port` sets the port. kit deploy passes both.

## The local CA

A local host gets its certificates from a certificate authority of this
machine, never from the internet. Its root is made once per machine in
`~/.config/ajo/ca/` (under `$XDG_CONFIG_HOME` when that is an absolute path):
`root.key`, mode 0600 in a 0700 directory of yours, and `root.pem`, the
certificate a browser imports. The root is an ECDSA P-256 CA named
`Ajo local root <id>`, valid for ten years, whose critical name constraint
lets it sign only `localhost`, the names under it and the address
`169.254.169.254`, so trusting it trusts no other site. kit never installs it
in a browser or system store. A root file that is a link, not yours, or (the
key) readable by others is refused.

The host's acme-client obtains its certificates from an ACME responder (RFC
8555, HTTP-01) at `https://169.254.169.254/directory`, the address its
metadata already uses, which the host blocks for the user that runs Apps. QEMU
runs the responder for each guest connection, so it runs only while the host
asks, and its state lives in the host's directory (`acme/`). It keeps one
account per host, accepts each nonce once and signs only the host's own name
and names under it: it reads each challenge through the loopback port
forwarded to the host's port 80, with the name as `Host`, and signs a
certificate valid for seven days for exactly the one name the order and the
request carry.
