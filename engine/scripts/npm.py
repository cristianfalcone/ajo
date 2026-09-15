#!/usr/bin/env python3
"""Pack the two native npm packages from one verified release and builder receipt."""
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tarfile

REPO = Path(__file__).resolve().parent.parent
NAMES = ("ajo-engine", "ajo-engine-compiler")
COMMON = ("quickjs-MIT.txt", "quickjs-Unicode-3.0.txt", "musl-linked-notices.txt",
          "gcc-COPYING3", "gcc-COPYING.RUNTIME")
ENGINE = ("sqlite-blessing.txt", "tweetnacl-public-domain.txt", "argon2-CC0-1.0.txt",
          "mbedtls-Apache-2.0.txt", "gcc-longlong-notice.txt")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_release(path, pin, notices):
    """Read only the exact regular members of the paired release."""
    prefix = "ajo-engine-" + pin
    expected = set(NAMES) | {"PIN", "LICENSE", "THIRD_PARTY.md", "SHA256SUMS"} | notices
    files = {}
    seen = set()
    with tarfile.open(path, "r:gz") as archive:
        for member in archive:
            name = member.name
            if name in seen:
                raise ValueError("duplicate release member: " + name)
            seen.add(name)
            if member.isdir() and name in {prefix, prefix + "/licenses"}:
                continue
            if not name.startswith(prefix + "/") or not member.isfile():
                raise ValueError("unsafe release member: " + name)
            relative = name[len(prefix) + 1:]
            if relative not in expected:
                raise ValueError("unexpected release member: " + relative)
            files[relative] = archive.extractfile(member).read()
            if relative in NAMES and member.mode != 0o755:
                raise ValueError("executable mode must be 0755: " + relative)
    if set(files) != expected:
        raise ValueError("release members do not match the required inventory")
    checks = {}
    for line in files["SHA256SUMS"].decode("ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9_./-]+)", line)
        if not match or match[2] in checks:
            raise ValueError("invalid release checksum list")
        checks[match[2]] = match[1]
    if set(checks) != expected - {"SHA256SUMS"}:
        raise ValueError("release checksum coverage mismatch")
    for name, checksum in checks.items():
        if digest(files[name]) != checksum:
            raise ValueError("release checksum mismatch: " + name)
    if files["PIN"] != (pin + "\n").encode():
        raise ValueError("release PIN mismatch")
    for name in NAMES:
        if pin.encode() + b"\0" not in files[name]:
            raise ValueError("binary does not embed the release pin: " + name)
    return files


def static_pie(data, name):
    """Reject a wrong architecture or a dependency on a dynamic loader/library."""
    if data[:7] != b"\x7fELF\x02\x01\x01" or len(data) < 64:
        raise ValueError("not a Linux x64 static PIE: " + name)
    kind, machine = struct.unpack_from("<HH", data, 16)
    offset = struct.unpack_from("<Q", data, 32)[0]
    size, count = struct.unpack_from("<HH", data, 54)
    if (kind, machine, size) != (3, 62, 56) or not count or offset + size * count > len(data):
        raise ValueError("not a Linux x64 static PIE: " + name)
    for index in range(count):
        position = offset + size * index
        segment = struct.unpack_from("<I", data, position)[0]
        if segment == 3:
            raise ValueError("binary requires an ELF interpreter: " + name)
        if segment == 2:
            start = struct.unpack_from("<Q", data, position + 8)[0]
            length = struct.unpack_from("<Q", data, position + 32)[0]
            if start + length > len(data) or length % 16:
                raise ValueError("invalid ELF dynamic table: " + name)
            for entry in range(start, start + length, 16):
                tag = struct.unpack_from("<q", data, entry)[0]
                if tag == 0:
                    break
                if tag == 1:
                    raise ValueError("binary requires a shared library: " + name)


def receipt(directory):
    if (directory / "status").read_text().strip() != "0":
        raise ValueError("builder receipt did not succeed")
    commit = (directory / "source-commit").read_text().strip()
    current = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or current != commit:
        raise ValueError("builder source commit differs from checkout")
    fingerprint = subprocess.check_output([
        sys.executable, str(REPO / "scripts/builder-tree.py"), str(REPO),
        "src", "runtime", "scripts", "tests", "patches", "vendor/quickjs", "vendor/tweetnacl"
    ], text=True).strip()
    if fingerprint != (directory / "source.sha256").read_text().strip():
        raise ValueError("builder source fingerprint differs from checkout")
    lock = (directory / "inputs.lock").read_bytes()
    if lock != (REPO / "scripts/builder.lock").read_bytes():
        raise ValueError("builder input lock differs from checkout")
    return {"commit": commit, "fingerprint": fingerprint,
            "status": (directory / "source-status").read_text(),
            "lockSha256": digest(lock), "command": (directory / "command.txt").read_text(),
            "receiptSha256": {f.name: digest(f.read_bytes()) for f in sorted(directory.iterdir()) if f.is_file()}}


