#!/bin/sh
# Vast Monitor Linux agent installer.
#   Install:   curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh
#   Update:    curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --update
#   Uninstall: curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --uninstall
#   Controls:  curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --enable-controls
#              curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --disable-controls
set -eu
umask 077

repo="vinaykumar91692-gif/vast-monitor"
if [ "$(uname -s)" != Linux ]; then
    echo "Run this installer on the Linux host you want to monitor." >&2
    exit 1
fi
for program in curl tar openssl python3; do
    command -v "$program" >/dev/null || { echo "Required on the host: $program" >&2; exit 1; }
done

mode=install
case "${1:-}" in
    --update) mode=update; shift ;;
    --uninstall) mode=uninstall; shift ;;
    --enable-controls) mode=enable-controls; shift ;;
    --disable-controls) mode=disable-controls; shift ;;
esac
if [ "$mode" != install ] && [ "$#" -gt 0 ]; then
    echo "Usage: install-agent.sh [--update | --uninstall | --enable-controls | --disable-controls]" >&2
    exit 2
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"

download() {
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --silent --show-error \
        --location --connect-timeout 10 --max-time 180 "$1" -o "$2"
}

arch=$(uname -m)
case "$arch" in
    x86_64|aarch64) ;;
    *) echo "Unsupported architecture: $arch. No authenticated source fallback is available." >&2; exit 1 ;;
esac
asset="Vast-Monitor-Agent-linux-$arch.tar.gz"
manifest=Vast-Monitor-release-manifest.json
signature=Vast-Monitor-release-manifest.sig

# Resolve latest once, then fetch every artifact from that exact tag. An older
# valid signed release can still be replayed; this is not rollback protection.
download "https://api.github.com/repos/$repo/releases/latest" latest.json
tag=$(python3 - latest.json <<'PY'
import json, re, sys

try:
    with open(sys.argv[1], 'rb') as source:
        data = json.load(source)
except (OSError, ValueError, TypeError):
    raise SystemExit(1)
tag = data.get('tag_name') if isinstance(data, dict) else None
if not isinstance(tag, str) or not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag):
    raise SystemExit(1)
print(tag)
PY
) || {
    echo "Invalid release tag." >&2; exit 1
}
release="https://github.com/$repo/releases/download/$tag"
download "$release/$manifest" "$manifest"
download "$release/$signature" "$signature"
cat > release-public.pem <<'EOF'
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENzn4/jFuNcdkh9xke3F9dUw8sUwu
3KG5aGTEIJbRuRD3ahBPfb02wQZvmwZ0xKIXbVdoTrl0Jj0m4Ew8wU+Pow==
-----END PUBLIC KEY-----
EOF
if ! openssl dgst -sha256 -verify release-public.pem -signature "$signature" "$manifest" >/dev/null 2>&1; then
    echo "Release manifest signature verification failed." >&2; exit 1
fi
download "$release/$asset" "$asset"
if ! python3 - "$manifest" "$asset" "${tag#v}" <<'PY'
import hashlib, json, os, re, sys

def unique(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError('duplicate JSON key')
        out[key] = value
    return out

try:
    with open(sys.argv[1], 'rb') as source:
        manifest = json.load(source, object_pairs_hook=unique)
    asset, version = sys.argv[2:]
    entry = manifest['assets'][asset]
    size, digest = entry['size'], entry['sha256']
    if manifest['version'] != version or type(size) is not int or size < 0:
        raise ValueError('wrong version or size')
    if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
        raise ValueError('invalid digest')
    if os.path.getsize(asset) != size:
        raise ValueError('size mismatch')
    sha = hashlib.sha256()
    with open(asset, 'rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            sha.update(chunk)
    if sha.hexdigest() != digest:
        raise ValueError('digest mismatch')
except (OSError, ValueError, TypeError, KeyError) as exc:
    print('Release archive verification failed:', exc, file=sys.stderr)
    sys.exit(1)
PY
then
    exit 1
fi
# The packaged installer and agent binary are covered by the authenticated
# archive; never replace them with files from a mutable branch or build from
# source in the one-line installer.
tar -xzf "$asset"

cd agent
trusted_binary=./vast-monitor-agent
if [ ! -f "$trusted_binary" ] || [ ! -x "$trusted_binary" ] || [ -L "$trusted_binary" ]; then
    echo "The signed release archive is missing agent/vast-monitor-agent." >&2
    exit 1
fi
# This digest is computed from the binary extracted from the archive whose
# exact bytes matched the signed manifest. Export it so install-user.sh can
# verify the privileged helper it stages; any inherited value is ignored.
VAST_AGENT_TRUSTED_SHA256=$(python3 - "$trusted_binary" <<'PY'
import hashlib, sys

digest = hashlib.sha256()
with open(sys.argv[1], 'rb') as binary:
    for chunk in iter(lambda: binary.read(1024 * 1024), b''):
        digest.update(chunk)
print(digest.hexdigest())
PY
) || { echo "Could not compute the agent binary digest." >&2; exit 1; }
case "$VAST_AGENT_TRUSTED_SHA256" in
    ''|*[!0123456789abcdef]*) echo "Invalid agent binary digest." >&2; exit 1 ;;
esac
[ "${#VAST_AGENT_TRUSTED_SHA256}" = 64 ] || { echo "Invalid agent binary digest." >&2; exit 1; }
export VAST_AGENT_TRUSTED_SHA256

if [ "$mode" = install ]; then
    if [ ! -r /dev/tty ]; then
        echo "Run this installer from an interactive Linux terminal." >&2
        exit 1
    fi
    /bin/sh ./install-user.sh "$@" </dev/tty
else
    /bin/sh ./install-user.sh "--$mode"
fi
