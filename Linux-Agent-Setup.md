# Vast Monitor Agent

The Rust agent runs on the Linux host and serves telemetry over HTTPS. The Mac connects directly to a private IPv4 address and port using the password set during installation. The app asks you to verify the host certificate on first connection.

The agent reports CPU, RAM, swap, load, disk, network and readable hardware sensors. NVIDIA metrics use the host’s `nvidia-smi`. Docker metrics are optional and use `docker stats` under the existing login account. The service keeps up to an hour of minute samples in memory. History starts again after a restart.

## Install on Linux

On the Linux host, run the GitHub installer as the account that will own the agent. It uses an available release binary or builds from source. Python 3, OpenSSL 3, and GNU coreutils are required for setup. The source build also requires a [current stable Rust toolchain](https://rust-lang.org/install/), a C compiler, and Cargo registry access.

```sh
curl -fsSLo install-vast-agent.sh https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh
sh install-vast-agent.sh
```

To install from a local source archive, use:

```sh
tar -xzf Vast-Monitor-Agent-source.tar.gz
cd agent
./install-user.sh
```

The terminal wizard lists private IPv4 addresses on active interfaces. Pick the LAN address your Mac can reach or enter it manually, choose a port (default `9455`), then set a password. The installer hides password input. Docker monitoring uses the current account’s existing Docker access when available.

The installer starts a systemd user service when available. Otherwise it prints a startup command for a terminal or another service manager. To skip systemd explicitly, supply your address and port with `--no-service`. To keep a systemd user service running after logout or start it before login, the host administrator can enable lingering for that user with `loginctl enable-linger USER`.

In Vast Monitor on the Mac, open **Vitals → Connect host → Direct agent** and enter the host IP, port, and password. Before clicking **Trust certificate**, compare the certificate fingerprint shown by the app with the one the installer printed. If the host uses a firewall, allow the chosen TCP port from your Mac or its trusted LAN subnet.

To supply the address and port on the command line, run `./install-user.sh 192.168.1.50 9455` with the actual host address. Use `--no-docker` to skip Docker metrics.

## Update or diagnose

To update the binary while keeping your pairing, run `cargo build --release`, install `target/release/vast-monitor-agent` to `~/.local/bin/vast-monitor-agent`, then run `systemctl --user restart vast-monitor-agent`. View service output with `journalctl --user -u vast-monitor-agent`.

The TLS certificate created by the installer lasts one year. When replacing it, generate it with an IP Subject Alternative Name matching the listen address. Print its fingerprint with `openssl x509 -in ~/.config/vast-monitor-agent/cert.pem -noout -sha256 -fingerprint`, then verify it in the Mac app when reconnecting.
