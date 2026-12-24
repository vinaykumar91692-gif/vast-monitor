#!/bin/sh
set -eu
umask 077

usage() {
    echo "Usage: ./install-user.sh [PRIVATE_IPV4 [PORT] [--docker|--no-docker] [--no-service] [--controls|--no-controls]]" >&2
    echo "       ./install-user.sh --update" >&2
    echo "       ./install-user.sh --uninstall" >&2
    echo "       ./install-user.sh --enable-controls" >&2
    echo "       ./install-user.sh --disable-controls" >&2
    exit 2
}

[ "$(uname -s)" = Linux ] || { echo "Run this installer on the Linux host." >&2; exit 1; }
if [ "${1:-}" != --apply-controls-state ]; then cd "$(dirname "$0")"; fi
config="$HOME/.config/vast-monitor-agent"
unit_dir="$HOME/.config/systemd/user"
unit_file="$unit_dir/vast-monitor-agent.service"
bin_dir="$HOME/.local/bin"
destination="$bin_dir/vast-monitor-agent"
helper_dir="$HOME/.local/libexec"
helper="$helper_dir/vast-monitor-agent-helper"
# Must match controls::HELPER in agent/src/controls.rs.
system_helper=/usr/local/libexec/vast-monitor-agent-helper
sudoers_dir=/etc/sudoers.d
sudoers_file="$sudoers_dir/vast-monitor-agent"

# The agent runs as a systemd *user* service. Without lingering, systemd stops the user
# manager (and the agent) when the last login session ends, so Vitals disconnects as soon
# as nobody is logged in to the host. Keep the user manager alive across logouts and reboots.
# linger-begin
ensure_linger() {
    command -v loginctl >/dev/null 2>&1 || return 0
    linger_user=$(id -un)
    [ "$(loginctl show-user "$linger_user" -p Linger --value 2>/dev/null)" = yes ] && return 0
    if loginctl enable-linger "$linger_user" >/dev/null 2>&1; then
        echo "Enabled lingering so the agent keeps running after you log out."
        return 0
    fi
    if [ "$(id -u)" != 0 ] && command -v sudo >/dev/null 2>&1; then
        if sudo -n loginctl enable-linger "$linger_user" >/dev/null 2>&1 ||
            { [ -t 0 ] && [ -r /dev/tty ] && sudo loginctl enable-linger "$linger_user" </dev/tty; }; then
            echo "Enabled lingering so the agent keeps running after you log out."
            return 0
        fi
    fi
    echo "The agent stops when you log out of this host. Run once as an administrator: sudo loginctl enable-linger $linger_user" >&2
    return 0
}
# linger-end

as_admin() {
    if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
}

# A legacy helper is unsafe if group-writable or if any other-account bit is
# set (including the old world-executable setuid installs).
helper_mode_is_unsafe() {
    hm_mode=$1
    case "$hm_mode" in ''|*[!0-7]*) return 0 ;; esac
    [ $((0$hm_mode & 0027)) -ne 0 ]
}

