import { Cards, Code, H2, Note, Source, Steps } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-server</code> adds <code>kit deploy</code> to a Kit application. The command builds the App’s{' '}
      <code>Containerfile</code> with Podman, saves an OCI archive and hands it to an Ajo Server host, either through
      the administration App’s HTTPS API with an App-scoped token or over SSH. Both paths end in the same host
      deployment supervisor. This page follows a notes App from installation to a confirmed deployment; the package
      README on npm holds every flag, requirement and rule.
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
      Run these from the App root. No configuration is needed: Kit discovers the plugin among the installed packages.
      Deploying needs Node 22.18 or newer, Git with a named branch checked out and a Podman installation that can
      build and save images; SSH mode also needs an SSH client and a POSIX shell.
    </p>
    <p>
      The plugin’s own <a href="/docs/kit/build#plugins">engine metadata</a> adds the <code>/ajo/origin</code> root to
      the App’s descriptor and declares the optional <code>AJO_ORIGINS_FILE</code> variable, so the build includes
      Kit’s reader for the origins manifest the host mounts there; <a href="/docs/server/host#origins">Origins and
      CSRF</a> describes it.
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
      matching engine. For a standalone App, stage the engine and its ISC and third-party notices, which must accompany
      a redistributed image, under <code>runtime/</code>, and make the artifact readable by the container user. With the
      pair in a <a href="/docs/engine/run#toolchain">separate toolchain directory</a>, copy from its{' '}
      <code>node_modules</code> instead:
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
    <p>
      <code>USER 1000:1000</code> names both halves: a scratch image has no <code>/etc/passwd</code>,
      so <code>USER 1000</code> alone runs with group 0, outside the group the host grants on the App’s log. The build
      copies local files only, and an allowlist keeps everything else, credentials included, out of the build context:
    </p>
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
        The operator prepares the App’s <code>APP_URL</code> and secrets in the host’s environment file for the App
        before its first deployment. Afterwards, an Owner can replace secrets from the administration App; see{' '}
        <a href="/docs/server/host#secrets">App secrets</a>.
      </li>
      <li>
        The App must listen on <code>0.0.0.0:8080</code>, which Kit’s defaults already do, and answer{' '}
        <code>GET /</code> to be considered ready.
      </li>
      <li>The container’s root filesystem is read-only; persistent writes belong under the data root.</li>
    </ul>

    <H2 id="token">Deploy with a token</H2>
    <Steps>
      <li>
        <p>
          In the administration App, open Profile, then Tokens, and create a credential for the App. It names one App
          base name, which covers its production, staging and preview targets, holds only <code>apps:deploy</code> and
          expires after 90 days. The value appears only once.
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
    <p>
      The Git branch chooses the target, and the derivation is printed before anything is built: <code>main</code>,{' '}
      <code>master</code> or <code>production</code> deploy the production App, <code>staging</code> deploys{' '}
      <code>{'staging.<app>'}</code>, and any other branch a private preview. The client uploads the archive in
      verified chunks and prints the deployment ID before it submits. Success is reported only after the host confirms
      it; a version that fails readiness is a failed deployment, even when the rollback that follows succeeds. Token
      mode refuses the administration App, the App that serves the host’s own name and the names <code>admin</code>{' '}
      and <code>host</code>.
    </p>
    <p>If observation is interrupted, resume it with the same credential, App name and Git branch:</p>
    <Code lang="sh" code={`pnpm exec kit deploy https://panel.example.com --token /private/notes-deploy-token --name notes --resume <id>`} />
    <Note kind="caution" title="Uncertain outcomes stay uncertain">
      <p>
        <code>--resume</code> observes the existing receipt and never builds, uploads or submits again. A timeout means
        the result is unconfirmed, not failed: keep the ID and ask again later. An intent that never reached the host may
        need an operator to reconcile it.
      </p>
    </Note>

    <H2 id="recovery">Replacement and recovery</H2>
    <p>
      Every arrival gets a named version. If the new version does not answer HTTP, the host attempts to restore the
      previous image, together with the last environment revision proven to run with it, and still reports the
      deployment as failed.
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
      The host’s SSH identity must already be trusted; the command never accepts a new host key. The host imports the
      archive with the same image checks as a token upload. The SSH path is the operator’s trusted path: its helper
      script can also grant the typed host-operations capability meant for the administration App, which{' '}
      <code>kit deploy</code> never does. Give it only to trusted platform applications. <code>--resume</code> works
      only with a token.
    </p>

    <Cards items={[
      ['/docs/server/host', 'The host', 'Domains, secrets, backups and privileges after deployment.'],
      ['/docs/engine/run', 'Seal and run', 'Install the native pair and seal the artifact.'],
      ['/docs/server', 'Ajo Server', 'What the host includes and its current status.'],
    ]} />

    <Source href="https://www.npmjs.com/package/ajo-kit-server" />
  </>
)
