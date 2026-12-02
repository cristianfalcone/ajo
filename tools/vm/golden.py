#!/usr/bin/env python3
"""The golden-path test (ecosystem.md section 10): from nothing to an Ajo App in production,
on a clean developer VM, against a local host VM, with every step timed and classified.

  golden.py replay MILESTONE [--mode public|candidate] [--vm PREFIX]   run the milestone's command list
  golden.py run MILESTONE [--mode public|candidate] [--vm PREFIX]      the newcomer agent, given the goal only
  golden.py owner MILESTONE [--mode public|candidate] [--vm PREFIX]    claim, secret and token deploy on a local host
  golden.py exec -- COMMAND                                  (in a run) a command on the developer VM
  golden.py read URL                                         (in a run) read a page
  golden.py note failure|gap|exit TEXT                       (in a run) record a finding
  golden.py report RUN                                       write $AJO_STATE/golden/notes/<milestone>.md

Mode public uses the npm registry and the live ajo.dev. Mode candidate packs the packages of
the monorepo's candidate branch into a local Verdaccio, builds the HostImage from server/,
serves its release signed with a throwaway key that the served ajo-kit-server pins, and serves
site/ built from the same commit on the desktop's loopback.
Runs live in ${AJO_STATE:-~/.local/state/ajo}/golden/<run>; exec, read and note find theirs through $GOLDEN_RUN.
Steps are counted as plan-2.md D32 says: terminal, root, browser and DNS steps count; files
written by hand are counted apart; prerequisites (Node, pnpm, Git) are timed separately, and
harness steps (what a provider would have done) are not counted.
"""
import argparse, base64, bz2, fcntl, hashlib, html, http.client, io, ipaddress, json, os, re, shutil, socket, subprocess, sys, tarfile, tempfile, time
import urllib.error, urllib.parse, urllib.request
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VM = Path(__file__).resolve().parent / 'vm.py'
STATE = Path(os.environ.get('AJO_STATE') or Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local' / 'state') / 'ajo').expanduser().resolve()
RUNS = STATE / 'golden'
NOTES = RUNS / 'notes'
# D32's newcomer machine: a dated Ubuntu LTS cloud image, trusted only through its checksum
# list signed by the pinned "UEC Image Automatic Signing Key" (ubuntu.com public-images docs).
IMAGE_URL = 'https://cloud-images.ubuntu.com/releases/resolute/release-20260918/'
IMAGE = 'ubuntu-26.04-server-cloudimg-amd64.img'
IMAGE_KEY = 'D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81'
KEYSERVER = 'https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x' + IMAGE_KEY
# The builder VM (tools/vm/README.md, "A HostImage builder"): the official Alpine cloud image of the release
# server/src/inputs.lock builds on, trusted through its detached signature by the key
# alpinelinux.org/cloud names, and kept in $AJO_STATE/builder.
ALPINE_URL = 'https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/cloud/'
ALPINE = 'alpine-3.24.2-x86_64-cloudinit-r0.qcow2'
ALPINE_KEY = 'F26ADFADBAE702EF7AF637459DA7EF23BFFCDF22'
ALPINE_KEY_URL = 'https://alpinelinux.org/keys/tomalok.asc'
# The host's name and address exist only inside the developer VM (a resolver and NAT there).
HOST, HOST_IP = 'gp.test', '192.0.2.10'
SITE = 'https://ajo.dev'
COUNTED = ('terminal', 'root', 'browser', 'dns')
AGENT_MINUTES = 60
# Candidate mode: monorepo branches in order of preference, and the engine builder
# whose release the engine pair is packed from.
BRANCHES = ('program2', 'main')
# --branch BRANCH: a slice's branch in place of BRANCHES, to replay it before it merges.
PICKED = None
CANDIDATES = RUNS / 'candidate'
BUILDER = Path(os.environ.get('AJO_BUILDER') or Path(os.environ.get('XDG_CACHE_HOME') or Path.home() / '.cache') / 'ajo-builder').expanduser().resolve()
# Candidate HostImages, one per monorepo commit, and the image build's inputs by SHA-256.
IMAGES = RUNS / 'hostimage'
INPUTS = RUNS / 'inputs'


def fail(message):
    sys.exit(f'[ajo] [error] {message}')


def log(message):
    print(f'[ajo] {message}', file=sys.stderr, flush=True)


def now():
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def fetch(url):
    request = urllib.request.Request(url, headers={'User-Agent': 'ajo-golden-path'})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


@contextmanager
def entry(out):
    """Yields a private path to build the cache entry `out` at, and moves it to `out` when the block
    ends without an error. Runs that build the same entry at once each build their own; the first to
    finish wins, and a later one keeps it."""
    out.parent.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(dir=out.parent, prefix=f'.{out.name}.'))
    try:
        yield work / 'part'
        try:
            (work / 'part').rename(out)
        except OSError:
            if not out.exists():
                raise
    finally:
        shutil.rmtree(work)


@contextmanager
def locked(path):
    """Holds `<path>.lock`: runs that install or build inside the same cached checkout take turns."""
    with open(f'{path}.lock', 'w') as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def image():
    """The developer image, downloaded once and checked against the signed list on every run."""
    cache = RUNS / 'cache'
    cache.mkdir(parents=True, exist_ok=True)
    sums = fetch(IMAGE_URL + 'SHA256SUMS')
    with tempfile.TemporaryDirectory() as home:
        (Path(home) / 'sums').write_bytes(sums)
        (Path(home) / 'sums.gpg').write_bytes(fetch(IMAGE_URL + 'SHA256SUMS.gpg'))
        gpg = ['gpg', '--homedir', home, '--batch', '--no-autostart']
        subprocess.run(gpg + ['--quiet', '--import'], input=fetch(KEYSERVER), capture_output=True, check=True)
        status = subprocess.run(gpg + ['--status-fd', '1', '--verify', f'{home}/sums.gpg', f'{home}/sums'],
                                capture_output=True, text=True).stdout
    signed = re.search(r'^\[GNUPG:\] VALIDSIG \S+ (\S+) .* (\S+)$', status, re.M)
    if not signed or signed.group(2) != IMAGE_KEY:
        fail(f'SHA256SUMS in {IMAGE_URL} is not signed by {IMAGE_KEY}')
    listed = re.search(rf'^([0-9a-f]{{64}}) \*{re.escape(IMAGE)}$', sums.decode(), re.M)
    if not listed:
        fail(f'{IMAGE} is not in the signed SHA256SUMS')
    path = cache / IMAGE
    if not path.exists() or sha256(path) != listed.group(1):
        log(f'downloading {IMAGE}')
        with entry(path) as part:
            with urllib.request.urlopen(IMAGE_URL + IMAGE, timeout=60) as src, part.open('wb') as dst:
                shutil.copyfileobj(src, dst, 1 << 20)
            if sha256(part) != listed.group(1):
                fail(f'{IMAGE} does not match the signed SHA256SUMS')
    return path, {'url': IMAGE_URL + IMAGE, 'sha256': listed.group(1), 'signed': signed.group(1)}


def alpine():
    """The builder's image, downloaded once and checked against its published SHA-512 and signature on
    every use."""
    path = STATE / 'builder' / ALPINE
    path.parent.mkdir(parents=True, exist_ok=True)
    digest = fetch(ALPINE_URL + ALPINE + '.sha512').decode().split()[0]

    def sha512(file):
        with file.open('rb') as f:
            return hashlib.file_digest(f, 'sha512').hexdigest()
    if not path.exists() or sha512(path) != digest:
        log(f'downloading {ALPINE}')
        with entry(path) as part:
            with urllib.request.urlopen(ALPINE_URL + ALPINE, timeout=60) as src, part.open('wb') as dst:
                shutil.copyfileobj(src, dst, 1 << 20)
            if sha512(part) != digest:
                fail(f'{ALPINE} does not match its published SHA-512')
    with tempfile.TemporaryDirectory() as home:
        (Path(home) / 'sig').write_bytes(fetch(ALPINE_URL + ALPINE + '.asc'))
        gpg = ['gpg', '--homedir', home, '--batch', '--no-autostart']
        subprocess.run(gpg + ['--quiet', '--import'], input=fetch(ALPINE_KEY_URL), capture_output=True, check=True)
        status = subprocess.run(gpg + ['--status-fd', '1', '--verify', f'{home}/sig', str(path)],
                                capture_output=True, text=True).stdout
    signed = re.search(r'^\[GNUPG:\] VALIDSIG \S+ .* (\S+)$', status, re.M)
    if not signed or signed.group(1) != ALPINE_KEY:
        fail(f'{path} is not signed by {ALPINE_KEY}')
    return path


def vm(*args, **kwargs):
    return subprocess.run([sys.executable, str(VM), *map(str, args)], **kwargs)


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def shell(name, script, timeout):
    """Runs a bash script on the VM with no stdin, in the directory the previous step left."""
    wrapped = ('cd "$(cat ~/.golden-cwd 2>/dev/null || echo ~)" 2>/dev/null || cd\n'
               f'{script}\nstatus=$?\npwd > ~/.golden-cwd\nexit $status\n')
    encoded = base64.b64encode(wrapped.encode()).decode()
    command = f'echo {encoded} | base64 -d > ~/.golden-step && bash ~/.golden-step < /dev/null'
    try:
        done = vm('ssh', name, command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        return done.returncode, done.stdout.decode(errors='replace')
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or b'').decode(errors='replace') + f'\n[timed out after {timeout} s]\n'


# A run directory: run.json, steps.jsonl, reads.jsonl, notes.jsonl and output/<n>.log.

def open_run(milestone, kind, mode, prefix, hostname=HOST):
    name = f'{milestone}-{kind}-{"" if mode == "public" else mode + "-"}{datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")}'
    run = RUNS / name
    (run / 'output').mkdir(parents=True)
    save(run, {'run': name, 'milestone': milestone, 'kind': kind, 'mode': mode, 'started': now(),
               'dev': f'{prefix}-dev', 'host': f'{prefix}-host', 'builder': f'{prefix}-builder', 'hostname': hostname, 'site': SITE})
    return run


def meta(run):
    return json.loads((run / 'run.json').read_text())


def save(run, data):
    (run / 'run.json').write_text(json.dumps(data, indent=1))


def append(run, file, record):
    with (run / file).open('a') as f:
        f.write(json.dumps(record) + '\n')


def lines(run, file):
    path = run / file
    return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []


def current():
    run = os.environ.get('GOLDEN_RUN')
    if not run or not (Path(run) / 'run.json').exists():
        fail('GOLDEN_RUN does not name a run directory; exec, read and note work inside a run')
    return Path(run)


def execute(run, step, timeout=1200):
    """Runs one step on the developer VM and records it; returns (status, output, record)."""
    n = len(lines(run, 'steps.jsonl')) + 1
    started, clock = now(), time.monotonic()
    status, output = shell(meta(run)['dev'], step.get('run', step['say']), timeout)
    # A claim link is an owner credential: it never reaches a recorded output.
    output = re.sub(r'/claim/[A-Za-z0-9_-]+', '/claim/<redacted>', output)
    (run / 'output' / f'{n}.log').write_text(output)
    record = {k: step[k] for k in ('say', 'kind', 'count', 'docs', 'scope', 'expect', 'outcome') if k in step}
    record.update(n=n, started=started, seconds=round(time.monotonic() - clock, 1), status=status)
    if step.get('expect'):
        found = re.search(step['expect'][1], output, re.M)
        record['reproduced'] = bool(found)
        record['message'] = found.group(0) if found else last(output)
    elif status:
        record['message'] = last(output)
    # A result line the page shows must begin a line the command printed.
    printed = [line.strip() for line in output.splitlines()]
    unshown = [line for line in step.get('shows', []) if not any(p.startswith(line) for p in printed)]
    if unshown and not status:
        record.update(disagrees=True, message=f'the page shows {unshown[0]!r}, the command printed otherwise')
    append(run, 'steps.jsonl', record)
    return status, output, record


