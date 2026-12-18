#!/bin/sh
set -eu
umask 077

repo="vinaykumar91692-gif/vast-monitor"
if [ "$(uname -s)" != Linux ]; then
    echo "Run this installer on the Linux host you want to monitor." >&2
    exit 1
fi
for program in curl tar sha256sum; do
    command -v "$program" >/dev/null || { echo "Required on the host: $program" >&2; exit 1; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"

download() {
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --silent --show-error \
        --location --connect-timeout 10 --max-time 180 "$1" -o "$2"
}

arch=$(uname -m)
asset="Vast-Monitor-Agent-linux-$arch.tar.gz"
release="https://github.com/$repo/releases/latest/download"
if case "$arch" in x86_64|aarch64) true ;; *) false ;; esac &&
    download "$release/$asset" "$asset" &&
    download "$release/$asset.sha256" "$asset.sha256"; then
    sha256sum --check "$asset.sha256"
    tar -xzf "$asset"
else
    echo "Using the source installer. This path needs stable Rust, Cargo and a C toolchain." >&2
    download "https://github.com/$repo/archive/refs/heads/main.tar.gz" source.tar.gz
    tar -xzf source.tar.gz --strip-components=1 vast-monitor-main/agent
fi
cd agent
if [ ! -r /dev/tty ]; then
    echo "Run this installer from an interactive Linux terminal." >&2
    exit 1
fi
/bin/sh ./install-user.sh "$@" </dev/tty
