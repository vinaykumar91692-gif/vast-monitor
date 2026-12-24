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
    match = re.fullmatch(r'(agent-)?v([0-9]+\.[0-9]+\.[0-9]+)', tag, flags=re.ASCII)
    if not match:
        raise ValueError('release tag must be vMAJOR.MINOR.PATCH or agent-vMAJOR.MINOR.PATCH')
    agent_only = match[1] is not None
    directory = Path(directory)
    entries = sorted(directory.iterdir(), key=lambda path: path.name)
    if not entries:
        raise ValueError('no release artifacts found')
    if any(path.name in (MANIFEST, SIGNATURE) for path in entries):
        raise ValueError('manifest or signature already exists')
    if any(path.is_symlink() or not path.is_file() for path in entries):
        raise ValueError('release artifacts must be regular files')
    if agent_only and {path.name for path in entries} != {
        f'Vast-Monitor-Agent-linux-{arch}.tar.gz{suffix}'
        for arch in ('x86_64', 'aarch64') for suffix in ('', '.sha256')
    }:
        raise ValueError('agent releases require exactly the two agent archives and their checksums')
    assets = {}
    for path in entries:
        digest = hashlib.sha256()
        size = 0
        with path.open('rb') as artifact:
            while chunk := artifact.read(1024 * 1024):
                digest.update(chunk)
                size += len(chunk)
        assets[path.name] = {'sha256': digest.hexdigest(), 'size': size}
    manifest = {'version': match[2], 'assets': assets}
    if agent_only:
        manifest['channel'] = 'agent'
    encoded = json.dumps(manifest, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    (directory / MANIFEST).write_bytes(encoded)


if __name__ == '__main__':
    try:
        if len(sys.argv) != 3:
            raise ValueError('usage: release_manifest.py TAG DIST_DIRECTORY')
        create_manifest(sys.argv[1], sys.argv[2])
    except (OSError, ValueError) as error:
        sys.exit(str(error))