verify_restricted_helper() {
    vh_path=$1
    vh_meta=$(as_admin stat -c '%u:%g:%a' "$vh_path" 2>/dev/null) || return 1
    [ -n "$vh_meta" ] || return 1
    vh_owner=${vh_meta%%:*}
    vh_rest=${vh_meta#*:}
    vh_group=${vh_rest%%:*}
    vh_mode=${vh_rest#*:}
    [ "$vh_owner" = 0 ] && [ "$vh_group" = 0 ] || return 1
    case "$vh_mode" in ''|*[!0-7]*) return 1 ;; esac
    # Require root ownership, setuid, owner execute and no group-write or
    # other-account bits. The ACL mask supplies the agent's execute access.
    [ $((0$vh_mode & 04000)) -ne 0 ] || return 1
    [ $((0$vh_mode & 0100)) -ne 0 ] || return 1
    [ $((0$vh_mode & 0027)) -eq 0 ] || return 1
    vh_acl=$(as_admin getfacl -n -c -p "$vh_path" 2>/dev/null) || return 1
    vh_entries=$(printf '%s\n' "$vh_acl" | grep -v '^#' | sed '/^[[:space:]]*$/d' | LC_ALL=C sort)
    vh_expected=$(printf 'user::rwx\nuser:%s:--x\ngroup::---\nmask::--x\nother::---\n' "$source_uid" | LC_ALL=C sort)
    [ -n "$vh_entries" ] && [ "$vh_entries" = "$vh_expected" ]
}

remove_stale_sudoers() {
    rs_visible=0
    [ -e "$sudoers_file" ] && rs_visible=1
    if [ "$rs_visible" = 0 ] && [ "$controls" = 1 ] && [ -f "$system_helper" ]; then
        return 0
    fi
    if [ "$(id -u)" = 0 ]; then
        rm -f "$sudoers_file" 2>/dev/null || true
    elif command -v sudo >/dev/null 2>&1; then
        if sudo -n rm -f "$sudoers_file" 2>/dev/null; then
            :
        elif [ "$rs_visible" = 1 ] && [ -r /dev/tty ]; then
            sudo rm -f "$sudoers_file" </dev/tty 2>/dev/null || true
        fi
    fi
    if [ "$rs_visible" = 1 ] && [ -e "$sudoers_file" ]; then
        return 1
    fi
    return 0
}

# This function runs only as the account owning the user service, never as
# root on behalf of another account. Atomic renames do not follow final links.
apply_controls_state() {
    value=$1
    [ -d "$config" ] && [ -x "$destination" ] || { echo "Install the agent first." >&2; return 1; }
    tmp=$(mktemp "$config/.agent-env.XXXXXXXX") || return 1
    if [ -r "$config/agent.env" ]; then
        awk -v value="$value" '!/^VAST_AGENT_CONTROLS=/ {print} END {print "VAST_AGENT_CONTROLS=" value}' "$config/agent.env" > "$tmp" || { rm -f "$tmp"; return 1; }
    elif [ -r "$unit_file" ]; then
        awk -v value="$value" '/^Environment=VAST_AGENT_(BIND|DOCKER)=/ {sub(/^Environment=/, ""); print} END {print "VAST_AGENT_CONTROLS=" value}' "$unit_file" > "$tmp" || { rm -f "$tmp"; return 1; }
    else
        rm -f "$tmp"; echo "Missing agent settings; update the installation first." >&2; return 1
    fi
    if ! mv -f "$tmp" "$config/agent.env"; then
        rm -f "$tmp"; return 1
    fi
    if [ -f "$unit_file" ]; then
        tmp=$(mktemp "$unit_dir/.vast-monitor-unit.XXXXXXXX") || return 1
        if ! awk -v value="$value" '
          /^NoNewPrivileges=/ || /^Environment="?VAST_AGENT_CONTROLS=/ {next}
          /^\[Service\]$/ {print; print "Environment=VAST_AGENT_CONTROLS=" value; next}
          {print}
        ' "$unit_file" > "$tmp" || ! mv -f "$tmp" "$unit_file"; then
            rm -f "$tmp"; return 1
        fi
        systemctl --user daemon-reload && systemctl --user restart vast-monitor-agent.service || {
            echo "Could not restart the user service; settings saved but not yet active." >&2; return 1;
        }
    else
        bind=$(sed -n 's/^VAST_AGENT_BIND=//p' "$config/agent.env" | head -n 1)
        docker=$(sed -n 's/^VAST_AGENT_DOCKER=//p' "$config/agent.env" | head -n 1)
        case "$bind" in ?*:?*) ;; *) echo "Missing agent bind address." >&2; return 1 ;; esac
        pid=$(tr -cd '0-9' < "$config/agent.pid" 2>/dev/null || true)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" || return 1
            tries=0
            while kill -0 "$pid" 2>/dev/null && [ "$tries" -lt 30 ]; do sleep 0.1; tries=$((tries + 1)); done
            if kill -0 "$pid" 2>/dev/null; then echo "Old agent did not stop." >&2; return 1; fi
        fi
        VAST_AGENT_BIND="$bind" VAST_AGENT_DOCKER="${docker:-0}" VAST_AGENT_CONTROLS="$value" \
            nohup "$destination" </dev/null >"$config/agent.log" 2>&1 &
        pid=$!; sleep 1
        kill -0 "$pid" 2>/dev/null || { echo "Agent restart failed; see $config/agent.log." >&2; return 1; }
        printf '%s\n' "$pid" > "$config/agent.pid"
    fi
}

