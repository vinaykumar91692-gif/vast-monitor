#!/bin/sh
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO="$(CDPATH= cd -- "$HERE/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/vast-monitor-preflight.XXXXXX")"
TMP="$(CDPATH= cd -- "$TMP" && pwd)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_contains() {
    file=$1
    text=$2
    label=$3
    grep -F -- "$text" "$file" >/dev/null 2>&1 || fail "$label: missing '$text'"
}

assert_not_contains() {
    file=$1
    text=$2
    label=$3
    if grep -F -- "$text" "$file" >/dev/null 2>&1; then
        fail "$label: unexpected '$text'"
    fi
}

# Isolate child scripts from real keyring tools and package managers.
mkdir -p "$TMP/tools" "$TMP/bin-base" "$TMP/bin-secret" "$TMP/bin-bus-locked"
for tool in cat chmod cp dirname ln mkdir rm sed; do
    source_path="$(command -v "$tool" || true)"
    [ -n "$source_path" ] || fail "test host is missing required tool: $tool"
    ln -s "$source_path" "$TMP/tools/$tool"
done

write_stub() {
    path=$1
    shift
    printf '%s\n' "$@" > "$path"
    chmod 755 "$path"
}

write_stub "$TMP/bin-base/busctl" '#!/bin/sh' 'exit 1'
write_stub "$TMP/bin-base/gdbus" '#!/bin/sh' 'exit 1'
write_stub "$TMP/bin-base/python3" '#!/bin/sh' \
    'printf "launched:"' \
    'for arg in "$@"; do printf " %s" "$arg"; done' \
    'printf "\n"'
for manager in sudo apt dnf pacman; do
    write_stub "$TMP/bin-base/$manager" '#!/bin/sh' \
        'printf "%s %s\n" "$0" "$*" >> "${TEST_PM_LOG:-/dev/null}"' \
        'exit 99'
done
write_stub "$TMP/bin-secret/secret-tool" '#!/bin/sh' \
    'if [ "$1" != lookup ] || [ "$#" -lt 3 ] || [ $(( $# % 2 )) -eq 0 ]; then' \
    '  printf "%s\n" "secret-tool: usage: secret-tool lookup attribute value ..." >&2' \
    '  exit 2' \
    'fi' \
    'case "${TEST_SECRET_MODE:-unlocked}" in' \
    '  locked)' \
    '    printf "%s\n" "secret-tool: Cannot create an item in a locked collection" >&2' \
    '    exit 1' \
    '    ;;' \
    '  unavailable)' \
    '    printf "%s\n" "secret-tool: D-Bus connection failed" >&2' \
    '    exit 2' \
    '    ;;' \
    '  *) exit 1 ;;' \
    'esac'
write_stub "$TMP/bin-bus-locked/busctl" '#!/bin/sh' 'printf "%s\n" "b true"'

PATH_NO_TOOL="$TMP/bin-base:$TMP/tools"
PATH_WITH_TOOL="$TMP/bin-secret:$TMP/bin-base:$TMP/tools"
PATH_BUS_LOCKED="$TMP/bin-bus-locked:$TMP/bin-secret:$TMP/bin-base:$TMP/tools"

make_fixture() {
    target=$1
    mkdir -p "$target/app" "$target/home"
    cp "$HERE/install.sh" "$target/install.sh"
    cp "$HERE/vast-monitor" "$target/vast-monitor"
    cp "$HERE/vast-monitor.desktop" "$target/vast-monitor.desktop"
    printf '<svg></svg>\n' > "$target/app/icon.svg"
    printf 'raise SystemExit("placeholder")\n' > "$target/app/window.py"
    chmod 755 "$target/install.sh" "$target/vast-monitor"
}

run_launcher() {
    fixture=$1
    path=$2
    mode=$3
    shift 3
    status=0
    PATH="$path" TEST_SECRET_MODE="$mode" TEST_PM_LOG="$TMP/pm.log" \
        /bin/sh "$fixture/vast-monitor" "$@" >"$TMP/out" 2>"$TMP/err" || status=$?
    return "$status"
}

run_preflight_only() {
    fixture=$1
    path=$2
    mode=$3
    status=0
    PATH="$path" TEST_SECRET_MODE="$mode" TEST_PM_LOG="$TMP/pm.log" \
        /bin/sh "$fixture/vast-monitor" --preflight >"$TMP/out" 2>"$TMP/err" || status=$?
    return "$status"
}

run_install() {
    fixture=$1
    path=$2
    mode=$3
    status=0
    HOME="$fixture/home" XDG_DATA_HOME="$fixture/home/.local/share" \
        PATH="$path" TEST_SECRET_MODE="$mode" TEST_PM_LOG="$TMP/pm.log" \
        /bin/sh "$fixture/install.sh" >"$TMP/out" 2>"$TMP/err" || status=$?
    return "$status"
}

