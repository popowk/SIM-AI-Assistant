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
                     "size": len(data), "sha256": digest}
            payload = {"schema": 1, "version": "0.5.8", "build": 125,
                       "bundleIdentifier": "com.simai.assistant", "architecture": "arm64",
                       "entries": [entry, dict(entry, path="Contents/Resources/copy")]}
            def run():
                return subprocess.run([sys.executable, str(SCRIPT), tmp, "0.5.8"],
                                      capture_output=True, text=True)
            self.assertNotEqual(run().returncode, 0)
            manifest.write_text(json.dumps(payload))
            result = run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), [name])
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
