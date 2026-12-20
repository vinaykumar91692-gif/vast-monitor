# Vast Monitor Agent

The Vast Monitor agent runs on the Linux host and serves telemetry over HTTPS. The desktop app connects directly to a private IPv4 address and port using the password set during installation. The installer displays a Host ID so you can identify the machine in the desktop app.

The agent reports CPU, RAM, swap, load, disk, network and readable hardware sensors. NVIDIA metrics use the host’s `nvidia-smi`. Docker metrics are optional and use `docker stats` under the existing login account. The service keeps up to an hour of minute samples in memory. History starts again after a restart.

It can also change **GPU power limits** (`nvidia-smi -pl`) and **fan speeds** — GPU fans per fan through NVML, motherboard CPU / system fans through hwmon PWM channels — for the Vitals page of the desktop apps.

## GPU power and fan control

The installer asks whether to allow power and fan control. The changes themselves need root on the host, so the agent does not run as root: it calls a small root helper at `/usr/local/libexec/vast-monitor-agent-helper` (a copy of the agent binary) with `--control` arguments. A sudoers rule in `/etc/sudoers.d/vast-monitor-agent` allows only that helper for the installing account, and the helper validates every argument — a GPU index, a watt limit, a hwmon device/channel and a percentage — before writing any `/sys/class/hwmon` attribute or running `nvidia-smi` / NVML.

The installer asks whether to allow power and fan control (also when an address and port are passed as arguments); when you answer **y** it runs `sudo` once (asking for your administrator password on the terminal) to install the helper and removes `NoNewPrivileges=yes` from the agent’s systemd user unit — with that setting the setuid helper cannot elevate and the app shows “The Vast Monitor control helper needs root privileges.” You can enable or revoke it later on the host:

```sh
# via the installer (no checkout needed)
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --enable-controls
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --disable-controls
# from a checkout of this repository
./install-user.sh --enable-controls     # asks for your administrator password via sudo
./install-user.sh --disable-controls    # revoke it again
```

`--update` refreshes the helper copy along with the binary, repairs the service unit if it still has `NoNewPrivileges=yes`, and `--uninstall` removes the helper and the sudoers rule.

Fan names on the Controls page come from whatever the host exposes: hwmon labels (`pwmN_label` / `fanN_label`), or the standard lm-sensors configuration — add a `label` for your board to `/etc/sensors.d/` (for example inside `chip "nct6798-*"` add `label fan1 "CPU Fan"` and `label fan2 "CHA_FAN1"`). A fan's name can also be picked in the app (click the fan name) — that choice is saved in `~/.config/vast-monitor-agent/controls.json` under `fanRoles` and overrides the labels. A motherboard fan type already in use can’t be selected on another controller. Change the current controller’s type first. **Automatic** is also unavailable when the detected type is in use elsewhere. This does not limit the dedicated fan controls for individual GPUs. Without the helper the agent still serves telemetry and the Vitals page shows the power and fan cards in read-only mode with the reason. On hosts without an NVIDIA driver or controllable fans the cards say so; GPU fan control also needs a driver that exposes the NVML fan control calls.

## Install on Linux

Run this on the Linux host, as the account that will own the agent:

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh
```

The installer downloads the latest release binary for the machine’s architecture (x86_64 or aarch64), verifies its SHA-256 checksum and runs the setup wizard. If no release binary matches, it builds from source — that path needs a [current stable Rust toolchain](https://rust-lang.org/install/), a C compiler and Cargo registry access. Either way, setup needs Python 3, OpenSSL 3 and GNU coreutils on the host.

The terminal wizard lists private IPv4 addresses on active interfaces. Pick the LAN address your desktop can reach or enter it manually, choose a port (default `9455`), then set a password of at least 12 characters. The installer hides password input. Docker monitoring uses the current account’s existing Docker access when available.

The installer starts a systemd user service when available. Otherwise it starts a background process and writes its log to `~/.config/vast-monitor-agent/agent.log`. On hosts without systemd, arrange for your service manager to start the agent after reboot if you need it to remain available. To keep a systemd user service running after logout or start it before login, the host administrator can enable lingering for that user with `loginctl enable-linger USER`.

In Vast Monitor, open **Vitals → Connect host → Direct agent** and enter the host IP, port, and password. Compare the **Host ID** shown in Vast Monitor with the one the installer displays on that host, then select **Code matches**. If the host uses a firewall, allow the chosen TCP port from your desktop or its trusted LAN subnet.

To skip the address and port prompts, pass them on the command line — the password is still asked in the terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- 192.168.1.50 9455
```

Add `--no-docker` to skip Docker metrics and `--no-service` to skip the systemd user service. From a checkout of this repository, run `cd agent && ./install-user.sh` with the same arguments.

## Update

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --update
```

This downloads the latest release binary, verifies the checksum, replaces `~/.local/bin/vast-monitor-agent` and restarts the service (or the background process) with the same address, port and Docker setting. The certificate, password and Host ID stay the same, so the desktop app keeps working without reconnecting. From a checkout run `cd agent && ./install-user.sh --update` — it rebuilds with Cargo when there is no release binary next to the script.

## Uninstall

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --uninstall
```

Stops and disables the systemd user service (or kills the background process), removes the unit file, `~/.local/bin/vast-monitor-agent` and `~/.config/vast-monitor-agent` (password, certificate, settings, log). From a checkout: `cd agent && ./install-user.sh --uninstall`.

## Diagnose

- Service status: `systemctl --user status vast-monitor-agent` · logs: `journalctl --user -u vast-monitor-agent --since today`.
- Background process (no systemd user session): log at `~/.config/vast-monitor-agent/agent.log`, PID at `~/.config/vast-monitor-agent/agent.pid`.
- Is it listening? `ss -ltn | grep 9455` (replace the port if you chose another).
- Firewall: allow the chosen TCP port from your desktop or its trusted LAN subnet.

The TLS certificate created by the installer lasts one year. When replacing it, generate it with an IP Subject Alternative Name matching the listen address and restart the agent. To look up the Host ID of an existing installation, run this on the host and match it in Vast Monitor when reconnecting:

```sh
openssl x509 -in ~/.config/vast-monitor-agent/cert.pem -noout -sha256 -fingerprint |
  cut -d= -f2 | tr -d ':' | cut -c1-20 | sed 's/..../&-/g; s/-$//'
```