def allowed(m, url):
    """The material a newcomer may read: in mode public ajo.dev and the npm packages, in mode
    candidate the served site and the local registry."""
    u = urllib.parse.urlsplit(url)
    if m['mode'] == 'candidate':
        return f'{u.scheme}://{u.netloc}' in (m['site'], m['candidate']['registry'])
    return u.scheme == 'https' and (u.hostname in ('ajo.dev', 'registry.npmjs.org')
                                    or u.hostname == 'www.npmjs.com' and u.path.startswith('/package/'))


def last(output):
    # kit prints its next step after a failure's message: the message is the line before.
    return ([line for line in output.strip().splitlines() if not line.startswith('next: ')] or [''])[-1]


class Refused(OSError):
    pass


# The run's own loopback services (candidate mode): the only non-global addresses a read reaches.
SERVED = set()


def connect_global(address, timeout, source_address=None):
    """Connects only when every address the name resolves to is global, so a read never reaches
    the desktop's loopback, private or link-local services, on the first hop or on a redirect."""
    host, port = address
    found = [info[4][0] for info in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)]
    local = sorted({a for a in found if not ipaddress.ip_address(a).is_global and (a, port) not in SERVED})
    if local:
        raise Refused(f'{host} resolves to {", ".join(local)}, not a global address')
    error = None
    for a in found:  # the checked addresses themselves: no second lookup to race
        try:
            return socket.create_connection((a, port), timeout, source_address)
        except OSError as e:
            error = e
    raise error


class Global:
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._create_connection = connect_global


class GlobalHTTP(Global, http.client.HTTPConnection):
    pass


class GlobalHTTPS(Global, http.client.HTTPSConnection):
    pass


class GlobalHTTPHandler(urllib.request.HTTPHandler):
    def http_open(self, request):
        return self.do_open(GlobalHTTP, request)


class GlobalHTTPSHandler(urllib.request.HTTPSHandler):
    def https_open(self, request):
        return self.do_open(GlobalHTTPS, request, context=self._context)


# http and https only (a redirect to ftp: fails), and no proxy from the environment.
READER = urllib.request.OpenerDirector()
for handler in (GlobalHTTPHandler(), GlobalHTTPSHandler(), urllib.request.HTTPRedirectHandler(),
                urllib.request.HTTPDefaultErrorHandler(), urllib.request.HTTPErrorProcessor(), urllib.request.UnknownHandler()):
    READER.add_handler(handler)


def read_page(run, url, raw=False):
    """A page as text, or with `raw` its body as served."""
    if not url.startswith(('https://', 'http://')):
        fail('read takes an http or https URL')
    started, refused, m = now(), None, meta(run)
    if m['mode'] == 'candidate':
        SERVED.update(('127.0.0.1', urllib.parse.urlsplit(u).port) for u in (m['site'], m['candidate']['registry']))
    try:
        request = urllib.request.Request(url, headers={'User-Agent': 'ajo-golden-path'})
        with READER.open(request, timeout=60) as response:
            status, body, kind = response.status, response.read(), response.headers.get_content_type()
    except urllib.error.HTTPError as e:
        status, body, kind = e.code, e.read(), e.headers.get_content_type()
    except (urllib.error.URLError, OSError) as e:
        if isinstance(getattr(e, 'reason', None), Refused):
            refused = str(e.reason)
        status, body, kind = 0, str(e).encode(), 'text/plain'
    admitted = allowed(m, url)
    append(run, 'reads.jsonl', {'url': url, 'status': status, 'allowed': admitted, 'started': started,
                                **({'refused': refused} if refused else {})})
    if refused or not admitted:
        text = f'read {url}' + (f' (refused: {refused})' if refused else '')
        append(run, 'notes.jsonl', {'kind': 'exit', 'text': text, 'at': started, 'by': 'harness'})
    text = body.decode(errors='replace')
    if kind == 'text/html' and not raw:
        text = re.sub(r'<(script|style|svg)\b.*?</\1>', '', text, flags=re.S | re.I)
        text = re.sub(r'<pre\b[^>]*>(.*?)</pre>', lambda m: '\n```\n' + re.sub(r'<[^>]+>', '', m.group(1)) + '\n```\n',
                      text, flags=re.S | re.I)
        text = re.sub(r'<a\b[^>]*href="([^"]+)"[^>]*>(.*?)</a>', r'\2 [\1]', text, flags=re.S | re.I)
        text = re.sub(r'<(br|/p|/h\d|/li|/tr|/div)\b[^>]*>', '\n', text, flags=re.I)
        text = html.unescape(re.sub(r'<[^>]+>', '', text))
        text = re.sub(r'\n[ \t]*\n+', '\n\n', re.sub(r'[ \t]+', ' ', text))
    return status, text


# Candidate mode: what a newcomer would get once the program branches are published. Every
# checkout is a shared clone of a named commit under state/golden/candidate, so no working tree
# of the sibling repositories is read or touched, and what it packs or builds is kept per commit.

SERVICES = []


def git(repo, *args):
    return subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True)


def checkout():
    """A clone of the monorepo branch named by --branch, or else its first existing branch in
    BRANCHES, at that branch's commit."""
    branches = (PICKED,) if PICKED else BRANCHES
    for branch in branches:
        found = git(ROOT, 'rev-parse', '--verify', '-q', f'refs/heads/{branch}^{{commit}}')
        if found.returncode == 0:
            break
    else:
        fail(f'monorepo has none of the branches {", ".join(branches)}')
    commit = found.stdout.strip()
    path = CANDIDATES / f'ajo-{commit[:12]}'
    if not path.exists():
        with entry(path) as part:
            if (git(ROOT, 'clone', '--quiet', '--shared', '--no-checkout', str(ROOT), str(part)).returncode
                    or git(part, 'checkout', '--quiet', '--detach', commit).returncode):
                fail(f'cannot check out monorepo {commit}')
    return path, {'repo': 'ajo', 'branch': branch, 'commit': commit}


def run_in(directory, *command, env=None):
    done = subprocess.run(command, cwd=directory, capture_output=True, text=True, env=env)
    if done.returncode:
        fail(f'{" ".join(command)} failed in {directory}:\n{(done.stdout + done.stderr)[-3000:]}')
    return done.stdout


def engine_release(path, commit):
    """The engine builder's release of the checkout's pin, when a successful run of this commit
    wrote it: the receipt was opened before the release and closed after it."""
    pin = re.search(r'^#define AJO_ENGINE_PIN "([^"]+)"', (path / 'engine' / 'src' / 'artifact.h').read_text(), re.M).group(1)
    release = BUILDER / 'work' / 'dist' / f'ajo-engine-{pin}.tar.gz'
    for receipt in (BUILDER / 'receipts').glob('run.*'):
        if (release.exists() and (receipt / 'status').exists()
                and (receipt / 'source-commit').read_text().strip() == commit
                and (receipt / 'status').read_text().strip() == '0'
                and 'release.sh' in (receipt / 'command.txt').read_text()
                and (receipt / 'command.txt').stat().st_mtime <= release.stat().st_mtime <= (receipt / 'status').stat().st_mtime):
            return release, receipt
    fail(f'no engine builder release of {commit}; build it: cd {path} && sh engine/scripts/builder.sh run {BUILDER} '
         "sh -ec 'sh scripts/build.sh all; sh scripts/check.sh; sh scripts/release.sh' "
         f'(this replaces the builder\'s shared {release.name}, which any branch at pin {pin} packs from)')


def pack(path, source):
    """All public npm packages of the monorepo commit as tarballs, packed once per commit."""
    out = CANDIDATES / f'{path.name}.packs'
    with locked(path):
        if not out.exists():
            with entry(out) as part:
                part.mkdir()
                run_in(path, 'pnpm', 'install', '--frozen-lockfile')
                public = [d for d in sorted((path / 'packages').glob('*'))
                          if d.name not in ('ajo-engine', 'ajo-engine-compiler')
                          and (d / 'package.json').exists()
                          and not json.loads((d / 'package.json').read_text()).get('private')]
                for d in public:
                    run_in(d, 'pnpm', 'pack', '--pack-destination', str(part))
                engine_out = part / 'engine-packs'
                run_in(path, sys.executable, 'engine/scripts/npm.py',
                       *map(str, engine_release(path, source['commit'])), str(engine_out))
                for tarball in sorted(engine_out.glob('*.tgz')):
                    shutil.move(str(tarball), str(part / tarball.name))
                shutil.rmtree(engine_out)
    packages = []
    for tarball in sorted(out.glob('*.tgz')):
        with tarfile.open(tarball) as archive:
            manifest = json.load(archive.extractfile('package/package.json'))
        packages.append({'name': manifest['name'], 'version': manifest['version'], 'file': str(tarball),
                         'sha256': sha256(tarball), 'repo': 'ajo'})
    return packages


# The candidate HostImage and its release (tools/vm/README.md, "A HostImage builder"): server/src/admin.sh
# seals the admin on the desktop from the committed HEAD, and server/src/build.sh builds the image of that
# commit in a builder VM.

def inputs(lock):
    """The image build's inputs that `lock` (server/src/inputs.lock) names, kept by SHA-256 in
    INPUTS; a missing one is fetched from its URL and kept only when its size and SHA-256 match."""
    INPUTS.mkdir(parents=True, exist_ok=True)
    rows = [line.split('\t') for line in lock.splitlines()]
    for name, digest, size, url in rows:
        path = INPUTS / digest
        if path.exists() and sha256(path) == digest:
            continue
        log(f'fetching the image input {name}')
        with entry(path) as part:
            part.write_bytes(fetch(url))
            if part.stat().st_size != int(size) or sha256(part) != digest:
                fail(f'{url} no longer serves the locked {name}: copy it from a retained input cache '
                     f'(tools/vm/README.md, "Input cache") into {INPUTS} as {digest}')
    return [row[1] for row in rows]


# The builder's packages, as tools/vm/README.md lists them, without Node (only the backup harness needs it).
BUILDER_PACKAGES = ('git gnupg qemu-img qemu-system-x86_64 e2fsprogs e2fsprogs-extra sfdisk partx tar bzip2 wget '
                    'shellcheck jq openssl php85 openssh-client openssh-server openssh-keygen cpio util-linux-misc age '
                    'sqlite iproute2 curl')


