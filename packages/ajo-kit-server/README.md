# ajo-kit-server

The private ajo-kit deployment plugin. Add it as an App devDependency to make
the kit deploy command available:

~~~sh
kit deploy ajo-ops@panel.example.com --key /path/to/ssh-key
~~~

The plugin builds the App's Containerfile with Podman, saves an OCI archive and
passes it to [deploy.sh](deploy.sh). It requires Podman, SSH and a POSIX shell;
Windows users run deployment from a Linux environment.

## Target selection

| Git branch | Deployment |
| --- | --- |
| main, master, production | Production App |
| staging | staging.<app> |
| Any other named branch | Preview label derived from the branch-name hash |

A detached HEAD is rejected. The derivation is printed before building.
The host port registry supplies each App's loopback port; the first App
normally serves the host's own name.

## Replacement and recovery

Every arrival gets a named version. Before replacing a running App, deployment
records its image id. If the new version does not answer HTTP, it attempts to
restore that image and still reports deployment failure. Successful deployment
retains the newest three named versions.

SSH host identity must already be trusted. The script does not accept a new
host key. Loading an OCI archive avoids requiring a remote image registry.

## Direct helper

~~~sh
sh deploy.sh <archive.oci> <ssh-key> <user@host> <app-name> [--ops | --env <label>]
~~~

--ops grants the typed host-operations capability and is intended for the admin.
It cannot be combined with an environment. The generic kit deploy command
does not expose --ops; use the helper for the internal admin deployment.

[src/commands.ts](src/commands.ts) owns CLI planning and branch selection.
[deploy.sh](deploy.sh) owns transfer, readiness, replacement and rollback.
[The host launcher](../../src/providers/digitalocean.sh) owns runtime hardening;
the client must not duplicate those flags.

From the repository root:

~~~sh
pnpm --filter ajo-kit-server typecheck
pnpm --filter ajo-kit-server test
~~~

POSIX integration contracts also run through the
[repository gate](../../docs/development.md).
