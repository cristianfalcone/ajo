# ajo-kit-server

Extends an ajo-kit App to work on an `ajo-server` host.

Add it as a devDependency and the `kit` CLI gains:

```sh
kit deploy <user@host> --key <ssh-identity>
```

`deploy` builds the App's `Containerfile` with podman, saves it as an OCI
archive, and ships it with [`deploy.sh`](./deploy.sh) — which publishes on
loopback only, refuses to replace a running App, never accepts an unknown host
key on your behalf, and reports success only once the App answers over HTTP.

Where it lands is decided by your git branch — you never name an environment
or compute a hostname:

- `main`, `master` or `production` deploy **production**: `blog.<host>`
- `staging` deploys **staging**: `staging.blog.<host>`
- any other branch deploys a **preview** named by the short hash of the
  branch name — `df7c7a.blog.<host>` — so a preview keeps its URL while the
  branch advances. The derivation is printed before anything builds.

It needs podman, ssh and a POSIX shell; on Windows, run it from WSL. The host
is an `ajo-server` HostImage: nginx proxies the fixed loopback port the script
publishes, so there is no port to choose.

Not published yet; consumed via `workspace:*` inside this repository.
