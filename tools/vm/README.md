# Local VMs

Rootless QEMU with KVM for `server/` HostImage checks on an Alpine desktop. Nothing is
installed on the system: `tools.sh` fetches Alpine v3.24 packages with `apk fetch`,
unpacks them with `apk extract` (both verify signatures against `/etc/apk/keys`) and
writes wrappers to `${AJO_STATE:-~/.local/state/ajo}/tools/bin`.

```sh
sh tools/vm/tools.sh                             # once: qemu, qemu-img, ssh, php, shellcheck, jq
export PATH=${AJO_STATE:-$HOME/.local/state/ajo}/tools/bin:$PATH
```

## The repository smoke test

The `server/` harness finds the tools on PATH:

```sh
./server/tests/smoke.sh <release-directory>
```

## A disposable VM

```sh
python3 tools/vm/vm.py up demo "${AJO_STATE:-$HOME/.local/state/ajo}/golden/hostimage/<entry>/image.qcow2" --forward 8080:80
python3 tools/vm/vm.py ssh demo 'doas rc-status'       # or pipe a script on stdin
python3 tools/vm/vm.py down demo                       # powers off and deletes its state
```

The image is a HostImage as qcow2 or qcow2.bz2 (a release ships `image.raw.bz2`; golden.py
keeps each candidate's qcow2 in `$AJO_STATE/golden/hostimage`, see below). `up` boots a
copy-on-write overlay, so the image is never modified. It serves the
DigitalOcean metadata first boot reads (id, hostname, SSH key, DMI serial), waits for
first boot and pins the guest's SSH host key to the fingerprint printed on the console.
The network is restricted to the host unless `--net` allows outbound traffic (a builder VM that installs packages). State lives
in `$AJO_STATE/vm/<name>` until `down`.

`--nocloud` boots a qcow2 cloud image instead: vm.py seeds cloud-init's NoCloud data (host
name, the VM key) from a read-only FAT drive labelled `cidata` and, since such an image
prints no fingerprint line vm.py reads, pins the first host key served on the loopback-only
SSH forward. The key goes to the image's default user (`--user` names it for `ssh`), or with
`--doas` to a new `--user` account with password-less doas, as the Alpine builder needs. A
local seed matters on Alpine: its cloud-init has no ds-identify and tries every local
datasource before a network seed, and GCE's waits 300 s on DHCP. `--hostname` sets the
guest's name when it differs from the VM's.

## A HostImage builder

`server/` image and native admin gates (as root) and the backup harness run in a
disposable builder booted from the official Alpine cloud image of the release
`server/src/inputs.lock` builds on (3.24.2 today).
No image is kept from an earlier build: it is fetched from dl-cdn.alpinelinux.org and trusted
through its detached GPG signature by the key alpinelinux.org/cloud names (Jake Buchholz,
`F26A DFAD BAE7 02EF 7AF6 3745 9DA7 EF23 BFFC DF22`, served at
`https://alpinelinux.org/keys/tomalok.asc`) and its published SHA-512. golden.py's
`alpine()` does the same and keeps it in `$AJO_STATE/builder`; by hand:

```sh
set -eu
url=https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/cloud/alpine-3.24.2-x86_64-cloudinit-r0.qcow2
dir=${AJO_STATE:-$HOME/.local/state/ajo}/builder home=$(mktemp -d)
mkdir -p "$dir"
curl -fsS -o "$dir/${url##*/}" "$url"
curl -fsS -o "$dir/${url##*/}.asc" "$url.asc"
curl -fsS -o "$dir/${url##*/}.sha512" "$url.sha512"
curl -fsS https://alpinelinux.org/keys/tomalok.asc | gpg --homedir "$home" --batch --import
gpg --homedir "$home" --batch --status-fd 1 --verify "$dir/${url##*/}.asc" "$dir/${url##*/}" |
	grep -q '^\[GNUPG:\] VALIDSIG .* F26ADFADBAE702EF7AF637459DA7EF23BFFCDF22$'
echo "$(cat "$dir/${url##*/}.sha512")  $dir/${url##*/}" | sha512sum -c
rm -rf "$home"

python3 tools/vm/vm.py up builder "$dir/${url##*/}" --nocloud --doas --net --ram 6144 --cpus 6 --disk 24G
python3 tools/vm/vm.py ssh builder               # then work as ajo-ops with doas
```

