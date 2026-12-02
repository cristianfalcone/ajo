# Task walkthrough

The admin is measured by the tasks an operator comes to it for. This walkthrough
drives the real screens with Playwright through seven of them: see if everything
is healthy, deploy or activate a version, add a domain, change a secret, invite
someone, create a token and read an App's logs. It runs each task in light, dark
and at 390 px, and records per task the clicks, the fields typed, the keystrokes,
the time, the pages visited and whether documentation was needed. A task, or half
of one, that the admin cannot do is recorded as such.

Every page state it visits gets the screens plays and a full-page capture: the
focus ring on every Tab stop, target size (WCAG 2.2 SC 2.5.8), reflow at 320 px,
no transform motion under reduced motion, boundaries under forced colours, and
axe-core. After the tasks, each variant plays once every page route no task
reached, such as `/config`, or the claim page on the invitation task 5 made,
and then every open layer and tab panel no task leaves on screen (the command
search, the phone's navigation drawer, the App page's other tabs, its Deploy
and Activate dialogs, the settings pages' add, change and remove layers, and
the Invite dialog's form), each captured as the viewport it covers. Each
modal layer is then closed twice, with Escape and with a pointer on its own
Cancel, Close or Done control (on its backdrop when it has none): focus must
return to the control that opened it, with the focus ring after the key and
without it after the pointer.
Signed out, it then plays the public pages' error states: a sign-in with a
passkey the panel never registered, and a claim link that claims nothing.
The run writes its report, prints one line per play and fails when a task or
the harness cannot finish, when any play fails, when axe finds a serious or
critical violation, or when a route could not be played.

~~~sh
pnpm --filter admin walkthrough --out <new directory>
pnpm --filter admin size
~~~

`walkthrough` writes `report.md`, `results.json`, `server.log` and
`captures/<variant>/` into the directory (by default a new one under
`packages/admin/.tmp/walkthrough/`). `size` builds the admin as the budget test
does and prints the client JavaScript and CSS each route loads on first visit,
raw, gzip and Brotli. Chunk hashes and the order of the theme variables change
between builds, so it measures them normalized: two builds of the same code
print the same figures.

[../visual/linux-chromium/](../visual/linux-chromium/) keeps a reviewed run's
captures as the admin's references, one per page state in `light/`, `dark/` and
`mobile/`, named as in `captures/` without the number. They are reviewed by eye
against a new run and are not a gate: captures depend on the machine's fonts and
browser, and the fixture's figures and times change between runs.

## What it runs against

[host.ts](host.ts) creates a fixture host under the output directory, the `/ajo`
tree the admin reads through `AJO_ROOT`: host, Apps, images, ports, certificates,
data, previews, backups, containment and security projections, App logs,
configuration views and the operations FIFO. A fake agent answers lifecycle,
configuration and domain requests on the FIFO with the receipts and projections
a host publishes; it reads a configuration request's names and deletes the file
without keeping a value. It rewrites the Apps projection and the containment
sweep once a minute, as a healthy host does, so a long run raises no stale
alert. It stands in for the HostImage; a pass here is not evidence about a
host.

[run.ts](run.ts) applies the migrations with `kit migrate up`, mints the Owner's
invitation with the admin's own `bootstrap` hook (the engine runs it at boot,
`kit dev` does not) and starts `kit dev` on a free port. Before anything counts
it requests the client's whole module graph from `kit dev`, every route and the
modules a page loads on first use, until a pass finds nothing new: a cold Vite
would otherwise optimize a dependency the first time a page imports it and reload
that page under a task. The run fails if Vite still reloads a page after that.
It also loads every route in full, the public ones signed out and the rest
right after the sign-in: `kit dev` adds a Playa family's classes to the
stylesheet only once a module that imports the family is transformed, so a
route first reached by a client navigation would otherwise paint unstyled and
restyle under a task. The browser claims the
invitation with a CDP virtual authenticator, a throwaway passkey that exists only
in that browser, and creates the team a developer invitation needs before the
tasks start. Credentials the run sees (the app secret, the claim, invitation and
deployment tokens, the secret value it types) are masked in captures and removed
from the log and the report; the run fails if one, or its first 16 characters,
reaches a text it wrote. A one-time token is read back from the clipboard after
its Copy button, and every capture also masks any token-shaped text or field
value, registered or not; after a task fails, its end capture masks every alert
and code block too. The fixture tree is deleted at the end.

## Browser

Playwright's Chromium must run on the machine. On a host where it does not, map
another Chrome into a browsers directory for the revision the installed
Playwright expects and point `PLAYWRIGHT_BROWSERS_PATH` at it.

## Limits

Time is the automated run without its plays; it includes page loads and the fake
host's answers and is not a person's time. Whether documentation was needed is
the author's judgement, written next to each task in [run.ts](run.ts). Deploying
a new version is `kit deploy` from a checkout, outside the admin; the walkthrough
records it as not possible there and measures activation. DNS publication for a
domain happens at the provider and is not counted.
