# Vast Monitor Agent

The Vast Monitor agent runs on the Linux host and serves telemetry over HTTPS. The desktop app connects directly to a private IPv4 address and port using the password set during installation. The installer displays a Host ID so you can identify the machine in the desktop app.

The agent reports CPU, RAM, swap, load, disk, network and readable hardware sensors. NVIDIA metrics use the host’s `nvidia-smi`. Docker metrics are optional and use `docker stats` under the existing login account. The service keeps up to an hour of minute samples in memory. History starts again after a restart.

It can also change **GPU power limits** (`nvidia-smi -pl`) and GPU fan speeds through NVML on the Controls page of the desktop apps.

## GPU power and fan control

GPU power and fan changes require privileged operations. The installer offers optional control setup that installs a root-owned copy of the agent binary at `/usr/local/libexec/vast-monitor-agent-helper` with execute-only named-account ACL access; no sudoers rule is installed. Telemetry does not require enabling controls, and you should review the installer and helper before enabling it.

Controls are enabled against an expected SHA-256 digest supplied in `VAST_AGENT_TRUSTED_SHA256`. The one-line installer computes this variable from the agent binary inside the signed-manifest-verified release archive before running the packaged installer, so answering **yes** at the prompt or using `--enable-controls` works without extra setup. `--disable-controls` and `--uninstall` do not need a digest.

For a manual enable from a checkout, set `VAST_AGENT_TRUSTED_SHA256` to the SHA-256 of the installed `~/.local/bin/vast-monitor-agent` binary obtained from an independently verified source: verify `Vast-Monitor-Agent-linux-<arch>.tar.gz` against the signed `Vast-Monitor-release-manifest.json`, extract `agent/vast-monitor-agent`, and hash that file with `sha256sum`. Do not treat the adjacent `.sha256` asset as independent proof.

```sh
# via the installer (no checkout needed; the verified digest is supplied automatically)
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --enable-controls
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --disable-controls
# from a checkout, as the agent account; the script invokes sudo itself
VAST_AGENT_TRUSTED_SHA256=<64-hex-digest> ./install-user.sh --enable-controls
./install-user.sh --disable-controls
```

Use `--update` to update the agent, and `--uninstall` to remove it and its control setup. An existing restricted helper stays in place until a replacement has been staged and matched the trusted digest; without `VAST_AGENT_TRUSTED_SHA256` the restricted helper is kept unrefreshed, while a legacy world-accessible helper is revoked and controls are not re-enabled.

The Controls page controls **GPU power limits** and **GPU fans** only. Motherboard / system fan control is not part of the agent or the apps. Without the helper the agent still serves telemetry and the Controls page shows a read-only note with the reason. On hosts without an NVIDIA driver or controllable fans the cards say so; GPU fan control also needs a driver that exposes the NVML fan control calls.

## Install on Linux

Run this on the Linux host, as the account that will own the agent:

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh
```

The installer pins an independent `agent-vMAJOR.MINOR.PATCH` release, not the latest desktop release, and downloads `Vast-Monitor-release-manifest.json`, its ECDSA P-256 SHA-256 signature `Vast-Monitor-release-manifest.sig`, and `Vast-Monitor-Agent-linux-x86_64.tar.gz` or `Vast-Monitor-Agent-linux-aarch64.tar.gz` from that exact tag. It verifies the manifest signature with the embedded release public key, then checks the archive's exact size and SHA-256 against the signed manifest before extracting the packaged installer, `setup-ui.py`, `README.md` and `vast-monitor-agent`. There is no source fallback and no release files are fetched from a mutable branch: unsupported architectures (anything other than x86_64 or aarch64), missing or unsigned manifests, wrong versions, size or digest mismatches, and invalid archives fail closed before `install-user.sh` runs. Setup needs Python 3, OpenSSL 3, `curl`, `tar`, `timeout` and GNU coreutils on the host; building from a checkout also needs a [current stable Rust toolchain](https://rust-lang.org/install/) and a C compiler.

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

This verifies the signed release manifest and archive, replaces `~/.local/bin/vast-monitor-agent` and restarts the service (or the background process) with the same address, port and Docker setting. The bootstrap computes `VAST_AGENT_TRUSTED_SHA256` from the manifest-verified binary before running the packaged installer, so an existing restricted control helper is refreshed to the verified binary. The certificate, password and Host ID stay the same, so the desktop app keeps working without reconnecting.

From a checkout run `cd agent && ./install-user.sh --update` — it rebuilds with Cargo when there is no release binary next to the script. Set `VAST_AGENT_TRUSTED_SHA256` to the verified new binary digest to refresh a restricted helper; without it, the working restricted helper is preserved unrefreshed and a legacy world-accessible helper is revoked without re-enabling controls.

An updater or helper installed before signed-manifest verification is a one-time trust boundary: the signed installer verifies the replacement and revokes legacy helpers, but it cannot retroactively authenticate what was already on the host. Verify or remove such an installation before relying on it.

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
