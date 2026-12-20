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
for program in curl tar sha256sum; do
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
asset="Vast-Monitor-Agent-linux-$arch.tar.gz"
release="https://github.com/$repo/releases/latest/download"
if case "$arch" in x86_64|aarch64) true ;; *) false ;; esac &&
    download "$release/$asset" "$asset" &&
    download "$release/$asset.sha256" "$asset.sha256"; then
    sha256sum --check "$asset.sha256"
    tar -xzf "$asset"
else
    if [ "$mode" = update ]; then
        echo "No prebuilt agent release is available for this machine; building from source (needs stable Rust, Cargo and a C toolchain)." >&2
    else
        echo "Using the source installer. This path needs stable Rust, Cargo and a C toolchain." >&2
    fi
    download "https://github.com/$repo/archive/refs/heads/main.tar.gz" source.tar.gz
    tar -xzf source.tar.gz --strip-components=1 vast-monitor-main/agent
fi

# Always run the installer scripts from main, so installer fixes do not need a new release.
for name in install-user.sh setup-ui.py; do
    if download "https://raw.githubusercontent.com/$repo/main/agent/$name" "$name"; then
        mv -f "$name" "agent/$name"
    fi
done

cd agent
if [ "$mode" = install ]; then
    if [ ! -r /dev/tty ]; then
        echo "Run this installer from an interactive Linux terminal." >&2
        exit 1
    fi
    /bin/sh ./install-user.sh "$@" </dev/tty
else
    /bin/sh ./install-user.sh "--$mode"
fi