def pack(release, build, output):
    source = receipt(build)
    pin = re.search(r'^#define AJO_ENGINE_PIN "([^"]+)"',
                    (REPO / "src/artifact.h").read_text(), re.M)[1]
    notices = {"licenses/" + name for name in COMMON + ENGINE}
    files = read_release(release, pin, notices)
    for name in NAMES:
        static_pie(files[name], name)
    for name in {"LICENSE", "THIRD_PARTY.md"} | notices:
        if files[name] != (REPO / name).read_bytes():
            raise ValueError("release notice differs from checkout: " + name)
    output.mkdir(parents=True, exist_ok=False)
    results = []
    for name in NAMES:
        package = REPO / "packages" / name
        metadata = json.loads((package / "package.json").read_text())
        if (metadata["name"] != name or metadata["bin"] != {name: "bin/" + name}
                or metadata.get("scripts") or metadata.get("dependencies")
                or metadata.get("optionalDependencies")):
            raise ValueError("invalid native package metadata: " + name)
        stage = output / name
        (stage / "bin").mkdir(parents=True)
        (stage / "licenses").mkdir()
        contents = {"bin/" + name: files[name], "PIN": files["PIN"], "LICENSE": files["LICENSE"]}
        for notice in COMMON + (ENGINE if name == "ajo-engine" else ()):
            contents["licenses/" + notice] = files["licenses/" + notice]
        for item in ("package.json", "README.md", "THIRD_PARTY.md"):
            contents[item] = (package / item).read_bytes()
        provenance = {"schema": 1, "package": name, "version": metadata["version"], "pin": pin,
                      "source": source, "releaseSha256": digest(release.read_bytes()),
                      "binarySha256": digest(files[name]),
                      "packageInputsSha256": {key: digest(value) for key, value in sorted(contents.items())},
                      "limits": "Descriptive local build records; not authenticated or proof of reproducible builds."}
        contents["PROVENANCE.json"] = (json.dumps(provenance, indent=2) + "\n").encode()
        contents["SHA256SUMS"] = "".join(digest(value) + "  " + key + "\n"
                                        for key, value in sorted(contents.items())).encode()
        for key, value in contents.items():
            target = stage / key
            target.write_bytes(value)
            target.chmod(0o755 if key.startswith("bin/") else 0o644)
        completed = subprocess.run(["npm", "pack", "--ignore-scripts", "--json", "--pack-destination", str(output)],
                                   cwd=stage, check=True, capture_output=True, text=True)
        (output / (name + ".pack.json")).write_text(completed.stdout)
        (output / (name + ".pack.stderr")).write_text(completed.stderr)
        result = json.loads(completed.stdout)[name]
        tarball = output / result["filename"]
        with tarfile.open(tarball, "r:gz") as archive:
            members = archive.getmembers()
            if {item.name for item in members} != {"package/" + key for key in contents} or len(members) != len(contents):
                raise ValueError("npm tarball inventory mismatch: " + name)
            for item in members:
                key = item.name[len("package/"):]
                mode = 0o755 if key.startswith("bin/") else 0o644
                if not item.isfile() or item.mode != mode or archive.extractfile(item).read() != contents[key]:
                    raise ValueError("npm tarball content or mode mismatch: " + key)
        results.append({"name": name, "version": metadata["version"], "file": tarball.name,
                        "sha256": digest(tarball.read_bytes()), "integrity": result["integrity"],
                        "bytes": tarball.stat().st_size, "binarySha256": digest(files[name])})
    (output / "packages.json").write_text(json.dumps(results, indent=2) + "\n")
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("usage: python3 scripts/npm.py RELEASE BUILDER_RECEIPT OUTPUT")
    try:
        pack(*(Path(value).resolve() for value in sys.argv[1:]))
    except (OSError, ValueError, KeyError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit("[ajo] [error] " + str(error))
