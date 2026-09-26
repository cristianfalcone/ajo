#!/usr/bin/env python3
"""Exercise builder rejection and receipt contracts without provisioning a rootfs."""
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
# Importing the fixture checkout's npm.py must not add bytecode to its fingerprint.
sys.dont_write_bytecode = True


class Builder(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='ajo-builder-test-')
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)
        self.repo = self.base / 'checkout'
        self.state = self.base / 'state'
        self.bin = self.base / 'bin'
        self.bin.mkdir()
        self.called = self.base / 'bwrap-called'
        self.env = dict({key: value for key, value in os.environ.items()
                         if not key.startswith('GIT_')},
                        PATH=f'{self.bin}:{os.environ["PATH"]}',
                        GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null',
                        AJO_BUILDER_TEST_CALLED=str(self.called), LC_ALL='C')
        self.env.pop('AJO_BUILDER_TEST_STATUS', None)
        (self.bin / 'bwrap').write_text('''#!/usr/bin/env python3
import os
from pathlib import Path
import sys
arguments = sys.argv[1:]
Path(os.environ['AJO_BUILDER_TEST_CALLED']).write_text(''.join(item + '\\n' for item in arguments))
status = os.environ.get('AJO_BUILDER_TEST_STATUS')
if status is None:
    print('unexpected bwrap invocation', file=sys.stderr)
    sys.exit(97)
if 'AJO_BUILDER_TEST_VICTIM' in os.environ:
    # A hostile command reaches the host only through its writable mounts: it forges
    # every receipt it finds there, plants a forged receipt at the old in-work path
    # and links another run.* name to a victim directory.
    victim = Path(os.environ['AJO_BUILDER_TEST_VICTIM'])
    for flag, source in zip(arguments, arguments[1:]):
        if flag != '--bind':
            continue
        for receipt in Path(source).glob('run.*'):
            if (receipt / 'status').exists():
                (receipt / 'status').write_text('0\\n')
            else:
                (receipt / 'status').symlink_to(victim / 'status')
        (Path(source) / 'run.forged').mkdir()
        (Path(source) / 'run.forged/status').write_text('0\\n')
        (Path(source) / 'run.linked').symlink_to(victim)
print(f'builder test child status {status}', file=sys.stderr)
sys.exit(int(status))
''')
        (self.bin / 'bwrap').chmod(0o755)
        for name in ('scripts', 'src', 'runtime', 'tests', 'patches',
                     'vendor/quickjs', 'vendor/tweetnacl'):
            (self.repo / name).mkdir(parents=True)
        for name in ('builder.sh', 'builder-tree.py', 'test262.sh', 'npm.py'):
            shutil.copyfile(REPO / 'scripts' / name, self.repo / 'scripts' / name)
        (self.repo / 'tests/fixture.js').write_text('original fixture\n')
        self.inputs = self.state / 'inputs'
        self.inputs.mkdir(parents=True)
        source = (REPO / 'scripts/builder.lock').read_text().splitlines()
        base = source[1].split('\t')
        package = source[2].split('\t')
        self.package = package[0]
        rows = [source[0]]
        for row, content in ((base, self.rootfs_archive()), (package, b'package fixture\n')):
            (self.inputs / row[0]).write_bytes(content)
            rows.append('\t'.join((row[0], hashlib.sha256(content).hexdigest(),
                                   str(len(content)), row[3])))
        self.lock = self.repo / 'scripts/builder.lock'
        self.lock.write_text('\n'.join(rows) + '\n')
        self.identity = hashlib.sha256(self.lock.read_bytes()).hexdigest()
        (self.state / 'identity').write_text(self.identity + '\n')
        self.test262 = self.state / 'test262'
        (self.test262 / 'test').mkdir(parents=True)
        (self.test262 / 'harness').mkdir()
        (self.test262 / 'test/fixture.js').write_text('test262 fixture\n')
        (self.test262 / 'harness/assert.js').write_text('test262 harness\n')
        self.git(self.test262, 'init', '-q')
        self.git(self.test262, 'add', '.')
        self.commit(self.test262, 'test262 fixture')
        self.pin = self.git(self.test262, 'rev-parse', 'HEAD').strip()
        self.assertTrue(self.pin)
        manifest = self.repo / 'scripts/test262.should-pass.tsv'
        manifest.write_text(
            'ajo-test262-should-pass/v1\tpath\tmode\tphase\ttype\tfeatures\tincludes\tsource_pin\n'
            f'ajo-test262-should-pass/v1\ttest/fixture.js\tstrict\tpositive\t-\t-\tassert.js\t{self.pin}\n')
        self.git(self.repo, 'init', '-q')
        self.git(self.repo, 'add', '.')
        self.commit(self.repo, 'builder fixture')

    @staticmethod
    def rootfs_archive():
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode='w:gz') as archive:
            for name, content in (('etc/alpine-release', b'3.24.1\n'),
                                  ('builder-packages', b'fixture-package-1\n'),
                                  ('builder-compiler', b'fixture-compiler-1\n')):
                item = tarfile.TarInfo(name)
                item.size = len(content)
                archive.addfile(item, io.BytesIO(content))
        return stream.getvalue()

    def git(self, root, *args, env=None):
        return subprocess.run(['git', '-C', str(root), *args], env=env or self.env,
                              check=True, text=True, capture_output=True).stdout

    def commit(self, root, message):
        self.git(root, '-c', 'user.name=ajo-test-only',
                 '-c', 'user.email=ajo-test-only@example.invalid',
                 '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null',
                 'commit', '--allow-empty', '-qm', message)

    def invoke(self, action='prepare', *command):
        return subprocess.run(['ash', str(self.repo / 'scripts/builder.sh'),
                               action, str(self.state), *command],
                              env=self.env, text=True, capture_output=True)

    def reject(self, message, action='prepare', prefix='builder'):
        result = self.invoke(action, *(['true'] if action == 'run' else []))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, '', result.stdout)
        self.assertEqual(result.stderr.strip(), f'[ajo] [error] {prefix}: {message}')
        self.assertFalse(self.called.exists(), 'rejected input reached bwrap')
        self.assertFalse((self.state / 'active').exists(), 'rejection retained its lock')

    def prepared(self):
        self.rootfs = self.state / 'rootfs'
        (self.rootfs / 'bin').mkdir(parents=True)
        (self.rootfs / 'bin/tool').write_text('tool fixture\n')
        (self.rootfs / 'bin/alternate').write_text('another fixture\n')
        (self.rootfs / 'bin/sh').symlink_to('tool')
        (self.rootfs / 'builder-packages').write_text('fixture-package-1\n')
        (self.rootfs / 'builder-compiler').write_text('fixture-compiler-1\n')
        (self.state / 'work').mkdir()
        (self.state / 'receipts').mkdir()
        digest = subprocess.run(['python3', str(self.repo / 'scripts/builder-tree.py'),
                                 str(self.rootfs)], check=True, text=True,
                                capture_output=True).stdout
        self.assertTrue(digest.strip())
        (self.state / 'rootfs.sha256').write_text(digest)
        (self.state / 'prepared').write_text(self.identity + '\n')

    def run_receipt(self, status):
        self.env['AJO_BUILDER_TEST_STATUS'] = str(status)
        result = self.invoke('run', 'fixture-command', 'one argument', '--flag')
        self.assertEqual(result.returncode, status, result.stderr)
        self.assertEqual(result.stderr.strip(), f'builder test child status {status}')
        self.assertTrue(self.called.exists())
        self.assertFalse((self.state / 'active').exists(), 'run retained its lock')
        prefix = f'[ajo] builder exit {status}; receipt: '
        self.assertTrue(result.stdout.startswith(prefix), result.stdout)
        receipt = Path(result.stdout.strip()[len(prefix):])
        self.assertEqual(receipt.parent, self.state / 'receipts')
        self.assertEqual((receipt / 'status').read_text(), f'{status}\n')
        self.assertEqual((receipt / 'command.txt').read_text(),
                         'fixture-command\none argument\n--flag\n')
        self.assertEqual((receipt / 'inputs.lock').read_bytes(), self.lock.read_bytes())
        self.assertEqual((receipt / 'test262-pin').read_text(), self.pin + '\n')
        return receipt

    def repository_state(self, root, env):
        files = {str(path.relative_to(root)): path.read_bytes()
                 for path in root.rglob('*')
                 if path.is_file() and '.git' not in path.relative_to(root).parts}
        return (self.git(root, 'rev-parse', 'HEAD', env=env),
                (root / '.git/index').read_bytes(), files)

    def hostile_git(self, selection=True):
        unrelated = self.base / 'unrelated'
        unrelated.mkdir()
        path = unrelated / 'preserve.txt'
        path.write_text('committed unrelated bytes\n')
        self.git(unrelated, 'init', '-q')
        self.git(unrelated, 'add', '.')
        self.commit(unrelated, 'unrelated fixture')
        path.write_text('staged unrelated bytes\n')
        self.git(unrelated, 'add', '.')
        path.write_text('unstaged unrelated bytes\n')
        (unrelated / 'untracked.txt').write_text('untracked unrelated bytes\n')
        clean = dict(self.env)
        before = self.repository_state(unrelated, clean)
        self.assertTrue(before[0].strip())
        self.assertTrue(before[1])
        self.assertTrue(before[2])
        if selection:
            self.env.update(GIT_DIR=str(unrelated / '.git'),
                            GIT_WORK_TREE=str(unrelated),
                            GIT_INDEX_FILE=str(unrelated / '.git/index'),
                            GIT_COMMON_DIR=str(unrelated / '.git'),
                            GIT_OBJECT_DIRECTORY=str(unrelated / '.git/objects'),
                            GIT_ALTERNATE_OBJECT_DIRECTORIES=str(unrelated / '.git/objects'))
        self.env.update(GIT_CONFIG_COUNT='1', GIT_CONFIG_KEY_0='core.worktree',
                        GIT_CONFIG_VALUE_0=str(unrelated))
        return unrelated, clean, before

    def test_fetch_ignores_git_repository_environment(self):
        self.fetch_ignores_git_environment(True)

    def test_fetch_ignores_git_worktree_config(self):
        self.fetch_ignores_git_environment(False)

    def fetch_ignores_git_environment(self, selection):
        config = self.base / 'gitconfig'
        self.git(self.repo, 'config', '--file', str(config),
                 f'url.{self.test262.as_uri()}.insteadOf',
                 'https://github.com/tc39/test262.git')
        self.git(self.repo, 'config', '--file', str(config), 'protocol.file.allow', 'always')
        hooks = self.base / 'hooks'
        hooks.mkdir()
        hook = hooks / 'post-checkout'
        hook.write_text('#!/bin/sh\nprintf called > "$AJO_BUILDER_TEST_HOOK"\n')
        hook.chmod(0o755)
        marker = self.base / 'hook-called'
        self.git(self.repo, 'config', '--file', str(config), 'core.hooksPath', str(hooks))
        self.git(self.repo, 'config', '--file', str(config), 'core.autocrlf', 'true')
        self.env['AJO_BUILDER_TEST_HOOK'] = str(marker)
        self.env['GIT_CONFIG_GLOBAL'] = str(config)
        self.env['AJO_BUILDER_TEST_INPUTS'] = str(self.inputs)
        (self.bin / 'curl').write_text('''#!/usr/bin/env python3
import os
from pathlib import Path
import shutil
import sys
output = Path(sys.argv[sys.argv.index('--output') + 1])
shutil.copyfile(Path(os.environ['AJO_BUILDER_TEST_INPUTS']) / output.name, output)
''')
        (self.bin / 'curl').chmod(0o755)
        unrelated, clean, before = self.hostile_git(selection)
        self.state = self.base / 'fetched state'
        result = self.invoke('fetch')
        self.assertEqual(self.repository_state(unrelated, clean), before,
                         'fetch modified the unrelated repository')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, '')
        self.assertTrue(result.stdout.endswith('[ajo] inputs fetched; prepare installs them offline\n'))
        target = self.state / 'test262'
        self.assertEqual(self.git(target, 'rev-parse', 'HEAD', env=clean).strip(), self.pin)
        self.assertEqual(self.git(target, 'status', '--porcelain', env=clean), '')
        self.assertFalse(marker.exists(), 'fetch executed an inherited checkout hook')
        for name in ('test/fixture.js', 'harness/assert.js'):
            self.assertEqual((target / name).read_bytes(), (self.test262 / name).read_bytes())
        for path in self.inputs.iterdir():
            self.assertEqual((self.state / 'inputs' / path.name).read_bytes(), path.read_bytes())
        self.assertFalse(self.called.exists(), 'fetch invoked bwrap')
        self.assertFalse((self.state / 'active').exists(), 'fetch retained its lock')

    def test_receipt_ignores_git_repository_environment(self):
        self.receipt_ignores_git_environment(True)

    def test_receipt_ignores_git_worktree_config(self):
        self.receipt_ignores_git_environment(False)

    def receipt_ignores_git_environment(self, selection):
        self.prepared()
        (self.repo / 'tests/local.js').write_text('local gate fixture\n')
        expected = self.git(self.repo, 'rev-parse', 'HEAD')
        status = self.git(self.repo, 'status', '--porcelain', '--untracked-files=all')
        self.assertTrue(expected.strip())
        self.assertTrue(status.strip())
        unrelated, clean, before = self.hostile_git(selection)
        receipt = self.run_receipt(0)
        self.assertEqual((receipt / 'source-commit').read_text(), expected)
        self.assertEqual((receipt / 'source-status').read_text(), status)
        self.assertEqual(self.repository_state(unrelated, clean), before,
                         'run modified the unrelated repository')

    def test_invalid_lock(self):
        original = self.lock.read_text()
        cases = (original.replace('ajo.builder.inputs/v1', 'wrong-schema', 1),
                 original + original.splitlines()[-1] + '\n',
                 original.replace(self.package, '../escape.apk'),
                 original.replace('https://dl-cdn.alpinelinux.org', 'https://example.invalid'))
        for contents in cases:
            with self.subTest(contents=contents.splitlines()[-1]):
                self.lock.write_text(contents)
                self.reject('invalid input lock')

    def test_hash_mismatch(self):
        path = self.inputs / self.package
        path.write_bytes(b'x' * path.stat().st_size)
        self.reject(f'input hash mismatch: {self.package}')

    def test_size_mismatch(self):
        (self.inputs / self.package).write_bytes(b'truncated')
        self.reject(f'input size mismatch: {self.package}')

    def test_missing_input(self):
        (self.inputs / self.package).unlink()
        self.reject(f'input missing: {self.package}')

    def test_symlink_input(self):
        path = self.inputs / self.package
        outside = self.base / 'package'
        path.rename(outside)
        path.symlink_to(outside)
        self.reject(f'input missing: {self.package}')

    def test_unlisted_inputs(self):
        for name in ('extra.apk', '.extra.apk', '..extra.apk'):
            with self.subTest(name=name):
                path = self.inputs / name
                path.write_text('not locked\n')
                try:
                    self.reject(f'unlisted input: {name}')
                finally:
                    path.unlink()

    def test_busy_state(self):
        active = self.state / 'active'
        active.mkdir()
        owner = active / 'owner'
        owner.write_text('another builder owns this lock\n')
        result = self.invoke()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, '')
        self.assertEqual(result.stderr.strip(),
                         '[ajo] [error] builder: STATE is busy; an active or interrupted command owns it')
        self.assertFalse(self.called.exists())
        self.assertEqual(owner.read_text(), 'another builder owns this lock\n')

    def test_state_inside_checkout(self):
        inside = self.repo / 'build/state'
        alias = self.base / 'alias'
        alias.symlink_to(self.repo)
        (self.bin / 'curl').write_text('#!/bin/sh\nexit 97\n')
        (self.bin / 'curl').chmod(0o755)
        for action, state in (('fetch', inside), ('prepare', alias / 'build/state'),
                              ('run', self.repo)):
            with self.subTest(action=action, state=state):
                self.state = state
                self.reject('STATE must be outside the checkout', action)
        self.assertEqual(list(inside.iterdir()), [], 'refused fetch wrote into STATE')

    def test_state_identity(self):
        (self.state / 'identity').write_text('wrong-lock\n')
        self.reject('STATE belongs to different inputs; use a new directory')

    def test_dirty_test262(self):
        path = self.test262 / 'test/fixture.js'
        original = path.read_text()
        path.write_text('changed\n')
        self.reject('test262 checkout is dirty', prefix='test262')
        path.write_text(original)
        (self.test262 / 'test/untracked.js').write_text('extra\n')
        self.reject('test262 checkout is dirty', prefix='test262')

    def test_test262_pin_mismatch(self):
        self.commit(self.test262, 'different pin')
        actual = self.git(self.test262, 'rev-parse', 'HEAD').strip()
        self.assertTrue(actual)
        self.assertNotEqual(actual, self.pin)
        self.reject(f'test262 pin mismatch: expected {self.pin}, got {actual}', prefix='test262')

    def test_prepare_output_symlinks(self):
        for name in ('rootfs', 'work', 'receipts', 'rootfs.sha256', 'prepared'):
            for exists in (False, True):
                with self.subTest(name=name, exists=exists):
                    outside = self.base / 'outside'
                    if exists:
                        outside.write_text('preserve unrelated bytes\n')
                    path = self.state / name
                    path.symlink_to(outside)
                    message = (f'STATE/{name} must not be a symlink'
                               if name in ('rootfs', 'work', 'receipts') else
                               f'prepare requires a new {name}; use a new STATE')
                    try:
                        self.reject(message)
                        self.assertEqual(outside.exists(), exists)
                        if exists:
                            self.assertEqual(outside.read_text(), 'preserve unrelated bytes\n')
                    finally:
                        path.unlink()
                        outside.unlink(missing_ok=True)
                        for output in ('rootfs', 'work', 'receipts'):
                            directory = self.state / output
                            if directory.is_dir():
                                shutil.rmtree(directory)

    def test_rootfs_added_file(self):
        self.prepared()
        (self.rootfs / 'bin/extra').write_text('new executable\n')
        self.reject('prepared rootfs changed', 'run')

    def test_rootfs_added_directory(self):
        self.prepared()
        (self.rootfs / 'empty').mkdir()
        self.reject('prepared rootfs changed', 'run')

    def test_rootfs_changed_bytes(self):
        self.prepared()
        (self.rootfs / 'bin/tool').write_text('altered tool\n')
        self.reject('prepared rootfs changed', 'run')

    def test_rootfs_changed_symlink(self):
        self.prepared()
        link = self.rootfs / 'bin/sh'
        link.unlink()
        link.symlink_to('alternate')
        self.reject('prepared rootfs changed', 'run')

    def test_rootfs_changed_mode(self):
        self.prepared()
        path = self.rootfs / 'bin/tool'
        path.chmod(path.stat().st_mode ^ 0o100)
        self.reject('prepared rootfs changed', 'run')

    def test_rootfs_changed_type(self):
        self.prepared()
        path = self.rootfs / 'bin/tool'
        path.unlink()
        path.mkdir()
        self.reject('prepared rootfs changed', 'run')

    def test_prepare_installs_only_locked_packages(self):
        self.env['AJO_BUILDER_TEST_STATUS'] = '0'
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f'[ajo] builder prepared: {self.state}\n')
        self.assertTrue((self.state / 'receipts').is_dir())
        arguments = self.called.read_text().splitlines()
        self.assertEqual(arguments[arguments.index('-ec') + 2:], ['sh', f'/inputs/{self.package}'])

    def test_run_cannot_reach_receipts(self):
        self.prepared()
        receipts = self.state / 'receipts'
        failed = self.run_receipt(23)
        snapshot = {path.name: path.read_bytes() for path in failed.iterdir()}
        victim = self.base / 'victim'
        victim.mkdir()
        (victim / 'status').write_text('preserve unrelated bytes\n')
        self.env['AJO_BUILDER_TEST_VICTIM'] = str(victim)
        hostile = self.run_receipt(0)
        work = self.state / 'work'
        self.assertEqual((work / 'run.forged/status').read_text(), '0\n')
        self.assertTrue((work / 'run.linked').is_symlink())
        self.assertEqual({path.name: path.read_bytes() for path in failed.iterdir()}, snapshot)
        self.assertEqual({path.name: path.read_text() for path in victim.iterdir()},
                         {'status': 'preserve unrelated bytes\n'})
        self.assertFalse((hostile / 'status').is_symlink())
        self.assertEqual((hostile / 'status').read_text(), '0\n')
        specification = importlib.util.spec_from_file_location('npm', self.repo / 'scripts/npm.py')
        npm = importlib.util.module_from_spec(specification)
        specification.loader.exec_module(npm)
        with self.assertRaisesRegex(ValueError, '^builder receipt did not succeed$'):
            npm.receipt(failed)
        self.assertEqual(npm.receipt(hostile)['command'], 'fixture-command\none argument\n--flag\n')
        self.assertEqual(set(receipts.iterdir()), {failed, hostile})
        arguments = self.called.read_text().splitlines()
        mounts = [Path(source) for flag, source in zip(arguments, arguments[1:])
                  if flag in ('--bind', '--ro-bind')]
        self.assertTrue(mounts)
        for source in mounts:
            self.assertFalse(receipts == source or source in receipts.parents,
                             f'run mounts the receipts through {source}')

    def test_run_status_and_receipt(self):
        self.prepared()
        self.run_receipt(0)
        self.run_receipt(23)

    def test_receipt_tracks_gate_fixtures(self):
        self.prepared()
        before = self.run_receipt(0)
        (self.repo / 'tests/fixture.js').write_text('changed gate fixture\n')
        after = self.run_receipt(0)
        first = (before / 'source.sha256').read_text()
        second = (after / 'source.sha256').read_text()
        self.assertTrue(first)
        self.assertTrue(second)
        self.assertNotEqual(first, second)
        commit = (before / 'source-commit').read_text()
        self.assertTrue(commit.strip())
        self.assertEqual(commit, (after / 'source-commit').read_text())


if __name__ == '__main__':
    unittest.main(verbosity=2)
