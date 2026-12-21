#!/bin/sh
set -eu

desktop="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
repo="$(dirname -- "$desktop")"
dist="${1:-$repo/dist}"
mkdir -p "$dist"
stage="$(/usr/bin/mktemp -d "$dist/.VastMonitor-linux.XXXXXX" 2>/dev/null || mktemp -d "$dist/.VastMonitor-linux.XXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT
mkdir -p "$stage/app"
for name in app.js index.html icon.svg style.css motion.js vitals.js monitor.py host_actions.py host_data.py direct_agent.py credentials.py window.py; do
    cp "$desktop/windows/$name" "$stage/app/$name"
done
cp "$desktop/themes.json" "$stage/app/themes.json"
mkdir -p "$stage/app/theme-art"
cp "$desktop"/theme-art/art/*.png "$stage/app/theme-art/"
mkdir -p "$stage/app/theme-art/bg"
cp "$desktop"/theme-art/bg/*.jpg "$stage/app/theme-art/bg/"
cp "$desktop/linux/vast-monitor" "$stage/vast-monitor"
cp "$desktop/linux/install.sh" "$stage/install.sh"
cp "$desktop/linux/vast-monitor.desktop" "$stage/vast-monitor.desktop"
chmod +x "$stage/vast-monitor" "$stage/install.sh"
chmod 644 "$stage/vast-monitor.desktop"
tar -C "$stage" -czf "$dist/Vast-Monitor-Linux-x64.tar.gz" .
echo "Created $dist/Vast-Monitor-Linux-x64.tar.gz"