cloud-init grows the root filesystem to the overlay's size and creates `ajo-ops`; the
image's `virt` kernel has the `nbd` and `kvm_intel` modules. Inside, as ajo-ops with doas:
set the v3.24 `main` and `community` repositories;
`apk add` git, gnupg, qemu-img, qemu-system-x86_64, e2fsprogs, e2fsprogs-extra, sfdisk,
partx, tar, bzip2, wget, shellcheck, jq, openssl, php85, openssh-client, openssh-server,
openssh-keygen, cpio, util-linux-misc, age, sqlite, iproute2, curl and nodejs-current (the
backup harness needs Node 25 or newer); then `modprobe nbd max_part=16` and `kvm_intel`
(the smoke boots the image with nested KVM).

- Source: the image build takes a clean committed HEAD, so bring the commit, not a copy of
  files: `git bundle create - <branch> | python3 tools/vm/vm.py ssh builder
  'cat > ajo.bundle'`, then clone that bundle in the builder and check out the
  commit. Generated inputs (the sealed admin in `packages/admin/dist/ajo` and
  `dist/auth-session`, the engine pair) are built on the desktop and copied in; compare
  their sha256 on both sides.
- Input cache: `/var/cache/ajo-inputs` holds one object per SHA-256 of `server/src/inputs.lock`
  (`name sha256 size url`), root-owned, the directory 0755 and the objects 0444.
  `$AJO_STATE/ajo-inputs-3.24.2-4f18d0ea/cache` keeps the 3.24.2 inputs in the older
  per-directory layout; this converts them without fetching anything (all 121 rows
  match):

  ```sh
  set -eu
  old=${AJO_STATE:-$HOME/.local/state/ajo}/ajo-inputs-3.24.2-4f18d0ea/cache lock=server/src/inputs.lock
  new=<new directory>
  mkdir "$new"
  find "$old" -type f -exec sha256sum {} + > "$new.sums"
  tab=$(printf '\t')
  while IFS=$tab read -r name sum size url; do
  	file=$(awk -v s="$sum" '$1 == s { print $2; exit }' "$new.sums")
  	[ -n "$file" ] || { echo "[ajo] [error] missing $name" >&2; exit 1; }
  	[ "$(stat -c %s "$file")" = "$size" ] || { echo "[ajo] [error] size of $name" >&2; exit 1; }
  	cp "$file" "$new/$sum"
  done < "$lock"
  rm "$new.sums"
  ```

  Copy the result in, install it with those owners and modes, and let
  `doas unshare -n ./server/src/inputs.sh verify --cache /var/cache/ajo-inputs` accept it
  offline before building.
- Afterwards `python3 tools/vm/vm.py down builder`; `vm.py list` and `$AJO_STATE/vm` are empty and no
  QEMU process remains.

## Chrome for Playwright

Playwright's own Chromium does not run on musl. Browser gates use the Flatpak Google
Chrome through `~/.local/bin/google-chrome-playwright` (`exec /usr/bin/flatpak run
--no-documents-portal com.google.Chrome "$@"`), mapped into a private browsers directory for
the Chromium revision `<rev>` that the installed Playwright expects (`browsers.json` in its
`playwright-core`; 1.63.0 expects 1243, which is mapped). Without `--no-documents-portal`
every launch binds `/run/user/1000/doc/by-app/com.google.Chrome` from xdg-document-portal,
and when the portal loses its FUSE mount (seen twice on 2026-09-29, while several lanes
launched Chrome at once) every browser gate fails with `bwrap: Can't find source path`;
Playwright never needs the documents portal.

