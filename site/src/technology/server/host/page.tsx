import { Cards, H2, H3, Note, Steps, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Once your host is live, day-to-day work happens in the browser admin app while small, tightly scoped host
      programs execute every action underneath. Here is how custom domains, write-only secrets, backups, and security
      boundaries work on an Ajo Server host.
    </p>

    <H2 id="domains">Adding a custom domain</H2>
    <p>
      Every app keeps its default <code>{'https://<app>.<host>'}</code> URL. Production apps can add up to 8 custom
      domains alongside it (152 custom domains max per host; <code>www</code> counts as its own domain, and staging,
      previews, and platform names are reserved).
    </p>
    <Steps>
      <li>
        <p>
          Open the app’s <strong>Settings</strong> and then <strong>Domains</strong> in the admin panel (requires an
          Owner browser session with <code>config:manage</code>; deploy tokens cannot manage domains) and enter your
          domain.
        </p>
      </li>
      <li>
        <p>
          Add the DNS TXT record <code>{'_ajo.<domain>'}</code> with value <code>{'ajo-domain=<challenge>'}</code>{' '}
          (case-sensitive, valid for 1 hour; click <strong>Get TXT</strong> to refresh an expired challenge).
        </p>
      </li>
      <li>
        <p>
          Point your domain’s A/AAAA records to the host’s IP (Ajo Server never asks for your DNS provider API keys).
        </p>
      </li>
      <li>
        <p>
          Make sure your app is deployed with current <code>ajo-kit</code>, <code>ajo-kit-auth</code>, and{' '}
          <code>ajo-kit-server</code> so it reads the host’s origin manifest.
        </p>
      </li>
      <li>
        <p>
          Click <strong>Verify domain</strong>. The host checks DNS, issues TLS, reloads nginx, and confirms activation
          (if you see <code>origin_mismatch</code>, redeploy the app and verify again).
        </p>
      </li>
    </Steps>

    <H3 id="origins">How origins and CSRF stay safe</H3>
    <p>
      For every app, the host mounts a read-only <code>ajo.origins/v1</code> manifest at{' '}
      <code>/ajo/origin/origins.json</code> (with <code>AJO_ORIGINS_FILE</code> set) listing the app’s 1 to 9 allowed
      HTTPS origins. Kit checks every incoming <code>Host</code> header against that file automatically.
    </p>
    <ul>
      <li><strong>No cross-domain CSRF:</strong> form posts must match the exact domain the visitor is currently on.</li>
      <li><strong>Isolated sessions:</strong> custom domains do not redirect to each other or share cookies/passkeys across unrelated domains.</li>
      <li><strong>Canonical links:</strong> <code>origin(req)</code> always uses <code>APP_URL</code> (great for emails), while <code>requestOrigin(req)</code> returns the domain the visitor used.</li>
    </ul>

    <H3 id="removing-domains">Removing a domain</H3>
    <p>
      Confirm by typing the exact domain name; your other domains, data, and secrets stay untouched. The host refuses
      to remove an app’s canonical <code>APP_URL</code> until you switch it through a deployment.
    </p>

    <H2 id="secrets">Managing write-only secrets</H2>
    <p>
      Set environment variables (like <code>MAIL_TOKEN</code> or API keys) under <strong>Settings</strong> and then{' '}
      <strong>Secrets</strong> (Owner session required; deploy tokens ignored).
    </p>
    <ul>
      <li><strong>Write-only custody:</strong> secrets are stored in mode <code>0600</code> on the host. The admin UI, receipts, and logs only ever show variable names and revision status, never values.</li>
      <li><strong>Patch updates:</strong> leave existing entries blank to keep them unchanged; only non-empty replacements and explicit removals apply.</li>
      <li><strong>Set before first deploy:</strong> open <strong>Not deployed yet</strong> on the Apps page to pre-load secrets before pushing an app that requires them.</li>
      <li><strong>Safe restarts:</strong> <code>APP_URL</code> stays host-managed. If a restart is interrupted, recovery preserves either the last working container or finishes the new one cleanly (never edit host journals by hand).</li>
    </ul>

    <H2 id="backups">Backups: two layers, clearly separated</H2>
    <Table
      head={['Layer', 'What it saves', 'What it proves', 'What it does NOT prove']}
      rows={[
        ['Host local archives', 'All app data on disk (including admin, excluding upload spool) with local restore.', 'Verified local snapshot and restore path.', 'Survival if the VPS itself is lost.'],
        ['Backup coordinator', 'Encrypted SQLite snapshots and page deltas uploaded off-host (currently Google Drive via drive.file).', 'Remote readback of immutable encrypted files.', 'End-to-end host-loss restore (packaging and full drill still open).'],
      ]}
    />
    <p>
      The backup coordinator runs as its own isolated workload outside the admin app so backups continue even while the
      admin panel updates.
    </p>
    <Note kind="caution" title="Always rehearse restores into a separate directory">
      <p>
        Container rollbacks never roll back database migrations or data. Never test a backup by overwriting your live
        database; restore into a separate folder and verify with the matching secrets and origin config.
      </p>
    </Note>

    <H2 id="architecture">Under the hood: how the host is built</H2>
    <Table
      head={['Component', 'Job']}
      rows={[
        ['HostImage build', 'Assembles Alpine offline from a reviewed package lock in isolated namespaces and verifies every input before release.'],
        ['First boot', 'Reads provider metadata, creates host identity, grows disk, sets up nginx/TLS, publishes SSH fingerprints over HTTPS, and boots the admin app (failing closed on error).'],
        ['Deploy supervisor & launcher', 'Imports app archives, applies cgroup limits and read-only mounts, journals every version swap, checks readiness, and handles rollback. Never bypass the launcher with raw Podman commands.'],
        ['State projections & FIFO ops', <>Publishes read-only host stats under <code>/var/lib/ajo-state</code> and accepts strictly typed verbs (<code>start</code>, <code>stop</code>, <code>restart</code>, <code>remove</code>, <code>activate</code>, <code>update</code>) over a FIFO rather than exposing a Podman socket.</>],
      ]}
    />

    <H3 id="submitted">“Submitted” does not mean “finished”</H3>
    <p>
      Every admin action gets a request ID and waits for a matching host receipt. If a receipt times out, the UI marks
      it unconfirmed rather than retrying blindly (never treat an unconfirmed timeout as permission to delete data).
    </p>

    <H2 id="privileges">Security &amp; privilege model</H2>
    <p>
      Ajo Server is built for a <strong>single trusted owner</strong> hosting their own apps. Rootless Podman and
      resource limits contain everyday bugs and noisy neighbors, not hostile multi-tenant attackers.
    </p>
    <Table
      head={['Actor', 'What it can access']}
      rows={[
        [<>Host owner (<code>ajo-ops</code>)</>, <>Root-equivalent administration via passwordless <code>doas</code>.</>],
        ['Ordinary app', 'Only its own /ajo/data directory, declared engine capabilities, and read-only origin/state mounts.'],
        ['Admin app', 'Host projections, its own accounts DB, and the typed operations FIFO (more privileged than normal apps).'],
        ['Backup coordinator', 'Read access to every app’s SQLite database plus its own spool and signing keys.'],
      ]}
    />
    <ul>
      <li><strong>Same rootless UID mapping:</strong> isolation relies on bind mounts and file permissions, not separate Linux users per container.</li>
      <li><strong>Fresh images only:</strong> never clone an already-booted host disk, or you duplicate host identities.</li>
      <li><strong>Operator CLI docs:</strong> root-level host builds, SSH maintenance, and security patch steps live in the monorepo’s <a href="https://github.com/cristianfalcone/ajo/blob/main/server/docs/operations.md">operations guide</a>.</li>
    </ul>

    <Cards items={[
      ['/technology/server/deploy', 'Deploy an App', 'Branch targets, CI tokens, rollbacks, and host updates.'],
      ['/technology/server', 'Ajo Server', 'High-level overview and current release status.'],
      ['/technology/engine/security', 'Engine security', 'What Ajo Engine enforces inside every container.'],
    ]} />
  </>
)
