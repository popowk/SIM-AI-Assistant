#!/usr/bin/env python3
"""Print the exact content-addressed files required by the current manifest."""
import hashlib
import json
import pathlib
import re
import sys


def inventory(dist, version):
    manifest = json.loads((dist / "SIMAI-update-manifest.json").read_text())
    if (manifest.get("schema") != 1 or manifest.get("version") != version
            or manifest.get("bundleIdentifier") != "com.simai.assistant"
            or manifest.get("architecture") != "arm64"
            or type(manifest.get("build")) is not int or manifest["build"] <= 0):
        raise ValueError("Manifest identity does not match release")
    entries = manifest.get("entries")
    if not isinstance(entries, list) or not 0 < len(entries) <= 256:
        raise ValueError("Invalid manifest entries")
    required = {}
    paths = set()
    for entry in entries:
        path = entry["path"]
        if path in paths:
            raise ValueError("Duplicate bundle path")
        paths.add(path)
        if entry["kind"] == "symlink":
            continue
        if entry["kind"] != "file":
            raise ValueError("Unknown manifest entry kind")
        digest = entry["sha256"]
        size = entry["size"]
        if not re.fullmatch(r"[0-9a-f]{64}", digest) or type(size) is not int or size < 0:
            raise ValueError("Invalid asset digest or size")
        name = f"SIMAI-file-{digest}.bin"
        if name in required and required[name] != size:
            raise ValueError("Conflicting asset sizes")
        required[name] = size
    if not required:
        raise ValueError("Manifest contains no files")
    for name, size in required.items():
        asset = dist / name
        if not asset.is_file() or asset.is_symlink() or asset.stat().st_size != size:
            raise ValueError(f"Missing or invalid asset: {name}")
        with asset.open("rb") as stream:
            digest = hashlib.sha256()
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        if name != f"SIMAI-file-{digest.hexdigest()}.bin":
            raise ValueError(f"Digest mismatch: {name}")
    return sorted(required)


if __name__ == "__main__":
    for name in inventory(pathlib.Path(sys.argv[1]), sys.argv[2]):
        print(name)
