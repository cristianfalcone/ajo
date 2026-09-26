import { Art } from '../../components/art'
import { Cards, Code, H2, H3, Note, Source, Steps, Table } from '../ui'

export default () => (
  <>
    <figure class="doc-figure">
      <Art name="engine" alt="A brass clockwork mechanism sealing a scroll inside a glass bottle on the shore." />
    </figure>

    <p>
      Ajo Engine runs an Ajo Kit application in production as a small, isolated Linux process. It is built on
      QuickJS-NG and executes one thing: a sealed artifact of precompiled bytecode whose manifest declares what the
      application may touch. Kit owns the application framework and Ajo Server owns deployment and containers; the
      engine owns execution and the native capabilities underneath.
    </p>

    <H2 id="packages">Two programs, one release</H2>
    <p>The engine ships as two native npm packages built from the same source tree.</p>
    <Table
      head={['Package', 'Runs on', 'What it does']}
      rows={[
        [
          <code>ajo-engine</code>,
          'The production host or container',
          'The runtime: a parserless QuickJS-NG core, an epoll reactor and the narrow capability surface Kit applications need.',
        ],
        [
          <code>ajo-engine-compiler</code>,
          'The build host',
          'The toolchain: compiles a Kit build into a sealed bytecode artifact that the runtime loads.',
        ],
      ]}
    />
    <p>
      Both are static PIE executables linked with musl. They have no installation scripts, downloaders or runtime npm
      dependencies, and the installed binary runs without Node. Always use the same version of both packages: the
      runtime only loads bytecode written for its own engine pin, described <a href="#pin">below</a>.
    </p>
    <Note>
      <p>
        The bare name <code>ajo</code> belongs to the UI library. The engine binaries are
        named <code>ajo-engine</code> and <code>ajo-engine-compiler</code>.
      </p>
    </Note>

    <H2 id="not">What it is not</H2>
    <p>
      The engine is deliberately narrow. It exists to run Kit applications, and it gives up generality to keep the
      production process small and its authority explicit.
    </p>
    <ul>
      <li>
        <strong>Not a Node replacement.</strong> It does not emulate Node, and general Node compatibility is not
        planned. Node remains the development, build and test host; it is not an alternative production runtime.
      </li>
      <li>
        <strong>No source evaluation.</strong> The production binary has no JavaScript parser, no <code>eval</code>,
        no REPL. It executes sealed bytecode, never JavaScript or TypeScript source.
      </li>
      <li>
        <strong>No Node module loader and no native add-ons.</strong> Modules come only from the artifact and from
        the engine’s own <code>runtime:*</code> modules. Kit’s build rejects Node builtins before anything is
        compiled.
      </li>
      <li>
        <strong>Not a browser.</strong> Web-style globals such as <code>fetch</code>, <code>URL</code> and{' '}
        <code>Intl</code> are a deliberate subset, not browser or Node parity.
      </li>
    </ul>

    <H2 id="flow">From source to a running app</H2>
    <Steps>
      <li>
        <p>
          Kit builds the server modules, the client assets and a compiler descriptor into <code>.ajo/</code>. Node
          hosts this step only.
        </p>
      </li>
      <li>
        <p>
          <code>ajo-engine-compiler</code> validates the declared module graph, compiles it with QuickJS-NG and
          writes a <a href="/docs/engine/artifact">sealed artifact</a>.
        </p>
      </li>
      <li>
        <p>
          <code>ajo-engine</code> validates the artifact and its pin, installs its native modules and precompiled
          prelude, then evaluates the entry module.
        </p>
      </li>
      <li>
        <p>
          The reactor dispatches I/O, timers and worker completions and drains JavaScript jobs. JavaScript stays on
          a single thread.
        </p>
      </li>
    </Steps>
    <p>For a notes application, the whole path is two commands on a verified Linux host:</p>
    <Code lang="sh" code={`pnpm exec kit build --compiler /path/to/ajo-engine-compiler
NODE_ENV=production APP_URL=http://localhost:8080 /path/to/ajo-engine dist/ajo`} />
    <p>
      <a href="/docs/engine/run">Seal and run</a> covers installation, environment and data in detail.
    </p>

    <H2 id="capabilities">What an application can use</H2>
    <p>
      The runtime provides a small set of native capabilities, each exposed as a <code>runtime:*</code> module that
      an artifact must declare before it can import it.
    </p>
    <Table
      head={['Area', 'Provided by the engine']}
      rows={[
        ['HTTP', 'An HTTP/1.1 server with bounded bodies and connection budgets, server-sent events and static files.'],
        ['Outbound requests', 'A bounded HTTP(S) client with TLS verification, used by the global fetch; only global destinations.'],
        ['SQLite', 'Connections, prepared statements and consistent online backup.'],
        ['Cryptography', 'SHA-256, HMAC, Argon2id, Ed25519 signatures and age file encryption.'],
        ['Filesystem', 'Operations confined to the roots the artifact declares.'],
        ['IPC', 'Atomic writes to exact, declared FIFOs. There is no process execution.'],
      ]}
    />
    <p>
      Kit applications normally reach these through Kit itself rather than importing them.
      The <a href="/docs/engine/runtime">runtime surface</a> lists every module, export and limit.
    </p>

    <H2 id="platforms">Verified platforms</H2>
    <p>
      The packages declare Linux and x64 in their npm metadata. These are the environments where both executables
      have been verified:
    </p>
    <Table
      head={['Environment', 'C library', 'Status']}
      rows={[
        ['Linux x64, Alpine 3.24.1', 'musl 1.2.6', 'Verified'],
        ['Linux x64, Freedesktop 25.08 runtime', 'glibc 2.42', 'Verified'],
        ['macOS', '', 'No support claimed'],
        ['Windows', '', 'No support claimed'],
        ['ARM, on any system', '', 'No support claimed'],
      ]}
    />
    <p>
      No support is claimed for an untested minimum Linux kernel either. Because the binaries are static, no libc
      package is needed on the host. npm rejects installation on unsupported hosts. pnpm’s default configuration can
      install an incompatible package; set <code>engine-strict=true</code> to make it refuse. A package manager may
      add its own command shim, but the packaged executable has no Node or shell dependency.
    </p>

    <H2 id="status">Pre-release status</H2>
    <p>
      <code>ajo-engine</code> and <code>ajo-engine-compiler</code> 0.1.0 are pre-release. What exists today: the
      parserless runtime and matching compiler, the precompiled prelude, sealed artifacts with capability and
      feature evidence, the native HTTP, fetch, filesystem, IPC, SQLite and crypto modules, Kit integration, and the
      Ajo Server administration and backup workloads, which run only on the engine.
    </p>
    <p>
      Changes to the artifact format or to the runtime modules still require coordinated compiler and runtime pins
      and updates to their consumers. Open items, such as sanitizer findings in shutdown paths and a
      provenance contract for releases, are tracked in the
      public <a href="https://github.com/cristianfalcone/ajo-js/blob/main/docs/roadmap.md">roadmap</a>.
    </p>

    <H3 id="pin">The engine pin</H3>
    <p>
      Bytecode is specific to one QuickJS-NG build. Each artifact records the exact engine pin it was compiled for,
      for example <code>quickjs-ng-0.16.1-bc27</code>, and the runtime refuses to start an artifact with any other
      pin. The <code>PIN</code> file in each package names it.
    </p>
    <ul>
      <li>
        A new upstream tag, a bytecode-affecting configuration change, or a module or export added to, removed from
        or renamed in the runtime surface requires a new pin.
      </li>
      <li>Fixes within an existing surface do not automatically change the pin.</li>
      <li>A pin change requires resealing every artifact. The pin does not uniquely identify a compiled binary.</li>
    </ul>
    <p>
      Each package also carries <code>SHA256SUMS</code> and <code>PROVENANCE.json</code>, which identify its contents
      and recorded build inputs. These local records do not authenticate a publisher or prove reproducible builds.
      Ajo-authored code is ISC licensed; linked third-party code keeps the licenses and notices listed
      in <code>THIRD_PARTY.md</code> and <code>licenses/</code>.
    </p>

    <Cards items={[
      ['/docs/engine/run', 'Seal and run', 'Install the native pair, seal a Kit build and start it.'],
      ['/docs/engine/artifact', 'The artifact', 'What a sealed directory contains and why loading fails closed.'],
      ['/docs/engine/runtime', 'Runtime surface', 'The runtime modules, the web globals and their limits.'],
      ['/docs/engine/security', 'Security model', 'What the engine enforces and what it leaves to the host.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo-js/blob/main/docs/architecture.md',
      'https://github.com/cristianfalcone/ajo-js/blob/main/README.md',
    ]} />
  </>
)