# Private entry point, used only after dropping privilege to the target user.
if [ "${1:-}" = --apply-controls-state ]; then
    [ "$(id -u)" != 0 ] || { echo "Refusing to modify user state as root." >&2; exit 1; }
    [ "$#" = 2 ] && { [ "$2" = 0 ] || [ "$2" = 1 ]; } || usage
    apply_controls_state "$2"
    exit $?
fi

mode=install
case "${1:-}" in
    --update) mode=update; shift ;;
    --uninstall) mode=uninstall; shift ;;
    --enable-controls) mode=enable; shift ;;
    --disable-controls) mode=disable; shift ;;
esac
if [ "$mode" != install ] && [ "$#" -gt 0 ]; then usage; fi
if [ "$(id -u)" = 0 ] && { [ "$mode" = install ] || [ "$mode" = update ] || [ "$mode" = uninstall ]; }; then
    echo "Run install, update and uninstall as the agent account, not as root; use sudo only for controls." >&2
    exit 1
fi

if [ "$mode" = uninstall ]; then
    if [ ! -e "$config" ] && [ ! -e "$destination" ] && [ ! -e "$unit_file" ]; then
        echo "No Vast Monitor agent installation was found for this account." >&2
        exit 1
    fi
    if [ -f "$unit_file" ]; then
        if systemctl --user show-environment >/dev/null 2>&1; then
            systemctl --user disable --now vast-monitor-agent.service >/dev/null 2>&1 || true
        fi
        rm -f "$unit_file"
        systemctl --user daemon-reload >/dev/null 2>&1 || true
    fi
    if [ -f "$config/agent.pid" ]; then
        old_pid=$(tr -cd '0-9' < "$config/agent.pid" 2>/dev/null || true)
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            kill "$old_pid" 2>/dev/null || true
        fi
    fi
    rm -f "$destination" "$destination.new"
    if [ -n "${HOME:-}" ] && [ "$config" = "$HOME/.config/vast-monitor-agent" ]; then
        rm -rf "$config"
    fi
    if [ "$(id -u)" = 0 ]; then
        rm -f "$system_helper" "$sudoers_file"
    else
        removed=0
        if command -v sudo >/dev/null 2>&1; then
            if sudo -n rm -f "$system_helper" "$sudoers_file" 2>/dev/null; then
                removed=1
            elif [ -r /dev/tty ] && sudo rm -f "$system_helper" "$sudoers_file" </dev/tty 2>/dev/null; then
                removed=1
            fi
        fi
        if [ "$removed" = 0 ] && { [ -e "$system_helper" ] || [ -e "$sudoers_file" ]; }; then
            echo "Power and fan controls stay enabled on this host. Remove $system_helper and $sudoers_file as an administrator to revoke them." >&2
        fi
    fi
    echo "Vast Monitor agent removed from this account."
    exit 0
fi