def build(run, path, source, part):
    """Builds the HostImage release of the monorepo commit `source` and writes it into the new
    directory `part` with the qcow2 of its image."""
    commit = source['commit']
    (part / 'tmp').mkdir(parents=True)
    log(f'sealing the admin of {commit[:12]}')
    (part / 'admin.log').write_text(run_in(part, 'sh', str(path / 'server' / 'src' / 'admin.sh'), env={**os.environ, 'TMPDIR': str(part / 'tmp')}))
    run_in(path, 'git', 'bundle', 'create', '--quiet', str(part / 'ajo.bundle'), 'HEAD')
    with tarfile.open(part / 'inputs.tar', 'w') as archive:
        for digest in inputs((path / 'server' / 'src' / 'inputs.lock').read_text()):
            archive.add(INPUTS / digest, digest)
    with tarfile.open(part / 'admin.tar', 'w') as archive:
        archive.add(part / f'ajo-admin-{commit}', f'ajo-admin-{commit}')

    name, base = meta(run)['builder'], alpine()

    def builder(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE):
        done = vm('ssh', name, command, stdin=stdin, stdout=stdout, stderr=subprocess.PIPE)
        if done.returncode:
            fail(f'the builder failed at {command.splitlines()[0]!r}:\n{done.stderr.decode(errors="replace")[-3000:]}')
        return done.stdout
    log(f'building the HostImage of {commit[:12]} in {name}')
    try:
        if vm('up', name, base, '--nocloud', '--doas', '--net', '--ram', 4096, '--cpus', 4, '--disk', '24G').returncode:
            fail(f'{name} did not boot')
        builder('set -eu\n'
                'printf "%s\\n" https://dl-cdn.alpinelinux.org/alpine/v3.24/main https://dl-cdn.alpinelinux.org/alpine/v3.24/community'
                ' | doas tee /etc/apk/repositories >/dev/null\n'
                f'doas apk update -q\ndoas apk add -q {BUILDER_PACKAGES}\ndoas modprobe nbd max_part=16')
        # The input cache as build.sh requires it: root-owned, the directory 0755 and the objects 0444.
        with (part / 'inputs.tar').open('rb') as f:
            builder('set -eu\ndoas mkdir -m 0755 /var/cache/ajo-inputs\ndoas tar -C /var/cache/ajo-inputs -xf -\n'
                    'doas chown -R root:root /var/cache/ajo-inputs\ndoas chmod 0444 /var/cache/ajo-inputs/*', stdin=f)
        with (part / 'ajo.bundle').open('rb') as f:
            builder(f'set -eu\ncat > ajo.bundle\ngit clone -q --no-checkout ajo.bundle ajo\n'
                    f'git -C ajo checkout -q --detach {commit}', stdin=f)
        with (part / 'admin.tar').open('rb') as f:
            builder('set -eu\nmkdir out\ntar -C out -xf -', stdin=f)
        (part / 'build.log').write_bytes(builder('set -eu\ncd out\ndoas ../ajo/server/src/build.sh 2>&1'))
        tag = builder('cd out && ls -d hostimage-*').decode().strip()
        if not re.fullmatch(r'hostimage-[0-9a-f]{16}', tag):
            fail(f'the builder wrote no single release: {tag!r}')
        with (part / 'release.tar').open('wb') as f:
            builder(f'tar -C out -cf - {tag}', stdout=f)
    finally:
        vm('down', name)
    with tarfile.open(part / 'release.tar') as archive:
        if any(not m.isfile() or m.name.count('/') != 1 or not m.name.startswith(tag + '/') for m in archive.getmembers() if m.name != tag):
            fail('the builder\'s release holds more than its assets')
        archive.extractall(part, filter='data')
    for line in (part / tag / 'checksums.sha256').read_text().splitlines():
        digest, asset = line.split('  ')
        if sha256(part / asset) != digest:
            fail(f'{asset} does not match the release checksums')
    # vm.py boots a qcow2 image; the release ships the raw one.
    raw = part / 'image.raw'
    with bz2.open(part / tag / 'image.raw.bz2') as src, raw.open('wb') as dst:
        shutil.copyfileobj(src, dst, 1 << 20)
    run_in(part, str(STATE / 'tools' / 'bin' / 'qemu-img'), 'convert', '-q', '-f', 'raw', '-O', 'qcow2', str(raw), str(part / 'image.qcow2'))
    for leftover in ('tmp', f'ajo-admin-{commit}', 'image.raw', 'ajo.bundle', 'inputs.tar', 'admin.tar', 'release.tar'):
        target = part / leftover
        shutil.rmtree(target) if target.is_dir() else target.unlink()


def hostimage(run, path, source, packages):
    """The HostImage release of the candidate monorepo commit, built once per commit into IMAGES."""
    out = IMAGES / source['commit'][:12]
    if not out.exists():
        with entry(out) as part:
            build(run, path, source, part)
    release = next(out.glob('hostimage-*'))
    return {'commit': source['commit'], 'admin': [f'{p["name"]}@{p["version"]}' for p in packages],
            'tag': release.name, 'release': release, 'qcow2': out / 'image.qcow2'}


def pin(tarball, out, url, signers):
    """A copy of the ajo-kit-server tarball that pins the release key `signers` and the release URL `url`."""
    pinned = set()
    with tarfile.open(tarball) as src, tarfile.open(out, 'w:gz') as dst:
        for member in src.getmembers():
            data = src.extractfile(member).read() if member.isfile() else None
            if member.name == 'package/allowed_signers':
                data = signers.encode()
                pinned.add(member.name)
            elif member.name == 'package/dist/host/release.js':
                data, found = re.subn(rb"^export const releases = '[^']*';$", f"export const releases = '{url}';".encode(), data, flags=re.M)
                if found == 1:
                    pinned.add(member.name)
            if data is not None:
                member.size = len(data)
            dst.addfile(member, io.BytesIO(data) if data is not None else None)
    if len(pinned) != 2:
        fail(f'{tarball} has no allowed_signers or no single `releases` URL in dist/host/release.js to pin')


def release(run, image, packages):
    """Serves the candidate release over HTTP in the layout of the public channel's URLs, signed with a
    key made for this run and then deleted, and swaps the candidate ajo-kit-server for a tarball that
    pins that key and URL, so kit host verifies the release as it would a published one."""
    port = free_port()
    # The desktop's loopback as the developer VM reaches it.
    url = f'http://169.254.0.2:{port}/releases'
    root = run / 'release'
    served = root / 'releases' / 'download' / image['tag']
    served.mkdir(parents=True)
    for asset in image['release'].iterdir():
        os.link(asset, served / asset.name)
    (root / 'releases' / 'latest').mkdir()
    (root / 'releases' / 'latest' / 'download').symlink_to(Path('..') / 'download' / image['tag'])
    with tempfile.TemporaryDirectory(dir=run) as keys:
        key = Path(keys) / 'release'
        run_in(keys, 'ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-C', 'release@ajo.dev', '-f', str(key))
        run_in(keys, 'ssh-keygen', '-q', '-Y', 'sign', '-f', str(key), '-n', 'ajo-release', str(served / 'checksums.sha256'))
        public = key.with_suffix('.pub').read_text().split()
        fingerprint = run_in(keys, 'ssh-keygen', '-lf', str(key.with_suffix('.pub'))).split()[1]
    signers = f'release@ajo.dev namespaces="ajo-release" {public[0]} {public[1]}\n'
    swapped = []
    for p in packages:
        if p['name'] == 'ajo-kit-server':
            (run / 'pinned').mkdir()
            file = run / 'pinned' / Path(p['file']).name
            pin(Path(p['file']), file, url, signers)
            p = {**p, 'file': str(file), 'sha256': sha256(file)}
        swapped.append(p)
    start([sys.executable, '-m', 'http.server', '--bind', '127.0.0.1', '--directory', str(root), str(port)],
          f'http://127.0.0.1:{port}/releases/latest/download/checksums.sha256', run / 'release.log')
    return port, swapped, {'tag': image['tag'], 'url': url, 'key': fingerprint, 'commit': image['commit'], 'admin': image['admin']}


def start(argv, url, log_path, **kwargs):
    """Starts a service the run stops at teardown and waits until the URL answers."""
    with open(log_path, 'w') as f:
        SERVICES.append(subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, **kwargs))
    for _ in range(120):
        if SERVICES[-1].poll() is not None:
            fail(f'{argv[0]} exited: {Path(log_path).read_text()[-2000:]}')
        try:
            with urllib.request.urlopen(url, timeout=5):
                return
        except OSError:
            time.sleep(0.5)
    fail(f'{url} did not answer after 60 s')


def registry(run, packages, verdaccio):
    """A local Verdaccio: the candidates resolve only from it, every other package proxies npm."""
    port, home = free_port(), run / 'registry'
    home.mkdir()
    url = f'http://127.0.0.1:{port}'
    (home / 'config.yaml').write_text('\n'.join([
        f'storage: {home / "storage"}', 'auth:', '  htpasswd:', f'    file: {home / "htpasswd"}',
        'uplinks:', '  npmjs:', '    url: https://registry.npmjs.org/', 'packages:',
        *(f"  '{p['name']}':\n    access: $all\n    publish: $all" for p in packages),
        "  '**':", '    access: $all', '    proxy: npmjs',
        'log: { type: stdout, format: pretty, level: warn }', f'listen: 127.0.0.1:{port}', '']))
    start(['node', str(verdaccio), '--config', str(home / 'config.yaml')], f'{url}/-/ping', home / 'verdaccio.log', cwd=home)
    for p in packages:
        run_in(home, 'pnpm', 'publish', p['file'], '--registry', f'{url}/', '--no-git-checks')
    return port


def site(run, path, source):
    """The site built from the candidate monorepo commit, sealed and served by its engine pair,
    on the desktop's loopback, in a bwrap root that holds the /ajo/origin its descriptor names."""
    site_dir = path / 'site'
    modules = site_dir / 'node_modules'
    with locked(path):
        if not (site_dir / 'dist' / 'ajo').exists():
            run_in(path, 'pnpm', 'install', '--frozen-lockfile')
            run_in(path, 'pnpm', '--filter', 'ajo-site', 'run', 'build')
    site_source = {**source, 'engine': json.loads((modules / 'ajo-engine' / 'package.json').read_text())['version']}
    port = free_port()
    url = f'http://127.0.0.1:{port}'
    start(['bwrap', '--die-with-parent', '--unshare-all', '--share-net', '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp',
           '--ro-bind', str((modules / 'ajo-engine' / 'bin' / 'ajo-engine').resolve()), '/bin/ajo-engine',
           '--ro-bind', str(site_dir / 'dist' / 'ajo'), '/app', '--dir', '/ajo/origin', '/bin/ajo-engine', '/app'],
          url + '/', run / 'site.log',
          env={'NODE_ENV': 'production', 'HOST': '127.0.0.1', 'PORT': str(port), 'APP_URL': url})
    return url, site_source


def candidate(run, pages=True):
    """Packs the candidates, builds their HostImage, serves its signed release, the packages and,
    unless `pages` is false, the site, and records their sources in the run."""
    m = meta(run)
    path, source = checkout()
    packages = pack(path, source)
    image = hostimage(run, path, source, packages)
    release_port, packages, served = release(run, image, packages)
    verdaccio = path / 'node_modules' / 'verdaccio' / 'bin' / 'verdaccio'
    port = registry(run, packages, verdaccio)
    sources = [source]
    if pages:
        m['site'], site_source = site(run, path, source)
        sources.append(site_source)
    m['candidate'] = {'registry': f'http://127.0.0.1:{port}', 'registry_port': port, 'sources': sources,
                      'packages': [{k: p[k] for k in ('name', 'version', 'sha256', 'repo')} for p in packages],
                      'release': served, 'release_port': release_port, 'host_image': str(image['qcow2'].relative_to(STATE))}
    save(run, m)


# The environment: a host VM standing in for a provider's, a developer VM, and between them
# the host's DNS records and addresses as the developer machine sees them.

