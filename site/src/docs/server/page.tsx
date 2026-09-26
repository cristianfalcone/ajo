import { Art } from '../../components/art'
import { Cards, H2, Note, Source, Steps, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="server" alt="A small lighthouse whose tower is made of server racks, keeping watch over the sea." />
    </figure>

    <p>
      Ajo Server is an Alpine Linux host image and a set of administration tools for running Ajo Kit applications on
      Ajo Engine. It is a single-host system operated by a trusted owner: one machine, rootless containers, an
      administration App in the browser and a deploy command on the developer’s side. The project is experimental,
      and this section is explicit about where it stops.
    </p>

    <H2 id="included">What is included</H2>
    <ul>
      <li>A network-isolated image build from a reviewed Alpine package lock.</li>
      <li>First boot, SSH access, nginx and TLS, rootless Podman and resource limits.</li>
      <li>An administration App with passkeys, live host data, typed operations and alerts.</li>
      <li>Deployment over SSH or with an App-scoped token, with named versions and rollback.</li>
      <li>Local App-data backups and a separate encrypted SQLite backup coordinator.</li>
    </ul>

    <H2 id="builds">Two separate builds</H2>
    <p>
      The host and the Apps it runs are built independently. The HostImage supplies the operating system and the host
      tools; each App is its own artifact, deployed later into a rootless container.
    </p>
    <Table
      head={['Build', 'Produced on', 'Contains']}
      rows={[
        [
          'HostImage',
          'A dedicated, disposable Alpine builder with a verified input cache',
          'The operating system, first boot, SSH, nginx and TLS, rootless Podman, the deployment supervisor and the host programs.',
        ],
        [
          'App artifact',
          'The developer’s build host, with Kit and the engine compiler',
          'An OCI image holding the ajo-engine binary and one sealed App.',
        ],
      ]}
    />
    <p>
      The image does not include the administration App or a configured backup destination. The administration App
      is itself an App, normally the first one deployed to a new host.
    </p>

    <H2 id="engine">The engine is the only App runtime</H2>
    <p>
      Every App on the host, including the administration App and the backup coordinator, runs on{' '}
      <a href="/docs/engine">Ajo Engine</a>. Node runs development, build tools and JavaScript tests on the
      developer’s machine and the builder; it is not installed on the host as an App runtime. An App image contains
      the engine binary and a sealed artifact, and runs as UID and GID 1000.
    </p>

    <H2 id="packages">Packages</H2>
    <p>
      Only the deployment plugin is published to npm. The other workspace packages are private parts of the host
      and its administration App.
    </p>
    <Table
      head={['Package', 'Distribution', 'Responsibility']}
      rows={[
        [<code>ajo-kit-server</code>, 'npm, 0.1.1', <>The <code>kit deploy</code> command, token transport and SSH helper.</>],
        [<code>admin</code>, 'Private', 'The host administration UI and its server handlers.'],
        [<code>admin-host</code>, 'Private', 'The admin’s access to engine capabilities, with a development adapter.'],
        [<code>backup</code>, 'Private', 'SQLite capture, encryption, remote verification and restore tooling.'],
      ]}
    />

    <H2 id="path">From image to first App</H2>
    <p>
      Provisioning is manual today. This is the order of operations; the exact commands live in the
      repository’s <a href="https://github.com/cristianfalcone/ajo-server/blob/main/docs/operations.md">operations
      guide</a>, which should be followed directly.
    </p>
    <Steps>
      <li>
        <p>
          Build the image on a disposable Alpine builder and run its smoke test. The release directory holds the
          compressed qcow2 image, a manifest, the input lock and checksum files. Verify the checksums after
          transferring it; the manifest describes the build, it is not a signature from a release service.
        </p>
      </li>
      <li>
        <p>
          Import it as a DigitalOcean custom image and create a Droplet with the fully qualified host name, the
          owner’s SSH public key, and a region and size suited to the workload.
        </p>
      </li>
      <li>
        <p>
          Create DNS A records for the host and for its wildcard, both pointing to the public IP: for example{' '}
          <code>panel.example.com</code> and <code>*.panel.example.com</code>. Each App then gets its own name such
          as <code>notes.panel.example.com</code>, with an exact route and a certificate the host obtains itself.
          Unknown names stay unavailable.
        </p>
      </li>
      <li>
        <p>
          Before the first SSH connection, verify the host-key fingerprint through the provider console or another
          trusted channel. A key from <code>ssh-keyscan</code> is a candidate, not proof.
        </p>
      </li>
      <li>
        <p>
          Configure the administration App’s <code>APP_URL</code> and <code>APP_SECRET</code> on the host, then deploy
          it over SSH with the operations capability.
        </p>
      </li>
      <li>
        <p>
          On first start the admin writes a single-use claim URL to its log. Read it over authenticated SSH, open it
          on the public HTTPS origin and register a passkey.
        </p>
      </li>
      <li>
        <p>
          Create a deployment token in the admin and deploy Apps with <code>kit deploy</code>, as
          described in <a href="/docs/server/deploy">Deploy an App</a>.
        </p>
      </li>
    </Steps>
    <p>
      If a required first-boot step fails, the host keeps access closed. Inspect the console output and the boot
      result before retrying; do not bypass the access gate.
    </p>

    <H2 id="status">Status and release limits</H2>
    <p>
      The project has working builds, deployments and recovery tests. It has no supported release service and no
      automated host replacement. DigitalOcean is the current image target; support for another provider waits
      until a second provider can demonstrate the same host contract. A successful test run is evidence for that
      test’s scope, not a production-readiness claim, and existing deployments are not a public release channel.
    </p>
    <Table
      head={['Area', 'Where it stands']}
      rows={[
        ['Token deployment for external developers', 'Partial. Passed local and temporary live acceptance; a first human developer’s own environment remains a separate checkpoint.'],
        ['Backup and recovery', 'Partial. Mechanisms exist; supported packaging for the coordinator and a complete host-loss drill remain.'],
        ['Release for other operators', 'Partial. A durable signing identity and distribution of verified images are not established.'],
        ['Host provisioning', 'Planned. Image import, Droplet creation and DNS are manual steps.'],
        ['Safe host replacement', 'Planned. It requires complete recovery evidence first.'],
        ['Unattended operation', 'Partial. Automatic TLS renewal has not yet been observed on a long-lived host.'],
        ['Development platforms', 'Deferred. Podman and SSH behavior on Windows and macOS is not verified.'],
      ]}
    />
    <Note kind="caution" title="Before relying on an App’s data">
      <p>
        A local archive does not protect against host loss, and a successful remote upload does not prove that a
        restore works. Choose a backup destination and rehearse a restore into a separate directory before the data
        matters. <a href="/docs/server/host#backups">The host</a> describes each backup layer.
      </p>
    </Note>

    <Cards items={[
      ['/docs/server/deploy', 'Deploy an App', 'Prepare an image, create a token and run kit deploy.'],
      ['/docs/server/host', 'The host', 'Domains, secrets, backups and the privilege model.'],
      ['/docs/engine', 'Ajo Engine', 'The runtime every App on the host uses.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo-server/blob/main/README.md',
      'https://github.com/cristianfalcone/ajo-server/blob/main/docs/roadmap.md',
    ]} />
  </>
)