if [ "$mode" = enable ] || [ "$mode" = disable ]; then
    if [ "$(id -u)" != 0 ]; then
        if ! command -v sudo >/dev/null 2>&1; then
            echo "Run this command as an administrator (sudo) to change power and fan controls." >&2
            exit 1
        fi
        if ! sudo -n true 2>/dev/null; then
            if [ -r /dev/tty ]; then
                sudo -v </dev/tty || { echo "Administrator access is required to change power and fan controls." >&2; exit 1; }
            else
                echo "Run this command as an administrator (sudo) to change power and fan controls." >&2
                exit 1
            fi
        fi
    fi
    source_user=$(id -un)
    if [ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ]; then source_user=$SUDO_USER; fi
    if [ "$(id -u)" = 0 ] && [ "$source_user" = root ]; then
        echo "Invoke controls as the agent account or through sudo from that account." >&2; exit 1
    fi
    source_home="$HOME"
    if [ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ]; then
        source_home=$(getent passwd "$source_user" | cut -d: -f6)
        [ -n "$source_home" ] || { echo "Cannot determine target home." >&2; exit 1; }
    fi
    update_state() {
        if [ "$(id -u)" = 0 ] && [ "$source_user" != root ]; then
            source_uid=$(id -u "$source_user")
            runuser -u "$source_user" -- env HOME="$source_home" XDG_RUNTIME_DIR="/run/user/$source_uid" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$source_uid/bus" sh -s -- --apply-controls-state "$1" < "$(pwd)/install-user.sh"
        else
            apply_controls_state "$1"
        fi
    }
    if [ "$mode" = enable ]; then
        # Explicitly revoke legacy group-writable or world-accessible helpers,
        # but retain a restricted helper until the replacement has passed
        # digest checking.
        if [ -e "$system_helper" ]; then
            helper_mode=$(as_admin stat -c '%a' "$system_helper" 2>/dev/null || true)
            if helper_mode_is_unsafe "$helper_mode"; then
                as_admin rm -f "$system_helper" || {
                    echo "Could not revoke unsafe legacy helper: $system_helper" >&2; exit 1;
                }
                # Do not leave controls marked enabled without a safe helper.
                update_state 0 >/dev/null 2>&1 || true
            fi
        fi
        as_admin rm -f "$sudoers_file"
        source_binary="$source_home/.local/bin/vast-monitor-agent"
        if [ ! -x "$source_binary" ]; then
            echo "Install the Vast Monitor agent first." >&2
            exit 1
        fi
        # The expected digest must come from an independently trusted channel,
        # not the release download or its adjacent checksum file.
        trusted=${VAST_AGENT_TRUSTED_SHA256:-}
        case "$trusted" in *[!0123456789abcdef]*|'') echo "Set VAST_AGENT_TRUSTED_SHA256 to the independently verified agent SHA-256 before enabling controls." >&2; exit 1 ;; esac
        [ "${#trusted}" = 64 ] || { echo "Invalid trusted SHA-256." >&2; exit 1; }
        command -v setfacl >/dev/null && command -v getfacl >/dev/null && command -v sha256sum >/dev/null || {
            echo "Controls require setfacl, getfacl and sha256sum." >&2; exit 1;
        }
        source_uid=$(id -u "$source_user")
        as_admin install -d -m 755 "$(dirname "$system_helper")"
        # Refuse an unsafe parent; root staging must not be user-replaceable.
        parent=$(dirname "$system_helper")
        [ ! -L "$parent" ] && [ "$(as_admin stat -c '%u:%a' "$parent")" = 0:755 ] || {
            echo "Unsafe helper directory: $parent" >&2; exit 1;
        }
        stage=$(as_admin mktemp -d "$parent/.vast-monitor-helper.XXXXXXXX") || {
            echo "Could not create helper staging directory." >&2; exit 1;
        }
        # Clear inherited access and default ACLs from staging before creating
        # or tagging the helper; its access must come only from the named-user
        # ACL below.
        if ! as_admin setfacl -b -k "$stage"; then
            as_admin rm -rf "$stage"
            echo "Could not clear inherited ACLs from the helper staging directory." >&2; exit 1
        fi
        if ! as_admin install -m 600 "$source_binary" "$stage/helper" ||
           [ "$(as_admin sha256sum "$stage/helper" | cut -d' ' -f1)" != "$trusted" ]; then
            as_admin rm -rf "$stage"
            if [ ! -e "$system_helper" ]; then update_state 0 >/dev/null 2>&1 || true; fi
            echo "Agent digest mismatch; privileged helper was not installed." >&2
            exit 1
        fi
        # Named-user ACL, not a shared group: existing sessions can execute it
        # without gaining access for other accounts. The default group is root.
        if ! as_admin chown root:root "$stage/helper" ||
           ! as_admin chmod 4700 "$stage/helper" ||
           ! as_admin setfacl -b "$stage/helper" ||
           ! as_admin setfacl -m "u:$source_uid:--x,g::---,m::--x,o::---" "$stage/helper" ||
           ! as_admin chmod u+s "$stage/helper" ||
           ! verify_restricted_helper "$stage/helper"; then
            as_admin rm -rf "$stage"
            as_admin rm -f "$sudoers_file"
            if [ ! -e "$system_helper" ]; then update_state 0 >/dev/null 2>&1 || true; fi
            echo "Could not install restricted helper." >&2; exit 1
        fi
        if ! as_admin mv -f "$stage/helper" "$system_helper"; then
            as_admin rm -rf "$stage"
            as_admin rm -f "$sudoers_file"
            if [ ! -e "$system_helper" ]; then update_state 0 >/dev/null 2>&1 || true; fi
            echo "Could not install restricted helper." >&2; exit 1
        fi
        if ! verify_restricted_helper "$system_helper"; then
            as_admin rm -f "$system_helper" "$sudoers_file"
            update_state 0 || true
            echo "Restricted helper verification failed; power and fan controls were not enabled." >&2
            exit 1
        fi
        as_admin rmdir "$stage"
        as_admin rm -f "$sudoers_file"
        update_state 1 || { echo "Helper installed, but enabling the agent failed." >&2; exit 1; }
        echo "Power and fan controls enabled for the Vast Monitor agent."
    else
        as_admin rm -f "$sudoers_file" "$system_helper"
        update_state 0 || { echo "Helper revoked, but restarting the agent failed." >&2; exit 1; }
        echo "Power and fan controls disabled. Fan and power changes are no longer allowed until enabled again."
    fi
    exit 0
