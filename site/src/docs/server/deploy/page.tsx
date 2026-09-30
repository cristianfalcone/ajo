import { Cards, Code, H2, Note, Source, Steps } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-server</code> adds <code>kit host</code> and <code>kit deploy</code> to a Kit application.{' '}
      <a href="/docs/start/deploy">Deploy your first App</a> walks from an empty directory to a live App; this page
      covers what comes after it: adding the plugin to an App of your own, the image it builds, branch targets,
      deploying with a token, recovery, and updating or deleting a host. The package README on npm holds every code,
      result field and credential file.
    </p>

    <H2 id="install">Add it to an App</H2>
    <p>
      The starter already lists the plugin. In another App, install it as a development dependency, add the engine pair
      as described in <a href="/docs/engine/run#install">Seal and run</a>, and name the host in{' '}
      <code>package.json</code>, which <code>kit host create</code> also does when it runs in the App:
    </p>
    <Code lang="sh" code={`pnpm add -D ajo-kit-server`} />
    <Code lang="json" title="package.json" code={`{ "name": "blog", "kit": { "host": "apps.example.com" } }`} />
    <p>
      The App’s name is <code>package.json#name</code> without its npm scope. No other configuration is needed: Kit
      discovers the plugin among the installed packages. The plugin’s own{' '}
      <a href="/docs/kit/build#plugins">engine metadata</a> adds the <code>/ajo/origin</code> root to the App’s
      descriptor and declares the optional <code>AJO_ORIGINS_FILE</code> variable, so the build includes Kit’s reader
      for the origins manifest the host mounts there; <a href="/docs/server/host#origins">Origins and CSRF</a>{' '}
      describes it.
    </p>

    <H2 id="image">The App image</H2>
    <p>
      <code>kit deploy</code> runs <code>kit build</code>, which seals the App into <code>dist/ajo</code>, and then
      writes the image itself, with no Podman or Containerfile. It is a <code>FROM scratch</code> image of one layer
      with the engine at <code>/bin/ajo-engine</code>, its ISC license and third-party notices
      under <code>/usr/share/licenses/ajo-engine</code>, the artifact at <code>/app</code>, an empty directory for each
      filesystem root the artifact declares, and, when the App declares network access, a CA store for outbound TLS.
      It runs as <code>USER 1000:1000</code>, and the same input gives the same bytes.
    </p>
    <ul>
      <li>
        The App listens on <code>0.0.0.0:8080</code>, which Kit’s defaults already do, and answers <code>GET /</code>{' '}
        to be considered ready.
      </li>
      <li>The host imports one <code>linux/amd64</code> image of at most 128 MiB.</li>
      <li>
        The container’s root filesystem is read-only; persistent writes belong under <code>/ajo/data</code>, the App’s
        own data directory.
      </li>
      <li>
        The host sets <code>APP_URL</code> to the App’s generated address and generates <code>APP_SECRET</code>. When
        the host lacks a name the App requires, the deploy stops with <code>env_missing</code> before anything is
        replaced; set it in the App’s <a href="/docs/server/host#secrets">Secrets</a>, also before the first deploy.
      </li>
    </ul>

    <H2 id="targets">Targets</H2>
    <p>
      The Git branch chooses the target, and the command prints it before anything is built: <code>main</code>,{' '}
      <code>master</code> or <code>production</code> deploy the production App at <code>{'https://<app>.<host>'}</code>,{' '}
      <code>staging</code> deploys <code>{'staging.<app>'}</code>, and any other branch a private preview. A detached
      HEAD is refused. A preview answers 403 without its access link, which the host operator gives out and each
      deployment rotates. The host’s own name always serves the administration App.
    </p>

    <H2 id="token">Deploy with a token</H2>
    <p>
      <code>kit host create</code> records the host’s SSH access, so the machine that created the host deploys over SSH.
      Another machine, such as a teammate’s or a CI runner, deploys with an App token instead:
    </p>
    <Steps>
      <li>
        <p>
          In the administration App, open Profile, then Tokens, and create a token for the App. It names one App base
          name, which covers its production, staging and preview targets, holds only <code>apps:deploy</code> and
          expires after 90 days. The value appears only once.
        </p>
      </li>
      <li>
        <p>Save it as the only line of a private file in the host’s directory, outside the project:</p>
        <Code lang="sh" code={`(umask 077; mkdir -p ~/.config/ajo/hosts/apps.example.com/tokens)
(umask 077; cat > ~/.config/ajo/hosts/apps.example.com/tokens/blog)`} />
      </li>
      <li>
        <p>
          Run <code>pnpm kit deploy</code>. With no SSH access recorded for the host, it sends the token over verified
          HTTPS to the administration App at <code>{'https://<host>'}</code>, and nowhere else.
        </p>
      </li>
    </Steps>
    <p>
      The client uploads the image in verified chunks and prints the deployment ID before it submits. Success is
      reported only after the host confirms it; a version that fails readiness is a failed deployment, even when the
      rollback that follows succeeds. A token cannot deploy the administration App or an App with privileged host
      mounts, and it refuses the names <code>admin</code> and <code>host</code>. It never changes the App’s secrets or
      grants host administration.
    </p>
    <p>If observation is interrupted, resume it from the same App and Git branch, with the same token:</p>
    <Code lang="sh" code={`pnpm kit deploy --resume <id>`} />
    <Note kind="caution" title="Uncertain outcomes stay uncertain">
      <p>
        <code>--resume</code> works only with a token. It observes the existing receipt and never builds, uploads or
        submits again. A timeout means the result is unconfirmed, not failed: keep the
        ID and ask again later. An intent that never reached the host may need an operator to reconcile it.
      </p>
    </Note>
    <p>
      Over SSH, <code>kit deploy</code> connects as <code>ajo-ops</code> with the recorded identity and trusts only the
      host key that <code>kit host create</code> checked over HTTPS; an unknown or changed key stops it
      with <code>host_key_untrusted</code>. The SSH path is the operator’s trusted path: its helper script can also grant
      the typed host-operations capability meant for the administration App, which <code>kit deploy</code> never does.
    </p>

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

    <H2 id="hosts">Update or delete a host</H2>
    <Code lang="sh" code={`pnpm kit host update`} />
    <p>
      Run in the App, it installs the latest release’s administration App on the host in <code>kit.host</code>, over
      the recorded SSH access, when that admin is newer than the installed one and the host provides the contract it
      requires. It never installs an older admin (it answers <code>admin_is_current</code>) and never replaces the
      HostImage: when the latest admin needs a newer host, it stops with <code>admin_needs_newer_host</code>, and a host
      moves to a newer image only by being created again.
    </p>
    <Code lang="sh" code={`pnpm kit host delete apps.example.com`} />
    <p>
      The name is the confirmation. It removes a host that <code>kit host create</code> made, with every App on it and
      their data: a local host’s QEMU process and disk, or a DigitalOcean host’s Droplet, SSH key and, when{' '}
      <code>kit host create</code> could not delete it and no host still being created uses it, image. A failure keeps
      the host’s directory, so running it again finishes the job.
    </p>

    <Cards items={[
      ['/docs/start/deploy', 'Deploy your first App', 'Create a host and deploy the starter to it.'],
      ['/docs/server/host', 'The host', 'Domains, secrets, backups and privileges after deployment.'],
      ['/docs/server', 'Ajo Server', 'What the host includes and its current status.'],
    ]} />

    <Source href="https://www.npmjs.com/package/ajo-kit-server" />
  </>
)
