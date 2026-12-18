#!/bin/sh
set -eu

desktop="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
dist="${1:-$desktop/../dist}"
mkdir -p "$dist"
dist="$(CDPATH= cd -- "$dist" && pwd)"
work="$(/usr/bin/mktemp -d "$dist/.VastMonitor-release.XXXXXXXX")"
trap '/bin/rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/image"
app="$work/image/Vast Monitor.app"
/bin/sh "$desktop/build-native" "$app"
/bin/ln -s /Applications "$work/image/Applications"

/usr/bin/hdiutil makehybrid -hfs -hfs-volume-name 'Vast Monitor' \
    -o "$work/staging.dmg" "$work/image"
dmg="$work/Vast-Monitor-macOS.dmg"
/usr/bin/hdiutil convert "$work/staging.dmg" -format UDZO -o "$dmg"
/usr/bin/hdiutil verify "$dmg"

zip="$work/Vast-Monitor-macOS.zip"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$zip"
/usr/bin/ditto -x -k "$zip" "$work/unpacked"
/usr/bin/codesign --verify --deep --strict "$work/unpacked/Vast Monitor.app"
/bin/mv -f "$zip" "$dmg" "$dist/"
echo "Created the universal macOS release in $dist"
