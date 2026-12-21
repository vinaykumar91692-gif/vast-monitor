#!/usr/bin/env python3
"""Create the exact-byte release manifest for the files to be published."""
import hashlib
import json
from pathlib import Path
import re
import sys

MANIFEST = 'Vast-Monitor-release-manifest.json'
SIGNATURE = 'Vast-Monitor-release-manifest.sig'


def create_manifest(tag, directory):
    if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag, flags=re.ASCII):
        raise ValueError('release tag must be vMAJOR.MINOR.PATCH')
    directory = Path(directory)
    entries = sorted(directory.iterdir(), key=lambda path: path.name)
    if not entries:
        raise ValueError('no release artifacts found')
    if any(path.name in (MANIFEST, SIGNATURE) for path in entries):
        raise ValueError('manifest or signature already exists')
    if any(path.is_symlink() or not path.is_file() for path in entries):
        raise ValueError('release artifacts must be regular files')
    assets = {}
    for path in entries:
        digest = hashlib.sha256()
        size = 0
        with path.open('rb') as artifact:
            while chunk := artifact.read(1024 * 1024):
                digest.update(chunk)
                size += len(chunk)
        assets[path.name] = {'sha256': digest.hexdigest(), 'size': size}
    encoded = json.dumps({'version': tag[1:], 'assets': assets},
                         ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    (directory / MANIFEST).write_bytes(encoded)


if __name__ == '__main__':
    try:
        if len(sys.argv) != 3:
            raise ValueError('usage: release_manifest.py TAG DIST_DIRECTORY')
        create_manifest(sys.argv[1], sys.argv[2])
    except (OSError, ValueError) as error:
        sys.exit(str(error))
