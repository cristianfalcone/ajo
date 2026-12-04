# Ajo Kit Server LLM Instructions

`ajo-kit-server` adds the `kit host` and `kit deploy` commands to an ajo-kit
App. They create a host from the signed HostImage release, on this machine or on
DigitalOcean, and build, seal and deploy the App to it. This file holds the
rules for running those commands; [README.md](./README.md) holds what each
command does, its result fields, every code and the credential files.

The path from an empty directory to a live App is on ajo.dev, in
[Deploy your first App](https://ajo.dev/docs/start/deploy), and
[llms.txt](https://ajo.dev/llms.txt) indexes every documentation page.

## Commands

| Command | Run it |
|---------|--------|
| `pnpm kit host create --provider local --name <name>.localhost` | In the App, where it also sets `package.json#kit.host`. Linux x86_64 with KVM only |
| `pnpm kit host create --provider digitalocean --name <host> [--region <slug>] [--size <slug>]` | In the App, after `doctl auth init`. `--name` is a public name whose DNS the person controls |
| `pnpm kit deploy` | In the App, on Linux x64: it builds, seals, sends and waits for the host |
| `pnpm kit deploy --resume <id>` | To keep observing a token deployment; it deploys nothing |
| `pnpm kit host update` | In the App: installs the latest release's admin on its host, never the HostImage |
| `pnpm kit host delete <host>` | Only when the person names that host: it removes the host with every App and its data |

## Output

| Topic | Rule |
|-------|------|
| **JSON** | Add `--json`: stdout holds one document, `{ "ok": true, "result", "next" }` or `{ "ok": false, "error": { "code", "message" }, "next" }`, and progress goes to stderr. Branch on `error.code`, then do what `next` says; where it disagrees with a rule under Codes that need care, the rule wins |
| **Not done yet** | Two successes need one more step. `state: "waiting_dns"` from `host create`: create the two A records in `result.dns` at the DNS provider, then run the same command again. `https: "pending <reason>"` from `deploy`: the App answers over HTTP and the host requests its certificate again by itself (every minute while it has no certificate for its own name, else every 15 minutes, and less often, up to once a day, after failed attempts), so do not deploy again for it |
| **Current** | `state: "admin_is_current"` from `host update` is a success that changed nothing |
| **Resume** | `host create` resumes what its host directory records: after `host_timeout` or an interrupted run, run the same command again instead of deleting the host |

## Codes that need care

| Code | Rule |
|------|------|
| `host_key_untrusted`, `image_unverified` | Stop and tell the person. Never edit `known_hosts`, and never download or boot an image by hand |
| `deploy_unconfirmed` | The outcome is unknown: do not deploy again. With a token, `next` is `pnpm kit deploy --resume <id>`, which observes it; over SSH, check the unit on the host first |
| `env_missing` | The person sets the named secrets on the App's Secrets page that `next` links. Never put a secret in the project |
| `credential_missing`, `credential_rejected` | Credentials live in `~/.config/ajo/hosts/<host>/`, never in the project. An App token comes from the admin's Tokens tab and only the person can create it |
| `provider_auth`, `privileged_ports` | The person takes the step `next` names: `doctl auth init` with their token, the root step once per machine, or stopping what holds port 80 or 443 |
| `local_host_exists` | One local host runs per machine. Its `next` deletes the other host with its Apps and data: ask first |
| `admin_needs_newer_host` | `host update` never replaces the HostImage. A newer admin needs a new host, which is the person's decision |
| `admin_unrecorded` | The host runs an admin deployed by other means. Stop and tell the person: only they know its release, and they record it on the host as `next` says |

## Safety

| Topic | Rule |
|-------|------|
| **Claim link** | `result.claim` is an owner credential, single use for 24 hours. Give it to the person; never write it to a file, a log or a commit |
| **Cost** | A DigitalOcean host's Droplet costs money until `kit host delete` removes it, also while the Droplet is off; its custom image costs storage until `kit host create` deletes it once the Droplet is active. Create or delete one only when the person asks |