fi

if [ "$mode" = update ]; then
    if [ ! -d "$config" ]; then
        echo "No installed Vast Monitor agent was found at $config. Run the installer first." >&2
        exit 1
    fi
    new_binary="./vast-monitor-agent"
    if [ ! -x "$new_binary" ]; then
        if [ -r "$HOME/.cargo/env" ]; then . "$HOME/.cargo/env"; fi
        command -v cargo >/dev/null || {
            echo "This build has no prebuilt agent binary and Cargo is not installed." >&2
            exit 1
        }
        cargo build --release
        new_binary="target/release/vast-monitor-agent"
    fi

    # Recover the address, port and Docker setting of the installed agent.
    bind=""
    docker=""
    controls=""
    if [ -r "$config/agent.env" ]; then
        bind=$(sed -n 's/^VAST_AGENT_BIND=//p' "$config/agent.env" | head -n 1)
        docker=$(sed -n 's/^VAST_AGENT_DOCKER=//p' "$config/agent.env" | head -n 1)
        controls=$(sed -n 's/^VAST_AGENT_CONTROLS=//p' "$config/agent.env" | head -n 1)
    fi
    if [ -z "$bind" ] && [ -r "$unit_file" ]; then
        bind=$(sed -n 's/^Environment=VAST_AGENT_BIND=//p' "$unit_file" | head -n 1)
        docker=$(sed -n 's/^Environment=VAST_AGENT_DOCKER=//p' "$unit_file" | head -n 1)
    fi
    if [ -z "$controls" ] && [ -r "$unit_file" ]; then
        controls=$(sed -n 's/^Environment="\{0,1\}VAST_AGENT_CONTROLS=\([01]\)"\{0,1\}$/\1/p' "$unit_file" | head -n 1)
    fi
    # Older installations had no switch; installing the helper was opt-in.
    if [ -z "$controls" ] && [ -f "$system_helper" ]; then controls=1; fi
    [ "$controls" = 1 ] || controls=0
    pid=""
    if [ -f "$config/agent.pid" ]; then
        pid=$(tr -cd '0-9' < "$config/agent.pid" 2>/dev/null || true)
    fi
    if [ -z "$bind" ] && [ -n "$pid" ] && [ -r "/proc/$pid/environ" ]; then
        bind=$(tr '\0' '\n' < "/proc/$pid/environ" | sed -n 's/^VAST_AGENT_BIND=//p' | head -n 1)
        docker=$(tr '\0' '\n' < "/proc/$pid/environ" | sed -n 's/^VAST_AGENT_DOCKER=//p' | head -n 1)
    fi
    if [ -z "$bind" ] && [ -r "$config/agent.log" ]; then
        bind=$(sed -n 's|^Vast Monitor Agent listening on https://||p' "$config/agent.log" | tail -n 1)
    fi
    case "$bind" in ?*:?*) ;; *) bind="" ;; esac

    mkdir -p "$bin_dir"
    install -m 755 "$new_binary" "$destination.new"
    mv -f "$destination.new" "$destination"

    restarted=0
    # Never copy the mutable user binary into a setuid helper on update.
    # Refresh only after an administrator supplies an independent digest.
    if [ -f "$system_helper" ] || [ -e "$sudoers_file" ]; then
        requested_controls=$controls
        legacy=0
        if [ -e "$system_helper" ]; then
            helper_mode=$(stat -c '%a' "$system_helper" 2>/dev/null || true)
            if helper_mode_is_unsafe "$helper_mode"; then legacy=1; fi
        fi
        if [ "$legacy" = 1 ]; then
            sh ./install-user.sh --disable-controls || {
                echo "Unsafe legacy helper could not be revoked; administrator action required." >&2; exit 1;
            }
            controls=0
        fi
        if [ "$requested_controls" = 1 ] && [ -n "${VAST_AGENT_TRUSTED_SHA256:-}" ]; then
            sh ./install-user.sh --enable-controls || {
                echo "Helper refresh failed; an existing restricted helper was retained." >&2; exit 1;
            }
            controls=1
        elif [ "$requested_controls" = 1 ]; then
            echo "Existing helper was not refreshed; supply an independently trusted SHA-256 to refresh it." >&2
        fi
    fi
    # Remove the obsolete sudoers rule whenever no helper remains or controls
    # are disabled, and whenever a stale rule is present at all.
    if [ -e "$sudoers_file" ] || [ "$controls" != 1 ] || [ ! -f "$system_helper" ]; then
        if ! remove_stale_sudoers; then
            echo "Could not remove stale $sudoers_file; remove it as an administrator." >&2
            exit 1
        fi
    fi
    if [ -f "$unit_file" ] && systemctl --user show-environment >/dev/null 2>&1; then
        if [ -n "$bind" ]; then
            printf 'VAST_AGENT_BIND=%s\nVAST_AGENT_DOCKER=%s\nVAST_AGENT_CONTROLS=%s\n' "$bind" "${docker:-0}" "$controls" > "$config/agent.env"
        fi
        # Older units wrote NoNewPrivileges=yes, which stops the setuid control helper from elevating.
        if [ -r "$unit_file" ] && grep -q '^NoNewPrivileges=' "$unit_file" 2>/dev/null; then
            if sed '/^NoNewPrivileges=/d' "$unit_file" > "$unit_file.tmp"; then
                mv -f "$unit_file.tmp" "$unit_file"
                echo "Removed NoNewPrivileges from the Vast Monitor agent service so the control helper can run."
            else
                rm -f "$unit_file.tmp"
            fi
            systemctl --user daemon-reload >/dev/null 2>&1 || true
        fi
        if systemctl --user restart vast-monitor-agent.service; then
            restarted=1
            echo "Vast Monitor agent updated and restarted (systemd user service)."
            ensure_linger
        else
            echo "Could not restart the systemd user service. Starting the agent as a background process." >&2
            systemctl --user stop vast-monitor-agent.service >/dev/null 2>&1 || true
            rm -f "$unit_file"
            systemctl --user daemon-reload >/dev/null 2>&1 || true
        fi
    fi
    if [ "$restarted" = 0 ]; then
        if [ -z "$bind" ]; then
            echo "The agent binary was updated, but the agent is not running and its settings could not be read." >&2
            echo "Remove it with --uninstall and run the installer again." >&2
            exit 1
        fi
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            tries=0
            while kill -0 "$pid" 2>/dev/null && [ "$tries" -lt 30 ]; do
                sleep 0.1
                tries=$((tries + 1))
            done
        fi
        printf 'VAST_AGENT_BIND=%s\nVAST_AGENT_DOCKER=%s\nVAST_AGENT_CONTROLS=%s\n' "$bind" "${docker:-0}" "$controls" > "$config/agent.env"
        VAST_AGENT_BIND="$bind" VAST_AGENT_DOCKER="${docker:-0}" VAST_AGENT_CONTROLS="$controls" \
            nohup "$destination" </dev/null >"$config/agent.log" 2>&1 &
        new_pid=$!
        sleep 1
        if ! kill -0 "$new_pid" 2>/dev/null; then
            echo "The updated agent could not start. See $config/agent.log." >&2
            exit 1
        fi
        printf '%s\n' "$new_pid" > "$config/agent.pid"
        echo "Vast Monitor agent updated and restarted (background process)."
    fi
    exit 0
