import { Cards, Code, H2, H3, Note, Source, Steps, Table } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-server</code> adds <code>kit deploy</code> to a Kit application. The command builds the App’s{' '}
      <code>Containerfile</code> with Podman, saves an OCI archive and hands it to an Ajo Server host, either through
      the administration App’s HTTPS API with an App-scoped token or over SSH. Both paths end in the same host
      deployment supervisor. This page follows a notes App from installation to a confirmed deployment.
    </p>

    <H2 id="install">Install the plugin</H2>
    <p>
      Use <code>ajo-kit</code> 0.3.2 or newer and install the plugin as a development dependency of the App that will
      run the command:
    </p>
    <Code lang="sh" code={`pnpm add ajo-kit@0.3.2
pnpm add -D ajo-kit-server@0.1.1
pnpm exec kit deploy --help`} />
    <p>
      Run these from the App root, where <code>package.json</code>, the <code>Containerfile</code> and the
      installed plugin live. The App must already use <code>ajo</code> and <code>ajo-kit</code>, with Vite available
      for Kit’s command line, and its build environment must install development dependencies. No configuration is
      needed: Kit discovers the plugin among the installed packages.
    </p>

    <H3 id="plugin">What the plugin adds to the build</H3>
    <p>
      The plugin’s own <a href="/docs/kit/build#plugins">engine metadata</a> adds the <code>/ajo/origin</code> root to
      the App’s descriptor and declares the optional <code>AJO_ORIGINS_FILE</code> variable, so the build includes
      Kit’s reader for the origins manifest the host mounts there; <a href="/docs/server/host#origins">Origins and
      CSRF</a> describes it.
    </p>

    <H2 id="prerequisites">Prerequisites</H2>
    <Table
      head={['Requirement', 'Token mode', 'SSH mode']}
      rows={[
        ['Node 22.18 or newer', 'Yes', 'Yes'],
        ['Git, with a named branch checked out', 'Yes', 'Yes'],
        ['A Podman installation that can build and save images', 'Yes', 'Yes'],
        ['An SSH client and a POSIX shell', 'No', 'Yes'],
      ]}
    />
    <p>
      On Windows, run SSH deployments from a Linux environment; the command refuses SSH mode there. Token mode needs
      only Node and Podman.
    </p>

    <H2 id="image">Prepare the image</H2>
    <p>
      <code>kit deploy</code> runs Podman build and save. It does not run <code>kit build</code> or compile the App.
      On a Linux x64 build host, install the engine and compiler as one exact-pinned pair, commit the lockfile from
      that installation, and <a href="/docs/engine/run#seal">seal the production artifact</a>:
    </p>
    <Code lang="sh" code={`pnpm add -D --save-exact ajo-engine@0.1.0 ajo-engine-compiler@0.1.0
pnpm exec kit build --compiler "$PWD/node_modules/.bin/ajo-engine-compiler"`} />
    <p>
      The compiler writes <code>dist/ajo</code>, and the <code>Containerfile</code> must include that artifact and the
      matching engine. A standalone App builds from its own directory. An App inside a workspace builds from the root
      that holds <code>pnpm-workspace.yaml</code>, so its <code>COPY</code> paths are relative to that root.
    </p>
    <p>
      For a standalone App, stage the engine and its ISC and third-party notices, which must accompany a redistributed
      image, under <code>runtime/</code>, and make the artifact readable by the container user. With the pair in
      a <a href="/docs/engine/run#toolchain">separate toolchain directory</a>, copy from its <code>node_modules</code>{' '}
      instead:
    </p>
    <Code lang="sh" code={`mkdir -p runtime/notices/licenses
cp node_modules/ajo-engine/bin/ajo-engine runtime/ajo-engine
cp node_modules/ajo-engine/LICENSE node_modules/ajo-engine/THIRD_PARTY.md runtime/notices/
cp -R node_modules/ajo-engine/licenses/. runtime/notices/licenses/
chmod 755 runtime/ajo-engine
chmod -R a+rX dist/ajo`} />
    <Code lang="text" title="Containerfile" code={`FROM scratch
COPY runtime/ajo-engine /bin/ajo-engine
COPY runtime/notices /usr/share/licenses/ajo-engine
COPY dist/ajo /app
USER 1000:1000
ENV NODE_ENV=production
EXPOSE 8080
ENTRYPOINT ["/bin/ajo-engine"]
CMD ["/app"]`} />
    <p>Every image keeps these conditions:</p>
    <ul>
      <li>
        The engine is mode 755, and <code>chmod -R a+rX</code> only makes App files readable by the container user; do
        not widen write permissions.
      </li>
      <li>
        <code>USER 1000:1000</code> names both halves. A scratch image has no <code>/etc/passwd</code>,
        so <code>USER 1000</code> alone runs with group 0, outside the group the host grants on the App’s log.
      </li>
      <li>The build copies local files only; no image step fetches tools or packages.</li>
      <li>The notices stay under <code>/usr/share/licenses/ajo-engine</code> in any redistributed image.</li>
    </ul>
    <p>An allowlist keeps everything else, credentials included, out of the build context:</p>
    <Code lang="text" title=".containerignore" code={`*
!Containerfile
!runtime/
runtime/*
!runtime/ajo-engine
!runtime/notices/
!runtime/notices/**
!dist/
dist/*
!dist/ajo/
!dist/ajo/**`} />
    <p>Two additions depend on what the App does:</p>
    <ul>
      <li>
        <strong>SQLite on disk.</strong> Declare <code>/ajo/data</code> as a filesystem root and
        add <code>ENV AJO_DATA=/ajo/data DATABASE_PATH=notes.sqlite</code>. The host mounts each App’s own persistent
        data directory at <code>/ajo/data</code>. See <a href="/docs/kit/database#data-on-disk">Data on disk</a>.
      </li>
      <li>
        <strong>Outbound HTTPS</strong>, for example mail delivery. The engine verifies TLS peers, so stage a CA bundle
        the operator has verified as <code>runtime/ca-certificates.crt</code> (mode 644), add it to the allowlist and
        copy it with <code>COPY runtime/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt</code>.
      </li>
    </ul>

    <H2 id="host">Configure the host first</H2>
    <p>
      Token deployment delivers an image. It does not configure the App’s environment, and the token grants no host
      administration.
    </p>
    <ul>
      <li>
        The App needs <code>NODE_ENV=production</code> and an <code>APP_URL</code>. The operator prepares the App URL
        and any secrets in the host’s environment file for the App before its first deployment. Without a
        configured <code>APP_URL</code>, the host uses the App’s generated address. Afterwards, an Owner can replace
        secrets from the administration App; see <a href="/docs/server/host#secrets">App secrets</a>.
      </li>
      <li>
        The App must listen on <code>0.0.0.0:8080</code>. Kit’s defaults for <code>HOST</code> and <code>PORT</code> already
        match.
      </li>
      <li>
        Readiness is a successful response to <code>GET /</code>. When a new version does not answer, the host
        attempts to restore the previous one.
      </li>
      <li>
        The container’s root filesystem is read-only; persistent writes belong under the data root.
      </li>
    </ul>

    <H2 id="token">Deploy with a token</H2>
    <Steps>
      <li>
        <p>
          In the administration App, open Profile, then Tokens, and create a credential for the App. It names one App
          base name, which covers its production, staging and preview targets. Its permission is
          fixed to <code>apps:deploy</code> and it expires after 90 days. The value appears only once.
        </p>
      </li>
      <li>
        <p>Store it in a private file outside the build context, readable only by you:</p>
        <Code lang="sh" code={`chmod 600 /private/notes-deploy-token`} />
      </li>
      <li>
        <p>From a named Git branch, pass the file’s path, not the credential itself:</p>
        <Code lang="sh" code={`pnpm exec kit deploy https://panel.example.com --token /private/notes-deploy-token --name notes`} />
      </li>
    </Steps>
    <p>The command and the host enforce a few rules around the credential:</p>
    <ul>
      <li>
        Before it invokes Podman, the command refuses a token file with group or other access on POSIX systems, and
        a token file inside the build context, including a parent workspace.
      </li>
      <li>
        The destination is the admin’s HTTPS origin, optionally with a port, and nothing else: no path, query,
        fragment or embedded credentials. Certificates are verified and redirects are refused.
      </li>
      <li>
        The token must belong to the selected App and still hold <code>apps:deploy</code>. Token deployment cannot
        replace the administration App, the App serving the host’s own name or an App with privileged host mounts.
      </li>
    </ul>
    <p>
      The client then hashes the archive, reserves an upload, sends ordered 512 KiB chunks and requires the host to
      verify the full digest before it submits the deployment. An archive can be at most 128 MiB. The admin keeps
      one retained upload per account, and an upload expires 15 minutes after it is created.
    </p>
    <p>
      The deployment ID is printed before submission. Success is reported only after the host’s terminal receipt
      confirms it. A version that fails readiness is a failed deployment, even when the rollback that follows
      succeeds.
    </p>

    <H3 id="resume">Resume observation</H3>
    <p>If observation is interrupted, resume it with the same credential, App name and Git branch:</p>
    <Code lang="sh" code={`pnpm exec kit deploy https://panel.example.com --token /private/notes-deploy-token --name notes --resume <id>`} />
    <p>
      <code>--resume</code> observes the existing receipt and never builds, uploads or submits again. After a verified
      terminal result, it can clean up the upload. Observation is bounded to 15 minutes; a timeout means the result
      is unconfirmed, so keep the ID and ask again later.
    </p>
    <Note kind="caution" title="Uncertain outcomes stay uncertain">
      <p>
        If the reservation response itself is lost, its ID is unknown and it cannot be resumed; the client does not
        create another reservation automatically. Before submission, a failed run tries to remove its known upload.
        After submission, an uncertain source is preserved until a verified terminal result. A cleanup error is
        reported separately from the deployment outcome, and an intent that never reached the host may need an
        operator to reconcile it.
      </p>
    </Note>

    <H2 id="targets">Target selection</H2>
    <p>The Git branch chooses the target. The derivation is printed before anything is built.</p>
    <Table
      head={['Git branch', 'Deployment']}
      rows={[
        [<><code>main</code>, <code>master</code>, <code>production</code></>, 'The production App'],
        [<code>staging</code>, <code>{'staging.<app>'}</code>],
        ['Any other named branch', 'A preview whose label derives from a hash of the branch name, so it stays stable as the branch advances'],
      ]}
    />
    <p>
      A detached <code>HEAD</code> is rejected. The host’s port registry gives each App its loopback port; the first
      App, normally the administration App, serves the host’s own name.
    </p>

    <H3 id="names">App names</H3>
    <p>
      The App name defaults to <code>package.json#name</code>, and <code>--name</code> overrides it. A name has at
      most 32 characters, starts with a lowercase letter, ends with a letter or digit, and contains only lowercase
      letters, digits and dashes. Use the base name the token covers. A scoped npm package name needs an explicit{' '}
      <code>--name</code>. The names <code>admin</code> and <code>host</code> are refused in token mode.
    </p>

    <H3 id="previews">Previews</H3>
    <p>
      Previews are private by default. The operator supplies their access link; opening the URL without its grant
      returns 403. Each deployment rotates that grant, so ask for the new link after an update. The deployment token
      and the preview grant serve separate purposes.
    </p>

    <H2 id="recovery">Replacement and recovery</H2>
    <p>
      Every arrival gets a named version. Before replacing a running App, the host records its image ID. If the new
      version does not answer HTTP, the host attempts to restore that image, together with the last environment
      revision proven to run with it, and still reports the deployment as failed. A successful deployment retains
      the newest three named versions.
    </p>
    <ul>
      <li>Rollback restores an image. It never rolls back App data or database migrations.</li>
      <li>A failed rollback is recorded and needs an operator.</li>
      <li>After a confirmed rollback, fix the cause and submit a new deployment.</li>
      <li>SSH and token deployments, lifecycle actions and preview retirement share one deployment lock.</li>
    </ul>

    <H2 id="ssh">SSH mode</H2>
    <p>An operator can deploy with an SSH identity instead of a token. The two credentials are mutually exclusive.</p>
    <Code lang="sh" code={`pnpm exec kit deploy ajo-ops@panel.example.com --key /path/to/ssh-key`} />
    <p>
      The host’s SSH identity must already be trusted; the script never accepts a new host key. No remote image
      registry is involved: the host imports the OCI archive like a token upload, with the same image checks (one
      linux/amd64 image running as <code>USER 1000:1000</code>) and the same 128 MiB bound. The SSH path is the
      operator’s trusted path and keeps the platform capabilities that token deployment lacks. <code>--resume</code>{' '}
      works only with a token.
    </p>

    <H3 id="helper">The direct helper</H3>
    <p>The package ships the SSH transport as <code>deploy.sh</code>, which can also be run by hand:</p>
    <Code lang="sh" code={`sh deploy.sh <archive.oci> <ssh-key> <user@host> <unit> [--ops]`} />
    <p>
      The unit is the App name, or an environment label and the App name joined by a dot, such
      as <code>staging.notes</code>; the host validates it. <code>--ops</code> grants the typed host-operations
      capability and is intended for the administration App. The host refuses it for an environment,
      and <code>kit deploy</code> does not expose it. Give it only to trusted platform applications.
    </p>

    <Cards items={[
      ['/docs/server/host', 'The host', 'Domains, secrets, backups and privileges after deployment.'],
      ['/docs/engine/run', 'Seal and run', 'Install the native pair and seal the artifact.'],
      ['/docs/server', 'Ajo Server', 'What the host includes and its current status.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo-server/blob/main/packages/ajo-kit-server/README.md" />
  </>
)