```sh
dir=~/.cache/pw-flatpak
mkdir -p "$dir/chromium-<rev>/chrome-linux64" "$dir/chromium_headless_shell-<rev>/chrome-headless-shell-linux64" ~/.cache/pwtest
ln -s ~/.local/bin/google-chrome-playwright "$dir/chromium-<rev>/chrome-linux64/chrome"
ln -s ~/.local/bin/google-chrome-playwright "$dir/chromium_headless_shell-<rev>/chrome-headless-shell-linux64/chrome-headless-shell"
touch "$dir/chromium_headless_shell-<rev>/DEPENDENCIES_VALIDATED"
```

Run Playwright with `PLAYWRIGHT_BROWSERS_PATH=~/.cache/pw-flatpak TMPDIR=~/.cache/pwtest`:
the sandboxed Chrome reaches its profile only under the home directory. A runner that
takes an executable gets the wrapper itself (ajo's bench: `PLAYWRIGHT_EXECUTABLE`).
`~/.local/bin/google-chrome` stays the plain launcher for opening pages by hand.
Firefox and WebKit are not available here, and full Chrome requests `/favicon.ico` where
the headless shell does not, which is why the Playa stories manager smoke fails on this
desktop.

## The golden-path test

`golden.py` measures a newcomer's path from nothing to an App in production (ecosystem.md
section 10): a clean developer VM (a signed Ubuntu LTS cloud image) and a host VM from a
HostImage, every step timed and classified as plan-2.md D32 counts it.

```sh
python3 tools/vm/golden.py replay m2 --vm <prefix> --mode candidate   # the milestone's command list; fails on a regression
python3 tools/vm/golden.py replay m3 --vm <prefix> --mode candidate   # the local path, read from the served pages
python3 tools/vm/golden.py run m2 --vm <prefix> --mode candidate      # the newcomer agent, given only the goal
python3 tools/vm/golden.py owner m3 --vm <prefix> --mode candidate    # claim, secret and token deploy
python3 tools/vm/golden.py report <run>                               # rewrite $AJO_STATE/golden/notes/<milestone>.md
```

Replay and run boot `<prefix>-dev` and `<prefix>-host` and always take them down. Mode public
has no host to boot until a HostImage is published (baseline G4): the baseline's image that
stood in for one was not kept, so a public run that needs a host VM stops before booting. Inside the
developer VM the host is `gp.test` at `192.0.2.10`: a resolver answers its zone and NAT
reaches its forwarded ports, as its DNS records and public address would. The agent runs
from a scratch directory with only `golden.py exec`, `read` and `note`; a read outside
ajo.dev and the npm registry is recorded as an exit from the docs, and `read` refuses any
address that is not global. The developer VM rejects the gateway (the desktop's loopback)
except the host's forwards; the agent has root there, so that is a guard, not a boundary.
Runs are kept in `$AJO_STATE/golden/<run>` (steps, outputs, reads, notes and the agent
transcript).

`--mode candidate` runs the same commands against a monorepo branch instead of npm and
ajo.dev. The selected branch (`--branch`, default `program2` or `main`) is cloned at its
commit under `$AJO_STATE/golden/candidate` (the working tree is never touched) and packed
once per commit: `pnpm pack` for every public package under `packages/`, and
`engine/scripts/npm.py` over the engine builder's release of that commit (using `AJO_BUILDER`,
default `~/.cache/ajo-builder`). A local Verdaccio serves the candidates and proxies every
other package from npm; the developer VM's pnpm reads it from `~/.npmrc` and exempts
exactly the candidate versions from its one-day `minimumReleaseAge`. `site/` is built from
the same commit and served on the desktop's loopback in a `bwrap` root; `read` admits only
the site and the registry.

The candidate HostImage is built as "A HostImage builder" above describes, once per commit,
into `$AJO_STATE/golden/hostimage/<commit>/` (the release directory and the qcow2 a host VM
boots): `server/src/admin.sh` seals the admin on the desktop, and `<prefix>-builder` (booted
from the Alpine image in `$AJO_STATE/builder`) runs `server/src/build.sh` with the inputs
of `server/src/inputs.lock`, kept by SHA-256 in `$AJO_STATE/golden/inputs` (a missing one
is fetched from its URL and must match). Every cache entry is built at a private path beside
it and moved into place so concurrent runs never share a half-built entry.
Each run signs that release with a throwaway key it then deletes, serves it over HTTP in the
layout of the public channel, and swaps the registry's `ajo-kit-server` for the candidate
tarball pinning that key (`allowed_signers`) and URL (`releases`), so `kit host create` verifies
it as a published release. A candidate replay passes when it adds no failure: no unexpected one,
and no known failure that the milestone's last passing candidate replay reached and no longer
had. A step that expects a known failure and fails with another message is unexpected. Only a
passing run becomes that reference.

