import { Cards, Code, H2, Note, Source, Steps } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Already shipped the starter with <a href="/technology/server/start">Deploy your first App</a>? This page covers
      everything that comes next: wiring <code>ajo-kit-server</code> into an existing app, how Git branches pick
      production/staging/previews, CI token deploys, automatic rollback, and updating or deleting hosts.
    </p>

    <H2 id="install">Add deploy commands to any Kit app</H2>
    <p>
      Install <code>ajo-kit-server</code> as a dev dependency, add the engine pair (<a href="/technology/engine/run#install">Seal
      and run</a>), and point <code>package.json#kit.host</code> at your host (or let <code>kit host create</code>{' '}
      write it for you):
    </p>
    <Code lang="sh" code={`pnpm add -D ajo-kit-server`} />
    <Code lang="json" title="package.json" code={`{ "name": "blog", "kit": { "host": "apps.example.com" } }`} />
    <p>
      Your app’s deployed name comes from <code>package.json#name</code> (without any npm scope). Kit discovers the
      plugin automatically and merges its <a href="/technology/kit/build#plugins">engine metadata</a> (adding the{' '}
      <code>/ajo/origin</code> root and optional <code>AJO_ORIGINS_FILE</code> so custom domains work cleanly; see{' '}
      <a href="/technology/server/host#origins">Origins and CSRF</a>).
    </p>

    <H2 id="targets">Git branches pick the target</H2>
    <p>
      You never pass environment flags by hand. <code>pnpm kit deploy</code> reads your current Git branch and prints
      the destination before building:
    </p>
    <ul>
      <li><strong><code>main</code>, <code>master</code>, or <code>production</code>:</strong> deploys production at <code>{'https://<app>.<host>'}</code>.</li>
      <li><strong><code>staging</code>:</strong> deploys staging at <code>{'https://staging.<app>.<host>'}</code>.</li>
      <li><strong>Any other branch:</strong> deploys a private preview that answers <code>403</code> until you share its rotated preview link from the admin panel.</li>
      <li><strong>Reserved &amp; detached:</strong> detached HEAD is refused, and the bare host name always serves the admin app.</li>
    </ul>

    <H2 id="image">Inside the App container image</H2>
    <p>
      <code>pnpm kit deploy</code> builds and seals <code>dist/ajo</code> and packs a deterministic, single-layer{' '}
      <code>FROM scratch</code> OCI image directly in Node (zero Podman or Containerfile needed locally). Inside it
      places <code>/bin/ajo-engine</code>, its licenses under <code>/usr/share/licenses/ajo-engine</code>, your
      artifact at <code>/app</code>, empty folders for declared filesystem roots, and a CA bundle whenever your app
      declares outbound network access.
    </p>
    <ul>
      <li><strong>Strict container contract:</strong> <code>linux/amd64</code>, max 128 MiB, runs as <code>USER 1000:1000</code> on a read-only root filesystem (persistent writes belong under <code>/ajo/data</code>).</li>
      <li><strong>Health check &amp; env:</strong> the app listens on <code>0.0.0.0:8080</code> (Kit’s default) and answers <code>GET /</code>. The host provides <code>APP_URL</code> and generates <code>APP_SECRET</code>; if any custom required variable is missing, deploy stops early with <code>env_missing</code> so you can add it in <a href="/technology/server/host#secrets">Secrets</a> first.</li>
    </ul>

    <H2 id="token">Deploy from CI or a teammate’s machine with a token</H2>
    <p>
      The machine that ran <code>kit host create</code> deploys over its pinned SSH key (connecting as{' '}
      <code>ajo-ops</code>; any host key change stops immediately with <code>host_key_untrusted</code>). For CI runners
      or teammates, mint a scoped deploy token instead:
    </p>
    <Steps>
      <li>
        <p>
          Open <strong>Profile</strong> and then <strong>Tokens</strong> in the admin app and create a token for your
          app’s base name. It covers production, staging, and previews, carries only <code>apps:deploy</code>, and
          expires after 90 days. Copy it right away (it is shown once).
        </p>
      </li>
      <li>
        <p>Store it in a private file outside your Git repository:</p>
        <Code lang="sh" code={`(umask 077; mkdir -p ~/.config/ajo/hosts/apps.example.com/tokens)
(umask 077; cat > ~/.config/ajo/hosts/apps.example.com/tokens/blog)`} />
      </li>
      <li>
        <p>
          Run <code>pnpm kit deploy</code>. With no SSH key recorded for that host, Kit uploads the image in verified
          chunks over HTTPS directly to <code>{'https://<host>'}</code>.
        </p>
      </li>
    </Steps>
    <p>
      Deploy tokens stay strictly narrow: a token can never deploy the admin app or an app with privileged host mounts,
      always refuses the names <code>admin</code> and <code>host</code>, and never reads or modifies secrets.
    </p>
    <p>If your connection drops while waiting for confirmation, resume checking the same receipt:</p>
    <Code lang="sh" code={`pnpm kit deploy --resume <id>`} />
    <Note kind="caution" title="Timeouts are unconfirmed, not failed">
      <p>
        <code>--resume</code> works only with a token and never rebuilds or re-uploads. If a deploy times out, keep its
        deployment ID and check again with <code>--resume</code> instead of blindly re-running.
      </p>
    </Note>

    <H2 id="recovery">Automatic rollback</H2>
    <p>
      Every deploy gets a named version. If the new container fails its HTTP readiness check, the host automatically
      attempts to restore the previous working image and environment revision while still reporting the deploy as
      failed.
    </p>
    <ul>
      <li><strong>Code only:</strong> rollback restores the previous container image, never SQLite data or applied migrations.</li>
      <li><strong>One change at a time:</strong> SSH and token deploys, lifecycle actions, and preview cleanups share one deployment lock so operations never race.</li>
      <li><strong>If rollback itself fails:</strong> the host records the incident clearly for the operator to inspect.</li>
    </ul>

    <H2 id="hosts">Update or delete a host</H2>
    <p>Upgrade the admin app on your host whenever a newer compatible HostImage release ships:</p>
    <Code lang="sh" code={`pnpm kit host update`} />
    <p>
      This installs a newer admin app over SSH (returning <code>admin_is_current</code> if already up to date, or{' '}
      <code>admin_needs_newer_host</code> if a new HostImage is required).
    </p>
    <p>To tear down a host completely (local QEMU VM + disk, or DigitalOcean Droplet + SSH key), pass its exact name:</p>
    <Code lang="sh" code={`pnpm kit host delete apps.example.com`} />
    <p>
      This permanently deletes the host and all apps/data on it. If an external cleanup step fails mid-way, the local
      host folder stays behind so re-running the command finishes cleanup cleanly.
    </p>

    <Cards items={[
      ['/technology/server/start', 'Deploy your first App', 'End-to-end walkthrough from empty directory to live HTTPS.'],
      ['/technology/server/host', 'The host', 'Custom domains, write-only secrets, backups, and host isolation.'],
      ['/technology/server', 'Ajo Server', 'What is inside a HostImage and current release status.'],
    ]} />

    <Source href="https://www.npmjs.com/package/ajo-kit-server" />
  </>
)
