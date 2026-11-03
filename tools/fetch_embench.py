#!/usr/bin/env python3
"""Fetch the pinned Embench sources without overwriting local changes."""
from __future__ import annotations

import hashlib
import io
import json
import sys
import tarfile
from pathlib import Path, PurePosixPath
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]


def verify(data: bytes, expected: str, name: str) -> None:
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"Embench checksum mismatch: {name}")


def validate_name(name: str) -> None:
    """Accept only ordinary relative POSIX paths from the manifest."""
    if not isinstance(name, str) or not name or "\\" in name:
        raise ValueError(f"invalid Embench source name: {name!r}")
    # Check the lexical spelling before PurePosixPath normalizes it. This
    # rejects empty, dot, and dot-dot components instead of silently accepting
    # names such as ``src//foo`` or ``src/./foo``.
    parts = name.split("/")
    if name.startswith("/") or any(part in ("", ".", "..") for part in parts):
        raise ValueError(f"invalid Embench source name: {name!r}")


def safe_source_path(source: Path, name: str) -> Path:
    """Return a destination while rejecting symlinked path components."""
    validate_name(name)
    path = source
    if path.is_symlink():
        raise ValueError(f"Embench source directory must not be a symlink: {source}")
    for part in PurePosixPath(name).parts:
        path = path / part
        if path.is_symlink():
            raise ValueError(f"Embench source path must not be a symlink: {path}")
    return path


def ensure_parent(path: Path, source: Path) -> None:
    parent = path.parent
    # Create each directory separately so a pre-existing symlink is caught.
    relative = parent.relative_to(source)
    current = source
    for part in relative.parts:
        current = current / part
        if current.exists():
            if current.is_symlink() or not current.is_dir():
                raise ValueError(f"Embench source parent is not a directory: {current}")
        else:
            current.mkdir()


def fetch_sources(root: Path = ROOT) -> None:
    source = root / "external/embench"
    manifest_path = source / "UPSTREAM.json"
    if source.is_symlink():
        raise ValueError(f"Embench source directory must not be a symlink: {source}")
    manifest = json.loads(manifest_path.read_text())
    files = manifest["files"]
    if not isinstance(files, dict) or not files:
        raise ValueError("Embench manifest has no files")

    missing: list[tuple[str, Path]] = []
    for name, digest in files.items():
        validate_name(name)
        path = safe_source_path(source, name)
        if path.exists():
            if path.is_symlink() or not path.is_file():
                raise ValueError(f"Embench source must be a regular file: {path}")
            verify(path.read_bytes(), digest, str(path))
        else:
            missing.append((name, path))
    if not missing:
        return

    archive = manifest["archive"]
    archive_digest = archive["sha256"]
    cache_dir = root / "build/downloads"
    if cache_dir.is_symlink() or (cache_dir.exists() and not cache_dir.is_dir()):
        raise ValueError(f"Embench archive cache directory is not a directory: {cache_dir}")
    cache = cache_dir / f"embench-{archive_digest}.tar.gz"
    if cache.exists() or cache.is_symlink():
        if cache.is_symlink() or not cache.is_file():
            raise ValueError(f"Embench archive cache must be a regular file: {cache}")
        data = cache.read_bytes()
        verify(data, archive_digest, str(cache))
    else:
        print(f"Fetching Embench {manifest['commit']}", flush=True)
        with urlopen(archive["url"], timeout=60) as response:
            data = response.read()
        verify(data, archive_digest, archive["url"])
        cache_dir.mkdir(parents=True, exist_ok=True)
        if cache.exists() or cache.is_symlink():
            if cache.is_symlink() or not cache.is_file():
                raise ValueError(f"Embench archive cache must be a regular file: {cache}")
            verify(cache.read_bytes(), archive_digest, str(cache))
        else:
            with cache.open("xb") as stream:
                stream.write(data)

    prefix = f"embench-iot-{manifest['commit']}/"
    contents: dict[str, bytes] = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        for name, _ in missing:
            member_name = prefix + name
            members = [member for member in tar.getmembers() if member.name == member_name]
            if len(members) != 1 or not members[0].isreg():
                raise ValueError(f"Embench archive entry is not a regular file: {name}")
            stream = tar.extractfile(members[0])
            if stream is None:
                raise ValueError(f"Embench archive entry cannot be read: {name}")
            payload = stream.read()
            verify(payload, files[name], name)
            contents[name] = payload

    for name, path in missing:
        ensure_parent(path, source)
        # Exclusive creation protects both local edits and concurrent fetches.
        with path.open("xb") as stream:
            stream.write(contents[name])


if __name__ == "__main__":
    try:
        fetch_sources()
    except (OSError, ValueError, KeyError, tarfile.TarError, json.JSONDecodeError) as error:
        sys.exit(f"Embench fetch failed: {error}")
