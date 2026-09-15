#!/usr/bin/env python3
"""Behavior checks for the native release-to-npm boundary; no native execution."""
import importlib.util
import io
from pathlib import Path
import struct
import tarfile
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("pack_native", Path(__file__).resolve().parents[1] / "scripts/npm.py")
PACK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACK)
PIN = "test-bytecode-contract"
PREFIX = "ajo-engine-" + PIN + "/"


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

    def test_duplicate_rejected(self):
        self.archive(extra=tarfile.TarInfo(PREFIX + "PIN"))
        with self.assertRaisesRegex(ValueError, "^duplicate release member: .*PIN$"):
            self.read()

    def test_failed_receipt_rejected_before_source_reads(self):
        directory = self.path.parent / "receipt"
        directory.mkdir()
        (directory / "status").write_text("1\n")
        with self.assertRaisesRegex(ValueError, "^builder receipt did not succeed$"):
            PACK.receipt(directory)


class Native(unittest.TestCase):
    def image(self, segment=1, tag=0):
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

    def test_static_pie_admitted(self):
        PACK.static_pie(self.image(), "tool")

    def test_dynamic_loader_rejected(self):
        with self.assertRaisesRegex(ValueError, "^binary requires an ELF interpreter: tool$"):
            PACK.static_pie(self.image(3), "tool")

    def test_shared_library_rejected(self):
        with self.assertRaisesRegex(ValueError, "^binary requires a shared library: tool$"):
            PACK.static_pie(self.image(2, 1), "tool")

    def test_wrong_architecture_rejected(self):
        image = self.image()
        struct.pack_into("<H", image, 18, 183)
        with self.assertRaisesRegex(ValueError, "^not a Linux x64 static PIE: tool$"):
            PACK.static_pie(image, "tool")


if __name__ == "__main__":
    unittest.main()
