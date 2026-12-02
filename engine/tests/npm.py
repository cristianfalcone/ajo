#!/usr/bin/env python3
"""Behavior checks for the native release-to-npm boundary; no native execution."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import re
import struct
import tarfile
import tempfile
import types
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location("pack_native", Path(__file__).resolve().parents[1] / "scripts/npm.py")
PACK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACK)
PIN = "test-bytecode-contract"
PREFIX = "ajo-engine-" + PIN + "/"


def elf(segment=1, tag=0):
    data = bytearray(136)
    data[:7] = b"\x7fELF\x02\x01\x01"
    struct.pack_into("<HH", data, 16, 3, 62)
    struct.pack_into("<Q", data, 32, 64)
    struct.pack_into("<HH", data, 54, 56, 1)
    struct.pack_into("<I", data, 64, segment)
    struct.pack_into("<Q", data, 72, 120)
    struct.pack_into("<Q", data, 96, 16)
    struct.pack_into("<q", data, 120, tag)
    return data


class Release(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.path = Path(self.temporary.name) / "release.tar.gz"
        self.files = {name: b"binary\0" + PIN.encode() + b"\0" for name in PACK.NAMES}
        self.files.update({"PIN": (PIN + "\n").encode(), "LICENSE": b"own license",
                           "THIRD_PARTY.md": b"inventory", "licenses/example.txt": b"third-party notice"})

    def archive(self, *, overrides=None, extra=None, omitted=None):
        checks = "".join(PACK.digest(value) + "  " + name + "\n" for name, value in self.files.items())
        members = dict(self.files, SHA256SUMS=checks.encode())
        members.update(overrides or {})
        if omitted:
            del members[omitted]
        with tarfile.open(self.path, "w:gz") as archive:
            for name, value in members.items():
                item = tarfile.TarInfo(PREFIX + name)
                item.mode = 0o755 if name in PACK.NAMES else 0o644
                item.size = len(value)
                archive.addfile(item, io.BytesIO(value))
            if extra:
                archive.addfile(extra)

    def read(self):
        return PACK.read_release(self.path, PIN, {"licenses/example.txt"})

    def test_valid_exact_release(self):
        self.archive()
        self.assertEqual(self.read()["ajo-engine"], self.files["ajo-engine"])

    def test_corrupt_binary_reports_checksum(self):
        self.archive(overrides={"ajo-engine": b"tampered"})
        with self.assertRaisesRegex(ValueError, "^release checksum mismatch: ajo-engine$"):
            self.read()

    def test_missing_member_rejected(self):
        self.archive(omitted="PIN")
        with self.assertRaisesRegex(ValueError, "^release members do not match"):
            self.read()

    def test_missing_checksum_rejected(self):
        self.archive(overrides={"SHA256SUMS": b""})
        with self.assertRaisesRegex(ValueError, "^release checksum coverage mismatch$"):
            self.read()

    def test_incompatible_pair_even_with_valid_checksums(self):
        self.files["ajo-engine-compiler"] = b"another contract"
        self.archive()
        with self.assertRaisesRegex(ValueError, "^binary does not embed the release pin: ajo-engine-compiler$"):
            self.read()

    def test_different_pin_even_with_valid_checksums(self):
        self.files["PIN"] = b"wrong\n"
        self.archive()
        with self.assertRaisesRegex(ValueError, "^release PIN mismatch$"):
            self.read()

    def test_path_traversal_rejected_without_extraction(self):
        self.archive(extra=tarfile.TarInfo("../outside"))
        with self.assertRaisesRegex(ValueError, "^unsafe release member: ../outside$"):
            self.read()
        self.assertFalse((self.path.parent.parent / "outside").exists())

    def test_link_rejected(self):
        link = tarfile.TarInfo(PREFIX + "link")
        link.type = tarfile.SYMTYPE
        link.linkname = "/etc/passwd"
        self.archive(extra=link)
        with self.assertRaisesRegex(ValueError, "^unsafe release member: .*link$"):
            self.read()

    def test_failed_receipt_rejected_before_source_reads(self):
        directory = self.path.parent / "receipt"
        directory.mkdir()
        (directory / "status").write_text("1\n")
        with self.assertRaisesRegex(ValueError, "^builder receipt did not succeed$"):
            PACK.receipt(directory)

    def test_dirty_source_status_rejected(self):
        directory = self.path.parent / "dirty-receipt"
        directory.mkdir()
        commit = "a" * 40
        (directory / "status").write_text("0\n")
        (directory / "source-commit").write_text(commit + "\n")
        (directory / "source-status").write_text(" M engine/src/engine.c\n")
        with mock.patch.object(PACK.subprocess, "check_output", return_value=commit + "\n"):
            with self.assertRaisesRegex(ValueError, "^builder source tree was dirty$"):
                PACK.receipt(directory)


class Native(unittest.TestCase):
    def test_static_pie_admitted(self):
        PACK.static_pie(elf(), "tool")

    def test_dynamic_loader_rejected(self):
        with self.assertRaisesRegex(ValueError, "^binary requires an ELF interpreter: tool$"):
            PACK.static_pie(elf(3), "tool")

    def test_shared_library_rejected(self):
        with self.assertRaisesRegex(ValueError, "^binary requires a shared library: tool$"):
            PACK.static_pie(elf(2, 1), "tool")

    def test_wrong_architecture_rejected(self):
        image = elf()
        struct.pack_into("<H", image, 18, 183)
        with self.assertRaisesRegex(ValueError, "^not a Linux x64 static PIE: tool$"):
            PACK.static_pie(image, "tool")


class Packages(unittest.TestCase):
    """Packs a release built from the checkout's notices, with npm pack faked."""

    def test_notices_per_package(self):
        pin = re.search(r'^#define AJO_ENGINE_PIN "([^"]+)"', (PACK.REPO / "src/artifact.h").read_text(), re.M)[1]
        members = {name: (PACK.REPO / name).read_bytes() for name in
                   ["LICENSE", "THIRD_PARTY.md"] + ["licenses/" + notice for notice in PACK.COMMON + PACK.ENGINE]}
        members.update({name: bytes(elf()) + pin.encode() + b"\0" for name in PACK.NAMES})
        members["PIN"] = (pin + "\n").encode()
        members["SHA256SUMS"] = "".join(PACK.digest(value) + "  " + name + "\n" for name, value in members.items()).encode()
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            release = directory / "release.tar.gz"
            with tarfile.open(release, "w:gz") as archive:
                for name, value in members.items():
                    item = tarfile.TarInfo("ajo-engine-" + pin + "/" + name)
                    item.size = len(value)
                    archive.addfile(item, io.BytesIO(value))

            def npm(command, cwd, **options):
                # Like npm pack: the `files` entries plus the files npm always includes.
                metadata = json.loads((cwd / "package.json").read_text())
                name = metadata["name"]
                listed = set(metadata["files"]) | {"package.json", "README.md", "LICENSE"}
                tarball = Path(command[-1]) / (name + ".tgz")
                with tarfile.open(tarball, "w:gz") as archive:
                    for path in sorted(cwd.rglob("*")):
                        relative = path.relative_to(cwd).as_posix()
                        if path.is_file() and (relative in listed or relative.split("/")[0] in listed):
                            archive.add(path, "package/" + relative)
                return types.SimpleNamespace(stdout=json.dumps({name: {"filename": tarball.name, "integrity": "test"}}))

            with mock.patch.object(PACK, "receipt", return_value={}), \
                    mock.patch.object(PACK.subprocess, "run", npm), contextlib.redirect_stdout(io.StringIO()):
                PACK.pack(release, directory / "receipt", directory / "npm")
            runtime = (directory / "npm/ajo-engine/THIRD_PARTY.md").read_bytes()
            compiler = (directory / "npm/ajo-engine-compiler/THIRD_PARTY.md").read_bytes()
            self.assertTrue(runtime and compiler)
            self.assertEqual(runtime, members["THIRD_PARTY.md"])
            self.assertEqual(compiler, (PACK.REPO.parent / "packages/ajo-engine-compiler/THIRD_PARTY.md").read_bytes())
            with tarfile.open(directory / "npm/ajo-engine.tgz") as archive:
                guide = archive.extractfile("package/LLMs.md").read()
            with tarfile.open(directory / "npm/ajo-engine-compiler.tgz") as archive:
                self.assertNotIn("package/LLMs.md", archive.getnames())
            expected = (PACK.REPO.parent / "packages/ajo-engine/LLMs.md").read_bytes()
            self.assertTrue(guide and expected)
            self.assertEqual(guide, expected)


if __name__ == "__main__":
    unittest.main()