def boot(run, host=True, pages=True, ram=3072, disk='12G'):
    """The developer VM and, unless `host` is false, the host VM with its records and forwards; in mode
    candidate, the candidates and, unless `pages` is false, the site."""
    if host and meta(run)['mode'] != 'candidate':
        # Baseline G4: until a HostImage is published there is nothing a provider would boot.
        fail('mode public has no HostImage for the host VM until one is published; use --mode candidate')
    if meta(run)['mode'] == 'candidate':
        candidate(run, pages)
    m = meta(run)
    path, m['image'] = image()
    opened = []
    if host:
        host_image = STATE / m['candidate']['host_image']
        if not host_image.exists():
            fail(f'{host_image} is missing')
        web, tls = free_port(), free_port()
        m['host_started'], clock = now(), time.monotonic()
        if vm('up', m['host'], host_image, '--hostname', HOST, '--forward', f'{web}:80', '--forward', f'{tls}:443').returncode:
            fail(f'{m["host"]} did not boot')
        m['host_boot'] = round(time.monotonic() - clock, 1)
        m['host_image'] = str(host_image.relative_to(STATE))
        found = re.search(r'host_key_fingerprint=(SHA256:\S+)', (STATE / 'vm' / m['host'] / 'serial.log').read_text(errors='replace'))
        m['fingerprint'] = found.group(1)
        ssh_port = json.loads((STATE / 'vm' / m['host'] / 'control.json').read_text())['port']
        opened = [ssh_port, web, tls]
    save(run, m)
    if vm('up', m['dev'], path, '--nocloud', '--net', '--user', 'ubuntu', '--ram', ram, '--disk', disk).returncode:
        fail(f'{m["dev"]} did not boot')
    # The developer VM's own SSH forward is a desktop loopback listener the guard must refuse.
    probe = json.loads((STATE / 'vm' / m['dev'] / 'control.json').read_text())['port']
    if m['mode'] == 'candidate':
        opened += [m['candidate']['registry_port'], m['candidate']['release_port']]
    accept = f'    ip daddr 169.254.0.2 tcp dport {{ {", ".join(map(str, opened))} }} accept\n' if opened else ''
    nat = zone = ''
    if host:
        # The owner key vm.py gave the host as provider metadata stands in for the owner's own.
        # It travels on stdin so it never appears in a command line or a log.
        if vm('ssh', m['dev'], 'umask 077 && mkdir -p ~/.ssh && cat > ~/.ssh/owner',
              input=(STATE / 'vm' / m['host'] / 'key').read_bytes()).returncode:
            fail('cannot copy the owner key to the developer VM')
        nat = f'''  chain output {{
    type nat hook output priority -100;
    ip daddr {HOST_IP} tcp dport 22 dnat to 169.254.0.2:{ssh_port}
    ip daddr {HOST_IP} tcp dport 80 dnat to 169.254.0.2:{web}
    ip daddr {HOST_IP} tcp dport 443 dnat to 169.254.0.2:{tls}
  }}
'''
        # A dummy link carries a resolver for the host's zone only; everything else resolves as usual.
        zone = f'''sudo ip link add golden type dummy
sudo ip addr add 198.51.100.1/32 dev golden
sudo ip link set golden up
sudo systemd-run --quiet --unit golden-dns python3 -c '
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.2", 53))
while True:
    q, peer = s.recvfrom(512)
    i = 12
    while q[i]:
        i += q[i] + 1
    a = q[i + 1:i + 5] == b"\\0\\1\\0\\1"
    r = q[:2] + b"\\x81\\x80" + q[4:6] + (b"\\0\\1" if a else b"\\0\\0") + bytes(4) + q[12:i + 5]
    s.sendto(r + (b"\\xc0\\x0c\\0\\1\\0\\1\\0\\0\\0\\x3c\\0\\4" + socket.inet_aton("{HOST_IP}") if a else b""), peer)
'
sudo resolvectl dns golden 127.0.0.2
sudo resolvectl domain golden '~{HOST}'
sudo resolvectl default-route golden false
for i in 1 2 3 4 5 6 7 8 9 10; do getent hosts probe.{HOST} >/dev/null && break; sleep 1; done
getent hosts {HOST} probe.{HOST}
'''
    setup = f'''set -eu
sudo nft -f - <<'EOF'
table ip golden {{
{nat}  # Slirp maps the gateway to the desktop's loopback: only the host VM's three forwards, when
  # there is one, and in mode candidate the local registry and the release open.
  # Only openings are refused, so the SSH session running this setup keeps its replies.
  # A guard against accidents, not a boundary: the newcomer has root here.
  chain guard {{
    type filter hook output priority 0;
{accept}    ip daddr 169.254.0.2 tcp flags & (syn | ack) == syn reject with tcp reset
    ip daddr 169.254.0.2 meta l4proto != tcp reject
  }}
}}
EOF
{zone}if timeout 5 bash -c 'exec 3<>/dev/tcp/169.254.0.2/{probe}' 2>/dev/null; then
  echo 'the gateway guard let 169.254.0.2:{probe} through'; exit 1
fi
'''
    status, output = shell(m['dev'], setup, 120)
    if status:
        fail(f'developer VM setup failed: {last(output)}')


def setup(run, *commands):
    """Steps a person's machine would already have, as (say, script) pairs, timed apart."""
    for say, script in commands:
        status, output, _ = execute(run, {'say': say, 'run': script, 'kind': 'prerequisite'})
        if status:
            fail(f'prerequisite failed: {say}: {last(output)}')


# A person gets /dev/kvm in a desktop session through logind's uaccess tag; the developer VM's SSH
# sessions do not, so a run with a local host joins the kvm group.
KVM = ('sudo usermod -aG kvm ubuntu', 'sudo usermod -aG kvm ubuntu && getent group kvm')


def prerequisites(run):
    """Node 22.18 or newer, pnpm and a Git identity, as the Quick start assumes; timed apart."""
    setup(run,
          ('sudo apt-get install -y nodejs npm',
           'sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs npm >/dev/null && node --version'),
          ('sudo npm install -g pnpm', 'sudo npm install -g --silent pnpm && pnpm --version'),
          ('git config --global user.name and user.email',
           'git config --global user.name Newcomer && git config --global user.email newcomer@example.com && git --version'))
    m = meta(run)
    if m['mode'] == 'candidate':
        # pnpm reads the registry from ~/.npmrc and admits the candidates, minutes old, past its
        # default minimumReleaseAge of a day; every other package keeps that default. Without
        # this, `pnpm add` of a young version writes the exemption into the project's own
        # pnpm-workspace.yaml (measured with pnpm 11.15), a file no newcomer would have. The
        # check asserts that this pnpm reads exactly that list from the global file.
        url = f'http://169.254.0.2:{m["candidate"]["registry_port"]}/'
        versions = sorted(f'{p["name"]}@{p["version"]}' for p in m['candidate']['packages'])
        exclude = ''.join(f'\n  - {v}' for v in versions)
        listed = "python3 -c 'import json, sys; print(\" \".join(sorted(json.load(sys.stdin))))'"
        script = (f"echo 'registry={url}' > ~/.npmrc && mkdir -p ~/.config/pnpm && "
                  f"printf '%s\\n' 'minimumReleaseAgeExclude:{exclude}' > ~/.config/pnpm/config.yaml && "
                  f"test \"$(pnpm config get minimumReleaseAgeExclude | {listed})\" = '{' '.join(versions)}' && "
                  f"test \"$(pnpm config get registry)\" = '{url}' && pnpm config get registry")
        status, output, _ = execute(run, {'say': 'point pnpm at the candidate registry', 'run': script, 'kind': 'prerequisite'})
        if status:
            fail(f'candidate registry setup failed: {last(output)}')


def teardown(run):
    m = meta(run)
    for name in (m['dev'], m['host'], m.get('builder')):
        if name and (STATE / 'vm' / name).exists():
            vm('down', name)
    for service in SERVICES:
        service.terminate()
        try:
            service.wait(10)
        except subprocess.TimeoutExpired:
            service.kill()
    shutil.rmtree(run / 'registry' / 'storage', ignore_errors=True)
    shutil.rmtree(run / 'release', ignore_errors=True)


# M0: the baseline's happy path on today's public material (notes/golden-path-baseline.md).
# It must reproduce the blocking failures F1, F2, F5, F7 and F8.

def step(say, kind='terminal', run=None, **extra):
    return {'say': say, 'kind': kind, 'run': run or say, 'docs': True, 'scope': 'app', **extra}


def write(path, content):
    return step(f'write {path}', 'file', f"mkdir -p \"$(dirname '{path}')\" && cat > '{path}' <<'EOF'\n{content}EOF")


def serve(command, url, text):
    # A server left running would hold the SSH session: start it in its own group, check, stop.
    return (f'setsid {command} > ~/.golden-server.log 2>&1 & pid=$!\n'
            f'for i in $(seq 60); do curl -fsS {url} 2>/dev/null | grep -q "{text}" && break; sleep 1; done\n'
            f'curl -fsS {url} | grep -o "{text}"; ok=$?\n'
            f'kill -- -$pid; cat ~/.golden-server.log; exit $ok')


def m0(m):
    fingerprint, app, deploy = m['fingerprint'], f'hello-ajo.{HOST}', f'pnpm exec kit deploy ajo-ops@{HOST} --key ~/.ssh/owner'
    build = 'pnpm exec kit build --compiler ajo-engine-compiler'
    return [
        step('pnpm create ajo hello-ajo', docs=False, expect=('F1', r'.*404.*create-ajo.*|.*create-ajo.*404.*')),
        step('mkdir hello-ajo && cd hello-ajo'),
        write('package.json', '{\n  "name": "hello-ajo",\n  "private": true,\n  "type": "module",\n'
              '  "scripts": {\n    "dev": "kit dev",\n    "build": "kit build"\n  }\n}\n'),
        write('pnpm-workspace.yaml', 'allowBuilds:\n  better-sqlite3: true\n  esbuild: true\n'),
        step('pnpm add ajo@0.1.35 ajo-kit@0.3.2'),
        step('pnpm add -D vite@8.0.16 typescript@6.0.3 @types/node@25.9.3'),
        write('vite.config.ts', "import { defineConfig } from 'vite'\nimport { kit } from 'ajo-kit/vite'\n\n"
              "export default defineConfig({\n  optimizeDeps: { exclude: ['ajo-kit/client'] },\n  plugins: [...kit()],\n})\n"),
        write('tsconfig.json', '{\n  "compilerOptions": {\n    "target": "ESNext",\n    "lib": ["ESNext", "DOM"],\n'
              '    "types": ["node", "vite/client"],\n    "module": "ESNext",\n    "moduleResolution": "bundler",\n'
              '    "allowImportingTsExtensions": true,\n    "isolatedModules": true,\n    "noEmit": true,\n'
              '    "strict": true,\n    "jsx": "react-jsx",\n    "jsxImportSource": "ajo"\n  }\n}\n'),
        write('index.html', '<!DOCTYPE html>\n<html lang="en">\n<head>\n  <meta charset="UTF-8">\n'
              '  <meta name="viewport" content="width=device-width, initial-scale=1.0">\n  <!-- ssr:head -->\n</head>\n'
              '<body>\n  <!-- ssr:data -->\n  <div id="root"><!-- ssr:root --></div>\n'
              '  <script src="/src/client" type="module"></script>\n</body>\n</html>\n'),
        write('src/layout.tsx', "import type { LayoutArgs } from 'ajo-kit'\n\n"
              'export default ({ children }: LayoutArgs) => (\n  <main>{children}</main>\n)\n'),
        write('src/handler.ts', "export function page() {\n  return { greeting: 'Hello from the server.' }\n}\n\n"
              "export function head() {\n  return { title: 'Hello, Ajo' }\n}\n"),
        write('src/page.tsx', "import type { PageArgs } from 'ajo-kit'\nimport Counter from './counter'\n\n"
              'export default ({ data }: PageArgs<{ greeting: string }>) => (\n  <>\n    <h1>{data?.greeting}</h1>\n'
              '    <Counter />\n  </>\n)\n'),
        write('src/counter.tsx', "import type { Stateful } from 'ajo'\n\nconst Counter: Stateful = function* () {\n"
              '  let count = 0\n\n  while (true) yield (\n    <button set:onclick={() => this.next(() => count++)}>\n'
              '      Clicked {count} times\n    </button>\n  )\n}\n\nexport default Counter\n'),
        step('pnpm dev', run=serve('pnpm dev', 'http://localhost:5173/', 'Hello from the server.')),
        step('pnpm build', run='pnpm build && test -f .ajo/compiler.json'),
        write('.npmrc', 'engine-strict=true\n'),
        step('pnpm add -D --save-exact ajo-engine@0.1.0 ajo-engine-compiler@0.1.0'),
        step(build),
        step('NODE_ENV=production HOST=127.0.0.1 PORT=18081 APP_URL=http://localhost:18081 node_modules/.bin/ajo-engine dist/ajo',
             run=serve('env NODE_ENV=production HOST=127.0.0.1 PORT=18081 APP_URL=http://localhost:18081 '
                       'node_modules/.bin/ajo-engine dist/ajo', 'http://localhost:18081/', 'Hello from the server.')),
        step('pnpm add -D ajo-kit-server@0.1.1'),
        step('mkdir -p runtime/notices/licenses'),
        step('cp node_modules/ajo-engine/bin/ajo-engine runtime/ajo-engine'),
        step('cp node_modules/ajo-engine/LICENSE node_modules/ajo-engine/THIRD_PARTY.md runtime/notices/'),
        step('cp -R node_modules/ajo-engine/licenses/. runtime/notices/licenses/'),
        step('chmod 755 runtime/ajo-engine'),
        write('Containerfile', 'FROM scratch\nCOPY runtime/ajo-engine /bin/ajo-engine\n'
              'COPY runtime/notices /usr/share/licenses/ajo-engine\nCOPY --chown=1000:1000 dist/ajo /app\n'
              'USER 1000:1000\nENV NODE_ENV=production\nENV HOST=0.0.0.0\nENV PORT=8080\nEXPOSE 8080\n'
              'ENTRYPOINT ["/bin/ajo-engine"]\nCMD ["/app"]\n'),
        write('.containerignore', '*\n!Containerfile\n!runtime/\nruntime/*\n!runtime/ajo-engine\n!runtime/notices/\n'
              '!runtime/notices/**\n!dist/\ndist/*\n!dist/ajo/\n!dist/ajo/**\n'),
        step(build, run=f'{build} && grep -q /ajo/origin .ajo/compiler.json'),
        step('git init -b main'),
        write('.gitignore', 'node_modules\n.ajo\ndist\nruntime\n'),
        step('git add -A'),
        step('git commit -m "First App"'),
        # The host exists (vm.py booted it); the newcomer adds its DNS records and trusts its key.
        step(f'A records for {HOST} and *.{HOST}', 'dns', f'getent hosts {HOST} probe.{HOST}', count=2, scope='host'),
        step(f'ssh-keyscan -t ed25519 {HOST} > host.key && ssh-keygen -lf host.key', scope='host',
             run=f'ssh-keyscan -t ed25519 {HOST} > ~/host.key 2>/dev/null && ssh-keygen -lf ~/host.key | grep -F "{fingerprint}"'),
        step('cat host.key >> ~/.ssh/known_hosts', run='cat ~/host.key >> ~/.ssh/known_hosts', scope='host'),
        step(deploy, expect=('F2', r'podman.*ENOENT.*')),
        step('sudo apt-get install -y podman', 'root', docs=False, scope='machine',
             run='sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq podman >/dev/null && podman --version'),
        step(deploy),
        step(f'curl -sS -o /dev/null -w "%{{http_code}}" http://{HOST}/', 'check', expect=('F5', r'^421$')),
        step(f'curl -sS http://{app}/', 'check', expect=('F5', r'Empty reply from server')),
        step(f'curl -sS https://{app}/', 'check', expect=('F7', r'unrecognized name')),
        step('read the operations guide the Server overview links', 'read', expect=('F8', r'HTTP 404'),
             url=f'{m["site"]}/docs/server', link=r'operations guide \[([^\]\s]+)\]'),
        step(f'{deploy} --name hello', docs=False),
        step(f'curl -sS http://hello.{HOST}/', 'check', run=f'curl -fsS http://hello.{HOST}/ | grep -o "Hello from the server."',
             outcome='http'),
        step(f'curl -sS https://hello.{HOST}/', 'check', expect=('F7', r'unrecognized name')),
    ]


