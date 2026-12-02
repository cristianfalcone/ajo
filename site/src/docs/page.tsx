import { Art } from '../components/art'
import { packages, technologies } from '../platform'
import { Cards, H2, Note, Table } from './ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="mascot-book" alt="Ajo, the mark as a character, reading an open storybook." />
    </figure>

    <p>
      Most web stacks make you stitch together a UI library, a framework, a heavy Node runtime, and a hosted platform
      that bills you per app. Ajo takes a simpler path: four small, honest pieces built to work together, from your
      first component all the way to a server you control.
    </p>
    <p>
      You never have to adopt everything at once. Drop Ajo into a single page for a 4.2 KB browser UI, build a
      full-stack SQLite app with Kit, or ship dozens of tiny apps onto one cheap Linux VPS with Engine and Server.
    </p>

    <H2 id="layers">The four layers, at a glance</H2>
    <p>
      Each layer does one job well and keeps a clean border around it. Node runs your local dev server, builds, and
      tests; in production, Kit apps run on Ajo Engine instead.
    </p>
    <Table
      head={['Layer', 'What it does', 'Packages']}
      rows={technologies.map(tech => [
        <a href={tech.docs}>{tech.name}</a>,
        tech.line,
        tech.packages.map((name, index) => [index > 0 && ', ', <code key={name}>{name}</code>]),
      ])}
    />

    <H2 id="agents">Friendly to humans and AI agents</H2>
    <p>
      Every guide here starts with the big picture and working examples before diving into details. If you work with
      coding agents, Ajo ships machine-friendly context right alongside the human docs:
    </p>
    <ul>
      <li>
        <strong>Site index:</strong> point an agent at{' '}
        <a href="/llms.txt" target="_blank" rel="noopener"><code>/llms.txt</code></a> for the documentation map, or{' '}
        <a href="/llms-full.txt" target="_blank" rel="noopener"><code>/llms-full.txt</code></a> for every page in one
        Markdown file.
      </li>
      <li>
        <strong>Component rules:</strong> every project with <code>ajo</code> includes{' '}
        <code>node_modules/ajo/LLMs.md</code> so agents write idiomatic Ajo TSX instead of React.
      </li>
      <li>
        <strong>Predictable CLI:</strong> host and deploy commands support <code>--json</code> with stable error codes
        and clear next steps.
      </li>
    </ul>

    <H2 id="status">Where things stand</H2>
    <p>
      Ajo is in early releases. We prefer telling you what is solid and what is still rough rather than hiding limits
      in fine print.
    </p>
    <Table
      head={['Package', 'Version', 'Status']}
      rows={technologies.map(tech => {
        const main = packages.find(item => item.name === tech.packages[0])!
        return [<code>{main.name}</code>, main.version, tech.status]
      })}
    />
    <Note kind="caution" title="Before trusting it with real data">
      <p>
        Automated host replacement is not available yet. Before putting important data on an Ajo Server host, pick an
        off-host backup destination and rehearse a restore.
      </p>
    </Note>

    <H2 id="reading">Pick your starting point</H2>
    <p>
      The fastest way to understand Ajo is to run the official starter and poke at it. After that, jump straight to
      whichever layer you need.
    </p>
    <Cards items={[
      ['/docs/start', 'Quick start', 'Spin up a working app with auth, SQLite, and live updates in one minute.'],
      ['/docs/start/deploy', 'Deploy your first App', 'Ship your starter app over HTTPS to a local VM or DigitalOcean.'],
      ['/docs/ajo', 'Meet Ajo', 'See how generator components replace hooks with plain variables.'],
      ['/docs/kit', 'How Kit works', 'Learn the four special files behind file routes, loaders, and live data.'],
    ]} />
  </>
)