`m0` is the baseline's docs (the self-test in mode public); the candidates no longer follow
them, so its candidate replay stops early. `m3` reads its command list from the served pages:
`llms.txt` names the Quick start and Deploy your first App, and each line of a command block on
the deploy page's local path (`create`, `ports`, `local-create`, `deploy`) is one step. It fails
before running any when a line of those blocks is not one command (blank, a `#` comment or a `\`
continuation) or when the Quick start's create block does not open the deploy page's, and a step
fails when a result line the page shows after its block (`✓ ...`) begins no line of its output.
The host is `notes.localhost` from `kit host create --provider local` in the developer VM
(nested KVM, as in `owner`); the harness adds only the QEMU packages the page names in prose,
the browser's trust of the local root (curl with `--cacert` stands in for it) and the HTTP and
HTTPS checks, which pass only on the App's own page. The HTTPS check waits up to 18 minutes for
the host's own renewal when the deploy ended with HTTPS pending. The report shows the deploy's
result line, how much of the time to HTTPS that wait took, and every line a `pnpm kit` step
printed outside kit's `✓`, `○` and `✗` lines, their indented details and its `next:` line
(output of a tool or the host that the page does not show).

GOLDEN gates replay `m3` from M3 on (plan-2.md names it the consumer of p2-eco-06). `m2` is the
remote path: `pnpm create ajo notes`, `cd notes`, the host's two DNS records, the admin on the
host's name (the baseline HostImage, which mode public booted, had none and answered 503:
known failure F8), `pnpm kit deploy` and the App over HTTP, with no file written by hand, no Podman
and no version pinned (each package resolves from the mode's registry). It still runs `pnpm add
-D ajo-kit-server`, marked as not in the docs, although the candidate starter carries it since
p2-kit-08 (`create-ajo` is not on npm: 404 on 2026-09-28); the step stays until the `m2` list is
revised. The
host VM stands in for `kit host create --provider digitalocean`, and a harness step, not
counted, writes what that command records: `~/.config/ajo/hosts/gp.test/` (the owner key as
the SSH identity, the host key checked against the console fingerprint) and
`package.json#kit.host`.

`owner` is the owner scenario of plan-2.md D32, and fails unless every step works. It boots
only `<prefix>-dev`, with room for a local host (5 GiB of memory, a 24 GiB disk), serves no
site, and runs `pnpm create ajo notes`, `pnpm kit host create --provider local --name
notes.localhost` on nested KVM (with the QEMU packages and the port sysctl that command names),
then the owner's browser: headless Chromium from the snap, driven by its chromedriver through
`tools/vm/browser.py` with a WebDriver virtual authenticator (WebAuthn Level 3, section 11.3). The
browser trusts the local root, opens the claim link and registers a passkey, stores a secret
for `notes` before its first deploy and creates a deploy token for it. A second client state,
`XDG_CONFIG_HOME` naming a directory that holds that token and a copy of the local root
certificate (`ajo/ca/root.pem`, never its key) and, in mode candidate, of `pnpm/config.yaml` (the
candidates' exemption, which that variable also moves), then runs `pnpm kit deploy` and `pnpm kit
deploy --resume <id>`, and `kit host create` again must say there is no claim
link. The claim link and the token stay in the developer VM: recorded outputs redact the link,
and the token is never printed. Chromium trusts the root through its `CACertificates` policy; a
root imported with `certutil` into its NSS database was ignored (Chromium 153, 2026-09-28). The
local host fetches the latest HostImage release that the installed `ajo-kit-server` pins: in mode
candidate, the run's signed candidate release.