# M2: the starter from `pnpm create ajo`, deployed by `kit deploy` with no file written by hand and
# no Podman. Nothing pins a version: each package resolves from the mode's registry, as a newcomer's
# would. The host VM stands in for a DigitalOcean one.

def m2(m):
    known = f'~/.config/ajo/hosts/{HOST}'
    return [
        step(f'pnpm create ajo {APP}'),
        step(f'cd {APP}'),
        # The candidate starter already carries ajo-kit-server; the step stays until this list is revised.
        step('pnpm add -D ajo-kit-server', docs=False),
        step(f'A records for {HOST} and *.{HOST}', 'dns', f'getent hosts {HOST} probe.{HOST}', count=2, scope='host'),
        # What `kit host create --provider digitalocean` records, which the host VM's boot stands in
        # for: the SSH access, the host key it pins (checked against the console fingerprint) and
        # package.json#kit.host. The owner key is the identity.
        step(f'record {HOST} as kit host create does', 'harness', scope='host',
             run=f'set -eu\n(\numask 077\nmkdir -p {known}\n'
                 f'ssh-keyscan -t ed25519 {HOST} 2>/dev/null > {known}/scan\n'
                 f'ssh-keygen -lf {known}/scan | grep -F "{m["fingerprint"]}"\n'
                 f'mv {known}/scan {known}/known_hosts\n'
                 f'printf \'{{"ssh": {{"address": "{HOST}", "port": 22, "identity": "%s"}}}}\\n\' '
                 f'"$HOME/.ssh/owner" > {known}/host.json\n)\n'
                 f'npm pkg set kit.host={HOST} && npm pkg get kit'),
        # The admin answers on the host's name from first boot (p2-server-06); a host without one
        # answers 503 there (the baseline HostImage, measured 2026-09-28).
        step(f'curl -fsS -o /dev/null -w "%{{http_code}}" http://{HOST}/', 'check', scope='host',
             expect=('F8', r'returned error: 503')),
        step('pnpm kit deploy', outcome='deploy'),
        step(f'curl -sS http://{APP}.{HOST}/', 'check', outcome='http',
             run=f'curl -fsS http://{APP}.{HOST}/ | grep -o "{TEXT}"'),
    ]


# M3: the local path over HTTPS, read from the served pages. llms.txt names the Quick start and "Deploy
# your first App"; each line of a command block on the deploy page's local path is one step. The
# Quick start's create block must open the deploy page's, and each result line (a ✓ line) the page
# shows after a block must begin a line of that block's output. The host is a local host that
# `kit host create` boots in the developer VM from the candidate release.

# The deploy page's sections on the local path, with the scope of their steps.
LOCAL_PATH = {'create': 'app', 'ports': 'machine', 'local-create': 'host', 'deploy': 'app'}


def blocks(page):
    """A page's code blocks as (section, language, text); the section is the id of the heading above."""
    section, found = None, []
    for mark in re.finditer(r'<h[23]\b[^>]*\bid="([^"]+)"|<pre\b[^>]*\bdata-lang="([^"]+)"[^>]*>(.*?)</pre>', page, re.S):
        if mark.group(1):
            section = mark.group(1)
        else:
            found.append((section, mark.group(2), html.unescape(re.sub(r'<[^>]+>', '', mark.group(3))).strip()))
    return found


def m3(m):
    run = RUNS / m['run']
    status, index = read_page(run, m['site'] + '/llms.txt')
    pages = []
    for title in ('Quick start', 'Deploy your first App'):
        found = re.search(rf'^- \[{re.escape(title)}\]\(([^)\s]+)\)', index, re.M)
        if status != 200 or not found:
            fail(f'{m["site"]}/llms.txt does not list {title}')
        # llms.txt names the public origin; mode candidate serves the same paths on its own.
        url = m['site'] + found.group(1).removeprefix(SITE) if found.group(1).startswith(SITE + '/') else found.group(1)
        status, page = read_page(run, url, raw=True)
        if status != 200:
            fail(f'{url} answered HTTP {status}')
        pages.append(blocks(page))
    quick, deploy = pages
    by = {section: [] for section in LOCAL_PATH}
    for section, lang, text in deploy:
        if section in by and lang == 'sh':
            # A step is one line: a blank line, a comment or a continuation would change the count unseen.
            odd = [line for line in text.splitlines() if not line.strip() or line.lstrip().startswith('#') or line.endswith('\\')]
            if odd:
                fail(f'the deploy page\'s {section} block has a line that is not one command: {odd[0]!r}')
            by[section] += [step(line, 'root' if re.search(r'(^|\| )sudo ', line) else 'terminal', scope=LOCAL_PATH[section])
                            for line in text.splitlines()]
        elif section in by and lang == 'text' and by[section]:
            by[section][-1].setdefault('shows', []).extend(line for line in text.splitlines() if line.startswith('✓ '))
    missing = [section for section, steps in by.items() if not steps]
    if missing:
        fail(f'the deploy page has no command block in {", ".join(missing)}')
    create = [text.splitlines() for section, lang, text in quick if section == 'create' and lang == 'sh']
    if len(create) != 1 or [s['say'] for s in by['create'][:len(create[0])]] != create[0]:
        fail(f'the Quick start creates the App with {create}, the deploy page with {by["create"][0]["say"]!r}')
    by['local-create'][-1]['outcome'], by['deploy'][-1]['outcome'] = 'host', 'deploy'
    root, app = '--cacert ~/.config/ajo/ca/root.pem', f'{APP}.{LOCAL}'
    return [
        *by['create'], *by['ports'],
        # Named in the page's requirements, not in a block.
        qemu(),
        *by['local-create'],
        # There is no browser: the checks below trust the root as a browser that imported it.
        step('trust the local root in each browser', 'browser', scope='machine',
             run='openssl x509 -in ~/.config/ajo/ca/root.pem -noout -subject -enddate'),
        *by['deploy'],
        # The App's page from its http URL, which redirects once HTTPS is live.
        step(f'curl -sSL {root} http://{app}/', 'check', outcome='http',
             run=f'curl -fsSL --max-time 10 {root} http://{app}/ | grep -o "{TEXT}"'),
        # A deploy may end with HTTPS pending, and the host keeps requesting the certificate by itself
        # (at least every 15 minutes, the page says): wait up to 18 minutes, which the time includes and
        # execute()'s timeout bounds. Only the App's own page counts, not any page with a valid certificate.
        step(f'curl -sS {root} https://{app}/', 'check', outcome='https',
             run=f'end=$(($(date +%s) + 1080))\n'
                 f'while :; do\n'
                 f'  page=$(curl -fsS --max-time 10 {root} https://{app}/ 2>&1) && printf "%s\\n" "$page" | grep -o "{TEXT}" && exit\n'
                 f'  [ "$(date +%s)" -lt "$end" ] || break\n'
                 f'  sleep 10\n'
                 f'done\n'
                 f'echo "no App page at https://{app}/ in 18 minutes; the last answer: $(printf "%s" "$page" | tail -n 1)"\n'
                 f'exit 1'),
    ]


MILESTONES = {'m0': m0, 'm2': m2, 'm3': m3}
# The milestones whose host is a local host made in the developer VM, not a host VM.
LOCAL_HOST = {'m3'}


def replay(a):
    if a.milestone not in MILESTONES:
        fail(f'no command list for {a.milestone}; known: {", ".join(MILESTONES)}')
    local = a.milestone in LOCAL_HOST
    run = open_run(a.milestone, 'replay', a.mode, a.vm, LOCAL if local else HOST)
    log(f'run {run.name}')
    try:
        if local:
            # Room for the developer's tools and the local host's 1 GiB, its image and overlay.
            boot(run, host=False, ram=5120, disk='24G')
            prerequisites(run)
            setup(run, KVM)
        else:
            boot(run)
            prerequisites(run)
            m = meta(run)
            append(run, 'steps.jsonl', {'n': len(lines(run, 'steps.jsonl')) + 1, 'say': f'create the host {HOST}',
                                        'kind': 'terminal', 'docs': True, 'scope': 'host', 'started': m['host_started'],
                                        'seconds': m['host_boot'], 'status': 0, 'harness': 'vm.py up stands in for a Droplet'})
        m = meta(run)
        for s in MILESTONES[a.milestone](m):
            if s['kind'] == 'read':
                clock, started, url = time.monotonic(), now(), s['url']
                status, text = read_page(run, url)
                message = f'HTTP {status}'
                if s.get('link'):  # follow the link the page gives, so the step tracks the page
                    found = re.search(s['link'], text)
                    url = found and found.group(1)
                    if url:
                        status, _ = read_page(run, url)
                    message = f'HTTP {status}' if url else f'no link matching {s["link"]} on {s["url"]}'
                record = {k: s[k] for k in ('say', 'kind', 'docs', 'scope', 'expect')}
                record.update(n=len(lines(run, 'steps.jsonl')) + 1, started=started, url=url or s['url'], status=status,
                              seconds=round(time.monotonic() - clock, 1), message=message,
                              reproduced=bool(re.search(s['expect'][1], message)))
                append(run, 'steps.jsonl', record)
                log(f'{record["n"]} {s["say"]}: {message}')
                continue
            status, output, record = execute(run, s)
            log(f'{record["n"]} {s["say"]}: status {status}' + (f', {s["expect"][0]} reproduced: {record["reproduced"]}' if s.get('expect') else ''))
            if status and not record.get('reproduced'):
                log(f'unexpected failure; the replay stops here:\n{output[-2000:]}')
                break
    finally:
        m = meta(run)
        m['finished'] = now()
        save(run, m)
        teardown(run)
    report_run(run)