# Launcher succeeds when secret-tool and the keyring are available.
FX="$TMP/launch-ok"
make_fixture "$FX"
run_preflight_only "$FX" "$PATH_WITH_TOOL" unlocked || fail "launcher preflight should succeed"
[ ! -s "$TMP/out" ] || fail "launcher preflight should not launch python"
run_launcher "$FX" "$PATH_WITH_TOOL" unlocked || fail "launcher should launch when secret-tool is usable"
assert_contains "$TMP/out" "launched: $FX/app/window.py" "launcher success"

# --self-test uses the in-memory vault and must still run without a keyring.
run_launcher "$FX" "$PATH_NO_TOOL" unlocked --self-test || fail "--self-test should bypass keyring preflight"
assert_contains "$TMP/out" "launched: $FX/app/window.py --self-test" "--self-test launch"

# Missing secret-tool fails before opening the window with exact package guidance.
run_launcher "$FX" "$PATH_NO_TOOL" unlocked && fail "launcher should reject missing secret-tool"
assert_contains "$TMP/err" "libsecret-tools" "missing secret-tool"
assert_contains "$TMP/err" "sudo apt install libsecret-tools" "missing secret-tool"
assert_contains "$TMP/err" "sudo dnf install libsecret" "missing secret-tool"
assert_contains "$TMP/err" "sudo pacman -S libsecret" "missing secret-tool"
assert_contains "$TMP/err" "does not install packages automatically" "missing secret-tool"
assert_not_contains "$TMP/out" "launched:" "missing secret-tool"

# Locked or unreachable keyring fails before opening the window.
for mode in locked unavailable; do
    run_launcher "$FX" "$PATH_WITH_TOOL" "$mode" && fail "launcher should reject $mode keyring"
    assert_contains "$TMP/err" "unlocked desktop keyring" "launcher $mode keyring"
    assert_contains "$TMP/err" "not over SSH" "launcher $mode keyring"
    assert_not_contains "$TMP/out" "launched:" "launcher $mode keyring"
done

# busctl locked collection is detected without writing to the keyring.
run_launcher "$FX" "$PATH_BUS_LOCKED" unlocked && fail "launcher should reject locked busctl collection"
assert_contains "$TMP/err" "unlocked desktop keyring" "locked busctl keyring"
assert_not_contains "$TMP/out" "launched:" "locked busctl keyring"

# Installer succeeds and installs a launchable client.
FX="$TMP/install-ok"
make_fixture "$FX"
run_install "$FX" "$PATH_WITH_TOOL" unlocked || fail "installer should succeed when dependencies are ready"
assert_contains "$TMP/out" "Vast Monitor installed." "installer success"
PREFIX="$FX/home/.local/share/vast-monitor"
[ -x "$PREFIX/vast-monitor" ] || fail "installer did not install launcher"
[ -f "$PREFIX/app/window.py" ] || fail "installer did not copy app"
[ -L "$FX/home/.local/bin/vast-monitor" ] || fail "installer did not create bin symlink"
assert_contains "$FX/home/.local/share/applications/vast-monitor.desktop" \
    "Exec=$PREFIX/vast-monitor" "installer desktop entry"

PATH="$PATH_WITH_TOOL" TEST_SECRET_MODE=unlocked TEST_PM_LOG="$TMP/pm.log" \
    /bin/sh "$PREFIX/vast-monitor" >"$TMP/out" 2>"$TMP/err" || fail "installed launcher should start"
assert_contains "$TMP/out" "launched: $PREFIX/app/window.py" "installed launcher"

# Installer rejects missing secret-tool before creating the prefix.
FX="$TMP/install-missing"
make_fixture "$FX"
run_install "$FX" "$PATH_NO_TOOL" unlocked && fail "installer should reject missing secret-tool"
assert_contains "$TMP/err" "sudo apt install libsecret-tools" "installer missing secret-tool"
assert_contains "$TMP/err" "sudo dnf install libsecret" "installer missing secret-tool"
assert_contains "$TMP/err" "sudo pacman -S libsecret" "installer missing secret-tool"
[ ! -e "$FX/home/.local/share/vast-monitor" ] || fail "installer created prefix despite missing secret-tool"
[ ! -e "$FX/home/.local/bin/vast-monitor" ] || fail "installer created symlink despite missing secret-tool"

# Installer rejects a locked keyring before creating the prefix.
FX="$TMP/install-locked"
make_fixture "$FX"
run_install "$FX" "$PATH_WITH_TOOL" locked && fail "installer should reject locked keyring"
assert_contains "$TMP/err" "unlocked desktop keyring" "installer locked keyring"
[ ! -e "$FX/home/.local/share/vast-monitor" ] || fail "installer created prefix despite locked keyring"

# Package managers must never be invoked by either script.
[ ! -e "$TMP/pm.log" ] || fail "a package manager or sudo was invoked: $(cat "$TMP/pm.log")"

printf 'All Linux secret-tool preflight tests passed.\n'
