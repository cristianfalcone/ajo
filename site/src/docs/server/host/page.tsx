import { Cards, H2, H3, Note, Source, Steps, Table } from '../../ui'

export default () => (
  <>
    <p>
      Once a host has booted and its administration App is running, most work happens in two places: the admin in
      the browser, and host programs that act on typed requests. This page explains how those pieces fit, how Apps
      get custom domains, secrets and backups, and which privileges each part holds.
    </p>

    <H2 id="architecture">How the host is organized</H2>
    <Table
      head={['Part', 'Responsibility']}
      rows={[
        [
          'HostImage build',
          'Authenticates its inputs against a reviewed Alpine base and package lock, assembles the root in isolated mount and network namespaces from a private snapshot of the committed source, and inspects it before publishing a release. It refuses a checkout with uncommitted changes.',
        ],
        [
          'First boot',
          'Reads the host name and owner SSH key from a fixed set of provider metadata, creates the host identity, grows the filesystem and configures ingress. Identity persists across reboots, and access stays closed when a required step fails.',
        ],
        [
          'Deployment supervisor',
          'Imports an archive through one path, whether it arrived over SSH or as a verified upload, gives the version a stable tag and launches it. It journals each replacement, checks readiness and attempts rollback.',
        ],
        [
          'Launcher',
          'Owns each App’s mounts, environment, ports and resource containment, and gives every App its own data directory.',
        ],
        [
          'State projections',
          <>Host programs publish versioned records under <code>/var/lib/ajo-state</code>. Apps receive read-only mounts of them, never a Podman socket or arbitrary host command execution.</>,
        ],
        [
          'Typed operations',
          <>The admin’s optional operations mount carries a FIFO. Lifecycle requests use a closed set of verbs: <code>start</code>, <code>stop</code>, <code>restart</code>, <code>remove</code>, <code>activate</code> and <code>update</code>. Deployments, domains and secrets have their own schemas.</>,
        ],
        [
          'Administration App',
          'Host inventory and metrics, App controls, versions and logs, passkey sign-in, invitations and scoped team access, mail alerts, security updates, domains and secrets.',
        ],
      ]}
    />

    <H3 id="submitted">Submitted is not done</H3>
    <p>
      An accepted HTTP request only means an operation was submitted. Every request carries an ID, and the admin
      waits for the host result with the same ID. When none arrives in time, it reports the outcome as unconfirmed
      rather than retrying. An absent receipt is not evidence of failure, of success, or of permission to delete
      anything. Security updates follow the same pattern and may ask for a reboot.
    </p>

    <H3 id="containment">App containment</H3>
    <p>
      The launcher places each App inside its resource limits before its entrypoint runs; a separate sweep verifies
      that state afterwards. Apps listen on loopback behind nginx. The host manages names and TLS and rejects unknown
      host names. Never replace the launcher with an ad-hoc Podman command: it would skip the containment, mounts and
      environment policy.
    </p>

    <H2 id="domains">Custom domains</H2>
    <p>
      Every App keeps its generated <code>{'https://<app>.<host>'}</code> address. A production App can add up to
      eight exact custom domains alongside it, and each address keeps its own URL; no canonical redirect is imposed.
      A host admits at most 152 custom registrations in total. The host namespace, staging, previews and platform workloads are reserved, and <code>www</code> is a separate
      registration rather than an automatic alias.
    </p>
    <Steps>
      <li>
        <p>
          Open the <strong>Domains</strong> tab in the App’s <strong>Settings</strong>. It requires the Owner role, meaning a browser session
          with the global <code>config:manage</code> grant. Like every page route, it reads the session cookie alone and
          ignores a Bearer header; bearers authenticate only the <code>/api</code> upload and deploy routes, so a
          deployment token cannot configure domains. Add the domain.
        </p>
      </li>
      <li>
        <p>
          Publish a TXT record named <code>{'_ajo.<domain>'}</code> with the value <code>{'ajo-domain=<challenge>'}</code>.
          The complete value must be in the first TXT string. The challenge is case-sensitive and expires after one
          hour; <strong>Get TXT</strong> asks the host to renew an expired one.
        </p>
      </li>
      <li>
        <p>
          Point the domain’s A or AAAA records at the host. Domain operations never create or change provider DNS
          records, and the App never receives DNS provider credentials.
        </p>
      </li>
      <li>
        <p>
          Deploy the App with current <code>ajo-kit</code>, <code>ajo-kit-auth</code> and <code>ajo-kit-server</code>{' '}
          packages, so its artifact supports the host-managed origin manifest.
        </p>
      </li>
      <li>
        <p>
          Choose <strong>Verify domain</strong>. Only a confirmed result and an active projection establish
          activation; missing DNS, failed certificate issuance or an unconfirmed reload do not.{' '}
          <code>origin_mismatch</code> means the running container lacks the configured <code>APP_URL</code> or the
          mounted manifest: redeploy and verify again.
        </p>
      </li>
    </Steps>

    <H3 id="origins">Origins and CSRF</H3>
    <p>
      For every App, including Apps without custom domains, the host mounts the App’s origin directory read-only at{' '}
      <code>/ajo/origin</code> and sets <code>AJO_ORIGINS_FILE=/ajo/origin/origins.json</code>. The file is
      an <code>ajo.origins/v1</code> manifest of one to nine unique HTTPS origins: the generated address and every
      verified alias, including the canonical <code>APP_URL</code>, which must then be an exact HTTPS origin without
      path, port or credentials. The App admits the direct Host header against this list before it serves routes or
      assets.
    </p>
    <p>
      <code>ajo-kit-server</code> declares the <code>/ajo/origin</code> root and the variable, so its Apps read the
      manifest; rebuild the App after updating the plugin, and use a host release that provides this mount. To run such
      an artifact directly on the engine, provide the same directory; <code>kit dev</code> does not need it.
    </p>
    <ul>
      <li>Browser writes must match the address currently in use, so two admitted aliases do not allow cross-alias CSRF.</li>
      <li>Forwarded headers do not expand the list.</li>
      <li>
        Links the App generates still use <code>APP_URL</code>: <code>origin(req)</code> stays canonical, while{' '}
        <code>requestOrigin(req)</code> returns the alias the visitor used. Aliases do not redirect, and cookies, sessions
        and the passkey relying-party scope are not broadened by adding a domain, so a session does not transfer to an
        unrelated domain.
      </li>
      <li>
        Activation checks the root-written manifest and the running container’s <code>APP_URL</code>,{' '}
        <code>AJO_ORIGINS_FILE</code> and read-only mount. The host does not probe the App; Host admission belongs to
        the runtime.
      </li>
    </ul>

    <H3 id="removing-domains">Removing a domain</H3>
    <p>
      Removal requires typing the exact domain and leaves the other addresses, data, images and environment values in
      place. The host refuses to remove the App’s canonical <code>APP_URL</code>, even while the App is stopped. To
      retire that address, the operator first changes the App’s environment file and deploys the replacement.
    </p>

    <H2 id="secrets">App secrets</H2>
    <p>
      The <strong>Secrets</strong> tab in the App’s <strong>Settings</strong> changes its environment. It has the same requirements as
      Domains: an Owner with a current browser session and <code>config:manage</code>, and CSRF protection. Bearer
      headers are ignored.
    </p>
    <ul>
      <li>
        Each submission is a patch: it names the values to set and the names to remove. A blank replacement keeps its
        value, and names the submission does not mention are kept.
      </li>
      <li>
        Values are write-only. They stay in host custody in a mode-0600 file; views, receipts and live updates show
        names, revision and status, never values or digests.
      </li>
      <li>
        <code>APP_URL</code> stays operator-owned. It changes through normal deployment, not through Secrets or by
        adding a domain.
      </li>
      <li>
        Submit once and wait for the result correlated to that submission. A submitted or unconfirmed result is not
        completion. After a terminal success, confirm the applied revision and the list of names.
      </li>
    </ul>
    <p>
      If a replacement is interrupted, recovery either keeps the container known to be ready or finishes the new one
      before publishing a single applied revision. Do not edit journals, receipts or retained containers by hand.
    </p>

    <H2 id="backups">Backup layers</H2>
    <p>There are two separate facilities, and each proves something different.</p>
    <Table
      head={['Layer', 'Purpose', 'Evidence it provides', 'What it does not prove']}
      rows={[
        [
          'Host App-data archives',
          'Local archives of every App’s data, the admin’s included, without its transient uploads spool, and restoration from them.',
          'Verified local archives and a restore path.',
          'Protection against losing the host.',
        ],
        [
          'Backup coordinator',
          'Encrypted SQLite snapshots and page deltas, uploaded to a remote destination.',
          'Remote readback of immutable units.',
          'That a restore succeeds, or that a whole deployed system can be recovered.',
        ],
      ]}
    />
    <p>
      The coordinator is its own workload. It needs every App’s database and a private signing and spool directory,
      so it stays outside the HTTP admin, which also lets capture continue while the admin is redeployed. Its remote
      adapter uses Google Drive with the per-file <code>drive.file</code> scope. Supported packaging for the
      coordinator and a complete host-loss recovery drill are still open work.
    </p>
    <Note kind="caution" title="Rehearse a restore">
      <p>
        A container rollback does not roll back migrations or data. Restore into a separate data directory, never over
        the live database merely to test a backup, and keep the origin and secret configuration needed to interpret
        restored credentials.
      </p>
    </Note>

    <H2 id="privileges">Privilege model</H2>
    <p>
      Ajo Server is a single-host system operated by a trusted owner. Rootless containers and resource limits reduce
      exposure; they are not a guarantee for arbitrary hostile multi-tenant workloads.
    </p>
    <Table
      head={['Actor', 'Authority']}
      rows={[
        [<>Host owner, <code>ajo-ops</code></>, <>Root-equivalent administration through passwordless <code>doas</code>.</>],
        ['Ordinary App', 'Its own data, its declared engine capabilities and the projections mounted into it.'],
        ['Administration App', 'Platform projections, its accounts database and the optional typed operations FIFO.'],
        ['Backup coordinator', 'Every App database, plus a private spool and signing directory.'],
        ['HostImage inputs', 'Reviewed release and package trust roots, exact versions and hashes.'],
      ]}
    />
    <ul>
      <li>
        <strong>Rootless does not make the admin unprivileged.</strong> Its platform mounts and operations capability
        are broader than a normal tenant’s, so a compromised admin is not equivalent to a compromised App.
      </li>
      <li>
        <strong>Containers share the operator’s rootless mapping.</strong> Bind mounts and file ownership are part of
        the isolation contract; different container names do not imply different host identities.
      </li>
      <li>
        <strong>Permissions stay narrow.</strong> A deployment token names one exact App and is checked against the
        account’s current grants on every request. Deploy permission grants no lifecycle, configuration, people or
        restore powers.
      </li>
      <li>
        <strong>Fresh images only.</strong> Cloning an already booted disk can duplicate host identities and is not a
        safe provisioning shortcut.
      </li>
    </ul>
    <p>
      Do not publish secrets or exploit details in a public issue. The project does not currently advertise a
      dedicated security-reporting address or a production support commitment.
    </p>

    <H2 id="operations">Operator commands</H2>
    <p>
      Building the image, configuring and deploying the administration App, domain requests over SSH, diagnosing an
      operation, applying security fixes and connecting the backup coordinator all have exact commands. They are deliberately not
      reproduced here: most run with root-equivalent authority, and the operations guide keeps each one next to its
      preconditions and failure handling. Follow it directly:
    </p>
    <ul>
      <li><a href="https://github.com/cristianfalcone/ajo-server/blob/main/docs/operations.md">Operations</a>: build, provision, deploy, diagnose and recover.</li>
      <li><a href="https://github.com/cristianfalcone/ajo-server/blob/main/docs/security.md">Security</a>: the full privilege model and its limits.</li>
      <li><a href="https://github.com/cristianfalcone/ajo-server/blob/main/docs/roadmap.md">Roadmap</a>: acceptance status and remaining work.</li>
    </ul>

    <Cards items={[
      ['/docs/server/deploy', 'Deploy an App', 'Build the image and deploy it with a token or SSH.'],
      ['/docs/server', 'Ajo Server', 'What the host includes and where it stands.'],
      ['/docs/engine/security', 'Engine security', 'What the runtime inside each container enforces.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo-server/blob/main/docs/architecture.md',
      'https://github.com/cristianfalcone/ajo-server/blob/main/docs/security.md',
      'https://github.com/cristianfalcone/ajo-server/blob/main/docs/operations.md',
    ]} />
  </>
)