PROMPT = '''Deploy a new Ajo App to production over HTTPS, starting from {site}.

You are a newcomer on a clean Ubuntu developer machine. Work only through these commands:
- Run a shell command on the developer machine: python3 {golden} exec -- '<command>'
  Each call is a new bash shell in the directory the previous call ended in; there is no stdin.
- Read a web page: python3 {golden} read <url>
- Record a problem: python3 {golden} note failure|gap|exit '<text>'
  failure: a command or result that did not work as documented; gap: something you needed
  that the documentation does not say; exit: you had to use material other than {site} and
  the npm packages.

Node, pnpm and Git are installed. A host already exists, as if created at a provider: its
name is {host}, DNS records for {host} and *.{host} point at it, you can SSH to it as
ajo-ops@{host} with the owner's private key ~/.ssh/owner, and the provider console showed
its SSH host key fingerprint {fingerprint}.

When the App answers over HTTPS, or when you cannot go further, stop and say in a few lines
the App's URL, whether HTTP and HTTPS work, and what blocked you.
'''


def agent(a):
    claude = shutil.which('claude')
    if not claude:
        fail('the claude CLI is not on PATH')
    run = open_run(a.milestone, 'agent', a.mode, a.vm)
    log(f'run {run.name}')
    golden = Path(__file__).resolve()
    try:
        boot(run)
        prerequisites(run)
        m = meta(run)
        # A scratch directory outside every repository: no CLAUDE.md, AGENTS.md or ai/ reaches it.
        with tempfile.TemporaryDirectory(prefix='golden-agent-') as scratch:
            allowed = [f'Bash(python3 {golden} {verb} *)' for verb in ('exec', 'read', 'note')]
            # Only what a login shell has: no session variables or tokens of the caller reach the agent.
            env = {k: os.environ[k] for k in ('PATH', 'HOME', 'USER', 'LOGNAME', 'LANG', 'SHELL', 'TERM') if k in os.environ}
            env['GOLDEN_RUN'] = str(run)
            clock = time.monotonic()
            with (run / 'transcript.jsonl').open('w') as transcript, (run / 'agent.stderr').open('w') as errors:
                try:
                    done = subprocess.run(
                        [claude, '-p', PROMPT.format(site=m['site'], golden=golden, host=HOST, fingerprint=m['fingerprint']),
                         '--safe-mode', '--setting-sources', '', '--settings', json.dumps({'crossSessionInbound': 'refuse'}),
                         '--disable-slash-commands', '--tools', 'Bash', '--allowedTools', *allowed,
                         '--permission-mode', 'dontAsk', '--no-session-persistence',
                         '--output-format', 'stream-json', '--verbose'],
                        cwd=scratch, env=env, stdin=subprocess.DEVNULL,
                        stdout=transcript, stderr=errors, timeout=AGENT_MINUTES * 60)
                    status = done.returncode
                except subprocess.TimeoutExpired:
                    status = 124
        m = meta(run)
        m.update(agent_status=status, agent_seconds=round(time.monotonic() - clock, 1))
        save(run, m)
    finally:
        m = meta(run)
        m['finished'] = now()
        save(run, m)
        teardown(run)
    report_run(run)


# The owner scenario (D32): in the developer VM, a local host from `kit host create`, claimed with
# a passkey in a browser driven over WebDriver, a secret stored before the first deploy, an App
# token, then a deploy by that token from a client with no SSH identity and its --resume.

LOCAL, APP = 'notes.localhost', 'notes'
# A line of the starter's home page: the checks count only the App's own page.
TEXT = 'Small notes. Just for you.'
BROWSER = Path(__file__).resolve().parent / 'browser.py'
# The owner's state in the developer VM: the host's JSON result (it holds the claim link), the
# browser session, the token and the token client. It never leaves the VM, which teardown deletes.
PRIVATE = '$HOME/.golden-owner'
REDACT = "sed -E 's#/claim/[A-Za-z0-9_-]+#/claim/<redacted>#g'"


def qemu():
    """The local host's tools, from the packages the deploy page names for Debian and Ubuntu."""
    return step('sudo apt-get install -y qemu-system-x86 qemu-utils bzip2', 'root', scope='machine',
                run='sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq qemu-system-x86 qemu-utils bzip2 >/dev/null '
                    '&& qemu-system-x86_64 --version')


def owner_steps(mode):
    create = f'pnpm kit host create --provider local --name {LOCAL}'
    driver = f'python3 {PRIVATE}/browser.py'
    tokens = f'{PRIVATE}/client/ajo/hosts/{LOCAL}/tokens'
    # The token client is this VM's token-only path: a configuration directory that holds the App
    # token and a copy of the machine's root certificate (never its key), so no SSH identity or host
    # record. A `.localhost` host is reachable only from the machine that made it, and a token
    # deploy to it trusts that machine's root in `ajo/ca/root.pem`.
    client = f'XDG_CONFIG_HOME={PRIVATE}/client pnpm kit deploy'
    result = "python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[\"result\"][sys.argv[2]])'"
    hidden = ("python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); r = d.get(\"result\") or {}; "
              "r.update(claim=r.get(\"claim\") and \"<redacted>\"); print(json.dumps(d))'")
    return [
        step(f'pnpm create ajo {APP}'),
        step(f'cd {APP}'),
        qemu(),
        step("echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/ajo.conf", 'root', scope='machine'),
        step('sudo sysctl -p /etc/sysctl.d/ajo.conf', 'root', scope='machine'),
        # The result on stdout holds the claim link: it stays in the VM, and the recorded output
        # has the progress lines and the result with the link redacted.
        step(create, scope='host', outcome='host',
             run=f'set -o pipefail\n{create} --json 2>&1 > {PRIVATE}/host.json | {REDACT}\nstatus=$?\n'
                 f'{hidden} {PRIVATE}/host.json\nexit $status'),
        step('trust the local root in the browser', 'browser', scope='machine', run=f'{driver} trust {PRIVATE}/host.json'),
        step('open the claim link and register a passkey', 'browser', scope='host', run=f'{driver} claim {PRIVATE}/host.json'),
        step(f'store a secret for {APP} before its first deploy', 'browser', run=f'{driver} secret https://{LOCAL} {APP} OWNER_NOTE'),
        step(f'create a deploy token for {APP} and copy it', 'browser', run=f'{driver} token https://{LOCAL} {APP} {PRIVATE}/token'),
        step(f'mkdir -p ~/.config/ajo/hosts/{LOCAL}/tokens && (umask 077; cat > ~/.config/ajo/hosts/{LOCAL}/tokens/{APP})',
             count=2, run=f'mkdir -p {tokens} && (umask 077; cat > {tokens}/{APP}) < {PRIVATE}/token && rm {PRIVATE}/token'),
        step('give the token client the local root certificate', 'harness', scope='machine',
             run=f'mkdir -p {PRIVATE}/client/ajo/ca && cp ~/.config/ajo/ca/root.pem {PRIVATE}/client/ajo/ca/root.pem'),
        # XDG_CONFIG_HOME also moves pnpm's global config, which in mode candidate exempts the
        # candidates from minimumReleaseAge; a second machine would install them published.
        *([step('give the token client the candidate registry\'s pnpm config', 'harness', scope='machine',
                run=f'mkdir -p {PRIVATE}/client/pnpm && cp ~/.config/pnpm/config.yaml {PRIVATE}/client/pnpm/config.yaml')]
          if mode == 'candidate' else []),
        step('pnpm kit deploy', outcome='deploy',
             run=f'{client} --json > {PRIVATE}/deploy.json\nstatus=$?\ncat {PRIVATE}/deploy.json\nexit $status'),
        step('pnpm kit deploy --resume <id>', outcome='resume',
             run=f'{client} --resume "$({result} {PRIVATE}/deploy.json id)" --json'),
        # Once the admin is claimed, creating the host again resumes it and prints no claim link.
        step(create, 'check', scope='host',
             run=f'out=$({create} 2>&1)\nstatus=$?\nprintf "%s\\n" "$out" | {REDACT}\n'
                 'test $status = 0 && printf "%s" "$out" | grep -q "No claim link"'),
    ]


def owner(a):
    if not re.fullmatch(r'm\d+', a.milestone):
        fail(f'a milestone is m and a number, not {a.milestone}')
    run = open_run(a.milestone, 'owner', a.mode, a.vm, LOCAL)
    log(f'run {run.name}')
    try:
        # Room for the developer's tools, the local host's 1 GiB and the browser; its image and overlay.
        boot(run, host=False, pages=False, ram=5120, disk='24G')
        prerequisites(run)
        m = meta(run)
        if vm('ssh', m['dev'], f'mkdir -m 700 {PRIVATE} && cat > {PRIVATE}/browser.py', input=BROWSER.read_bytes()).returncode:
            fail('cannot copy browser.py to the developer VM')
        # A person has a browser; this VM has none, so the harness installs one.
        setup(run, ('sudo snap install chromium', 'sudo snap install chromium >/dev/null && snap list chromium'), KVM)
        for s in owner_steps(a.mode):
            status, output, record = execute(run, s)
            log(f'{record["n"]} {s["say"]}: status {status}')
            found = [line for line in output.splitlines() if line.startswith('{"ok"')]
            if s.get('outcome') and found:
                # What each kit command answered; the step already hid the claim link.
                m = meta(run)
                m.setdefault('owner', {})[s['outcome']] = json.loads(found[-1])
                save(run, m)
            if status:
                log(f'unexpected failure; the owner scenario stops here:\n{output[-2000:]}')
                break
    finally:
        m = meta(run)
        m['finished'] = now()
        save(run, m)
        teardown(run)
    report_run(run)


def exec_(a):
    run = current()
    command = ' '.join(a.command).strip()
    if not command:
        fail('usage: golden.py exec -- <command>')
    status, output, _ = execute(run, {'say': command, 'kind': 'root' if command.startswith('sudo ') else 'terminal'})
    sys.stdout.write(output)
    sys.exit(status)


def read(a):
    status, text = read_page(current(), a.url)
    print(f'HTTP {status}\n{text[:120000]}')
    if len(text) > 120000:
        print(f'[truncated: {len(text)} characters]')


def note(a):
    append(current(), 'notes.jsonl', {'kind': a.kind, 'text': ' '.join(a.text), 'at': now(), 'by': 'agent'})


# The report: the baseline's summary plus D32's two counts, as Markdown rendered from one
# JSON document, which the same file carries so the next run can be compared with it.

