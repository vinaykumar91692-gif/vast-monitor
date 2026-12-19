# Vast Monitor Agent

The Rust agent monitors CPU, memory, swap, load, disk, network, NVIDIA GPUs, readable sensors and optional Docker containers on a Linux host. It serves live readings and up to an hour of minute samples over HTTPS.

## Install on the host

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh
```

The installer asks for the host’s private IPv4 address, port (default 9455) and a password, installs the release binary to `~/.local/bin/vast-monitor-agent`, creates `~/.config/vast-monitor-agent/` (password, certificate, settings) and starts a systemd user service — or a background process when there is no user systemd session. It prints the Host ID to compare in the app: **Vitals → Connect host → Direct agent**.

```sh
# update the binary and restart, keeping the address, certificate and Host ID
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --update
# stop the agent and remove its service, binary and configuration
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --uninstall
```

From a checkout of this repository run `./install-user.sh` to install, `./install-user.sh --update` to upgrade or `./install-user.sh --uninstall` to remove the agent. Install options: `PRIVATE_IPV4 [PORT] [--docker|--no-docker] [--no-service]`.

Full guide, options and diagnostics: [Linux agent setup](https://github.com/vinaykumar91692-gif/vast-monitor/blob/main/Linux-Agent-Setup.md).

## Build and test

```sh
cargo test --manifest-path agent/Cargo.toml
cargo build --release --manifest-path agent/Cargo.toml
```
