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
cd "$(dirname "$0")"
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

mode=install
case "${1:-}" in
    --update) mode=update; shift ;;
    --uninstall) mode=uninstall; shift ;;
    --enable-controls) mode=enable; shift ;;
    --disable-controls) mode=disable; shift ;;
esac
if [ "$mode" != install ] && [ "$#" -gt 0 ]; then usage; fi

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
    as_admin() {
        if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
    }
    if [ "$mode" = enable ]; then
        # May run through sudo: keep the caller's HOME when it holds the agent, else use SUDO_USER's home.
        source_user="${SUDO_USER:-$(id -un)}"
        source_home="${HOME:-}"
        source_binary="$source_home/.local/bin/vast-monitor-agent"
        if [ ! -x "$source_binary" ] && [ -n "${SUDO_USER:-}" ]; then
            fallback_home=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true)
            if [ -n "$fallback_home" ] && [ -x "$fallback_home/.local/bin/vast-monitor-agent" ]; then
                source_home="$fallback_home"
                source_binary="$source_home/.local/bin/vast-monitor-agent"
            fi
        fi
        if [ ! -x "$source_binary" ]; then
            echo "Install the Vast Monitor agent first." >&2
            exit 1
        fi
        as_admin install -d -m 755 "$(dirname "$system_helper")"
        as_admin install -m 4755 "$source_binary" "$system_helper"
        tmp_sudoers=$(mktemp)
        printf '%s\n' "$source_user ALL=(root) NOPASSWD: $system_helper --control *" > "$tmp_sudoers"
        as_admin install -d -m 755 "$sudoers_dir"
        as_admin install -m 440 "$tmp_sudoers" "$sudoers_file"
        rm -f "$tmp_sudoers"
        if command -v visudo >/dev/null && ! as_admin visudo -cqf "$sudoers_file"; then
            as_admin rm -f "$sudoers_file"
            echo "Could not write a valid sudoers rule; power and fan controls were not enabled." >&2
            exit 1
        fi
        # Older installs wrote NoNewPrivileges=yes, which stops the setuid helper from elevating.
        unit_target="$source_home/.config/systemd/user/vast-monitor-agent.service"
        if [ -r "$unit_target" ] && grep -q '^NoNewPrivileges=' "$unit_target" 2>/dev/null; then
            if sed '/^NoNewPrivileges=/d' "$unit_target" > "$unit_target.tmp"; then
                if [ "$(id -u)" = 0 ]; then
                    chown "$source_user" "$unit_target.tmp" 2>/dev/null || true
                    mv -f "$unit_target.tmp" "$unit_target"
                else
                    mv -f "$unit_target.tmp" "$unit_target"
                fi
                if [ "$(id -u)" != 0 ] && systemctl --user show-environment >/dev/null 2>&1; then
                    systemctl --user daemon-reload >/dev/null 2>&1 || true
                    systemctl --user try-restart vast-monitor-agent.service >/dev/null 2>&1 || true
                else
                    echo "Restart the Vast Monitor agent service to apply the change." >&2
                fi
                echo "Removed NoNewPrivileges from the Vast Monitor agent service so the control helper can run."
            else
                rm -f "$unit_target.tmp"
            fi
        fi
        echo "Power and fan controls enabled for the Vast Monitor agent."
    else
        as_admin rm -f "$sudoers_file" "$system_helper"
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
    controls=0
    if [ -r "$config/agent.env" ]; then
        bind=$(sed -n 's/^VAST_AGENT_BIND=//p' "$config/agent.env" | head -n 1)
        docker=$(sed -n 's/^VAST_AGENT_DOCKER=//p' "$config/agent.env" | head -n 1)
        controls=$(sed -n 's/^VAST_AGENT_CONTROLS=//p' "$config/agent.env" | head -n 1)
    fi
    if [ -z "$bind" ] && [ -r "$unit_file" ]; then
        bind=$(sed -n 's/^Environment=VAST_AGENT_BIND=//p' "$unit_file" | head -n 1)
        docker=$(sed -n 's/^Environment=VAST_AGENT_DOCKER=//p' "$unit_file" | head -n 1)
        [ -n "$controls" ] || controls=$(sed -n 's/^Environment="\{0,1\}VAST_AGENT_CONTROLS=//p' "$unit_file" | head -n 1)
    fi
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
    # Keep the setuid control helper in step with the updated binary, even when the
    # update runs as the desktop user (passwordless sudo first, then a terminal prompt).
    if [ -f "$system_helper" ]; then
        if [ "$(id -u)" = 0 ]; then
            install -m 4755 "$destination" "$system_helper"
        elif command -v sudo >/dev/null 2>&1; then
            if sudo -n install -m 4755 "$destination" "$system_helper" 2>/dev/null; then
                :
            elif [ -r /dev/tty ] && sudo -v </dev/tty 2>/dev/null &&
                 sudo install -m 4755 "$destination" "$system_helper" 2>/dev/null; then
                :
            else
                echo "The Vast Monitor control helper is still the previous version. Refresh it with: sudo install -m 4755 \"$destination\" \"$system_helper\"" >&2
            fi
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
        :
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

if [ "$controls" = 1 ]; then
    if [ "$(id -u)" = 0 ]; then
        install -d -m 755 "$(dirname "$system_helper")"
        install -m 4755 "$destination" "$system_helper"
        printf '%s\n' "root ALL=(root) NOPASSWD: $system_helper --control *" > "$config/sudoers.tmp"
        install -d -m 755 "$sudoers_dir"
        install -m 440 "$config/sudoers.tmp" "$sudoers_file"
        rm -f "$config/sudoers.tmp"
    elif [ -t 0 ] && [ -r /dev/tty ] && command -v sudo >/dev/null 2>&1; then
        if sh ./install-user.sh --enable-controls </dev/tty; then
            :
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
