import { Art } from '../components/art'
import { Cards, H2, Note, Table } from './ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="mascot-book" alt="Ajo, the mark as a character, reading an open storybook." />
    </figure>

    <p>
      Ajo began as a small library for building interfaces with JSX and JavaScript generators. Around it grew a
      platform that can take an application from its first component to a server you control. Each piece is a
      separate package: use Ajo alone in any page, or follow the whole path.
    </p>

    <H2 id="layers">Four layers</H2>
    <Table
      head={['Layer', 'What it does', 'Packages']}
      rows={[
        [<a href="/docs/ajo">Ajo</a>, 'Renders components. Stateful components are generators; this.next() renders them again.', <code>ajo</code>],
        [<a href="/docs/kit">Ajo Kit</a>, 'Turns components into an application: file routes, server loaders and actions, SQLite, live updates.', <code>ajo-kit</code>],
        [<a href="/docs/engine">Ajo Engine</a>, 'Runs a Kit application as sealed, precompiled bytecode with declared capabilities.', <code>ajo-engine</code>],
        [<a href="/docs/server">Ajo Server</a>, 'Hosts Apps in rootless containers on an Alpine Linux image, with an administration App.', <code>ajo-kit-server</code>],
      ]}
    />
    <p>
      The layers are designed to fit together, but each boundary is explicit. Node runs development, builds and
      tests; in production a Kit application runs only on Ajo Engine. Ajo Server deploys what the engine runs.
    </p>

    <H2 id="status">Where things stand</H2>
    <p>These are early releases. The documentation describes what exists today, including its limits.</p>
    <Table
      head={['Package', 'Version', 'Status']}
      rows={[
        [<code>ajo</code>, '0.1.35', 'Published UI library.'],
        [<code>ajo-kit</code>, '0.3.2', 'Pre-1.0. The API is still being refined.'],
        [<code>ajo-engine</code>, '0.1.0', 'Pre-release. Verified on Linux x64 (Alpine musl, Freedesktop glibc).'],
        [<code>ajo-kit-server</code>, '0.1.1', 'Experimental host tooling. DigitalOcean is the current image target.'],
      ]}
    />
    <Note kind="caution" title="Production">
      <p>
        There is no supported release service for Ajo Server, and automated host replacement is not available yet.
        Before relying on an App’s data, choose a backup destination and rehearse a restore.
      </p>
    </Note>

    <H2 id="reading">How to read these docs</H2>
    <p>
      Start with the <a href="/docs/start">quick start</a> to build a page that renders server data. Each layer then has
      its own section, from first steps to a complete reference. The packages section covers authentication, mail
      and the component libraries. Every page links to the repository document it is based on.
    </p>
    <Cards items={[
      ['/docs/start', 'Quick start', 'Create a Kit application and render your first route.'],
      ['/docs/ajo/components', 'Components', 'Learn how stateless and stateful components work.'],
      ['/docs/kit/routing', 'Routing', 'See how files become routes, layouts and data.'],
      ['/docs/engine', 'Ajo Engine', 'Understand what runs your application in production.'],
    ]} />
  </>
)
