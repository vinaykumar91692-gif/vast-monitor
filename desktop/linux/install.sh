#!/bin/sh
set -eu

secret_tool_instructions() {
    cat >&2 <<'EOF'
Vast Monitor needs secret-tool (libsecret-tools) to store connections securely.

Install it with your distribution's package manager:
  Debian/Ubuntu: sudo apt install libsecret-tools
  Fedora/RHEL:   sudo dnf install libsecret
  Arch/Manjaro:  sudo pacman -S libsecret

Vast Monitor does not install packages automatically. Install secret-tool and try again.
EOF
}

keyring_locked_message() {
    cat >&2 <<'EOF'
Vast Monitor needs an unlocked desktop keyring before it can start.

The Secret Service keyring is locked or unavailable. Log in to your graphical
desktop session (not over SSH), unlock the keyring, and launch Vast Monitor again.
EOF
}

keyring_locked_state() {
    # Query the login collection without prompting for a password or writing
    # an item. Print "locked", "unlocked", or "unknown".
    if command -v busctl >/dev/null 2>&1; then
        if _vm_state=$(busctl --user --timeout=5 get-property org.freedesktop.secrets \
            /org/freedesktop/secrets/collection/login \
            org.freedesktop.Secret.Collection Locked 2>/dev/null); then
            case "$_vm_state" in
                *true*) printf '%s\n' locked; return 0 ;;
                *false*) printf '%s\n' unlocked; return 0 ;;
            esac
        fi
    fi
    if command -v gdbus >/dev/null 2>&1; then
        if _vm_state=$(gdbus call --session --dest org.freedesktop.secrets \
            --object-path /org/freedesktop/secrets/collection/login \
            --method org.freedesktop.DBus.Properties.Get \
            org.freedesktop.Secret.Collection Locked 2>/dev/null); then
            case "$_vm_state" in
                *true*) printf '%s\n' locked; return 0 ;;
                *false*) printf '%s\n' unlocked; return 0 ;;
            esac
        fi
    fi
    printf '%s\n' unknown
}

preflight() {
    if ! command -v secret-tool >/dev/null 2>&1; then
        secret_tool_instructions
        return 1
    fi

    _vm_keyring=$(keyring_locked_state)
    if [ "$_vm_keyring" = "locked" ]; then
        keyring_locked_message
        return 1
    fi

    # Probe secret-tool even when D-Bus reports unlocked so an unreachable
    # Secret Service fails here, before anything is installed. A lookup with
    # no match is exit 1 with no diagnostic; errors print to stderr.
    if _vm_probe=$(secret-tool lookup application vast-monitor preflight probe 2>&1 >/dev/null); then
        :
    else
        _vm_probe_status=$?
        if [ "$_vm_probe_status" -ne 1 ] || [ -n "$_vm_probe" ]; then
            keyring_locked_message
            return 1
        fi
    fi
    return 0
}

preflight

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
