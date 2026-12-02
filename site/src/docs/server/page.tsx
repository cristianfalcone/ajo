import { Art } from '../../components/art'
import { Cards, H2, Note, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="server" alt="A small lighthouse whose tower is made of server racks, keeping watch over the sea." />
    </figure>

    <p>
      Ajo Server turns a basic Linux VM into your own private app platform. You get automatic HTTPS, isolated
      containers, a passkey-protected admin panel in the browser, and one-command deploys from Git, all on a cheap
      machine you control completely.
    </p>
    <p>
      Instead of paying per app on a hosted PaaS or maintaining fragile shell scripts on a raw server, you boot a
      signed Alpine Linux HostImage and ship Kit apps to it with <code>pnpm kit deploy</code>.
    </p>

    <H2 id="included">What comes in the box</H2>
    <ul>
      <li>
        <strong>Signed Alpine HostImage:</strong> built offline from a reviewed package lock, shipped with nginx,
        automatic TLS, SSH, rootless Podman, and resource limits pre-configured.
      </li>
      <li>
        <strong>One-command host setup:</strong> create a local QEMU host for free testing or a DigitalOcean Droplet
        with <code>pnpm kit host create</code>.
      </li>
      <li>
        <strong>Built-in admin app:</strong> runs right on the host from first boot, with passkey login, live health
        and logs, custom domains, secrets, and deploy tokens.
      </li>
      <li>
        <strong>Safe, versioned deploys:</strong> ship over SSH or with an app-scoped CI token; if a new version fails
        to answer, the host rolls back to the previous image automatically.
      </li>
      <li>
        <strong>Backups:</strong> local app-data archives on the host plus a separate encrypted SQLite backup
        coordinator.
      </li>
    </ul>

    <H2 id="builds">Two clean halves: the host and each app</H2>
    <p>
      You never build the operating system yourself, and updating an app never touches the host OS. They are built and
      updated separately:
    </p>
    <Table
      head={['Piece', 'Who builds it', 'What is inside']}
      rows={[
        [
          'HostImage',
          'Published as a signed release from a disposable offline Alpine builder',
          'Alpine Linux, first-boot setup, SSH, nginx + TLS, rootless Podman, deploy supervisor, and the admin app.',
        ],
        [
          'App image',
          <>Your Linux x64 machine or CI when you run <code>pnpm kit deploy</code></>,
          'A minimal OCI container image holding the ajo-engine binary and your single sealed app.',
        ],
      ]}
    />
    <p>
      Even the admin app itself is just a regular Kit app running on <a href="/docs/engine">Ajo Engine</a> inside a
      rootless container (UID/GID 1000). Node is never installed on the host as an app runtime.
    </p>

    <H2 id="releases">How signed releases work</H2>
    <p>
      Every release publishes <code>image.raw.bz2</code>, a standalone admin app image, a compatibility manifest, and
      checksums signed with <code>ssh-keygen -Y</code>. Before downloading or booting anything,{' '}
      <code>kit host create</code> verifies that signature against the release key pinned inside{' '}
      <code>ajo-kit-server</code>.
    </p>
    <p>
      First boot is fail-closed: if any critical setup step fails, the host keeps access closed and{' '}
      <code>kit host create</code> stops rather than handing you a half-configured machine. Later on,{' '}
      <code>pnpm kit host update</code> updates the admin app from newer releases (see{' '}
      <a href="/docs/server/deploy#hosts">Update or delete a host</a>).
    </p>

    <H2 id="packages">Workspace packages</H2>
    <p>
      You only install <code>ajo-kit-server</code> from npm. The admin app ships pre-installed inside every HostImage
      release, and the remaining helper packages are internal to the host.
    </p>
    <Table
      head={['Package', 'Where you get it', 'Role']}
      rows={[
        [<code>ajo-kit-server</code>, 'npm (0.3.1)', <>Adds <code>kit host</code> and <code>kit deploy</code> commands to your project.</>],
        [<code>admin</code>, 'Bundled in each HostImage release', 'The browser administration UI and its server handlers.'],
        [<code>admin-host</code>, 'Internal', 'Connects the admin app to host capabilities and local dev fixtures.'],
        [<code>backup</code>, 'Internal', 'SQLite snapshot capture, encryption, verification, and restore tools.'],
      ]}
    />

    <H2 id="status">Honest limits today</H2>
    <p>
      Ajo Server is experimental and designed for a single host operated by a trusted owner. You can create a host,
      deploy apps with automatic HTTPS, and take backups today, while several portability features are next in line:
    </p>
    <Table
      head={['Area', 'Current status']}
      rows={[
        ['Cloud providers', 'DigitalOcean and local QEMU hosts today. Hetzner support and cross-provider moves are planned next.'],
        ['Host replacement', 'Planned. Upgrading to a newer HostImage currently means creating a new host rather than migrating in place.'],
        ['Admin updates', 'Working. pnpm kit host update upgrades the admin app on an existing host.'],
        ['Backups & recovery', 'Partial. Local archives and encrypted uploads work, but the backup coordinator is not packaged yet and full-host loss recovery is still unproven.'],
        ['Token deploys & long-term TLS', 'Partial. Both work in tests and maintainer hosts, though long-lived unattended renewal and external CI setups need more mileage.'],
        ['Dev machine OS', 'Linux only. Deploying requires Linux x64; local QEMU hosts require Linux x86_64 with KVM. macOS, Windows, and WSL are unsupported.'],
      ]}
    />
    <Note kind="caution" title="Before storing important data">
      <p>
        Local archives live on the same machine as your apps, and uploading an encrypted backup does not by itself
        prove a restore works. Pick an off-host backup destination and rehearse restoring into a clean directory before
        relying on production data. See <a href="/docs/server/host#backups">The host</a> for details on each backup
        layer.
      </p>
    </Note>

    <Cards items={[
      ['/docs/start/deploy', 'Deploy your first App', 'Step-by-step walkthrough from empty folder to live HTTPS.'],
      ['/docs/server/deploy', 'Deploy an App', 'Branch targets, CI tokens, rollbacks, and host updates.'],
      ['/docs/server/host', 'The host', 'Custom domains, secrets, backups, and security boundaries.'],
      ['/docs/engine', 'Ajo Engine', 'The tiny runtime powering every app on the host.'],
    ]} />
  </>
)
