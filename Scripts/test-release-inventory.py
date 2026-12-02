#!/usr/bin/env python3
import hashlib
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("release-inventory.py")


class InventoryTests(unittest.TestCase):
    def test_inventory(self):
        with tempfile.TemporaryDirectory() as tmp:
            dist = pathlib.Path(tmp)
            data = b"required content"
            digest = hashlib.sha256(data).hexdigest()
            name = f"SIMAI-file-{digest}.bin"
            asset = dist / name
            asset.write_bytes(data)
            (dist / ("SIMAI-file-" + "0" * 64 + ".bin")).write_bytes(b"stale")
            manifest = dist / "SIMAI-update-manifest.json"
            entry = {"kind": "file", "path": "Contents/MacOS/SIMAIAssistant",
                     "size": len(data), "sha256": digest, "mode": 493}
            payload = {"schema": 1, "version": "0.5.8", "build": 125,
                       "bundleIdentifier": "com.simai.assistant", "architecture": "arm64",
                       "entries": [entry, dict(entry, path="Contents/Info.plist", mode=420),
                                   dict(entry, path="Contents/_CodeSignature/CodeResources", mode=420),
                                   dict(entry, path="Contents/Resources/copy", mode=420)]}
            def run():
                return subprocess.run([sys.executable, str(SCRIPT), tmp, "0.5.8"],
                                      capture_output=True, text=True)
            self.assertNotEqual(run().returncode, 0)
            manifest.write_text(json.dumps(payload))
            result = run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), [name])
            original_entries = payload["entries"][:]
            for invalid in (
                original_entries + [dict(entry, path="Contents/INFO.plist")],
                original_entries + [dict(entry, path="Contents/../escape")],
                original_entries + [{"kind": "symlink", "path": "Contents/link", "target": "missing"}],
                original_entries + [dict(entry, path="Contents/Resources/other", size=len(data) + 1)],
                original_entries[1:],
                [dict(entry, mode=420)] + original_entries[1:],
            ):
                payload["entries"] = invalid
                manifest.write_text(json.dumps(payload))
                self.assertNotEqual(run().returncode, 0)
            payload["entries"] = original_entries
            manifest.write_text(json.dumps(payload))
            asset.write_bytes(b"x" * len(data))
            self.assertNotEqual(run().returncode, 0)
            asset.unlink()
            self.assertNotEqual(run().returncode, 0)
            asset.write_bytes(data)
            payload["version"] = "0.5.7"
            manifest.write_text(json.dumps(payload))
            self.assertNotEqual(run().returncode, 0)


if __name__ == "__main__":
    unittest.main()