fi

if [ -e "$config" ]; then
    echo "A Vast Monitor agent is already installed for this account ($config)." >&2
    echo "Upgrade the binary with --update or remove it with --uninstall." >&2
    exit 1
fi

docker=auto
service=1
controls=0
controls_set=0
interactive=0
if [ "$#" -eq 0 ]; then
    interactive=1
    command -v python3 >/dev/null || { echo "The terminal setup needs python3." >&2; exit 1; }
    choices=$(python3 setup-ui.py endpoint)
    read -r ip port <<CHOICES
$choices
CHOICES
else
    ip=$1
    port=9455
    shift
    if [ "$#" -gt 0 ]; then
        case "$1" in --*) ;; *) port=$1; shift ;; esac
    fi
    for option do
        case "$option" in
            --docker) docker=1 ;;
            --no-docker) docker=0 ;;
            --no-service) service=0 ;;
            --controls) controls=1; controls_set=1 ;;
            --no-controls) controls=0; controls_set=1 ;;
            *) usage ;;
        esac
    done
fi
case "$ip" in ""|*[!0-9.]*) usage ;; esac
case "$port" in ""|*[!0-9]*) usage ;; esac
awk -v ip="$ip" -v port="$port" 'BEGIN {
    if (port !~ /^[1-9][0-9]*$/ || port > 65535) exit 1
    if (split(ip, octet, ".") != 4) exit 1
    for (i = 1; i <= 4; i++) {
        if (octet[i] !~ /^(0|[1-9][0-9]*)$/ || octet[i] > 255) exit 1
    }
    if (octet[1] != 10 && octet[1] != 127 &&
        !(octet[1] == 192 && octet[2] == 168) &&
        !(octet[1] == 172 && octet[2] >= 16 && octet[2] <= 31)) exit 1
}' || usage