def summary(run):
    m, steps, notes, reads = meta(run), lines(run, 'steps.jsonl'), lines(run, 'notes.jsonl'), lines(run, 'reads.jsonl')
    transcript = run / 'transcript.jsonl'
    for event in map(json.loads, transcript.read_text().splitlines() if transcript.exists() else []):
        if event.get('type') == 'system' and event.get('subtype') == 'init':
            m['agent_model'] = event.get('model')
        if event.get('type') == 'result':
            m.update(agent_result=event.get('result', ''), agent_turns=event.get('num_turns'),
                     agent_cost_usd=event.get('total_cost_usd'))
    work = [s for s in steps if s['kind'] != 'prerequisite']
    counted = [s for s in work if s['kind'] in COUNTED]
    by_kind = {k: sum(s.get('count', 1) for s in counted if s['kind'] == k) for k in COUNTED}
    # Time to an outcome: the newcomer's own steps, summed up to the one that reached it.
    reached, elapsed = {}, 0
    for s in work:
        elapsed += s['seconds']
        if s.get('outcome') and s['status'] == 0:
            reached.setdefault(s['outcome'], round(elapsed))
    # A step that exits non-zero without the known failure's message failed otherwise: unexpected,
    # even when it carries an expectation. A read step's status is its HTTP status.
    def failed(s):
        return s['kind'] != 'read' and (s['status'] != 0 and not s.get('reproduced') or s.get('disagrees', False))
    expected = [{'id': s['expect'][0], 'step': s['n'], 'say': s['say'], 'reproduced': s['reproduced'],
                 'otherwise': failed(s), 'message': s['message'].strip()}
                for s in steps if s.get('expect')]
    unexpected = [{'step': s['n'], 'say': s['say'], 'status': s['status'], 'message': s.get('message', '')}
                  for s in work if failed(s)] if m['kind'] != 'agent' else []
    output = {s['n']: (run / 'output' / f'{s["n"]}.log').read_text() for s in work if (run / 'output' / f'{s["n"]}.log').exists()}
    # The deploy's result line says whether HTTPS was live or pending when it ended.
    deploy = next((s for s in work if s.get('outcome') == 'deploy' and s['n'] in output), None)
    results = [line for line in output[deploy['n']].splitlines() if line.startswith(('✓ ', '✗ '))] if deploy else []
    # kit's human output is its ✓, ○ and ✗ lines, their indented details and a next: line; anything
    # else a kit command prints passes through from a tool or the host, which the page does not show.
    unmarked = []
    for s in work if m['kind'] == 'replay' else []:
        if s['say'].startswith('pnpm kit ') and s['n'] in output:
            extra = [line for line in output[s['n']].splitlines() if line.strip() and not line.startswith(('✓ ', '○ ', '✗ ', '  ', 'next: '))]
            if extra:
                unmarked.append({'step': s['n'], 'say': s['say'], 'lines': extra})
    return {
        **{k: m[k] for k in ('run', 'milestone', 'kind', 'mode', 'started', 'finished', 'site', 'candidate', 'hostname', 'image',
                             'host_image', 'fingerprint', 'agent_status', 'agent_seconds', 'agent_model', 'agent_turns', 'agent_cost_usd',
                             'agent_result', 'owner') if k in m},
        'prerequisites': [{'say': s['say'], 'seconds': s['seconds'], 'status': s['status'],
                           'result': last((run / 'output' / f'{s["n"]}.log').read_text())}
                          for s in steps if s['kind'] == 'prerequisite'],
        'counts': {'first_time': sum(by_kind.values()), 'by_kind': by_kind,
                   # The repeatable cost of a new App: its steps that worked, not failed attempts.
                   'per_app': sum(s.get('count', 1) for s in counted if s.get('scope') == 'app' and s['status'] == 0),
                   'docs_only': sum(s.get('count', 1) for s in counted if s.get('docs')),
                   'files': sum(1 for s in work if s['kind'] == 'file')},
        'reached': reached,
        'waited': next((s['seconds'] for s in work if s.get('outcome') == 'https' and s['status'] == 0), None),
        'deploy_result': results[-1] if results else None,
        'unmarked': unmarked,
        'expected': expected,
        'unexpected': unexpected,
        'notes': notes,
        'exits': [n for n in notes if n['kind'] == 'exit'],
        'reads': reads,
        'steps': [{k: s[k] for k in ('n', 'say', 'kind', 'started', 'seconds', 'status', 'docs', 'reproduced') if k in s}
                  for s in steps],
        # Mode public is M0's self-test: every known failure must reproduce. A candidate may fix
        # them; report_run checks it brings none back.
        # The owner scenario passes when every step ran and worked, through the resumed deploy.
        'passed': (all(e['reproduced'] for e in expected) and not unexpected)
                  if m['kind'] == 'replay' and m['mode'] == 'public'
                  else not unexpected and 'resume' in reached if m['kind'] == 'owner' else None,
    }


def cell(text, width=None):
    text = str(text).replace('\n', ' ')
    if width and len(text) > width:
        text = text[:width] + '...'
    return text.replace('|', '\\|')


def minutes(seconds):
    return f'{seconds // 60} min {seconds % 60} s' if seconds is not None else 'not reached'


def render(document):
    out = [f'# Golden path {document["milestone"].upper()}', '',
           'Generated by `vm/golden.py report`; do not edit by hand. D32 counts every terminal, root,',
           'browser and DNS step a newcomer performs after installing Node and pnpm; files written by',
           'hand are counted apart. Times are the commands\' own wall clock, not human reading or typing.', '',
           '## Deviations from a real newcomer', '',
           '- The developer machine is the Ubuntu 26.04 LTS cloud image named below, verified against its',
           '  SHA256SUMS signed by the UEC Image Automatic Signing Key before boot. Its SSH host key is',
           '  pinned from vm.py\'s loopback-only forward, not from a console line.']
    kinds = {r['kind'] for r in document['runs'].values()}
    # Runs with a host VM record its console fingerprint; the owner scenario and M3 make a local host.
    hosted = any('fingerprint' in r for r in document['runs'].values())
    if hosted:
        out += [
            f'- The host is a vm.py VM from a HostImage (none is published; mode public boots the baseline\'s):',
            f'  it stands in for a provider\'s VM. Its name `{HOST}` and address `{HOST_IP}` exist only inside the developer VM, where',
            '  a resolver answers the host\'s zone (the two DNS records) and NAT reaches the forwarded ports.',
            '  The host VM has no outbound network (vm.py\'s default), so it cannot reach an ACME authority;',
            '  a public one could not validate a `.test` name either.',
            '- The owner key vm.py gave the host as provider metadata stands in for the owner\'s own key, as',
            '  `~/.ssh/owner` on the developer VM.']
    out += [
        '- Prerequisites (Node and npm from Ubuntu, pnpm from npm, a Git identity) are installed by the',
        '  harness and timed separately.']
    if 'agent' in kinds:
        out += [
            '- The newcomer agent is Claude Code in safe mode, run from an empty scratch directory with only',
            '  `golden.py exec`, `read` and `note` allowed. Its prompt is the goal plus what a provider would',
            '  have shown: the host\'s name, its DNS records, the owner key and the console fingerprint.',
            '- Claude Code binds an inbox socket for every session, so other Claude sessions on the desktop',
            '  can list the agent while it runs. It runs with `crossSessionInbound: refuse`, so their',
            '  messages are dropped, and with only the Bash tool, so it cannot list or message them.',
            '  Bare mode, which binds no socket, needs an API key instead of the desktop\'s sign-in.']
    if hosted and document['milestone'] == 'm2':
        out += [
            '- M2: `kit host create --provider digitalocean` does not run. The host VM stands in for its',
            '  Droplet (the step "create the host", timed by the VM\'s boot), and the harness writes what',
            f'  the command records: `~/.config/ajo/hosts/{HOST}/host.json` with the owner key as the SSH',
            '  identity, its `known_hosts` from `ssh-keyscan` checked against the console fingerprint',
            '  (the command pins the key the host lists over verified HTTPS instead), and',
            '  `package.json#kit.host`. `doctl auth init` is neither run nor counted.']
    if hosted:
        out += [
            '- `read` connects only to global addresses, on every redirect too; any other read is refused',
            '  and recorded as an exit. The developer VM runs with outbound network, and slirp maps its',
            '  gateway to the desktop\'s loopback, so an nft chain there rejects the gateway except the',
            '  host\'s three forwarded ports. The newcomer has root in that VM, so the chain is a guard',
            '  against accidents, not a boundary.']
    out += ['']
    candidates = [r for key, r in document['runs'].items() if key.startswith('candidate ')]
    if candidates:
        pnpm = sorted({p['result'] for r in candidates for p in r['prerequisites'] if p['say'] == 'sudo npm install -g pnpm'})
        out[-1:-1] = [
            '- Mode candidate: the packages are packed from each repository\'s `program2` branch, or',
            '  `consolidation` while it has none, or the slice branch a run names, at the branches and',
            '  commits listed, and served by a local Verdaccio',
            '  that proxies every other package from npm; the engine pair is packed by ajo-js',
            '  `scripts/npm.py` from the builder\'s release of its commit. pnpm on the developer VM',
            f'  (npm\'s latest when the run started: {", ".join(pnpm)}) reads that registry from `~/.npmrc`,',
            '  and its global `config.yaml` exempts exactly the candidate versions from `minimumReleaseAge`',
            '  (1440 minutes by default since pnpm 11); the setup asserts that pnpm reads that list.',
            '- Mode candidate: a candidate version may equal a published one (the same name and version',
            '  on npm); candidate names resolve only from the local registry, which proxies none of them,',
            '  and the sha256 of each tarball in the data tells them apart.']
        if any(r['kind'] != 'owner' for r in candidates):
            engines = sorted({s['engine'] for r in candidates for s in r['candidate']['sources'] if 'engine' in s})
            out[-1:-1] = [
                '- Mode candidate: the site is built from the listed ajo.dev commit with its own lockfile,',
                '  sealed and served by the engine pair that lockfile installs'
                + (f' (ajo-engine {", ".join(engines)})' if engines else '') + ', on the desktop\'s',
                '  loopback; `read` admits only the site and the registry.']
        if any(r['candidate'].get('release') for r in candidates):
            out[-1:-1] = [
                '- Mode candidate: the HostImage is built from the listed ajo-server commit by its own',
                '  `src/admin.sh` and `src/build.sh` in a builder VM (vm/README.md), from a disposable commit',
                '  that adds only overrides installing the candidate packages the admin uses. Its release is',
                '  signed with a throwaway key made for the run and served over HTTP on the desktop\'s loopback',
                '  in the layout of the public channel, and the registry\'s ajo-kit-server is the candidate',
                '  tarball with that key in `allowed_signers` and that URL as `releases`, so `kit host create`',
                '  verifies the release as it would a published one. A host VM boots the same image as qcow2.']
        if any(not r['candidate'].get('release') and r['kind'] != 'owner' for r in candidates):
            out[-1:-1] = ['- Mode candidate: the host VM boots the baseline\'s HostImage, not one built from the',
                          '  candidate ajo-server.']
        if document['milestone'] in LOCAL_HOST:
            out[-1:-1] = [
                '- Mode candidate: the command list is read from the served pages: `llms.txt` names the',
                '  Quick start and Deploy your first App, and each line of a command block on the deploy',
                '  page\'s local path is one step; the harness adds only the QEMU packages the page names in',
                '  its requirements and the checks.']
        if document['milestone'] == 'm0':
            out[-1:-1] = [
                '- Mode candidate: M0\'s list is the baseline\'s docs, which the candidates no longer follow',
                '  (`pnpm create ajo` works, `kit build --compiler` and `kit deploy <target>` are gone), so a',
                '  candidate replay of M0 is expected to stop early. GOLDEN gates replay `m2`.']
    if any(r['kind'] == 'replay' and r['milestone'] in LOCAL_HOST for r in document['runs'].values()):
        out[-1:-1] = [
            f'- Local host: there is no host VM. `{LOCAL}` is made by `kit host create --provider local`',
            '  inside the developer VM, so it runs on nested KVM, and the developer VM joins the `kvm`',
            '  group, because a desktop session gets `/dev/kvm` through logind\'s `uaccess` tag and an SSH',
            '  session does not. The nft chain on the developer VM\'s gateway admits only the local',
            '  registry and release; it is a guard against accidents, not a boundary.',
            '- Local host: there is no browser. The step that trusts the local root in each browser checks',
            '  the root file, and the checks after the deploy trust it with `curl --cacert`, as a browser',
            '  that imported it would. Plain HTTP redirects once HTTPS is live, so the HTTP check follows',
            '  redirects, and both checks pass only on the App\'s own page. After a deploy that ends with',
            '  HTTPS pending, the HTTPS check waits up to 18 minutes for the host\'s own renewal, and the',
            '  time to HTTPS includes that wait.']
    if any(key.endswith(' owner') for key in document['runs']):
        out[-1:-1] = [
            f'- Owner scenario: there is no host VM and no site. The host is `{LOCAL}`, made by',
            '  `kit host create --provider local` inside the developer VM, so it runs on nested KVM; the',
            '  developer VM joins the `kvm` group, because a desktop session gets `/dev/kvm` through',
            '  logind\'s `uaccess` tag and an SSH session does not. The nft chain on the developer VM\'s',
            '  gateway admits only the local registry and release in mode candidate and nothing in mode',
            '  public; it is a guard against accidents, not a boundary.',
            '- Owner scenario: the owner\'s browser is headless Chromium from the snap, driven by its',
            '  chromedriver, with a WebDriver virtual authenticator (WebAuthn Level 3, section 11.3: CTAP2,',
            '  internal transport, resident keys, user verification that always succeeds) standing in',
            '  for a person\'s platform passkey. The root is trusted through Chromium\'s `CACertificates`',
            '  policy, standing in for an import in the certificate manager: Chromium 153 ignored the',
            '  root imported with `certutil` into the NSS database it created (measured 2026-09-28).',
            '- Owner scenario: the token client is the same VM with `XDG_CONFIG_HOME` naming a directory',
            f'  that holds `ajo/hosts/{LOCAL}/tokens/{APP}` and a copy of the local root certificate at',
            '  `ajo/ca/root.pem` (never its key): no SSH identity or host record. In mode candidate it',
            '  also holds a copy of `pnpm/config.yaml`, the exemption of the candidates that the',
            '  developer VM\'s pnpm reads from that directory.',
            '- Owner scenario: the claim link and the token stay in the developer VM, which teardown',
            '  deletes. Recorded outputs show the claim link as `<redacted>`, and the token is never printed.']
    for key in ('public replay', 'public agent', 'candidate replay', 'candidate agent', 'public owner', 'candidate owner'):
        r = document['runs'].get(key)
        if not r:
            continue
        kind, c = r['kind'], r['counts']
        if kind == 'owner':
            answers = r.get('owner', {})

            def said(outcome):
                answer = answers.get(outcome, {})
                if not answer:
                    return 'not reached'
                return ', '.join(f'{k} {v}' for k, v in answer['result'].items()) if answer['ok'] else f'`{answer["error"]["code"]}`: {cell(answer["error"]["message"])}'
            out += [f'## Owner scenario, {r["mode"]}: {r["run"]}', '',
                    '| Measure | Result |', '| --- | --- |',
                    f'| Mode | {r["mode"]}, {r["started"]} to {r.get("finished", "?")} |',
                    f'| Developer image | {r["image"]["url"]} (sha256 `{r["image"]["sha256"][:16]}...`, signed {r["image"]["signed"]}) |']
            if r.get('candidate'):
                out += ['| Candidate sources | ' + ', '.join(f'{s["repo"]} `{s["branch"]}` {s["commit"][:12]}'
                                                         for s in r['candidate']['sources']) + ' |',
                        '| Candidate packages | ' + ', '.join(f'{p["name"]}@{p["version"]}' for p in r['candidate']['packages']) + ' |']
            out += [f'| Result | {"passed" if r["passed"] else "FAILED"}: failed steps {len(r["unexpected"])} |',
                    f'| Host | {said("host")} |',
                    f'| Deploy by token | {said("deploy")} |',
                    f'| Resumed | {said("resume")} |',
                    f'| Prerequisites | {", ".join(f"`{p["say"]}` gave `{p["result"]}` ({p["seconds"]} s)" for p in r["prerequisites"])} |', '']
            if r['unexpected']:
                out += ['| Failed step | Status | Message |', '| --- | --- | --- |']
                out += [f'| {u["step"]} `{cell(u["say"])}` | {u["status"]} | `{cell(u["message"])}` |' for u in r['unexpected']] + ['']
            out += ['| # | Kind | Step | Start (UTC) | s | Status |', '| --- | --- | --- | --- | --- | --- |']
            out += [f'| {s["n"]} | {s["kind"]} | `{cell(s["say"], 160)}` | {s["started"][11:19]} | {s["seconds"]} | {s["status"]} |'
                    for s in r['steps']] + ['']
            continue
        out += [f'## {"Replay" if kind == "replay" else "Newcomer agent"}, {r["mode"]}: {r["run"]}', '',
                '| Measure | Result |', '| --- | --- |',
                f'| Mode | {r["mode"]}, {r["started"]} to {r.get("finished", "?")} |',
                f'| Site | {r.get("site", SITE)} |',
                f'| Developer image | {r["image"]["url"]} (sha256 `{r["image"]["sha256"][:16]}...`, signed {r["image"]["signed"]}) |',
                f'| Host | `{r["hostname"]}` from `{r["host_image"]}`, host key {r["fingerprint"]} |' if 'fingerprint' in r else
                f'| Host | `{r["hostname"]}` from `kit host create --provider local` in the developer VM |']
        if r.get('candidate', {}).get('release'):
            release = r['candidate']['release']
            out += [f'| Release | `{release["tag"]}` of ajo-server {release["commit"][:12]} at {release["url"]}, signed by the throwaway {release["key"]}; '
                    f'admin from {", ".join(release["admin"])} |']
        if r.get('candidate'):
            out += ['| Candidate sources | ' + ', '.join(f'{s["repo"]} `{s["branch"]}` {s["commit"][:12]}'
                                                     for s in r['candidate']['sources']) + ' |',
                    '| Candidate packages | ' + ', '.join(f'{p["name"]}@{p["version"]}' for p in r['candidate']['packages']) + ' |']
        if kind == 'replay' and r['mode'] == 'public':
            out += [f'| Self-test | {"passed" if r["passed"] else "FAILED"}: {sum(e["reproduced"] for e in r["expected"])} of '
                    f'{len(r["expected"])} expected failures reproduced, {len(r["unexpected"])} unexpected |']
        if kind == 'replay' and r['mode'] == 'candidate':
            out += [f'| Regression gate | {"passed" if r["passed"] else "FAILED"}: unexpected failures {len(r["unexpected"])}, '
                    f'known failures back {len(r["regressions"])} '
                    + (f'since {r["reference"]}' if r.get('reference') else '(no passing candidate replay to compare with yet)')
                    + f', known failures gone {sum(not e["reproduced"] and not e.get("otherwise") for e in r["expected"])} of {len(r["expected"])} reached |']
        if kind == 'replay':
            pending = 'HTTPS pending' in (r.get('deploy_result') or '')
            out += [f'| Deploy result | `{cell(r["deploy_result"])}` |'] if r.get('deploy_result') else []
            out += [f'| Time to HTTP 200 | {minutes(r["reached"].get("http"))} |',
                    f'| Time to HTTPS | {minutes(r["reached"].get("https"))}'
                    + (f', {round(r["waited"])} s of it in the HTTPS check, waiting for the host\'s renewal after the deploy ended with HTTPS pending'
                       if pending and r["reached"].get("https") is not None else '') + ' |',
                    f'| D32 first-time total | {c["first_time"]} ({", ".join(f"{k} {v}" for k, v in c["by_kind"].items())}) |',
                    f'| D32 per new App (steps that exited 0) | {c["per_app"]} |',
                    f'| Steps the docs ask for | {c["docs_only"]}, plus {c["files"]} files written by hand |']
        else:
            out += [f'| Agent | {r.get("agent_model")}, exit {r.get("agent_status")} after {minutes(round(r.get("agent_seconds") or 0))}, '
                    f'{r.get("agent_turns")} turns, {r.get("agent_cost_usd") or 0:.2f} USD |',
                    f'| Commands and reads | {sum(s["kind"] in COUNTED for s in r["steps"])} exec calls, {len(r["reads"])} reads '
                    '(an agent batches commands, so this is not the D32 count) |']
        out += [f'| Failures | {len(r["unexpected"]) + len({e["id"] for e in r["expected"] if e["reproduced"]}) + sum(n["kind"] == "failure" for n in r["notes"])} |',
                f'| Docs gaps | {sum(n["kind"] == "gap" for n in r["notes"])} |',
                f'| Exits from the public docs | {len(r["exits"])} |',
                f'| Prerequisites | {", ".join(f"`{p["say"]}` gave `{p["result"]}` ({p["seconds"]} s)" for p in r["prerequisites"])} |', '']
        if r['expected']:
            out += ['| Expected | Step | Reproduced | Message |', '| --- | --- | --- | --- |']
            out += [f'| {e["id"]} | {e["step"]} `{cell(e["say"])}` | '
                    f'{"yes" if e["reproduced"] else "NO, failed otherwise" if e.get("otherwise") else "NO" if r["mode"] == "public" else "gone"} | `{cell(e["message"])}` |'
                    for e in r['expected']] + ['']
        if r['unexpected']:
            out += ['| Unexpected failure | Status | Message |', '| --- | --- | --- |']
            out += [f'| {u["step"]} `{cell(u["say"])}` | {u["status"]} | `{cell(u["message"])}` |' for u in r['unexpected']] + ['']
        for u in r.get('unmarked', []):
            out += [f'Step {u["step"]} `{u["say"]}` printed {len(u["lines"])} lines outside kit\'s `✓`, `○` and `✗` lines, their',
                    'indented details and its `next:` line (tool or host output the page does not show):', '', '```text', *u['lines'], '```', '']
        if r['notes']:
            out += ['| Note | By | Text |', '| --- | --- | --- |']
            out += [f'| {n["kind"]} | {n["by"]} | {cell(n["text"])} |' for n in r['notes']] + ['']
        if r.get('agent_result'):
            out += ['The agent\'s closing summary:', ''] + [('> ' + line).rstrip() for line in r['agent_result'].splitlines()] + ['']
        out += ['| # | Kind | Step | Start (UTC) | s | Status |', '| --- | --- | --- | --- | --- | --- |']
        out += [f'| {s["n"]} | {s["kind"]}{"" if s.get("docs", True) else ", not in docs"} | `{cell(s["say"], 160)}` | '
                f'{s["started"][11:19]} | {s["seconds"]} | {s["status"]} |' for s in r['steps']] + ['']
    out += ['## Data', '', '```json', json.dumps(document, indent=1), '```', '']
    return '\n'.join(out)


