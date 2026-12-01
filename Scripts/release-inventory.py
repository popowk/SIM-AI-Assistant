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
            or type(manifest.get("build")) is not int or not 1 <= manifest["build"] <= 1_000_000
            or not re.fullmatch(r"[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}", version)):
        raise ValueError("Manifest identity does not match release")
    entries = manifest.get("entries")
    if not isinstance(entries, list) or not 0 < len(entries) <= 256:
        raise ValueError("Invalid manifest entries")
    required = {}
    paths = set()
    by_path = {}
    total = 0

    def safe_component(part):
        return part not in (".", "..") and len(part) <= 200 and re.fullmatch(r"[A-Za-z0-9_.+-]+", part)

    for entry in entries:
        path = entry["path"]
        parts = path.split("/")
        if (not 2 <= len(parts) <= 12 or parts[0] != "Contents"
                or not all(safe_component(part) for part in parts)
                or path.lower() in paths):
            raise ValueError("Invalid or duplicate bundle path")
        paths.add(path.lower())
        by_path[path] = entry
        if entry["kind"] == "symlink":
            if (not safe_component(entry["target"])
                    or any(entry.get(key) is not None for key in ("sha256", "size", "mode"))):
                raise ValueError("Invalid symlink entry")
            continue
        if entry["kind"] != "file":
            raise ValueError("Unknown manifest entry kind")
        digest = entry["sha256"]
        size = entry["size"]
        if (not re.fullmatch(r"[0-9a-f]{64}", digest) or type(size) is not int
                or not 0 <= size <= 268_435_456 or entry.get("mode") not in (420, 493)
                or entry.get("target") is not None):
            raise ValueError("Invalid asset digest, size or mode")
        total += size
        if total > 536_870_912:
            raise ValueError("Bundle exceeds size limit")
        name = f"SIMAI-file-{digest}.bin"
        if name in required and required[name] != size:
            raise ValueError("Conflicting asset sizes")
        required[name] = size
    for path, entry in by_path.items():
        parts = path.split("/")
        if any("/".join(parts[:i]).lower() in paths for i in range(1, len(parts))):
            raise ValueError("File used as directory")
        if entry["kind"] == "symlink":
            parent = "/".join(parts[:-1]) + "/"
            seen = {path}
            next_path = parent + entry["target"]
            while True:
                if next_path in seen or next_path not in by_path:
                    raise ValueError("Invalid symlink chain")
                seen.add(next_path)
                next_entry = by_path[next_path]
                if next_entry["kind"] == "file":
                    break
                next_path = parent + next_entry["target"]
    for path in ("Contents/Info.plist", "Contents/MacOS/SIMAIAssistant",
                 "Contents/_CodeSignature/CodeResources"):
        if by_path.get(path, {}).get("kind") != "file":
            raise ValueError("Required bundle file missing")
    if by_path["Contents/MacOS/SIMAIAssistant"].get("mode") != 493:
        raise ValueError("Executable mode missing")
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
