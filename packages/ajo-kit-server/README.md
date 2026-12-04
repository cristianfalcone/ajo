# ajo-kit-server

The deployment plugin for an ajo-kit App on an ajo-server host. The package
contains the `kit deploy` and `kit host` commands and the SSH helper; it does
not include a HostImage, the admin App, the engine or the compiler.

[LLMs.md](./LLMs.md) holds the rules for agents that run these commands. It
ships with the package.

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

## Hosts

~~~sh
pnpm kit host create --provider local --name notes.localhost
pnpm kit host create --provider digitalocean --name apps.example.com [--region nyc3] [--size s-1vcpu-1gb]
pnpm kit host update
pnpm kit host delete notes.localhost
~~~

`kit host create` makes a host for Apps, or resumes one it made: run again
with the same name, it continues where it stopped (a stopped local host boots
again) and waits for the host again. Run in a
project, it sets `package.json#kit.host` to the name, keeping the file's
indentation. `kit host delete <host>` removes a host that `kit host create`
made, with what it made at its provider, and then its directory; the name is
the confirmation.

Both providers boot the latest HostImage release, resolved once: the command
fetches `checksums.sha256` and its signature from the public artifacts
repository's latest release, verifies them with `ssh-keygen -Y verify` against
the release key this package pins (`allowed_signers`, principal
`release@ajo.dev`, namespace `ajo-release`), takes the release tag from inside
the signed file, and from then on uses only that tag's versioned URLs
(`releases/download/<tag>/...`). The release's signed `manifest.tsv` must not
be older than the oldest release this package accepts (the latest release's
`source_date_epoch` when the package was published), so a latest pointer moved
back to an older signed release is refused. Nothing expires a release: a latest
pointer held on an older release at or above that one still boots it. Until
this package pins a release key, every release is refused with
`image_unverified`, before anything is made.

Both then trust the host the same way: they wait until it serves its name over
verified HTTPS, take its SSH key from `https://<host>/.well-known/ajo/host-keys`
and pin the key its SSH port presents only if it matches. They then wait for the
admin and read its claim link over SSH, from the admin's log, with that key, the
host's own identity and no SSH configuration file. The link is printed only
while the admin still presents it: on a host whose admin is already claimed, or
whose link expired, `claim` is null and the command says so. The claim URL is
an owner credential: it goes only to the terminal or to stdout, never to a
file. The host's SSH access is recorded in its directory, so `pnpm kit deploy`
from the project deploys over SSH.

### A local host

A local host is the HostImage in QEMU on this machine. `--name` is its full
name and ends in `.localhost`: the admin answers at `https://notes.localhost`
and Apps at `https://<app>.notes.localhost`, which browsers resolve to
loopback. It needs

- Linux x86_64 with KVM, and read and write access to `/dev/kvm`;
- `qemu-system-x86_64`, `qemu-img` and `bzip2` on PATH (on Debian and Ubuntu,
  the packages `qemu-system-x86`, `qemu-utils` and `bzip2`), and the OpenSSH
  client;
- ports 80 and 443 of 127.0.0.1, free and bindable without root. On Linux that
  is one root step, once per machine, which the command prints instead of
  running. After it any local user can bind ports 80 to 1023:

  ~~~sh
  echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/ajo.conf
  sudo sysctl -p /etc/sysctl.d/ajo.conf
  ~~~

One local host runs per machine, because those ports are shared.

The command fetches the release's `image.raw.bz2`, which must match its signed
checksum; it is decompressed once into `~/.cache/ajo/releases/<tag>/image.raw`
(under `$XDG_CACHE_HOME` when that is an absolute path), which every local
host of this machine shares.