for program in python3 openssl timeout; do
    command -v "$program" >/dev/null || { echo "Required on the host: $program" >&2; exit 1; }
done
if [ "$service" = 1 ] && ! systemctl --user show-environment >/dev/null 2>&1; then
    echo "No systemd user session detected. Starting the agent as a background process." >&2
    service=0
fi
if [ "$docker" = auto ]; then
    docker=0
    if command -v docker >/dev/null && timeout 8s docker version --format '{{.Server.Version}}' >/dev/null 2>&1; then
        docker=1
    fi
elif [ "$docker" = 1 ] && ! timeout 8s docker version --format '{{.Server.Version}}' >/dev/null; then
    echo "This user cannot read Docker. Use an account with existing Docker access or omit --docker." >&2
    exit 1
fi

mkdir -p "$HOME/.local/bin" "$HOME/.config"
setup="$(mktemp -d "$HOME/.config/.vast-monitor-agent.XXXXXXXX")"
trap 'rm -rf "$setup"' EXIT
trap 'exit 1' HUP INT TERM
python3 setup-ui.py password "$setup"
if [ "$controls_set" = 0 ] && [ -t 0 ] && [ -r /dev/tty ]; then
    printf '\nAllow GPU power and fan control from Vast Monitor? It installs a small helper that lets the agent change GPU power limits and fan speeds. [y/N]: ' >&2
    answer=""
    read -r answer </dev/tty || answer=""
    case "$answer" in y|Y|yes|YES) controls=1 ;; *) controls=0 ;; esac
