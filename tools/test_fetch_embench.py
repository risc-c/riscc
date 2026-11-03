#!/usr/bin/env python3
"""Exercise pinned Embench downloads and safe offline reuse."""
import hashlib
import io
import json
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from fetch_embench import fetch_sources


class FetchEmbenchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="embench-fetch-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / "external/embench"
        self.source.mkdir(parents=True)
        self.files = {
            "src/alpha/main.c": b"source\n",
            "support/board/board.c": b"board\n",
        }
        archive = io.BytesIO()
        with tarfile.open(fileobj=archive, mode="w:gz") as tar:
            for name, data in self.files.items():
                info = tarfile.TarInfo(f"embench-iot-pinned/{name}")
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
        self.archive = archive.getvalue()
        self.manifest = {
            "commit": "pinned",
            "archive": {
                "url": "https://example.invalid/embench.tar.gz",
                "sha256": hashlib.sha256(self.archive).hexdigest(),
            },
            "files": {
                name: hashlib.sha256(data).hexdigest()
                for name, data in self.files.items()
            },
        }
        (self.source / "UPSTREAM.json").write_text(json.dumps(self.manifest))

    def download(self):
        with patch("fetch_embench.urlopen", return_value=io.BytesIO(self.archive)) as fetch:
            fetch_sources(self.root)
        fetch.assert_called_once_with(self.manifest["archive"]["url"], timeout=60)

    def test_fresh_download_and_offline_nested_reuse(self):
        self.download()
        for name, data in self.files.items():
            self.assertEqual((self.source / name).read_bytes(), data)
        (self.source / "support/board/board.c").unlink()
        with patch("fetch_embench.urlopen", side_effect=AssertionError("network access")):
            fetch_sources(self.root)
        self.assertEqual(
            (self.source / "support/board/board.c").read_bytes(),
            self.files["support/board/board.c"],
        )

    def test_modified_source_is_preserved(self):
        path = self.source / "src/alpha/main.c"
        path.parent.mkdir(parents=True)
        path.write_bytes(b"local changes")
        with patch("fetch_embench.urlopen") as fetch, self.assertRaises(ValueError):
            fetch_sources(self.root)
        fetch.assert_not_called()
        self.assertEqual(path.read_bytes(), b"local changes")

    def test_bad_download_is_not_installed_or_cached(self):
        with patch("fetch_embench.urlopen", return_value=io.BytesIO(b"corrupt")):
            with self.assertRaises(ValueError):
                fetch_sources(self.root)
        self.assertFalse((self.source / "src/alpha/main.c").exists())
        self.assertFalse((self.root / "build/downloads").exists())

    def test_bad_cached_archive_is_rejected(self):
        cache = self.root / "build/downloads"
        cache.mkdir(parents=True)
        (cache / f"embench-{self.manifest['archive']['sha256']}.tar.gz").write_bytes(b"corrupt")
        with patch("fetch_embench.urlopen") as fetch, self.assertRaises(ValueError):
            fetch_sources(self.root)
        fetch.assert_not_called()
        self.assertFalse((self.source / "src/alpha/main.c").exists())

    def test_file_hash_failure_installs_nothing(self):
        self.manifest["files"]["support/board/board.c"] = "0" * 64
        (self.source / "UPSTREAM.json").write_text(json.dumps(self.manifest))
        with self.assertRaises(ValueError):
            self.download()
        self.assertFalse((self.source / "src/alpha/main.c").exists())

    def test_symlink_target_and_parent_are_rejected(self):
        target = self.source / "src/alpha/main.c"
        target.parent.mkdir(parents=True)
        target.symlink_to(self.source / "missing")
        with self.assertRaises(ValueError):
            fetch_sources(self.root)
        target.unlink()
        (self.source / "src/alpha").rmdir()
        (self.source / "src").rmdir()
        (self.source / "src").symlink_to(self.root / "outside", target_is_directory=True)
        with self.assertRaises(ValueError):
            fetch_sources(self.root)

    def test_manifest_path_traversal_is_rejected(self):
        for bad_name in (
            "../outside",
            "/tmp/outside",
            "src\\escape",
            "src/../outside",
            "src/./outside",
            "src//outside",
        ):
            self.manifest["files"][bad_name] = "0" * 64
            (self.source / "UPSTREAM.json").write_text(json.dumps(self.manifest))
            with patch("fetch_embench.urlopen") as fetch, self.assertRaises(ValueError):
                fetch_sources(self.root)
            fetch.assert_not_called()
            del self.manifest["files"][bad_name]


if __name__ == "__main__":
    unittest.main()
