#!/bin/sh
set -eu
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
PREFIX="$DATA/vast-monitor"
mkdir -p "$PREFIX" "$HOME/.local/bin" "$DATA/applications" "$DATA/icons/hicolor/scalable/apps"
rm -rf "$PREFIX/app"
cp -R "$HERE/app" "$PREFIX/app"
cp "$HERE/vast-monitor" "$PREFIX/vast-monitor"
chmod +x "$PREFIX/vast-monitor"
cp "$PREFIX/app/icon.svg" "$DATA/icons/hicolor/scalable/apps/vast-monitor.svg"
sed "s|^Exec=.*|Exec=$PREFIX/vast-monitor|" "$HERE/vast-monitor.desktop" > "$DATA/applications/vast-monitor.desktop"
ln -sf "$PREFIX/vast-monitor" "$HOME/.local/bin/vast-monitor"
if command -v update-desktop-database >/dev/null 2>&1; then update-desktop-database "$DATA/applications" >/dev/null 2>&1 || true; fi
echo "Vast Monitor installed. Launch it from your app menu or run: vast-monitor"