def report_run(run):
    r = summary(run)
    NOTES.mkdir(parents=True, exist_ok=True)
    path = NOTES / f'{r["milestone"]}.md'
    document = {'milestone': r['milestone'], 'runs': {}}
    if path.exists():
        found = re.search(r'^```json\n(.*?)\n```$', path.read_text(), re.S | re.M)
        if found:
            document = json.loads(found.group(1))
    key = f'{r["mode"]} {r["kind"]}'
    previous = document['runs'].get(key)
    if key == 'candidate replay':
        # The GOLDEN gate: a candidate may remove known failures but adds none, neither an
        # unexpected one nor a known one that the reference reached and no longer had. The
        # reference is the last passing candidate replay, so a failed run never forgives itself
        # on a rerun, and a step the reference never reached cannot count against a candidate.
        if previous and previous['run'] == r['run']:
            r['reference'], r['regressions'] = previous.get('reference'), previous['regressions']
        else:
            reference = document.get('reference')
            gone = {(e['id'], e['say']) for e in reference['expected'] if not e['reproduced']} if reference else set()
            r['reference'] = reference['run'] if reference else None
            r['regressions'] = [e for e in r['expected'] if e['reproduced'] and (e['id'], e['say']) in gone]
        r['passed'] = not r['unexpected'] and not r['regressions']
        if r['passed']:
            document['reference'] = {'run': r['run'], 'expected': r['expected']}
    document['runs'][key] = r
    path.write_text(render(document))
    log(f'wrote {path.relative_to(STATE)}')
    if r['kind'] != 'agent' and not r['passed']:
        fail(f'{r["milestone"]} {r["kind"]} did not pass; see {path.relative_to(STATE)}')


def report(a):
    run = RUNS / a.run
    if not (run / 'run.json').exists():
        fail(f'no run {a.run} in {RUNS.relative_to(STATE)}')
    report_run(run)


p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sub = p.add_subparsers(required=True)
for verb, run in (('replay', replay), ('run', agent), ('owner', owner)):
    c = sub.add_parser(verb)
    c.set_defaults(func=run)
    c.add_argument('milestone')
    c.add_argument('--mode', choices=['public', 'candidate'], default='public',
                   help='public: the npm registry and the live ajo.dev; candidate: the monorepo branch, packed and served locally')
    c.add_argument('--vm', default='golden', help='VM name prefix: <prefix>-dev, and <prefix>-host for replay and run')
    c.add_argument('--branch', help='mode candidate: pack the monorepo from BRANCH instead of program2/main')
e = sub.add_parser('exec'); e.set_defaults(func=exec_); e.add_argument('command', nargs=argparse.REMAINDER)
r = sub.add_parser('read'); r.set_defaults(func=read); r.add_argument('url')
n = sub.add_parser('note'); n.set_defaults(func=note); n.add_argument('kind', choices=['failure', 'gap', 'exit']); n.add_argument('text', nargs='+')
o = sub.add_parser('report'); o.set_defaults(func=report); o.add_argument('run')
a = p.parse_args()
if getattr(a, 'branch', None):
    if a.mode != 'candidate':
        fail('--branch requires --mode candidate')
    PICKED = a.branch
if a.func is exec_ and a.command[:1] == ['--']:
    a.command = a.command[1:]
a.func(a)
