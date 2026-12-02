import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      This page takes the starter from an empty directory to a live App over HTTPS, on a host of your own. Choose where
      the host runs: a <a href="#local">local host</a> on this machine, which needs no cloud account, or
      a <a href="#digitalocean">DigitalOcean</a> Droplet with a public name. Both run the same signed HostImage release
      with its administration App, and in both the App requests its certificate during its first deploy.
    </p>

    <H2 id="requirements">What you need</H2>
    <p>
      Node 22.18 or newer, pnpm and Git, on <strong>Linux x64</strong>: <code>kit deploy</code> seals the App
      with <code>ajo-engine-compiler</code>, which runs only there. On macOS or Windows the command stops
      with <code>platform_unsupported</code>, and WSL has not been verified; deploy from a Linux x64 machine or a CI
      runner instead. The rest depends on the host:
    </p>
    <Table
      head={['Requirement', 'Local host', 'DigitalOcean']}
      rows={[
        ['This machine', 'Linux x86_64 with KVM, and read and write access to /dev/kvm', 'Linux x64'],
        ['Tools', <><code>qemu-system-x86_64</code>, <code>qemu-img</code>, <code>bzip2</code> and the OpenSSH client</>, <><code>doctl</code>, DigitalOcean’s CLI, and the OpenSSH client</>],
        ['Once per machine', 'Two root commands for ports 80 and 443, and trusting the local root in each browser', <><code>doctl auth init</code></>],
        ['For each host', 'Nothing', 'Two DNS records at your DNS provider'],
        ['Cost', 'None', 'The Droplet until you delete the host, and its custom image until the Droplet is active'],
      ]}
    />
    <p>
      On Debian and Ubuntu, the local host’s tools come from the packages <code>qemu-system-x86</code>,{' '}
      <code>qemu-utils</code> and <code>bzip2</code>. A local host runs only on Linux x86_64 with KVM; on any other
      system <code>kit host create</code> stops with <code>local_unsupported</code>.
    </p>

    <H2 id="create">Create the App</H2>
    <Code lang="sh" code={`pnpm create ajo notes
cd notes`} />
    <p>
      The <a href="/docs/start">Quick start</a> describes what this creates. The starter lists{' '}
      <code>ajo-kit-server</code>, which adds the <code>kit host</code> and <code>kit deploy</code> commands, and the
      engine pair as optional dependencies. Its Git repository is on <code>main</code>, so it deploys to production;
      no commit is needed first.
    </p>

    <H2 id="local">A local host</H2>
    <p>
      A local host is the HostImage in QEMU on this machine, with no outbound network. Its name ends
      in <code>.localhost</code>, which browsers resolve to this machine: the administration App answers
      at <code>https://notes.localhost</code> and each App at <code>{'https://<app>.notes.localhost'}</code>.
    </p>

    <H3 id="ports">Once per machine: ports 80 and 443</H3>
    <p>
      The host listens on loopback ports 80 and 443. Linux reserves ports below 1024 for root, so lower that limit once,
      as root:
    </p>
    <Code lang="sh" code={`echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/ajo.conf
sudo sysctl -p /etc/sysctl.d/ajo.conf`} />
    <p>
      After it, any user of this machine can listen on ports 80 to 1023. <code>kit host create</code> never runs these
      commands itself: when a port needs root or is in use, it stops with <code>privileged_ports</code> and prints them.
    </p>

    <H3 id="local-create">Create the host</H3>
    <Code lang="sh" code={`pnpm kit host create --provider local --name notes.localhost`} />
    <p>
      The command downloads the latest HostImage release and verifies its signature, keeps the image in a cache this
      machine’s local hosts share, and boots it with KVM, 1 GiB of memory and a 20 GiB disk. It waits, at most 10
      minutes, until the host serves its name over HTTPS and its administration App is running. Then it
      sets <code>kit.host</code> in the App’s <code>package.json</code>:
    </p>
    <Code lang="text" code={`○ Download HostImage hostimage-0123456789abcdef
○ Boot notes.localhost from hostimage-0123456789abcdef
○ Waiting for https://notes.localhost
○ Pinned the SSH key SHA256:...
○ Waiting for the admin
✓ notes.localhost is ready: https://notes.localhost
  Claim the admin (single use, 24 hours): https://notes.localhost/claim/...
  Trust the local root once in each browser: import ~/.config/ajo/ca/root.pem as a certificate authority for websites
  (Chrome: chrome://certificate-manager; Firefox: about:preferences#privacy, View Certificates, Authorities)
○ package.json#kit.host is notes.localhost`} />
    <p>
      The host’s certificates come from a certificate authority on this machine, never from the internet. Its root is
      made once per machine in <code>~/.config/ajo/ca/</code> and can sign only <code>localhost</code>, the names
      under it and the host’s metadata address <code>169.254.169.254</code>, so trusting it trusts no other site.
      Import <code>root.pem</code> in each browser you will use, as the command says; kit never installs it anywhere.
    </p>
    <ul>
      <li>One local host runs per machine, because it takes ports 80 and 443.</li>
      <li>
        QEMU keeps running after the command ends. After this machine restarts, run the same command again from the
        App: it boots the host again. After removing or upgrading the App that created the host, the host can no longer
        renew its certificates, which live seven days, and nothing says so: once QEMU has stopped, boot it again with
        the same command, or delete the host and create it again.
      </li>
      <li>
        Everything happens on this machine, so a local host does not exercise outbound mail or off-host backups.
      </li>
    </ul>

    <H2 id="digitalocean">A DigitalOcean host</H2>
    <p>
      A DigitalOcean host is a Droplet made from the HostImage. Its name is a public host name whose DNS you control,
      such as <code>apps.example.com</code>: the administration App answers at <code>https://apps.example.com</code>{' '}
      and each App at <code>{'https://<app>.apps.example.com'}</code>. Install{' '}
      <a href="https://docs.digitalocean.com/reference/doctl/how-to/install/">doctl</a>, create an API token with read
      and write access in DigitalOcean’s control panel, and give it to doctl once:
    </p>
    <Code lang="sh" code={`doctl auth init`} />
    <p>Then create the host, with your own name:</p>
    <Code lang="sh" code={`pnpm kit host create --provider digitalocean --name apps.example.com`} />
    <p>
      The command imports the release’s image as a custom image in your account, creates an <code>s-1vcpu-1gb</code>{' '}
      Droplet from it in <code>nyc3</code> (<code>--region</code> chooses another), deletes the custom image once the
      Droplet is active and prints two DNS records:
    </p>
    <Code lang="text" code={`apps.example.com A 203.0.113.7
*.apps.example.com A 203.0.113.7`} />
    <p>
      Create both at your DNS provider. The command waits, at most 10 minutes, until they resolve; if they do not, it
      ends with the state <code>waiting_dns</code>, and running the same command again continues where it stopped. The
      host then requests its certificate from Let’s Encrypt by itself, and the command waits for its HTTPS and its
      administration App, and sets <code>kit.host</code> in the App’s <code>package.json</code>.
    </p>
    <Note kind="caution" title="A Droplet costs money">
      <p>
        The Droplet is billed by DigitalOcean from the moment it exists, also while it is off, until{' '}
        <code>pnpm kit host delete apps.example.com</code> removes it. The custom image costs storage until the command
        deletes it; if that fails, the command says so, and running it again or deleting the host tries again. The
        token stays in doctl’s own configuration. The <a href="https://www.npmjs.com/package/ajo-kit-server">ajo-kit-server README</a> lists
        DigitalOcean’s known limits for custom images.
      </p>
    </Note>

    <H2 id="deploy">Deploy</H2>
    <Code lang="sh" code={`pnpm kit deploy`} />
    <p>
      One command builds and seals the App, writes its image, sends it to the host in <code>kit.host</code> over the SSH
      access that <code>kit host create</code> recorded, and waits for the host’s outcome. The App’s name
      is <code>package.json#name</code>:
    </p>
    <Code lang="text" code={`○ Branch main: production (notes)
○ Build and seal
○ Package notes
○ Send to notes.localhost
✓ notes is live: https://notes.notes.localhost`} />
    <p>
      The App is live with its own certificate, and plain HTTP redirects to HTTPS. When the certificate is not ready
      yet, the deploy still succeeds and says <code>{'HTTPS pending <reason>'}</code>: the App answers over HTTP, and the
      host keeps requesting the certificate by itself, so there is nothing to deploy again. To ship a change, run{' '}
      <code>pnpm kit deploy</code> again; another branch deploys staging or a private preview
      (see <a href="/docs/server/deploy#targets">Targets</a>).
    </p>
    <p>
      Every command takes <code>--json</code>, and every failure names a stable code and the next step. The starter
      needs no secrets to go live: the host supplies <code>APP_URL</code> and generates <code>APP_SECRET</code>.
    </p>

    <H2 id="admin">Claim your host</H2>
    <p>
      The claim link that <code>kit host create</code> printed makes you the host’s owner. Open it in a browser (on a
      local host, after trusting the root) and register a passkey. It works once, for 24 hours, and it is an owner
      credential: keep it out of files, logs and commits. In the administration App you manage the host’s Apps, their
      secrets and domains, and the tokens that let other machines deploy.
    </p>

    <H2 id="mail">Turn on mail</H2>
    <p>
      The starter goes live with mail off: accounts and notes work, and where the App would send mail it says that mail
      is not set up yet. To send mail, open the App’s <strong>Settings</strong> in the administration App,
      then <strong>Secrets</strong>, and set all three of <code>MAIL_FROM</code>, <code>MAIL_URL</code>{' '}
      and <code>MAIL_TOKEN</code> for your email provider. The host
      replaces the running App with one that has them; no deploy is needed. A local host has no outbound network, so
      its Apps cannot deliver mail.
    </p>

    <Cards items={[
      ['/docs/server/deploy', 'Deploy an App', 'Targets, tokens, recovery, and updating or deleting a host.'],
      ['/docs/server/host', 'The host', 'Domains, secrets, backups and the privilege model.'],
      ['/docs/server', 'Ajo Server', 'What a host includes and where it stands.'],
    ]} />

    <Source href="https://www.npmjs.com/package/ajo-kit-server" />
  </>
)