fi
binary="target/release/vast-monitor-agent"
if [ -x "./vast-monitor-agent" ]; then
    binary="./vast-monitor-agent"
else
    if [ -r "$HOME/.cargo/env" ]; then . "$HOME/.cargo/env"; fi
    command -v cargo >/dev/null || { echo "Install stable Rust and Cargo to build the agent." >&2; exit 1; }
    cargo build --release
fi

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -sha256 -days 365 \
    -noenc -subj '/CN=Vast Monitor Agent' \
    -addext "subjectAltName=IP:$ip" -addext 'extendedKeyUsage=serverAuth' \
    -keyout "$setup/key.pem" -out "$setup/cert.pem"
requested_controls=$controls
controls=0
printf 'VAST_AGENT_BIND=%s:%s\nVAST_AGENT_DOCKER=%s\nVAST_AGENT_CONTROLS=%s\n' "$ip" "$port" "$docker" "$controls" > "$setup/agent.env"
install -m 755 "$binary" "$destination"
mv "$setup" "$config"

if [ "$service" = 1 ]; then
    mkdir -p "$unit_dir"
    cat > "$unit_file" <<UNIT
[Unit]
Description=Vast Monitor system telemetry agent
StartLimitIntervalSec=0

[Service]
Environment=VAST_AGENT_BIND=$ip:$port
Environment=VAST_AGENT_DOCKER=$docker
Environment=VAST_AGENT_CONTROLS=$controls
ExecStart=%h/.local/bin/vast-monitor-agent
Restart=on-failure
RestartSec=5
# NoNewPrivileges=yes would block the setuid control helper, so the unit leaves it unset.
UMask=0077

[Install]
WantedBy=default.target
UNIT

    if systemctl --user daemon-reload >/dev/null 2>&1 &&
        systemctl --user enable --now vast-monitor-agent.service; then
        ensure_linger
    else
        echo "Could not start the systemd user service. Starting the agent as a background process instead." >&2
        systemctl --user disable vast-monitor-agent.service >/dev/null 2>&1 || true
        rm -f "$unit_file"
        systemctl --user daemon-reload >/dev/null 2>&1 || true
        service=0
    fi
fi
if [ "$service" = 0 ]; then
    VAST_AGENT_BIND="$ip:$port" VAST_AGENT_DOCKER="$docker" VAST_AGENT_CONTROLS="$controls" \
        nohup "$destination" </dev/null >"$config/agent.log" 2>&1 &
    pid=$!
    sleep 1
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "The agent could not start. See $config/agent.log." >&2
        exit 1
    fi
    printf '%s\n' "$pid" > "$config/agent.pid"
fi

if [ "$requested_controls" = 1 ]; then
    if [ "$(id -u)" = 0 ] || { [ -t 0 ] && [ -r /dev/tty ] && command -v sudo >/dev/null 2>&1; }; then
        if sh ./install-user.sh --enable-controls; then
            controls=1
        else
            echo "Power and fan control is not enabled yet. Enable it later with: sh ./install-user.sh --enable-controls" >&2
        fi
    else
        echo "Power and fan control needs an administrator on this host. Enable it later with: sh ./install-user.sh --enable-controls" >&2
    fi
fi

fingerprint=$(openssl x509 -in "$config/cert.pem" -noout -sha256 -fingerprint)
code=$(printf '%s\n' "${fingerprint#*=}" | tr -d ':' | cut -c1-20 | sed 's/..../&-/g; s/-$//')
[ "${#code}" -eq 24 ] || { echo "Could not read the host verification code." >&2; exit 1; }
printf '\nAgent address  %s:%s\nHost ID  %s\n\n' "$ip" "$port" "$code"
printf 'In Vast Monitor, open Vitals → Connect host → Direct agent. Compare the Host ID displayed in the app with the one above.\n'
if [ "$controls" = 0 ]; then
    printf '\nGPU power and fan control is off. Turn it on later on this host:\n  curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --enable-controls\n' >&2
fi
