import { Cards, Code, H2, H3, Note, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      If you already ran the <a href="/technology/kit/start">Kit quick start</a>, keep your existing app and skip
      step 1. Otherwise, start with an empty folder.
    </p>
    <p>
      Pick where your host will live: a <a href="#local">local host</a> on your own Linux machine (free, no cloud
      account needed) or a <a href="#digitalocean">DigitalOcean</a> Droplet with a public domain. Both run the exact
      same signed HostImage with a built-in admin app and automatic HTTPS.
    </p>

    <H2 id="requirements">Before you start</H2>
    <p>
      You need <strong>Node 22.18+</strong>, <strong>pnpm</strong>, and <strong>Git</strong> on{' '}
      <strong>Linux x64</strong>. Because <code>kit deploy</code> seals your app with{' '}
      <code>ajo-engine-compiler</code> (a Linux x64 binary), running it on macOS or Windows stops with{' '}
      <code>platform_unsupported</code>, and WSL has not been verified. Deploy from a Linux x64 machine or a Linux CI
      runner instead.
    </p>
    <Table
      head={['Requirement', 'Local host', 'DigitalOcean']}
      rows={[
        ['Machine', 'Linux x86_64 with KVM, and read/write access to /dev/kvm', 'Linux x64'],
        ['Tools', <><code>qemu-system-x86_64</code>, <code>qemu-img</code>, <code>bzip2</code>, and OpenSSH</>, <><code>doctl</code> (DigitalOcean CLI) and OpenSSH</>],
        ['One-time setup', 'Allow unprivileged ports 80/443, and trust the local CA in your browser', <><code>doctl auth init</code></>],
        ['Per host', 'Nothing extra', 'Two DNS A records at your DNS provider'],
        ['Cost', 'Free', 'Droplet billing until deleted, plus temporary image storage during creation'],
      ]}
    />
    <Note title="Installing local VM tools on Debian or Ubuntu">
      <p>
        Install <code>qemu-system-x86</code>, <code>qemu-utils</code>, and <code>bzip2</code>. A local host requires
        Linux x86_64 with KVM; on any other machine, <code>kit host create</code> stops with{' '}
        <code>local_unsupported</code>.
      </p>
    </Note>

    <H2 id="create">1. Create your app</H2>
    <Code lang="sh" code={`pnpm create ajo notes
cd notes`} />
    <p>
      The starter already includes <code>ajo-kit-server</code> (which adds <code>kit host</code> and{' '}
      <code>kit deploy</code>) plus the engine packages as optional dependencies. Its Git repo starts on{' '}
      <code>main</code>, so you can deploy straight to production without even making a commit first.
    </p>

    <H2 id="local">2A. Option A: Create a local host (free)</H2>
    <p>
      A local host boots the real HostImage inside QEMU on your machine, completely offline. Give it a name ending in{' '}
      <code>.localhost</code> so browsers resolve it locally: your admin UI will live at{' '}
      <code>https://notes.localhost</code> and your apps at <code>{'https://<app>.notes.localhost'}</code>.
    </p>

    <H3 id="ports">One-time machine setup: ports 80 and 443</H3>
    <p>
      Linux reserves ports under 1024 for root. Lower that threshold once so the local host can bind loopback ports 80
      and 443 without running as root:
    </p>
    <Code lang="sh" code={`echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/ajo.conf
sudo sysctl -p /etc/sysctl.d/ajo.conf`} />
    <p>
      <code>kit host create</code> never runs <code>sudo</code> for you. If ports 80 or 443 are blocked or already in
      use, it stops with <code>privileged_ports</code> and prints these exact commands.
    </p>

    <H3 id="local-create">Boot the local host</H3>
    <Code lang="sh" code={`pnpm kit host create --provider local --name notes.localhost`} />
    <p>
      This downloads and verifies the latest signed HostImage, caches it for future local hosts, boots it in KVM
      (1 GiB RAM, 20 GiB disk), waits up to 10 minutes for HTTPS and the admin app, and saves <code>kit.host</code> in
      your <code>package.json</code>:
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
      Certificates come from a local certificate authority created once in <code>~/.config/ajo/ca/</code>. It can only
      sign <code>localhost</code> names and the host metadata IP (<code>169.254.169.254</code>), never public websites.
      Import <code>root.pem</code> once in your browser as printed above; Kit never modifies your browser trust store
      on its own.
    </p>
    <Note title="Good to know about local hosts">
      <ul>
        <li>Only one local host can run at a time because it uses ports 80 and 443.</li>
        <li>
          QEMU keeps running after the command finishes. If you reboot your machine, run the same{' '}
          <code>kit host create</code> command again from the app folder to start it back up. If you later remove or
          upgrade the app that created it, 7-day certificate renewal stops silently until you restart QEMU or recreate
          the host.
        </li>
        <li>
          Because a local host has no outbound internet, it does not exercise outbound mail or off-host backups.
        </li>
      </ul>
    </Note>

    <H2 id="digitalocean">2B. Option B: Create a DigitalOcean host</H2>
    <p>
      Want a public host on the internet? Pick a subdomain whose DNS you control, like <code>apps.example.com</code>:
      your admin UI will answer at <code>https://apps.example.com</code> and each app at{' '}
      <code>{'https://<app>.apps.example.com'}</code>.
    </p>
    <p>
      First, install <a href="https://docs.digitalocean.com/reference/doctl/how-to/install/">doctl</a>, create a
      read/write API token in DigitalOcean, and log in once:
    </p>
    <Code lang="sh" code={`doctl auth init`} />
    <p>Now create your host (replace <code>apps.example.com</code> with your own domain):</p>
    <Code lang="sh" code={`pnpm kit host create --provider digitalocean --name apps.example.com`} />
    <p>
      Kit imports the signed HostImage into DigitalOcean, creates an <code>s-1vcpu-1gb</code> Droplet in{' '}
      <code>nyc3</code> (pass <code>--region</code> to pick another), cleans up the temporary custom image once the
      Droplet boots, and prints two DNS records:
    </p>
    <Code lang="text" code={`apps.example.com A 203.0.113.7
*.apps.example.com A 203.0.113.7`} />
    <p>
      Add both records at your DNS provider. The command waits up to 10 minutes for DNS to propagate (if it times out
      with <code>waiting_dns</code>, just run the same command again to resume). Once DNS resolves, the host requests
      its Let’s Encrypt certificate on its own and records <code>kit.host</code> in <code>package.json</code>.
    </p>
    <Note kind="caution" title="Cloud billing reminder">
      <p>
        DigitalOcean bills the Droplet until you run <code>pnpm kit host delete apps.example.com</code> (even if
        powered off), plus temporary custom image storage until creation finishes cleaning it up. Your API token stays
        inside <code>doctl</code>. See the <a href="https://www.npmjs.com/package/ajo-kit-server">ajo-kit-server README</a>{' '}
        for DigitalOcean custom-image limits.
      </p>
    </Note>

    <H2 id="deploy">3. Deploy your app</H2>
    <p>With your host ready, shipping your app takes one command:</p>
    <Code lang="sh" code={`pnpm kit deploy`} />
    <p>
      Kit compiles and seals your app, packages its container image, uploads it over the SSH key saved during host
      creation, starts it under <code>package.json#name</code>, and waits for a healthy response:
    </p>
    <Code lang="text" code={`○ Branch main: production (notes)
○ Build and seal
○ Package notes
○ Send to notes.localhost
✓ notes is live: https://notes.notes.localhost`} />
    <p>
      Your app is now live over HTTPS, with plain HTTP redirecting automatically. If the TLS certificate is still
      issuing, the deploy still succeeds and notes <code>{'HTTPS pending <reason>'}</code> while the host retries in
      the background.
    </p>
    <p>
      No manual secrets are needed for the starter: the host sets <code>APP_URL</code> and generates{' '}
      <code>APP_SECRET</code> automatically. Ship updates anytime with <code>pnpm kit deploy</code>, or switch Git
      branches for staging and private previews (see <a href="/technology/server/deploy#targets">Targets</a>).
    </p>
    <Note kind="tip" title="Automating or running from an AI agent?">
      <p>
        Every <code>kit host</code> and <code>kit deploy</code> command accepts <code>--json</code> and returns stable
        error codes with the exact next step to recover.
      </p>
    </Note>

    <H2 id="admin">4. Claim your admin panel</H2>
    <p>
      Open the one-time claim link printed by <code>kit host create</code> in your browser (after trusting the local CA
      if you used a local host) and register a passkey to become the host owner.
    </p>
    <p>
      Treat that claim URL like a root password: it works once within 24 hours, so never paste it into logs or commits.
      Inside the admin panel you can inspect live logs, rotate secrets, attach custom domains, and mint deploy tokens
      for CI or teammates.
    </p>

    <H2 id="mail">5. Optional: Turn on outbound email</H2>
    <p>
      The starter goes live with email disabled so nothing breaks before you configure a provider. Accounts and notes
      work immediately; clicking send-email simply tells you mail is not configured yet.
    </p>
    <p>
      When you are ready on a public host, open your app’s <strong>Settings</strong> and then <strong>Secrets</strong>{' '}
      in the admin panel, and add <code>MAIL_FROM</code>, <code>MAIL_URL</code>, and <code>MAIL_TOKEN</code>. The
      host restarts your app with the new secrets automatically, with no redeploy needed. (Local hosts have no outbound
      internet, so they cannot send real mail.)
    </p>

    <Cards items={[
      ['/technology/server/deploy', 'Deploy an App', 'Branch targets, deploy tokens, rollbacks, and host updates.'],
      ['/technology/server/host', 'The host', 'Custom domains, secrets, backups, and container isolation.'],
      ['/technology/server', 'Ajo Server', 'How the host image works and what is ready today.'],
    ]} />

    <Source href="https://www.npmjs.com/package/ajo-kit-server" />
  </>
)
