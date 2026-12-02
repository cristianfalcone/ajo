import { Art } from '../../components/art'
import { Cards, H2, Note, Table } from '../ui'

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
      <li>A network-isolated image build from a reviewed Alpine package lock, published as signed releases.</li>
      <li>Hosts made from a release with <code>kit host create</code>, on this machine or on DigitalOcean.</li>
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
          'A dedicated, disposable Alpine builder with a verified input cache, published as a signed release',
          'The operating system, first boot, SSH, nginx and TLS, rootless Podman, the deployment supervisor, the host programs and the administration App.',
        ],
        [
          'App image',
          <>The developer’s Linux x64 machine, by <code>kit deploy</code></>,
          'An OCI image holding the ajo-engine binary and one sealed App.',
        ],
      ]}
    />
    <p>
      The administration App is itself an App. The HostImage carries the one from its own release and installs it at
      first boot, so a new host starts with its admin running and ready to be claimed. The image has no configured
      backup destination.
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
      Only the deployment plugin is published to npm. The administration App ships in each release, and the other
      workspace packages are private parts of the host and its administration App.
    </p>
    <Table
      head={['Package', 'Distribution', 'Responsibility']}
      rows={[
        [<code>ajo-kit-server</code>, 'npm, 0.3.1', <>The <code>kit host</code> and <code>kit deploy</code> commands, token transport and SSH helper.</>],
        [<code>admin</code>, 'Each release, inside the HostImage and on its own', 'The host administration UI and its server handlers.'],
        [<code>admin-host</code>, 'Private', 'The admin’s access to engine capabilities, with a development adapter.'],
        [<code>backup</code>, 'Private', 'SQLite capture, encryption, remote verification and restore tooling.'],
      ]}
    />

    <H2 id="releases">Releases</H2>
    <p>
      You do not build a host yourself. <code>kit host create</code> makes one from the latest release, on this machine
      with QEMU or on DigitalOcean, and <code>kit deploy</code> ships Apps to it; <a href="/docs/start/deploy">Deploy
      your first App</a> walks through both. Each release holds the HostImage as <code>image.raw.bz2</code>, the
      administration App on its own, a manifest and one checksum file, signed with <code>ssh-keygen -Y</code>. Before
      it uses anything, <code>kit host create</code> verifies that signature against the release key the plugin pins,
      and from then on downloads only that release’s versioned files. <code>kit host update</code> installs a newer
      administration App from a later release; <a href="/docs/server/deploy#hosts">Update or delete a host</a>{' '}
      describes it.
    </p>
    <p>
      If a required first-boot step fails, the host keeps access closed, and <code>kit host create</code> never gets
      past waiting for it. Do not bypass the access gate.
    </p>

    <H2 id="status">Status and release limits</H2>
    <p>
      You can create a host from a signed release, deploy Apps to it and back up their data, but there is no automated
      host replacement. DigitalOcean is the only cloud provider today.
    </p>
    <Table
      head={['Area', 'Where it stands']}
      rows={[
        ['Token deployment for external developers', 'Partial. It works, but is not yet proven outside the maintainer’s environments.'],
        ['Backup and recovery', 'Partial. You can archive App data on the host and restore it, or upload encrypted snapshots; the backup coordinator has no supported packaging yet, and recovery from a lost host is unproven.'],
        ['Host provisioning', 'Partial. kit host create makes a local host or a DigitalOcean Droplet from a verified release; you create the DNS records.'],
        ['Host updates', 'Partial. kit host update installs a newer administration App; a newer HostImage needs a new host.'],
        ['Safe host replacement', 'Planned. You cannot yet replace a host safely.'],
        ['Unattended operation', 'Partial. TLS renewal is automatic but unproven on a long-lived host.'],
        ['Development platforms', 'Linux only. Deploying needs Linux x64, and a local host Linux x86_64 with KVM; macOS and Windows are not supported, and WSL is not verified.'],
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
      ['/docs/start/deploy', 'Deploy your first App', 'Create a host and deploy an App to it over HTTPS.'],
      ['/docs/server/deploy', 'Deploy an App', 'Targets, tokens, recovery, and updating or deleting a host.'],
      ['/docs/server/host', 'The host', 'Domains, secrets, backups and the privilege model.'],
      ['/docs/engine', 'Ajo Engine', 'The runtime every App on the host uses.'],
    ]} />
  </>
)
