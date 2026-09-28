import { Art } from '../components/art'
import { packages, technologies } from '../platform'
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
      rows={technologies.map(tech => [
        <a href={tech.docs}>{tech.name}</a>,
        tech.line,
        tech.packages.map((name, index) => [index > 0 && ', ', <code key={name}>{name}</code>]),
      ])}
    />
    <p>
      The layers are designed to fit together, but each boundary is explicit. Node runs development, builds and
      tests; in production a Kit application runs only on Ajo Engine. Ajo Server deploys what the engine runs.
    </p>

    <H2 id="status">Where things stand</H2>
    <p>These are early releases. The documentation describes what exists today, including its limits.</p>
    <Table
      head={['Package', 'Version', 'Status']}
      rows={technologies.map(tech => {
        const main = packages.find(item => item.name === tech.packages[0])!
        return [<code>{main.name}</code>, main.version, tech.status]
      })}
    />
    <Note kind="caution" title="Production">
      <p>
        There is no supported release service for Ajo Server, and automated host replacement is not available yet.
        Before relying on an App’s data, choose a backup destination and rehearse a restore.
      </p>
    </Note>

    <H2 id="reading">How to read these docs</H2>
    <p>
      Start with the <a href="/docs/start">quick start</a> to create a working App from the official starter. Each
      layer then has its own section, from first steps to a complete reference. The packages section covers
      authentication, mail and the component libraries. Every page after the quick start ends by naming the
      repository documents it is based on.
    </p>
    <Cards items={[
      ['/docs/start', 'Quick start', 'Create an App with pnpm create ajo and run it.'],
      ['/docs/ajo/components', 'Components', 'Learn how stateless and stateful components work.'],
      ['/docs/kit/routing', 'Routing', 'See how files become routes, layouts and data.'],
      ['/docs/engine', 'Ajo Engine', 'Understand what runs your application in production.'],
    ]} />
  </>
)
