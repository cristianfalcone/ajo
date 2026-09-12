"""Malformed content-addressed artifacts must fail without crashing the runner."""

import hashlib
from pathlib import Path
import re
import resource
import struct
import subprocess
import sys
import tempfile

runner, fixture, allocation_runner = sys.argv[1:]
source = Path(__file__).resolve().parents[2] / 'src/test262-artifact.h'
magic = re.search(r'#define AJO_TEST262_ARTIFACT_MAGIC "([^"]+)"', source.read_text()).group(1).encode()
data = Path(fixture).read_bytes()
assert data.startswith(magic), 'fixture has the wrong format'
assert struct.unpack_from('<I', data, len(magic) + 16)[0] >= 2, 'fixture needs two units'
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def string_end(offset):
	return offset + 4 + struct.unpack_from('<I', data, offset)[0]


offset = len(magic) + 20
for _ in range(3):
	offset = string_end(offset)
offset = string_end(offset + 4)
second = string_end(offset)

with tempfile.TemporaryDirectory(prefix='ajo-test262-artifact-') as directory:
	def reject(payload, label, executable=runner, diagnostic=None):
		path = Path(directory) / (hashlib.sha256(payload).hexdigest() + '.t262')
		path.write_bytes(payload)
		result = subprocess.run([executable, str(path)], capture_output=True, text=True, timeout=5)
		assert result.returncode == 2, f'{label} exited {result.returncode}: {result.stderr}'
		expected = diagnostic or f'malformed test262 artifact {path}'
		assert expected in result.stderr, f'{label}: {result.stderr}'
		assert not result.stdout, f'{label}: {result.stdout}'

	reject(data[:second + 8], 'truncated unit name')
	reject(data[:len(magic) + 20], 'truncated header')
	reject(data + b'\x00', 'trailing bytes')
	count = bytearray(data)
	struct.pack_into('<I', count, len(magic) + 16, 0)
	reject(count, 'empty unit count')
	# Fault injection prevents the broken runner from attempting a huge allocation.
	struct.pack_into('<I', count, len(magic) + 16, 0xffffffff)
	reject(count, 'oversized unit count', allocation_runner)
	reject(data, 'unit allocation failure', allocation_runner, 'cannot allocate test262 units')

print('[ajo] malformed test262 artifact tests passed')