It then boots a 20 GiB copy-on-write overlay of that image with KVM and 1 GiB
of memory, with no outbound network: QEMU forwards loopback ports 80, 443 and
a free SSH port to the host, and serves the metadata a provider would
(`hostname`, the host's SSH key in `public-keys`, and `user-data` naming the
[local CA](#the-local-ca)'s ACME directory and root). QEMU keeps running after
the command ends. The command waits, at most 10 minutes, for the host's HTTPS,
verified by the local root, and its admin. Everything a local host runs happens
on this machine, so mail and off-host backups are not exercised.

QEMU runs the metadata and ACME responders of a local host with the Node and
the `ajo-kit-server` of the project whose `kit host create` booted it, and a
running host keeps those paths. After removing or upgrading that project, the
host can no longer renew its certificates, which live seven days, and nothing
says so: boot it again with `kit host create` from a project, once QEMU has
stopped (after this machine restarts), or `kit host delete` it and create it
again.

~~~
○ Download HostImage hostimage-0123456789abcdef
○ Boot notes.localhost from hostimage-0123456789abcdef
○ Waiting for https://notes.localhost
○ Pinned the SSH key SHA256:...
○ Waiting for the admin
✓ notes.localhost is ready: https://notes.localhost
  Claim the admin (single use, 24 hours): https://notes.localhost/claim/...
  Trust the local root once in each browser: import ~/.config/ajo/ca/root.pem as a certificate authority for websites
  (Chrome: chrome://certificate-manager; Firefox: about:preferences#privacy, View Certificates, Authorities)
○ package.json#kit.host is notes.localhost
~~~

With `--json`, the result is
`{ host, provider, state, release, admin, claim, root, project }`, where
`state` is `ready`, `claim` is the admin's single-use claim URL (or null),
`root` the local root's certificate file and `project` whether `kit.host` was
written. Open the claim URL after the browser trusts the root, and register the
owner's passkey.

### A DigitalOcean host

A DigitalOcean host is a Droplet made from the HostImage, imported as a custom
image. `--name` is a public host name whose DNS you control: the admin answers
at `https://apps.example.com` and Apps at `https://<app>.apps.example.com`.
`--region` is a region slug (default `nyc3`) and `--size` is a Droplet size slug
(default `s-1vcpu-1gb`, or e.g. `s-1vcpu-512mb-10gb`); a host keeps the region
and size it was created with. It needs

- `doctl`, DigitalOcean's CLI, on PATH and signed in once with
  `doctl auth init`, with a token that can read and write. The command calls
  only doctl, and the token stays in doctl's own configuration;
- the OpenSSH client.

It creates, in the account doctl uses, and records in the host's directory as
soon as DigitalOcean names each one:

1. an SSH key named after the host, for the host's own identity (`id_ed25519`
   in its directory);
2. a custom image named after the release tag, imported from the tag's
   versioned `image.raw.bz2` URL, with the image's signed SHA-256 as its
   description (`sha256:<hex>`). An available image of yours in the region with
   the same description is reused instead. DigitalOcean downloads the image
   itself, so the command cannot hash the bytes it imports. It hands
   DigitalOcean the URL of the release whose signature it verified, and first
   requires GitHub's API to serve that release as immutable, so its assets are
   the ones published beside the signature and cannot change; otherwise it
   stops with `image_unverified` before anything is made. It waits, at most 30
   minutes, for the import;
3. a Droplet named after the host, with the requested `--size` (default
   `s-1vcpu-1gb`, 1 vCPU / 1 GiB), from that image, with that SSH key. No
   user-data: the host requests its certificates from Let's Encrypt.

A custom image costs storage at DigitalOcean, and a Droplet no longer needs the
image it was created from ("Droplets you've created from a custom image are
not deleted when you delete the image from your account",
[DigitalOcean](https://docs.digitalocean.com/products/custom-images/how-to/delete/)).
So once the Droplet is active with its public address, the command deletes the
image and records that it did; a new host imports the release again, and the
command waits at most 30 minutes for that import. It keeps the image, and says
why, while another host directory of this machine records it and has no active
Droplet yet (a create waiting on it), or has a record it cannot read. A failed
delete is a line of output, not a failed command; the next `kit host create` or
`kit host delete` of the host tries again. A Droplet costs from the moment it
exists until `kit host delete` removes it. Running the command again resumes
from what the directory records; a recorded Droplet is never created again.

When the Droplet has its public IPv4 address, the command prints two DNS
records to create at your DNS provider, and waits, at most 10 minutes, until
both resolve to that address alone:

~~~
apps.example.com A 203.0.113.7
*.apps.example.com A 203.0.113.7
~~~

If they do not, it ends with success and `state` `waiting_dns`; run it again
once they resolve. The host requests its first certificate by itself when its
name reaches it, so the command then waits, at most 10 minutes, for its HTTPS,
verified by the public certificate authorities, and its admin.

~~~
○ Import hostimage-0123456789abcdef into nyc3
○ Waiting for DigitalOcean to import hostimage-0123456789abcdef
○ Create the Droplet apps.example.com (s-1vcpu-1gb, nyc3)
○ Waiting for the Droplet
○ Deleted the image 123456789
○ Point these DNS records at the Droplet, at your DNS provider:
  apps.example.com A 203.0.113.7
  *.apps.example.com A 203.0.113.7
○ Waiting for DNS
○ Waiting for https://apps.example.com
○ Pinned the SSH key SHA256:...
○ Waiting for the admin
✓ apps.example.com is ready: https://apps.example.com
  Claim the admin (single use, 24 hours): https://apps.example.com/claim/...
○ package.json#kit.host is apps.example.com
~~~

With `--json`, the result is
`{ host, provider, state, release, address, dns, admin, claim, project }`,
where `state` is `ready` or `waiting_dns`, `address` is the Droplet's IPv4
address and `dns` the two records as `{ type, name, value }`.

`kit host delete` deletes, by the IDs the directory records, the Droplet, the
SSH key and the image while create has not deleted it, taking one that is
already gone as deleted, and then removes the directory. It keeps the image
on the same terms as create. A failure keeps the directory, so running it
again finishes the job.

Known limits, stated by DigitalOcean for custom images: they list cloud-init
or an equivalent agent as a requirement, which the HostImage does not have (its
own first boot reads the metadata service, and earlier HostImages booted as
Droplets), and a Droplet from a custom image has no IPv6. That a Droplet reaches its own
public name, which its first certificate waits for, is not yet verified on
DigitalOcean.

### Updating the admin

~~~sh
pnpm kit host update
~~~

Run in a project, `kit host update` installs the latest release's admin on the
host in `package.json#kit.host`, over the SSH access and pinned key that
`kit host create` recorded. It never replaces the HostImage: a host moves to a
newer image only by being created again.

It resolves and verifies the latest release as `kit host create` does, and
reads its `manifest.tsv`, which must match its signed checksum. Over SSH it
reads the host's release record (the release its image comes from and the
host-operation contract it provides), the running admin's image ID, which
release's admin this command last installed and with which image ID, and the
image ID of the admin the host's boot installed from its HostImage. The running
admin is the last one this command installed while its image ID is the one
recorded, or else the image's own while it is the one the boot installed.
Otherwise nothing says which release it is (it was deployed by other means),
and the command stops with `admin_unrecorded`, sending nothing. Releases are
ordered by `source_date_epoch`, their source commit's time, in the signed
manifests, so the installed release's manifest is verified too.

- When the latest release is the installed one, or not newer, it answers
  `admin_is_current` and changes nothing: it never installs an older admin.
- When the latest admin requires another contract (`admin_contract` in its
  manifest) than the host provides, it stops with `admin_needs_newer_host`.
- Otherwise it downloads that release's `admin.oci`, which must match its
  signed checksum, sends it with `deploy.sh --ops` as the `admin` unit, waits
  for the host's outcome, and records the release and the new admin's image ID
  on the host (`/var/lib/ajo-ops/deploy/admin-release`).

~~~
○ Download the admin of hostimage-0123456789abcdef
○ Send the admin to apps.example.com
○ target ajo-ops@203.0.113.7
○ copying the archive
○ deploying admin
✓ admin hostimage-fedcba9876543210 to hostimage-0123456789abcdef
~~~

With `--json`, the result is `{ host, state, from, to }`, where `state` is
`updated` or `admin_is_current` and `from` and `to` are release tags (the
same one when current).

### Codes

| Code | When |
|---|---|
| `usage` | `--region` or `--size` with the local provider, a `--region` or `--size` that is not a valid slug, or a different region or size than the host's |
| `provider_unknown` | No `--provider`, or one other than `local` or `digitalocean` |
| `name_invalid` | `--name` is not a full host name ending in `.localhost` (local), or is not a public host name (DigitalOcean) |
| `provider_cli_missing` | DigitalOcean: `doctl` or the OpenSSH client is not on PATH |
| `provider_auth` | DigitalOcean: doctl has no token, or DigitalOcean refuses it; the next step is `doctl auth init` |
| `local_unsupported` | Not Linux x86_64, no usable `/dev/kvm`, or no OpenSSH client |
| `qemu_missing` | `qemu-system-x86_64`, `qemu-img` or `bzip2` is not on PATH |
| `privileged_ports` | Port 80 or 443 of loopback needs root, or is in use |
| `local_host_exists` | Another local host exists; the next step deletes it |
| `provider_failed` | The release could not be downloaded, a doctl command failed, or DigitalOcean could not import the image |
| `image_unverified` | No pinned key, a signature or checksum that does not verify, a latest release older than this package accepts, (DigitalOcean) a release GitHub does not serve as immutable, or an image that does not decompress |
| `host_unreachable` | QEMU did not start, stopped, or first boot or the admin install failed (its console is `serial.log` in the host's directory); or a local host's certificate is not from the current local root (it was made under a root since replaced); or the Droplet is gone or not active; or (update) the host did not answer SSH |
| `host_timeout` | The image import, the Droplet or the host's HTTPS took longer than its bound; running the command again keeps waiting |
| `host_key_untrusted` | The SSH key does not match the one the host lists over HTTPS, or (update) the host's key is not the recorded one or none is recorded (for a host `kit host create` made, the next step runs it again) |
| `host_unknown` | `kit host delete` names no host, or one `kit host create` did not make; `kit host create` finds a local host's directory with no record that holds a disk or a pinned SSH key; `kit host update` finds no valid `kit.host` or no directory for it |
| `credential_missing` | The host's directory, or the local root's, is a link or not yours with mode 0700 (the next step is `chmod 700`); `kit host update`: the host's directory records no SSH access, or a credential file has the wrong owner or mode |
| `credential_rejected` | `kit host update`: the host refused the SSH identity |
| `admin_needs_newer_host` | `kit host update`: the latest admin requires another host contract, or the host has no release record |
| `admin_unrecorded` | `kit host update`: the running admin is neither the one it last installed nor the one the host's boot installed, so its release is unknown |
| `deploy_refused`, `deploy_failed` | `kit host update`: the host refused or failed the admin deployment (`previous_restored` means the previous admin runs again), has no admin container, or could not report or record its admin |
| `deploy_unconfirmed` | `kit host update`: the host's outcome named no version, or the SSH deployment ended without one |
| `internal` | `ssh-keygen` could not make the host's SSH key, or QEMU did not stop on `kit host delete` |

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
document on stdout. It prints only its own lines: the build's output and what
SSH and the host print appear, indented, only when the deployment fails, and
the host sends its helpers' output to syslog under the `app-deploy` tag. A
success returns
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
| `credential_missing` | No SSH access or token for the App, a credential file with the wrong owner, mode or place, or no local root for a token deploy to a local host |
| `platform_unsupported` | Not Linux x64 |
| `build_failed`, `seal_failed` | `kit build` failed or did not seal; its own code passes through |
| `host_unreachable` | The host did not answer over SSH or HTTPS |
| `host_key_untrusted` | The host's SSH key is not the recorded one, or none is recorded (for a host `kit host create` made, the next step runs it again, which records the key after checking it) |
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
| `host.json` | `{ "ssh": { "address", "port", "identity" } }`: the host's SSH address (a name or IPv4 address), port and the absolute path of the operator's SSH private key; a host `kit host create` made adds `provider` and `release`, and a DigitalOcean one its `region`, optional `size` and the IDs of its SSH key, image (`null` once deleted) and Droplet | 0600, yours |
| `known_hosts` | The host's SSH key, in OpenSSH form, under that address and port (`[127.0.0.1]:2222` for a port other than 22) | yours, not writable by others |
| `tokens/<app>` | An App-scoped deployment token, as its only line | 0600, yours |

The directory of a host `kit host create` made, mode 0700 (it refuses one
that is a link or that others can enter), also holds its SSH
key pair (`id_ed25519`, the identity `host.json` names) and, for a local host,
the disk overlay (`disk.qcow2`), QEMU's `qemu.pid`, the console log
`serial.log` and the ACME responder's `acme/`. `kit host delete` removes all
of it.

When `host.json` records SSH access, the deploy goes over SSH as `ajo-ops`
with only that identity and no SSH configuration file, trusting only the
`known_hosts` it read before building: an unknown or changed key stops the
deploy with `host_key_untrusted`, and kit deploy never writes the file; only
`kit host create` does, for a host it made, after checking the key. Other keys of
`host.json` belong to the command that created the host. Otherwise the token
file is sent, over verified HTTPS, only to `https://<host>`, the admin on the
host's own name. A token deploy to a local host (`<name>.localhost`) runs on
the machine that made it: it trusts only that machine's local root in
`~/.config/ajo/ca/root.pem` (never its key), resolves the name to 127.0.0.1,
and stops before building with `credential_missing` when that root is missing.
Any other host is verified with Node's default trust. A credential whose real
path is inside `dist/ajo`, which the App image packages, is refused.

Create a token in the admin's Tokens tab (`/account/tokens`) and save its
one-time value:

~~~sh
(umask 077; mkdir -p ~/.config/ajo/hosts/apps.example.com/tokens)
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

Previews are private by default. The operator supplies their access link, and
a deployment over SSH prints it as `○ Preview link:`; opening the URL without
its preview grant returns 403. Each deployment rotates that grant, so obtain the
new link after an update. The deployment token and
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
for an environment. The generic kit deploy command does not expose --ops;
`kit host update` sends the admin with it. Without `--known-hosts`, SSH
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
