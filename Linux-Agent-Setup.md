# Vast Monitor Agent

The Rust agent runs on the Linux host and serves telemetry over HTTPS. The desktop app connects directly to a private IPv4 address and port using the password set during installation. The installer displays a Host ID so you can identify the machine in the desktop app.

The agent reports CPU, RAM, swap, load, disk, network and readable hardware sensors. NVIDIA metrics use the host’s `nvidia-smi`. Docker metrics are optional and use `docker stats` under the existing login account. The service keeps up to an hour of minute samples in memory. History starts again after a restart.

## Install on Linux

On the Linux host, run the GitHub installer as the account that will own the agent. It uses an available release binary or builds from source. Python 3, OpenSSL 3, and GNU coreutils are required for setup. The source build also requires a [current stable Rust toolchain](https://rust-lang.org/install/), a C compiler, and Cargo registry access.

```sh
curl -fsSLo install-vast-agent.sh https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh
sh install-vast-agent.sh
```

To install from a checkout of this repository, open its root directory and run:

```sh
cd agent
./install-user.sh
```

The terminal wizard lists private IPv4 addresses on active interfaces. Pick the LAN address your desktop can reach or enter it manually, choose a port (default `9455`), then set a password. The installer hides password input. Docker monitoring uses the current account’s existing Docker access when available.

The installer starts a systemd user service when available. Otherwise it starts a background process and writes its log to `~/.config/vast-monitor-agent/agent.log`. On hosts without systemd, arrange for your service manager to start the agent after reboot if you need it to remain available. To skip systemd explicitly, supply your address and port with `--no-service`. To keep a systemd user service running after logout or start it before login, the host administrator can enable lingering for that user with `loginctl enable-linger USER`.

In Vast Monitor, open **Vitals → Connect host → Direct agent** and enter the host IP, port, and password. Compare the **Host ID** shown in Vast Monitor with the one the installer displays on that host, then select **Code matches**. If the host uses a firewall, allow the chosen TCP port from your desktop or its trusted LAN subnet.

To supply the address and port on the command line, run `./install-user.sh 192.168.1.50 9455` with the actual host address. Use `--no-docker` to skip Docker metrics.

## Update or diagnose

To update the binary while keeping your connection, run `cargo build --release`, install `target/release/vast-monitor-agent` to `~/.local/bin/vast-monitor-agent`, then run `systemctl --user restart vast-monitor-agent`. View service output with `journalctl --user -u vast-monitor-agent`.

The TLS certificate created by the installer lasts one year. When replacing it, generate it with an IP Subject Alternative Name matching the listen address. To look up the Host ID on an existing installation, run the following in a terminal on the host. Match the ID displayed in Vast Monitor when reconnecting.

```sh
openssl x509 -in ~/.config/vast-monitor-agent/cert.pem -noout -sha256 -fingerprint |
  cut -d= -f2 | tr -d ':' | cut -c1-20 | sed 's/..../&-/g; s/-$//'
```
