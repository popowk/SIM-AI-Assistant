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
import subprocess
import tempfile

app, dist = map(pathlib.Path, sys.argv[1:3])
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "com.simai.assistant"
entries = []
for old in dist.glob("SIMAI-file-*.bin"):
    old.unlink()
for item in sorted(app.rglob("*")):
    relative = item.relative_to(app).as_posix()
    mode = item.lstat().st_mode
    # rglob includes the Contents directory itself, not just its children.
    # Only accept it as a real directory; all file/link entries must be inside.
    if relative == "Contents" and stat.S_ISDIR(mode):
        continue
    assert relative.startswith("Contents/"), relative
    assert all(re.fullmatch(r"[A-Za-z0-9_.+-]+", part) and part not in (".", "..")
               for part in relative.split("/")), relative
    if stat.S_ISLNK(mode):
        target = os.readlink(item)
        assert re.fullmatch(r"[A-Za-z0-9_.+-]+", target) and target not in (".", ".."), relative
        assert (item.parent / target).is_file(), relative
        entries.append({"path": relative, "kind": "symlink", "target": target})
    elif stat.S_ISDIR(mode):
        continue
    elif stat.S_ISREG(mode):
        with item.open("rb") as stream:
            hasher = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                hasher.update(chunk)
            digest = hasher.hexdigest()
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
# Reassemble from the actual publication payloads on the runner and
# verify the original code signature before releasing an update.
with tempfile.TemporaryDirectory(prefix="simai-update-verify-") as scratch:
    reconstructed = pathlib.Path(scratch) / "Reconstructed.app"
    reconstructed.mkdir()
    for entry in entries:
        if entry["kind"] != "file":
            continue
        destination = reconstructed / entry["path"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(dist / ("SIMAI-file-" + entry["sha256"] + ".bin"), destination)
        destination.chmod(entry["mode"])
    for entry in entries:
        if entry["kind"] == "symlink":
            destination = reconstructed / entry["path"]
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.symlink_to(entry["target"])
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(reconstructed)], check=True)
print("Incremental update manifest and reconstructed bundle verified:", len(entries), "entries")
