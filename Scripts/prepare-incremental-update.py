#!/usr/bin/env python3
"""Create a complete bundle manifest and content-addressed release assets."""
import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import stat
import sys

app, dist = map(pathlib.Path, sys.argv[1:3])
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "com.simai.assistant"
entries = []
for old in dist.glob("SIMAI-file-*.bin"):
    old.unlink()
for item in sorted(app.rglob("*")):
    relative = item.relative_to(app).as_posix()
    assert relative.startswith("Contents/")
    assert all(re.fullmatch(r"[A-Za-z0-9_.+-]+", part) and part not in (".", "..")
               for part in relative.split("/")), relative
    mode = item.lstat().st_mode
    if stat.S_ISLNK(mode):
        target = os.readlink(item)
        assert re.fullmatch(r"[A-Za-z0-9_.+-]+", target) and target not in (".", ".."), relative
        assert (item.parent / target).is_file(), relative
        entries.append({"path": relative, "kind": "symlink", "target": target})
    elif stat.S_ISDIR(mode):
        continue
    elif stat.S_ISREG(mode):
        with item.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        size = item.stat().st_size
        assert size <= 256 * 1024 * 1024, relative
        asset = dist / ("SIMAI-file-" + digest + ".bin")
        if not asset.exists():
            shutil.copyfile(item, asset)
        entries.append({"path": relative, "kind": "file", "sha256": digest,
                        "size": size, "mode": 493 if mode & 0o111 else 420})
    else:
        raise RuntimeError("Unsupported bundle entry: " + relative)
assert 0 < len(entries) <= 256
assert sum(e.get("size", 0) for e in entries) <= 512 * 1024 * 1024
manifest = {"schema": 1, "bundleIdentifier": info["CFBundleIdentifier"],
            "version": info["CFBundleShortVersionString"],
            "build": int(info["CFBundleVersion"]), "architecture": "arm64", "entries": entries}
(dist / "SIMAI-update-manifest.json").write_text(json.dumps(manifest, sort_keys=True, separators=(",", ":")))
print("Incremental update manifest:", len(entries), "entries")
