#!/usr/bin/env python3
"""Fingerprint names, types, modes, link targets and bytes without following links."""
import hashlib
import json
import os
from pathlib import Path
import stat
import sys


def fingerprint(root, entries):
    digest = hashlib.sha256()

    def visit(path):
        info = path.lstat()
        row = [str(path.relative_to(root)), info.st_mode]
        if stat.S_ISLNK(info.st_mode):
            row.append(os.readlink(path))
        elif stat.S_ISREG(info.st_mode):
            content = hashlib.sha256()
            with path.open('rb') as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                    content.update(chunk)
            row.append(content.hexdigest())
        elif not stat.S_ISDIR(info.st_mode):
            raise ValueError(f'unsupported file type: {path}')
        digest.update(json.dumps(row, ensure_ascii=True).encode() + b'\n')
        if stat.S_ISDIR(info.st_mode):
            for child in sorted(path.iterdir()):
                visit(child)

    for entry in sorted(entries or ['.']):
        visit(root / entry)
    return digest.hexdigest()


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit('usage: builder-tree.py ROOT [ENTRY ...]')
    try:
        print(fingerprint(Path(sys.argv[1]), sys.argv[2:]))
    except (OSError, ValueError) as error:
        sys.exit(f'[ajo] [error] builder: cannot fingerprint tree: {error}')
