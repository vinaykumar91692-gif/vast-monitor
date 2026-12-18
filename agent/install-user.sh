#!/bin/sh
set -eu
umask 077

usage() {
    echo "Usage: ./install-user.sh [PRIVATE_IPV4 [PORT] [--docker|--no-docker] [--no-service]]" >&2
    exit 2
}

[ "$(uname -s)" = Linux ] || { echo "Run this installer on the Linux host." >&2; exit 1; }
cd "$(dirname "$0")"
config="$HOME/.config/vast-monitor-agent"
unit_dir="$HOME/.config/systemd/user"
[ ! -e "$config" ] || { echo "Agent configuration already exists at $config. See README for updates." >&2; exit 1; }

docker=auto
service=1
if [ "$#" -eq 0 ]; then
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
install -m 755 "$binary" "$HOME/.local/bin/vast-monitor-agent"
mv "$setup" "$config"

if [ "$service" = 1 ]; then
    mkdir -p "$unit_dir"
    cat > "$unit_dir/vast-monitor-agent.service" <<UNIT
[Unit]
Description=Vast Monitor system telemetry agent
StartLimitIntervalSec=0

[Service]
Environment=VAST_AGENT_BIND=$ip:$port
Environment=VAST_AGENT_DOCKER=$docker
ExecStart=%h/.local/bin/vast-monitor-agent
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes
UMask=0077

[Install]
WantedBy=default.target
UNIT

    systemctl --user daemon-reload
    systemctl --user enable --now vast-monitor-agent.service
else
    VAST_AGENT_BIND="$ip:$port" VAST_AGENT_DOCKER="$docker" \
        nohup "$HOME/.local/bin/vast-monitor-agent" </dev/null >"$config/agent.log" 2>&1 &
    pid=$!
    sleep 1
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "The agent could not start. See $config/agent.log." >&2
        exit 1
    fi
    printf '%s\n' "$pid" > "$config/agent.pid"
fi

fingerprint=$(openssl x509 -in "$config/cert.pem" -noout -sha256 -fingerprint)
code=$(printf '%s\n' "${fingerprint#*=}" | tr -d ':' | cut -c1-20 | sed 's/..../&-/g; s/-$//')
[ "${#code}" -eq 24 ] || { echo "Could not read the host verification code." >&2; exit 1; }
printf '\nAgent address  %s:%s\nHost ID  %s\n\n' "$ip" "$port" "$code"
printf 'In Vast Monitor, open Vitals → Connect host → Direct agent. Compare the Host ID displayed in the app with the one above.\n'
